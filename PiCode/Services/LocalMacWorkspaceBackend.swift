//
//  LocalMacWorkspaceBackend.swift
//  PiCode
//
//  Full-capability macOS `WorkspaceBackend` wrapping local Git, Checkpoints,
//  multi-repo discovery, ProjectTrustService, ProjectFileIndex, and
//  SharedDocumentStore. Used for both pure local sessions AND local Managed
//  Daemon sync sessions (`isLocalManagedHost == true`) so Mac IDE features never
//  downgrade when syncing with iPhone/iPad.
//

import Foundation
import PieCore

final class LocalMacWorkspaceBackend: WorkspaceBackend, @unchecked Sendable {
    private let projectPath: String
    private let workspaceRootsProvider: @Sendable () -> [WorkspaceRootDescriptor]
    private let gitExecutableProvider: @Sendable () -> URL
    private let maxDiffBytesProvider: @Sendable () -> Int
    private let checkpointMaxUntrackedBytesProvider: @Sendable () -> Int
    private let sharedDocuments: SharedDocumentStore?
    private let trustService: ProjectTrustService
    private let checkpointCatalog: CheckpointCatalogStore
    public let remoteTarget: RemoteSessionTarget?

    init(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor] = [],
        preferences: PreferencesStore,
        sharedDocuments: SharedDocumentStore? = nil,
        remoteTarget: RemoteSessionTarget? = nil,
        trustService: ProjectTrustService = ProjectTrustService(),
        checkpointCatalog: CheckpointCatalogStore = CheckpointCatalogStore()
    ) {
        self.projectPath = projectPath
        let capturedRoots = workspaceRoots
        self.workspaceRootsProvider = { capturedRoots }
        self.gitExecutableProvider = {
            MainActor.assumeIsolated { preferences.resolvedGitExecutableURL }
        }
        self.maxDiffBytesProvider = {
            MainActor.assumeIsolated { preferences.gitMaxDiffBytes }
        }
        self.checkpointMaxUntrackedBytesProvider = {
            MainActor.assumeIsolated { preferences.checkpointMaxUntrackedFileBytes }
        }
        self.sharedDocuments = sharedDocuments
        self.remoteTarget = remoteTarget
        self.trustService = trustService
        self.checkpointCatalog = checkpointCatalog
    }

    init(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor] = [],
        gitExecutable: URL = URL(fileURLWithPath: "/usr/bin/git"),
        maxDiffBytes: Int = 2 * 1024 * 1024,
        checkpointMaxUntrackedBytes: Int = 5 * 1024 * 1024,
        sharedDocuments: SharedDocumentStore? = nil,
        remoteTarget: RemoteSessionTarget? = nil,
        trustService: ProjectTrustService = ProjectTrustService(),
        checkpointCatalog: CheckpointCatalogStore = CheckpointCatalogStore()
    ) {
        self.projectPath = projectPath
        self.workspaceRootsProvider = { workspaceRoots }
        self.gitExecutableProvider = { gitExecutable }
        self.maxDiffBytesProvider = { maxDiffBytes }
        self.checkpointMaxUntrackedBytesProvider = { checkpointMaxUntrackedBytes }
        self.sharedDocuments = sharedDocuments
        self.remoteTarget = remoteTarget
        self.trustService = trustService
        self.checkpointCatalog = checkpointCatalog
    }

    var capabilities: WorkspaceCapabilities {
        var caps = WorkspaceCapabilities.localFull
        if remoteTarget != nil {
            caps.insert(.backgroundTakeover)
        }
        return caps
    }

    private func makeGitStatusService() async -> GitStatusService {
        let (exec, maxBytes) = await MainActor.run {
            (gitExecutableProvider(), maxDiffBytesProvider())
        }
        return GitStatusService(executable: exec, maxDiffBytes: maxBytes)
    }

    private func makeGitWriteService() async -> GitWriteService {
        let exec = await MainActor.run { gitExecutableProvider() }
        return GitWriteService(executable: exec)
    }

    private func makeCheckpointService() async -> GitCheckpointService {
        let (exec, maxUntracked) = await MainActor.run {
            (gitExecutableProvider(), checkpointMaxUntrackedBytesProvider())
        }
        return GitCheckpointService(executable: exec, maxUntrackedFileBytes: maxUntracked)
    }

    // MARK: - Git Read

    func fetchWorkspaceGitState(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor],
        previousSelectedRoot: String?
    ) async -> GitWorkspaceState {
        let service = await makeGitStatusService()
        let roots: [WorkspaceRootDescriptor]
        if workspaceRoots.isEmpty {
            let canonical = CanonicalPath.of(projectPath)
            let name = URL(fileURLWithPath: canonical).lastPathComponent
            roots = [
                WorkspaceRootDescriptor(
                    id: canonical,
                    name: name.isEmpty ? canonical : name,
                    path: canonical,
                    isPrimary: true
                )
            ]
        } else {
            roots = workspaceRoots
        }
        let discovery = GitRepositoryDiscoveryService(gitService: service)
        return await discovery.workspaceState(for: roots, preferredSelectedRoot: previousSelectedRoot)
    }

    func branches(directory: String) async -> (branches: [String], defaultBaseRef: String?) {
        let service = await makeGitStatusService()
        async let list = service.branches(directory: directory)
        async let base = service.resolveDefaultBaseRef(directory: directory)
        return await (list, base)
    }

    func resolveDefaultBaseRef(directory: String) async -> String? {
        let service = await makeGitStatusService()
        return await service.resolveDefaultBaseRef(directory: directory)
    }

    func diff(
        directory: String,
        path: String,
        source: DiffSource,
        status: GitFileChange.Status,
        ignoreWhitespace: Bool
    ) async -> String {
        let service = await makeGitStatusService()
        return await service.diff(
            directory: directory,
            path: path,
            source: source,
            status: status,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    func fullDiff(directory: String) async -> String {
        let service = await makeGitStatusService()
        return await service.fullDiff(directory: directory)
    }

    func branchChanges(directory: String, baseRef: String) async -> [GitFileChange] {
        let service = await makeGitStatusService()
        return await service.branchChanges(directory: directory, baseRef: baseRef)
    }

    func branchDiff(
        directory: String,
        path: String,
        baseRef: String,
        ignoreWhitespace: Bool
    ) async -> String {
        let service = await makeGitStatusService()
        return await service.branchDiff(
            directory: directory,
            baseRef: baseRef,
            path: path,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    func recentCommits(directory: String, limit: Int) async -> [GitCommitSummary] {
        let service = await makeGitStatusService()
        return await service.recentCommits(directory: directory, limit: limit)
    }

    func commitChanges(directory: String, sha: String) async -> [GitFileChange] {
        let service = await makeGitStatusService()
        return await service.commitChanges(directory: directory, sha: sha)
    }

    func commitDiff(
        directory: String,
        path: String,
        sha: String,
        ignoreWhitespace: Bool
    ) async -> String {
        let service = await makeGitStatusService()
        return await service.commitDiff(
            directory: directory,
            sha: sha,
            path: path,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    func refRangeChanges(directory: String, fromRef: String, toRef: String) async -> [GitFileChange]? {
        let service = await makeGitStatusService()
        return await service.refRangeChanges(directory: directory, fromRef: fromRef, toRef: toRef)
    }

    func refRangeDiff(
        directory: String,
        path: String,
        fromRef: String,
        toRef: String,
        ignoreWhitespace: Bool
    ) async -> String {
        let service = await makeGitStatusService()
        return await service.refRangeDiff(
            directory: directory,
            fromRef: fromRef,
            toRef: toRef,
            path: path,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    func fileLines(directory: String, path: String, atRef ref: String) async -> [String]? {
        let service = await makeGitStatusService()
        return await service.fileLines(directory: directory, path: path, atRef: ref)
    }

    func fileLines(directory: String, path: String, source: DiffSource) async -> [String]? {
        let service = await makeGitStatusService()
        return await service.fileLines(directory: directory, path: path, source: source)
    }

    // MARK: - Git Write

    func applyHunk(directory: String, patch: String, cached: Bool, reverse: Bool) async -> String? {
        let service = await makeGitStatusService()
        return await service.applyPatch(directory: directory, patch: patch, cached: cached, reverse: reverse)
    }

    func commitChanges(
        directory: String,
        message: String,
        stageAll: Bool,
        amend: Bool
    ) async -> GitWriteResult {
        let writer = await makeGitWriteService()
        return await writer.commit(directory: directory, message: message, amend: amend, stageAll: stageAll)
    }

    func switchBranch(directory: String, to branch: String, create: Bool) async -> String? {
        let service = await makeGitStatusService()
        return await service.switchBranch(directory: directory, to: branch, create: create)
    }

    // MARK: - Files & Search

    func listFileTree(
        path: String?,
        maxDepth: Int?,
        maxEntries: Int?
    ) async throws -> RemoteFileTreeResponse {
        let baseDir: String
        if let path, !path.isEmpty {
            baseDir = (projectPath as NSString).appendingPathComponent(path)
        } else {
            baseDir = projectPath
        }
        let nodes = ProjectFileTree.children(of: baseDir)
        let cap = maxEntries ?? nodes.count
        let entries = nodes.prefix(cap).map { node in
            RemoteFileEntry(
                path: ProjectFileTree.relativePath(of: node.path, from: projectPath),
                name: node.name,
                isDir: node.isDirectory,
                sizeBytes: node.isDirectory ? nil : UInt64(max(0, node.byteSize))
            )
        }
        return RemoteFileTreeResponse(
            workspaceId: projectPath,
            basePath: path ?? "",
            entries: entries,
            truncated: nodes.count > cap
        )
    }

    func readFileContent(
        path: String,
        startLine: Int?,
        endLine: Int?,
        maxBytes: Int?
    ) async throws -> RemoteFileContentResponse {
        let fullPath = path.isAbsolutePath
            ? path
            : (projectPath as NSString).appendingPathComponent(path)
        let data = try Data(contentsOf: URL(fileURLWithPath: fullPath))
        let limit = maxBytes ?? (256 * 1024)
        let clipped = data.count > limit ? data.prefix(limit) : data
        let text = String(decoding: clipped, as: UTF8.self)
        let allLines = text.components(separatedBy: .newlines)
        let total = allLines.count
        let start = max(1, startLine ?? 1)
        let end = min(total, endLine ?? total)
        let sliceText = start <= end && total > 0
            ? allLines[(start - 1)..<end].joined(separator: "\n")
            : ""
        return RemoteFileContentResponse(
            workspaceId: projectPath,
            path: path,
            content: sliceText,
            totalLines: total,
            startLine: start,
            endLine: end,
            truncated: data.count > limit || end < total
        )
    }

    func searchFiles(query: String, limit: Int) async throws -> [WorkspaceFileSearchMatch] {
        let roots = workspaceRootsProvider()
        if roots.count > 1 {
            let matches = await ProjectFileIndex.shared.search(roots: roots, query: query, limit: limit)
            return matches.map { match in
                let rel = ProjectFileTree.relativePath(of: match.node.path, from: match.root.path)
                return WorkspaceFileSearchMatch(
                    relativePath: "\(match.root.name)/\(rel)",
                    absolutePath: match.node.path,
                    name: match.node.name
                )
            }
        }
        let matches = await ProjectFileIndex.shared.search(root: projectPath, query: query, limit: limit)
        return matches.map { node in
            WorkspaceFileSearchMatch(
                relativePath: ProjectFileTree.relativePath(of: node.path, from: projectPath),
                absolutePath: node.path,
                name: node.name
            )
        }
    }

    func invalidateFileIndex(root: String) async {
        await ProjectFileIndex.shared.invalidate(root: root)
    }

    // MARK: - Attachments

    func preparePromptImages(_ attachments: [Attachment]) async throws -> PreparedPromptImages {
        let images = attachments.compactMap { attachment -> PiImagePayload? in
            guard attachment.kind == .image, let data = attachment.imageData else { return nil }
            return PiImagePayload(data: data, mimeType: attachment.mimeType)
        }
        return PreparedPromptImages(inlineImages: images, blobIds: [])
    }

    // MARK: - Checkpoints

    func loadCheckpoints(sessionKey: String) -> [TurnCheckpointRecord] {
        checkpointCatalog.load(sessionKey: sessionKey)
    }

    func saveCheckpoints(_ records: [TurnCheckpointRecord], for sessionKey: String) -> [TurnCheckpointRecord] {
        checkpointCatalog.save(records, for: sessionKey)
    }

    func migrateCheckpoints(from oldKey: String, to newKey: String) {
        checkpointCatalog.migrate(from: oldKey, to: newKey)
    }

    func captureCheckpointSnapshot(
        directory: String,
        sessionKey: String,
        label: String
    ) async throws -> CheckpointSnapshot {
        let service = await makeCheckpointService()
        return try await service.captureSnapshot(directory: directory, sessionKey: sessionKey, label: label)
    }

    func captureCheckpointSnapshots(
        directories: [String],
        sessionKey: String,
        label: String
    ) async -> [String: CheckpointSnapshot] {
        let service = await makeCheckpointService()
        return await service.captureSnapshots(directories: directories, sessionKey: sessionKey, label: label)
    }

    func previewCheckpointRestore(
        checkpoint: TurnCheckpointRecord,
        concurrentActiveSessionCount: Int,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestorePreview {
        let service = await makeCheckpointService()
        return try await service.previewRestore(
            checkpoint: checkpoint,
            concurrentActiveSessionCount: concurrentActiveSessionCount,
            repoDisplayNames: repoDisplayNames
        )
    }

    func restoreCheckpoint(
        _ checkpoint: TurnCheckpointRecord,
        sessionKey: String,
        captureUndoSnapshot: Bool,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestoreResult {
        let service = await makeCheckpointService()
        return try await service.restoreCheckpoint(
            checkpoint,
            sessionKey: sessionKey,
            captureUndoSnapshot: captureUndoSnapshot,
            repoDisplayNames: repoDisplayNames
        )
    }

    func restoreCheckpointSnapshots(
        _ snapshotsByDirectory: [String: CheckpointSnapshot],
        sessionKey: String,
        deleteSourceRefs: Bool,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestoreResult {
        let service = await makeCheckpointService()
        return try await service.restoreSnapshots(
            snapshotsByDirectory,
            sessionKey: sessionKey,
            deleteSourceRefs: deleteSourceRefs,
            repoDisplayNames: repoDisplayNames
        )
    }

    func restoreCheckpointToTree(
        directory: String,
        sessionKey: String,
        targetTreeSHA: String,
        captureUndoSnapshot: Bool
    ) async throws -> CheckpointRestoreResult {
        let service = await makeCheckpointService()
        return try await service.restoreToTree(
            directory: directory,
            sessionKey: sessionKey,
            targetTreeSHA: targetTreeSHA,
            captureUndoSnapshot: captureUndoSnapshot
        )
    }

    func deleteCheckpointRef(directory: String, refName: String) async {
        let service = await makeCheckpointService()
        await service.deleteRef(directory: directory, refName: refName)
    }

    func deleteCheckpointSessionRefs(directories: [String], sessionKey: String) async {
        let service = await makeCheckpointService()
        await service.deleteSessionRefs(directories: directories, sessionKey: sessionKey)
    }

    // MARK: - Local Trust & External Buffer Sync

    func trustState(for cwd: String) -> ProjectTrustState {
        trustService.state(for: cwd)
    }

    func trustLaunchArguments(cwd: String) -> [String] {
        trustService.launchArguments(cwd: cwd)
    }

    func setTrustDecision(cwd: String, decision: Bool) throws -> ProjectTrustState {
        try trustService.setDecision(cwd: cwd, decision: decision)
        return trustService.state(for: cwd)
    }

    func trustParentFolder(of cwd: String) throws -> ProjectTrustState {
        try trustService.trustParentFolder(of: cwd)
        return trustService.state(for: cwd)
    }

    @MainActor
    func notifyExternalDocumentChanges(paths: [String], projectRoot: String) async {
        guard let sharedDocuments, !sharedDocuments.buffers.isEmpty else { return }
        if !paths.isEmpty {
            await sharedDocuments.checkExternalChangesAsync(paths: paths)
            return
        }
        let prefix = projectRoot.hasSuffix("/") ? projectRoot : projectRoot + "/"
        var matched: [String] = []
        for path in sharedDocuments.buffers.keys {
            let canonical = CanonicalPath.of(path)
            if canonical == projectRoot || canonical.hasPrefix(prefix) {
                matched.append(path)
            }
        }
        if !matched.isEmpty {
            await sharedDocuments.checkExternalChangesAsync(paths: matched)
        }
    }

    // MARK: - Local Managed Daemon Takeover / Delete Support

    func takeoverSession(_ sessionID: String) async throws -> OpenRemoteSessionResponse {
        guard let target = remoteTarget else {
            throw WorkspaceBackendError.unsupported("Remote takeover is only available for daemon-backed sessions.")
        }
        let client = try await target.supervisor.makeRestClient()
        return try await client.takeoverSession(sessionID)
    }

    func deleteRemoteSession(_ sessionID: String) async throws -> DeleteRemoteSessionResponse {
        guard let target = remoteTarget else {
            throw WorkspaceBackendError.unsupported("Remote deletion is only available for daemon-backed sessions.")
        }
        let client = try await target.supervisor.makeRestClient()
        return try await client.deleteSession(sessionID)
    }
}
