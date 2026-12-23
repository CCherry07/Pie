//
//  WorkspaceBackend.swift
//  PieCore
//
//  Orthogonal session runtime factory and workspace I/O backend protocols.
//  Separating runtime transport (`SessionRuntimeFactory`) from workspace I/O
//  (`WorkspaceBackend`) lets macOS local Managed Daemon Sync sessions pair
//  `RemotePiRPCClient` with `LocalMacWorkspaceBackend` without downgrading IDE
//  capabilities, while external remote and iOS sessions use `RemoteWorkspaceBackend`.
//

import Foundation

// MARK: - Capabilities & Topology

public struct WorkspaceCapabilities: OptionSet, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let localFilesystem           = WorkspaceCapabilities(rawValue: 1 << 0)
    public static let gitStatusAndDiff          = WorkspaceCapabilities(rawValue: 1 << 1)
    public static let gitBranchReview           = WorkspaceCapabilities(rawValue: 1 << 2)
    public static let gitHunkWrite              = WorkspaceCapabilities(rawValue: 1 << 3)
    public static let gitCommit                 = WorkspaceCapabilities(rawValue: 1 << 4)
    public static let gitBranchSwitchAndCommits = WorkspaceCapabilities(rawValue: 1 << 5)
    public static let gitWorktrees              = WorkspaceCapabilities(rawValue: 1 << 6)
    public static let turnCheckpoints           = WorkspaceCapabilities(rawValue: 1 << 7)
    public static let fileTreeAndRead           = WorkspaceCapabilities(rawValue: 1 << 8)
    public static let fileSearch                = WorkspaceCapabilities(rawValue: 1 << 9)
    public static let blobAttachments           = WorkspaceCapabilities(rawValue: 1 << 10)
    public static let localProjectTrust         = WorkspaceCapabilities(rawValue: 1 << 11)
    public static let localSessionHistory       = WorkspaceCapabilities(rawValue: 1 << 12)
    public static let backgroundTakeover        = WorkspaceCapabilities(rawValue: 1 << 13)
    public static let isolatedSidecar           = WorkspaceCapabilities(rawValue: 1 << 14)

    public static let localFull: WorkspaceCapabilities = [
        .localFilesystem,
        .gitStatusAndDiff,
        .gitBranchReview,
        .gitHunkWrite,
        .gitCommit,
        .gitBranchSwitchAndCommits,
        .gitWorktrees,
        .turnCheckpoints,
        .fileTreeAndRead,
        .fileSearch,
        .localProjectTrust,
        .localSessionHistory,
        .isolatedSidecar,
    ]
}

public struct RemoteSessionTarget: Sendable, Hashable {
    public let hostID: String
    public let hostDisplayName: String
    public let sessionID: String
    public let workspaceID: String?
    public let cwd: String
    public let initialProfile: RemoteSessionProfile
    public let isLocalManagedDaemon: Bool
    public let grantedScopes: Set<RemoteScope>
    public let hostCapabilities: HostCapabilities
    public let supervisor: RemoteConnectionSupervisor

    public init(
        hostID: String,
        hostDisplayName: String,
        sessionID: String,
        workspaceID: String?,
        cwd: String,
        initialProfile: RemoteSessionProfile = .interactive,
        isLocalManagedDaemon: Bool = false,
        grantedScopes: Set<RemoteScope>,
        hostCapabilities: HostCapabilities,
        supervisor: RemoteConnectionSupervisor
    ) {
        self.hostID = hostID
        self.hostDisplayName = hostDisplayName
        self.sessionID = sessionID
        self.workspaceID = workspaceID
        self.cwd = cwd
        self.initialProfile = initialProfile
        self.isLocalManagedDaemon = isLocalManagedDaemon
        self.grantedScopes = grantedScopes
        self.hostCapabilities = hostCapabilities
        self.supervisor = supervisor
    }

    public static func == (lhs: RemoteSessionTarget, rhs: RemoteSessionTarget) -> Bool {
        lhs.hostID == rhs.hostID
            && lhs.hostDisplayName == rhs.hostDisplayName
            && lhs.sessionID == rhs.sessionID
            && lhs.workspaceID == rhs.workspaceID
            && lhs.cwd == rhs.cwd
            && lhs.initialProfile == rhs.initialProfile
            && lhs.isLocalManagedDaemon == rhs.isLocalManagedDaemon
            && lhs.grantedScopes == rhs.grantedScopes
            && lhs.hostCapabilities == rhs.hostCapabilities
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(hostID)
        hasher.combine(hostDisplayName)
        hasher.combine(sessionID)
        hasher.combine(workspaceID)
        hasher.combine(cwd)
        hasher.combine(initialProfile)
        hasher.combine(isLocalManagedDaemon)
        hasher.combine(grantedScopes)
        hasher.combine(hostCapabilities)
    }

    public var canWriteSession: Bool { grantedScopes.contains(.sessionWrite) }
    public var canDecideApprovals: Bool { grantedScopes.contains(.approvalDecide) }
    public var canChangePermissionMode: Bool { grantedScopes.contains(.permissionMode) }
    public var canReadGit: Bool { grantedScopes.contains(.gitRead) }
    public var canWriteGit: Bool { grantedScopes.contains(.gitWrite) }
    public var canReadFiles: Bool { grantedScopes.contains(.filesRead) }
}

// MARK: - Shared Workspace Value Types

public struct GitCommitSummary: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { sha }
    public let sha: String
    public let shortSHA: String
    public let subject: String
    public let authorName: String
    public let relativeDate: String

    public init(
        sha: String,
        shortSHA: String,
        subject: String,
        authorName: String,
        relativeDate: String
    ) {
        self.sha = sha
        self.shortSHA = shortSHA
        self.subject = subject
        self.authorName = authorName
        self.relativeDate = relativeDate
    }
}

public struct GitWriteResult: Equatable, Sendable {
    public let success: Bool
    public let output: String
    public let errorMessage: String?
    public let commitSHA: String?

    public init(
        success: Bool,
        output: String,
        errorMessage: String?,
        commitSHA: String?
    ) {
        self.success = success
        self.output = output
        self.errorMessage = errorMessage
        self.commitSHA = commitSHA
    }
}

public struct WorkspaceFileSearchMatch: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { relativePath }
    public let relativePath: String
    public let absolutePath: String?
    public let name: String

    public init(relativePath: String, absolutePath: String? = nil, name: String? = nil) {
        self.relativePath = relativePath
        self.absolutePath = absolutePath
        self.name = name ?? (relativePath as NSString).lastPathComponent
    }
}

public struct PreparedPromptImages: Equatable, Sendable {
    public let inlineImages: [PiImagePayload]
    public let blobIds: [String]

    public init(inlineImages: [PiImagePayload] = [], blobIds: [String] = []) {
        self.inlineImages = inlineImages
        self.blobIds = blobIds
    }
}

public enum WorkspaceBackendError: LocalizedError, Equatable, Sendable {
    case unsupported(String)
    case permissionDenied(String)
    case workspaceNotResolved(String)

    public var errorDescription: String? {
        switch self {
        case .unsupported(let detail): return detail
        case .permissionDenied(let detail): return detail
        case .workspaceNotResolved(let detail): return detail
        }
    }
}

// MARK: - Orthogonal Runtime Factory Protocol

public struct SessionRuntimeLaunchContext: Sendable {
    public let descriptor: HarnessDescriptor
    public let installation: HarnessInstallation?
    public let projectPath: String
    public let sessionFile: URL?
    public let sessionDirectory: URL?
    public let workspacePreset: String?
    public let additionalDirectories: [String]
    public let workingDirectoryOverride: String?
    public let systemPrompt: String?
    public let model: String?
    public let trustArguments: [String]
    public let extraArguments: [String]
    public let environment: [String: String]
    public let recordRPCPayloads: Bool

    public init(
        descriptor: HarnessDescriptor,
        installation: HarnessInstallation? = nil,
        projectPath: String,
        sessionFile: URL? = nil,
        sessionDirectory: URL? = nil,
        workspacePreset: String? = nil,
        additionalDirectories: [String] = [],
        workingDirectoryOverride: String? = nil,
        systemPrompt: String? = nil,
        model: String? = nil,
        trustArguments: [String] = [],
        extraArguments: [String] = [],
        environment: [String: String] = [:],
        recordRPCPayloads: Bool = false
    ) {
        self.descriptor = descriptor
        self.installation = installation
        self.projectPath = projectPath
        self.sessionFile = sessionFile
        self.sessionDirectory = sessionDirectory
        self.workspacePreset = workspacePreset
        self.additionalDirectories = additionalDirectories
        self.workingDirectoryOverride = workingDirectoryOverride
        self.systemPrompt = systemPrompt
        self.model = model
        self.trustArguments = trustArguments
        self.extraArguments = extraArguments
        self.environment = environment
        self.recordRPCPayloads = recordRPCPayloads
    }
}

public protocol SessionRuntimeFactory: Sendable {
    var remoteTarget: RemoteSessionTarget? { get }
    @MainActor
    func prepareLaunchEnvironment(
        base: [String: String],
        descriptor: HarnessDescriptor,
        isReadOnlySubagent: Bool,
        browserAutomationEnabled: Bool
    ) async -> (environment: [String: String], warning: String?)
    @MainActor
    func makeRuntime(context: SessionRuntimeLaunchContext) throws -> any AgentRuntime
    @MainActor
    func teardownRuntimeResources()
    func generateSessionTitle(
        for prompt: String,
        installation: HarnessInstallation?,
        harness: HarnessDescriptor,
        directory: String,
        model: String?
    ) async -> String?
}

public extension SessionRuntimeFactory {
    @MainActor
    func prepareLaunchEnvironment(
        base: [String: String],
        descriptor: HarnessDescriptor,
        isReadOnlySubagent: Bool,
        browserAutomationEnabled: Bool
    ) async -> (environment: [String: String], warning: String?) {
        (base, nil)
    }

    @MainActor
    func teardownRuntimeResources() {}

    func generateSessionTitle(
        for prompt: String,
        installation: HarnessInstallation?,
        harness: HarnessDescriptor,
        directory: String,
        model: String?
    ) async -> String? {
        nil
    }
}

// MARK: - Workspace I/O Backend Protocol

public protocol WorkspaceBackend: AnyObject, Sendable {
    var capabilities: WorkspaceCapabilities { get }
    var remoteTarget: RemoteSessionTarget? { get }

    // MARK: Git Read
    func fetchWorkspaceGitState(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor],
        previousSelectedRoot: String?
    ) async -> GitWorkspaceState
    func branches(directory: String) async -> (branches: [String], defaultBaseRef: String?)
    func resolveDefaultBaseRef(directory: String) async -> String?
    func diff(
        directory: String,
        path: String,
        source: DiffSource,
        status: GitFileChange.Status,
        ignoreWhitespace: Bool
    ) async -> String
    func fullDiff(directory: String) async -> String
    func branchChanges(directory: String, baseRef: String) async -> [GitFileChange]
    func branchDiff(
        directory: String,
        path: String,
        baseRef: String,
        ignoreWhitespace: Bool
    ) async -> String
    func recentCommits(directory: String, limit: Int) async -> [GitCommitSummary]
    func commitChanges(directory: String, sha: String) async -> [GitFileChange]
    func commitDiff(
        directory: String,
        path: String,
        sha: String,
        ignoreWhitespace: Bool
    ) async -> String
    func refRangeChanges(directory: String, fromRef: String, toRef: String) async -> [GitFileChange]?
    func refRangeDiff(
        directory: String,
        path: String,
        fromRef: String,
        toRef: String,
        ignoreWhitespace: Bool
    ) async -> String
    func fileLines(directory: String, path: String, atRef ref: String) async -> [String]?
    func fileLines(directory: String, path: String, source: DiffSource) async -> [String]?

    // MARK: Git Write
    func applyHunk(directory: String, patch: String, cached: Bool, reverse: Bool) async -> String?
    func commitChanges(directory: String, message: String, stageAll: Bool, amend: Bool) async -> GitWriteResult
    func switchBranch(directory: String, to branch: String, create: Bool) async -> String?

    // MARK: Files & Search
    func listFileTree(path: String?, maxDepth: Int?, maxEntries: Int?) async throws -> RemoteFileTreeResponse
    func readFileContent(
        path: String,
        startLine: Int?,
        endLine: Int?,
        maxBytes: Int?
    ) async throws -> RemoteFileContentResponse
    func searchFiles(query: String, limit: Int) async throws -> [WorkspaceFileSearchMatch]
    func invalidateFileIndex(root: String) async

    // MARK: Attachments
    func preparePromptImages(_ attachments: [Attachment]) async throws -> PreparedPromptImages

    // MARK: Checkpoints (Local)
    func loadCheckpoints(sessionKey: String) -> [TurnCheckpointRecord]
    func saveCheckpoints(_ records: [TurnCheckpointRecord], for sessionKey: String) -> [TurnCheckpointRecord]
    func migrateCheckpoints(from oldKey: String, to newKey: String)
    func captureCheckpointSnapshot(
        directory: String,
        sessionKey: String,
        label: String
    ) async throws -> CheckpointSnapshot
    func captureCheckpointSnapshots(
        directories: [String],
        sessionKey: String,
        label: String
    ) async -> [String: CheckpointSnapshot]
    func previewCheckpointRestore(
        checkpoint: TurnCheckpointRecord,
        concurrentActiveSessionCount: Int,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestorePreview
    func restoreCheckpoint(
        _ checkpoint: TurnCheckpointRecord,
        sessionKey: String,
        captureUndoSnapshot: Bool,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestoreResult
    func restoreCheckpointSnapshots(
        _ snapshotsByDirectory: [String: CheckpointSnapshot],
        sessionKey: String,
        deleteSourceRefs: Bool,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestoreResult
    func restoreCheckpointToTree(
        directory: String,
        sessionKey: String,
        targetTreeSHA: String,
        captureUndoSnapshot: Bool
    ) async throws -> CheckpointRestoreResult
    func deleteCheckpointRef(directory: String, refName: String) async
    func deleteCheckpointSessionRefs(directories: [String], sessionKey: String) async

    // MARK: Local Trust & External Buffer Sync
    func trustState(for cwd: String) -> ProjectTrustState
    func trustLaunchArguments(cwd: String) -> [String]
    func setTrustDecision(cwd: String, decision: Bool) throws -> ProjectTrustState
    func trustParentFolder(of cwd: String) throws -> ProjectTrustState
    @MainActor
    func notifyExternalDocumentChanges(paths: [String], projectRoot: String) async

    // MARK: Remote Daemon & Isolated Sidecar
    func takeoverSession(_ sessionID: String) async throws -> OpenRemoteSessionResponse
    func deleteRemoteSession(_ sessionID: String) async throws -> DeleteRemoteSessionResponse
    func createIsolatedSidecarSession(
        parentSessionID: String?,
        model: String?,
        permissionMode: String?
    ) async throws -> OpenRemoteSessionResponse
    func promoteSidecarSession(_ sessionID: String) async throws -> RemotePromoteSessionResponse
}

// MARK: - Sensible Defaults

public extension WorkspaceBackend {
    func recentCommits(directory: String, limit: Int) async -> [GitCommitSummary] { [] }
    func commitChanges(directory: String, sha: String) async -> [GitFileChange] { [] }
    func commitDiff(directory: String, path: String, sha: String, ignoreWhitespace: Bool) async -> String { "" }
    func refRangeChanges(directory: String, fromRef: String, toRef: String) async -> [GitFileChange]? { nil }
    func refRangeDiff(directory: String, path: String, fromRef: String, toRef: String, ignoreWhitespace: Bool) async -> String { "" }
    func fileLines(directory: String, path: String, atRef ref: String) async -> [String]? { nil }
    func fileLines(directory: String, path: String, source: DiffSource) async -> [String]? { nil }
    func switchBranch(directory: String, to branch: String, create: Bool) async -> String? {
        PieCoreL10n.string("Switching branches is not supported on this workspace.")
    }
    func invalidateFileIndex(root: String) async {}

    func loadCheckpoints(sessionKey: String) -> [TurnCheckpointRecord] { [] }
    func saveCheckpoints(_ records: [TurnCheckpointRecord], for sessionKey: String) -> [TurnCheckpointRecord] { [] }
    func migrateCheckpoints(from oldKey: String, to newKey: String) {}
    func captureCheckpointSnapshot(
        directory: String,
        sessionKey: String,
        label: String
    ) async throws -> CheckpointSnapshot {
        throw WorkspaceBackendError.unsupported("Checkpoints are only available for local workspaces.")
    }
    func captureCheckpointSnapshots(
        directories: [String],
        sessionKey: String,
        label: String
    ) async -> [String: CheckpointSnapshot] { [:] }
    func previewCheckpointRestore(
        checkpoint: TurnCheckpointRecord,
        concurrentActiveSessionCount: Int,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestorePreview {
        throw WorkspaceBackendError.unsupported("Checkpoints are only available for local workspaces.")
    }
    func restoreCheckpoint(
        _ checkpoint: TurnCheckpointRecord,
        sessionKey: String,
        captureUndoSnapshot: Bool,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestoreResult {
        throw WorkspaceBackendError.unsupported("Checkpoints are only available for local workspaces.")
    }
    func restoreCheckpointSnapshots(
        _ snapshotsByDirectory: [String: CheckpointSnapshot],
        sessionKey: String,
        deleteSourceRefs: Bool,
        repoDisplayNames: [String: String]
    ) async throws -> CheckpointRestoreResult {
        throw WorkspaceBackendError.unsupported("Checkpoints are only available for local workspaces.")
    }
    func restoreCheckpointToTree(
        directory: String,
        sessionKey: String,
        targetTreeSHA: String,
        captureUndoSnapshot: Bool
    ) async throws -> CheckpointRestoreResult {
        throw WorkspaceBackendError.unsupported("Checkpoints are only available for local workspaces.")
    }
    func deleteCheckpointRef(directory: String, refName: String) async {}
    func deleteCheckpointSessionRefs(directories: [String], sessionKey: String) async {}

    func trustState(for cwd: String) -> ProjectTrustState { .notRequired }
    func trustLaunchArguments(cwd: String) -> [String] { [] }
    func setTrustDecision(cwd: String, decision: Bool) throws -> ProjectTrustState { .notRequired }
    func trustParentFolder(of cwd: String) throws -> ProjectTrustState { .notRequired }
    @MainActor
    func notifyExternalDocumentChanges(paths: [String], projectRoot: String) async {}

    func takeoverSession(_ sessionID: String) async throws -> OpenRemoteSessionResponse {
        throw WorkspaceBackendError.unsupported("Remote takeover is only available for remote workspaces.")
    }
    func deleteRemoteSession(_ sessionID: String) async throws -> DeleteRemoteSessionResponse {
        throw WorkspaceBackendError.unsupported("Remote session deletion is only available for remote workspaces.")
    }
    func createIsolatedSidecarSession(
        parentSessionID: String?,
        model: String?,
        permissionMode: String?
    ) async throws -> OpenRemoteSessionResponse {
        throw WorkspaceBackendError.unsupported("Remote isolated sidecar is only available for remote workspaces.")
    }
    func promoteSidecarSession(_ sessionID: String) async throws -> RemotePromoteSessionResponse {
        throw WorkspaceBackendError.unsupported("Remote sidecar promotion is only available for remote workspaces.")
    }
}
