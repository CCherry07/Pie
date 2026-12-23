//
//  RemoteWorkspaceBackend.swift
//  PieCore
//
//  WorkspaceBackend backed solely by a remote `pi-daemon` HTTPS Gateway.
//  Never touches the local host filesystem; gates features strictly by remote
//  topology and device `grantedScopes`.
//

import Foundation
import Synchronization

public final class RemoteWorkspaceBackend: WorkspaceBackend, @unchecked Sendable {
    public let target: RemoteSessionTarget
    private let clientProvider: @Sendable () async throws -> RemoteGatewayClient
    private let workspaceIDState: Mutex<String?>

    public init(
        target: RemoteSessionTarget,
        clientProvider: (@Sendable () async throws -> RemoteGatewayClient)? = nil
    ) {
        self.target = target
        self.workspaceIDState = Mutex(target.workspaceID)
        if let clientProvider {
            self.clientProvider = clientProvider
        } else {
            let supervisor = target.supervisor
            self.clientProvider = {
                try await supervisor.makeRestClient()
            }
        }
    }

    public var remoteTarget: RemoteSessionTarget? { target }

    /// Derived strictly from remote topology + device `grantedScopes`.
    /// Never includes `.localFilesystem`, `.turnCheckpoints`, `.gitBranchSwitchAndCommits`,
    /// `.localProjectTrust`, or `.localSessionHistory`.
    public var capabilities: WorkspaceCapabilities {
        var caps: WorkspaceCapabilities = []
        if target.canReadFiles {
            caps.insert(.fileTreeAndRead)
            caps.insert(.fileSearch)
        }
        if target.canReadGit {
            caps.insert(.gitStatusAndDiff)
            caps.insert(.gitBranchReview)
            caps.insert(.gitWorktrees)
        }
        if target.canWriteGit {
            caps.insert(.gitHunkWrite)
            caps.insert(.gitCommit)
        }
        if target.canWriteSession {
            caps.insert(.blobAttachments)
            caps.insert(.isolatedSidecar)
            caps.insert(.backgroundTakeover)
        }
        return caps
    }

    // MARK: - Workspace ID Resolution

    private func resolveWorkspaceID() async throws -> String {
        if let cached = workspaceIDState.withLock({ $0 }), !cached.isEmpty {
            return cached
        }
        let client = try await clientProvider()
        let projects = try await client.listProjects()
        if let matched = Self.longestPrefixProjectID(for: target.cwd, in: projects) {
            workspaceIDState.withLock { $0 = matched }
            return matched
        }
        throw WorkspaceBackendError.workspaceNotResolved(
            PieCoreL10n.string("Remote workspace could not be resolved for this session.")
        )
    }

    private static func longestPrefixProjectID(
        for cwd: String,
        in projects: [RemoteProjectSummary]
    ) -> String? {
        let normalizedCwd = normalizeRemotePath(cwd)
        var bestID: String?
        var bestLength = -1
        for project in projects {
            let candidates = [project.rootPath] + project.roots
            for rawRoot in candidates where !rawRoot.isEmpty {
                let root = normalizeRemotePath(rawRoot)
                let prefix = root.hasSuffix("/") ? root : root + "/"
                if normalizedCwd == root || normalizedCwd.hasPrefix(prefix) {
                    if root.count > bestLength {
                        bestLength = root.count
                        bestID = project.id
                    }
                }
            }
        }
        return bestID
    }

    private static func normalizeRemotePath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while path.count > 1 && path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    // MARK: - Git Read

    public func fetchWorkspaceGitState(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor],
        previousSelectedRoot: String?
    ) async -> GitWorkspaceState {
        guard target.canReadGit else {
            return GitWorkspaceState(
                repositories: [],
                selectedRepositoryRoot: nil,
                discoveryTruncated: false,
                lastUpdated: Date()
            )
        }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let response = try await client.gitStatus(workspaceID: wsID)
            let now = Date()
            guard response.isGitRepo else {
                return GitWorkspaceState(
                    repositories: [],
                    selectedRepositoryRoot: nil,
                    discoveryTruncated: false,
                    lastUpdated: now
                )
            }
            let repoRoot = target.cwd
            let changes = response.files.map { file in
                Self.mapStatusFile(file, repositoryRoot: repoRoot)
            }
            let repoState = GitRepositoryState(
                isRepository: true,
                root: repoRoot,
                branch: response.branch,
                changes: changes,
                error: nil,
                lastUpdated: now
            )
            let displayName = (repoRoot as NSString).lastPathComponent
            let entry = GitRepositoryEntry(
                rootPath: repoRoot,
                displayName: displayName.isEmpty ? repoRoot : displayName,
                associatedRootIDs: [],
                origin: .workspaceRoot,
                isWorktree: false,
                mainRepositoryRoot: nil,
                state: repoState
            )
            return GitWorkspaceState(
                repositories: [entry],
                selectedRepositoryRoot: repoRoot,
                discoveryTruncated: false,
                lastUpdated: now
            )
        } catch {
            return GitWorkspaceState(
                repositories: [],
                selectedRepositoryRoot: nil,
                discoveryTruncated: false,
                lastUpdated: Date()
            )
        }
    }

    public func branches(directory: String) async -> (branches: [String], defaultBaseRef: String?) {
        guard target.canReadGit else { return ([], nil) }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let response = try await client.gitBranches(workspaceID: wsID)
            return (response.branches, response.defaultBaseRef)
        } catch {
            return ([], nil)
        }
    }

    public func resolveDefaultBaseRef(directory: String) async -> String? {
        await branches(directory: directory).defaultBaseRef
    }

    public func diff(
        directory: String,
        path: String,
        source: DiffSource,
        forceFull: Bool
    ) async -> (diff: String, truncated: Bool) {
        guard target.canReadGit else { return ("", false) }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let scope: String
            switch source {
            case .staged:
                scope = "staged"
            case .branchDiff:
                scope = "branch"
            case .workingTree, .sessionWrite, .commitDiff:
                scope = "uncommitted"
            }
            let maxBytes = forceFull ? (8 * 1024 * 1024) : nil
            let response = try await client.gitDiff(
                workspaceID: wsID,
                scope: scope,
                file: path,
                base: nil,
                maxBytes: maxBytes
            )
            return (response.diff, response.truncated)
        } catch {
            return ("", false)
        }
    }

    public func fullDiff(directory: String) async -> String {
        guard target.canReadGit else { return "" }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let response = try await client.gitDiff(workspaceID: wsID, scope: "uncommitted")
            return response.diff
        } catch {
            return ""
        }
    }

    public func branchChanges(directory: String, baseRef: String) async -> [GitFileChange] {
        guard target.canReadGit else { return [] }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let base = baseRef.trimmingCharacters(in: .whitespacesAndNewlines)
            let response = try await client.gitBranchChanges(
                workspaceID: wsID,
                base: base.isEmpty ? nil : base
            )
            let repoRoot = target.cwd
            return response.files.map { file in
                GitFileChange(
                    path: file.path,
                    oldPath: nil,
                    repositoryRoot: repoRoot,
                    status: Self.mapBranchChangeStatus(file.status),
                    hasStagedChanges: file.staged,
                    hasUnstagedChanges: file.unstaged,
                    additions: file.additions,
                    deletions: file.deletions
                )
            }
        } catch {
            return []
        }
    }

    public func branchDiff(
        directory: String,
        path: String,
        baseRef: String,
        forceFull: Bool
    ) async -> (diff: String, truncated: Bool) {
        guard target.canReadGit else { return ("", false) }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let base = baseRef.trimmingCharacters(in: .whitespacesAndNewlines)
            let maxBytes = forceFull ? (8 * 1024 * 1024) : nil
            let response = try await client.gitDiff(
                workspaceID: wsID,
                scope: "branch",
                file: path,
                base: base.isEmpty ? nil : base,
                maxBytes: maxBytes
            )
            return (response.diff, response.truncated)
        } catch {
            return ("", false)
        }
    }

    // MARK: - Git Write

    public func applyHunk(
        directory: String,
        patch: String,
        cached: Bool,
        reverse: Bool
    ) async -> String? {
        guard target.canWriteGit else {
            return PieCoreL10n.string("This device does not have permission to modify Git changes on the remote host.")
        }
        let action: String
        if cached && !reverse {
            action = "stage"
        } else if cached && reverse {
            action = "unstage"
        } else if !cached && reverse {
            action = "revert"
        } else {
            return PieCoreL10n.string("Unsupported remote hunk operation.")
        }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            try await client.gitApplyHunk(workspaceID: wsID, action: action, patch: patch)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    public func commitChanges(
        directory: String,
        message: String,
        stageAll: Bool,
        amend: Bool
    ) async -> GitWriteResult {
        guard target.canWriteGit else {
            return GitWriteResult(
                success: false,
                output: "",
                errorMessage: PieCoreL10n.string("This device does not have permission to commit changes on the remote host."),
                commitSHA: nil
            )
        }
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return GitWriteResult(
                success: false,
                output: "",
                errorMessage: PieCoreL10n.string("Commit message cannot be empty."),
                commitSHA: nil
            )
        }
        if amend {
            return GitWriteResult(
                success: false,
                output: "",
                errorMessage: PieCoreL10n.string("Amending commits is not supported on remote workspaces."),
                commitSHA: nil
            )
        }
        do {
            let wsID = try await resolveWorkspaceID()
            let client = try await clientProvider()
            let response = try await client.gitCommit(workspaceID: wsID, message: trimmed, stageAll: stageAll)
            return GitWriteResult(
                success: response.committed,
                output: response.summary,
                errorMessage: response.committed ? nil : (response.summary.isEmpty ? PieCoreL10n.string("Remote commit failed.") : response.summary),
                commitSHA: nil
            )
        } catch {
            return GitWriteResult(
                success: false,
                output: "",
                errorMessage: error.localizedDescription,
                commitSHA: nil
            )
        }
    }

    // MARK: - Files & Search

    public func listFileTree(
        path: String?,
        maxDepth: Int?,
        maxEntries: Int?
    ) async throws -> RemoteFileTreeResponse {
        guard target.canReadFiles else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device does not have permission to browse files on the remote host.")
            )
        }
        let wsID = try await resolveWorkspaceID()
        let client = try await clientProvider()
        return try await client.fileTree(
            workspaceID: wsID,
            path: path,
            maxDepth: maxDepth,
            maxEntries: maxEntries
        )
    }

    public func readFileContent(
        path: String,
        startLine: Int?,
        endLine: Int?,
        maxBytes: Int?
    ) async throws -> RemoteFileContentResponse {
        guard target.canReadFiles else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device does not have permission to read files on the remote host.")
            )
        }
        let wsID = try await resolveWorkspaceID()
        let client = try await clientProvider()
        return try await client.fileContent(
            workspaceID: wsID,
            path: path,
            startLine: startLine,
            endLine: endLine,
            maxBytes: maxBytes
        )
    }

    public func searchFiles(query: String, limit: Int) async throws -> [WorkspaceFileSearchMatch] {
        guard target.canReadFiles else { return [] }
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        let wsID = try await resolveWorkspaceID()
        let client = try await clientProvider()
        let matches = try await client.searchFiles(workspaceID: wsID, query: trimmed, limit: limit)
        return matches.map { WorkspaceFileSearchMatch(relativePath: $0) }
    }

    // MARK: - Attachments

    public func preparePromptImages(_ attachments: [Attachment]) async throws -> PreparedPromptImages {
        let imageAttachments = attachments.compactMap { attachment -> (Data, String)? in
            guard attachment.kind == .image,
                  let base64 = attachment.imageData,
                  let rawData = Data(base64Encoded: base64) else {
                return nil
            }
            return (rawData, attachment.mimeType)
        }
        guard !imageAttachments.isEmpty else {
            return PreparedPromptImages()
        }
        guard target.canWriteSession else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device is read-only and cannot upload attachments to the remote host.")
            )
        }
        let client = try await clientProvider()
        var blobIds: [String] = []
        blobIds.reserveCapacity(imageAttachments.count)
        for (rawData, mimeType) in imageAttachments {
            let uploaded = try await client.uploadBlob(data: rawData, mimeType: mimeType)
            blobIds.append(uploaded.blobId)
        }
        return PreparedPromptImages(inlineImages: [], blobIds: blobIds)
    }

    // MARK: - Remote Daemon & Isolated Sidecar

    public func takeoverSession(_ sessionID: String) async throws -> OpenRemoteSessionResponse {
        guard target.canWriteSession else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device does not have permission to take over remote sessions.")
            )
        }
        let client = try await clientProvider()
        return try await client.takeoverSession(sessionID)
    }

    public func deleteRemoteSession(_ sessionID: String) async throws -> DeleteRemoteSessionResponse {
        guard target.canWriteSession else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device does not have permission to delete remote sessions.")
            )
        }
        let client = try await clientProvider()
        return try await client.deleteSession(sessionID)
    }

    public func createIsolatedSidecarSession(
        parentSessionID: String?,
        model: String?,
        permissionMode: String?
    ) async throws -> OpenRemoteSessionResponse {
        guard target.canWriteSession else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device is read-only and cannot start a remote Sidecar session.")
            )
        }
        let client = try await clientProvider()
        let request = CreateRemoteSessionRequest(
            cwd: target.cwd,
            workspacePreset: nil,
            additionalDirectories: [],
            permissionMode: permissionMode,
            model: model,
            sessionKind: .sidecar,
            parentSessionId: parentSessionID
        )
        return try await client.createSession(request)
    }

    public func promoteSidecarSession(_ sessionID: String) async throws -> RemotePromoteSessionResponse {
        guard target.canWriteSession else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device does not have permission to promote a remote Sidecar session.")
            )
        }
        let client = try await clientProvider()
        return try await client.promoteSession(sessionID)
    }

    // MARK: - Mapping Helpers

    private static func mapStatusFile(
        _ file: RemoteGitFileStatus,
        repositoryRoot: String
    ) -> GitFileChange {
        let idx = file.indexStatus.trimmingCharacters(in: .whitespaces)
        let wt = file.worktreeStatus.trimmingCharacters(in: .whitespaces)
        let isUntracked = idx == "?" || wt == "?"
        let hasStaged = !isUntracked && !idx.isEmpty
        let hasUnstaged = isUntracked || !wt.isEmpty
        let status: GitFileChange.Status
        if isUntracked {
            status = .untracked
        } else if idx == "U" || wt == "U" {
            status = .conflicted
        } else if idx == "A" || wt == "A" {
            status = .added
        } else if idx == "D" || wt == "D" {
            status = .deleted
        } else if idx == "R" || wt == "R" {
            status = .renamed
        } else if idx == "C" || wt == "C" {
            status = .copied
        } else if idx == "T" || wt == "T" {
            status = .typeChanged
        } else {
            status = .modified
        }
        return GitFileChange(
            path: file.path,
            oldPath: file.originalPath,
            repositoryRoot: repositoryRoot,
            status: status,
            hasStagedChanges: hasStaged,
            hasUnstagedChanges: hasUnstaged,
            additions: nil,
            deletions: nil
        )
    }

    private static func mapBranchChangeStatus(_ raw: String) -> GitFileChange.Status {
        switch raw.lowercased() {
        case "added", "a": return .added
        case "deleted", "d": return .deleted
        case "renamed", "r": return .renamed
        case "copied", "c": return .copied
        case "type_changed", "typechanged", "t": return .typeChanged
        case "untracked", "??": return .untracked
        case "conflicted", "u": return .conflicted
        default: return .modified
        }
    }
}
