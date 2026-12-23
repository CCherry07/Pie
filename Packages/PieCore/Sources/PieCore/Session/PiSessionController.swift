//
//  PiSessionController.swift
//  PiCode
//
//  Owns exactly one `pi --mode rpc` child process and translates its protocol
//  into the state the UI renders.
//
//  Principles:
//   - Pi is the runtime. PiCode never edits prompt context, tool behavior, or
//     session files; it sends documented RPC commands and renders what comes back.
//   - The transcript is derived, never authoritative. `get_messages` and
//     `message_end` win over anything assembled from streaming deltas.
//   - Live execution state (tool status, bash output, retries) is kept in
//     side tables keyed by Pi's own ids so rows stay stable while streaming.
//   - Every error surfaces in the UI instead of being swallowed.
//

import Foundation
import Observation

/// Optional host-UI render hooks (e.g. macOS WebView pool eviction and row-cache clearing)
/// registered by the host app so `PieCore` remains free of `WebKit`/`AppKit`.
@MainActor
public enum PiSessionRenderHooks {
    public static var onSessionStopped: (@MainActor (ObjectIdentifier) -> Void)?
    public static var onTranscriptReset: (@MainActor (ObjectIdentifier) -> Void)?
    public static var onCheckoutReset: (@MainActor (ObjectIdentifier) -> Void)?
}

@Observable
@MainActor
public final class PiSessionController {
    // MARK: - Identity

    /// Canonical working directory for this session.
    public let projectPath: String
    /// Non-nil when `projectPath` is a linked Git worktree (resolved once at init
    /// from `<projectPath>/.git` without spawning a subprocess).
    public let worktreeIdentity: WorktreeIdentity?
    /// Canonical main repository root for sidebar grouping, trust inheritance, and
    /// display naming; equals `projectPath` for regular non-worktree checkouts.
    public var mainProjectPath: String { worktreeIdentity?.mainRepositoryRoot ?? projectPath }
    public var isWorktreeSession: Bool { worktreeIdentity != nil }
    /// Named `workspaces.json` preset backing this session, when active.
    public private(set) var workspacePresetName: String?
    /// Resolved multi-root directories active for this session (primary root first).
    public private(set) var workspaceRoots: [WorkspaceRootDescriptor] = []
    /// Whether `confineToRoots` is enabled for this session's workspace.
    public private(set) var workspaceConfineToRoots: Bool = false
    /// Additional `--add-dir` directories passed on brand-new session launch.
    private let launchAdditionalDirectories: [String]
    /// Explicit `--cwd` override passed alongside `--workspace` when launching a
    /// worktree checkout inside a named workspace preset.
    private let launchWorkingDirectoryOverride: String?
    /// Normalized roots for file browsing, `@` mentions, and Git discovery.
    public var effectiveWorkspaceRoots: [WorkspaceRootDescriptor] {
        if !workspaceRoots.isEmpty { return workspaceRoots }
        let dir = CanonicalPath.of(projectPath)
        let label = URL(fileURLWithPath: dir).lastPathComponent
        return [
            WorkspaceRootDescriptor(
                id: "primary",
                name: label.isEmpty ? "primary" : label,
                path: dir,
                description: nil,
                isPrimary: true
            )
        ]
    }
    public var isMultiRootWorkspace: Bool { effectiveWorkspaceRoots.count > 1 }
    /// Sidebar grouping ID (`"workspace:<preset>"` or canonical `mainProjectPath`).
    public var groupingProjectID: String {
        if let preset = workspacePresetName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preset.isEmpty {
            return ProjectIdentity.workspaceProjectID(for: preset)
        }
        return CanonicalPath.of(mainProjectPath)
    }
    /// Project system prompt to append on launch, or `nil` when the project has
    /// none. Read once at init: changing it takes effect in the next process,
    /// which is exactly when Pi re-reads its system prompt anyway.
    private let systemPrompt: String?
    /// Model a new session should start on, chosen per project. `nil` falls back
    /// to the app default and then to the harness's own default.
    private let modelOverride: String?
    /// Isolated `--session-dir` override for Sidecar sessions (nil for regular sessions).
    private let sessionDirectory: String?
    /// Whether this controller backs a companion Sidecar chat rather than a main session.
    public let isSidecar: Bool
    /// Unique identifier for a parallel Sidecar thread so multiple unsaved Sidecar
    /// threads inside the same workspace keep strictly isolated composer drafts.
    public let sidecarThreadID: UUID?
    /// True when this controller backs a zero-process read-only subagent Inspector tab.
    public let isReadOnlySubagent: Bool
    /// Associated subagent ID when `isReadOnlySubagent == true`.
    public let readOnlySubagentID: String?
    /// Orthogonal runtime transport factory (`LocalMacRuntimeFactory` or `RemoteRuntimeFactory`).
    public let runtimeFactory: any SessionRuntimeFactory
    /// Orthogonal workspace I/O backend (`LocalMacWorkspaceBackend` or `RemoteWorkspaceBackend`).
    public let workspaceBackend: any WorkspaceBackend
    /// Feature capabilities of the attached workspace backend.
    public var workspaceCapabilities: WorkspaceCapabilities { workspaceBackend.capabilities }
    /// True when this session operates against an external remote workspace (never touches local disk).
    public var isExternalRemoteWorkspace: Bool { !workspaceCapabilities.contains(.localFilesystem) }
    /// Non-nil when this controller connects to a `pi-daemon` session over `WSS /v1/ws`.
    public var remoteTarget: RemoteSessionTarget? {
        runtimeFactory.remoteTarget ?? workspaceBackend.remoteTarget
    }
    public var isRemoteSession: Bool { remoteTarget != nil }
    /// Active remote session profile (`.interactive` pi-rpc vs `.background` daemon session).
    public private(set) var sessionProfile: RemoteSessionProfile = .interactive
    public var isBackgroundDaemonSession: Bool { sessionProfile == .background }
    /// Pending background daemon approvals hydrated from `DaemonSessionSnapshot` / `DaemonLiveEvent`.
    public private(set) var pendingDaemonApprovals: [RemotePendingApproval] = []
    @ObservationIgnored private var backgroundTransientItems: [TranscriptItem] = []
    /// Unified scope-gated permissions (always `true` for pure local sessions).
    public var canWriteSession: Bool { remoteTarget?.canWriteSession ?? true }
    public var canDecideApprovals: Bool { remoteTarget?.canDecideApprovals ?? true }
    public var canChangePermissionMode: Bool { remoteTarget?.canChangePermissionMode ?? true }
    public var canReadGit: Bool { remoteTarget?.canReadGit ?? true }
    public var canWriteGit: Bool { remoteTarget?.canWriteGit ?? true }
    public var canReadFiles: Bool { remoteTarget?.canReadFiles ?? true }
    /// Live transport state reported by `RemotePiRPCClient` (reconnecting, snapshot sync, live seq).
    public private(set) var remoteConnectionState: RuntimeConnectionState?
    /// The harness this session runs on. Pi and Oh My Pi share the Pi-family RPC
    /// transport; the descriptor carries the argv differences.
    public let harness: HarnessDescriptor
    private let installation: PiInstallation?
    private let preferences: any SessionPreferencesPort
    public let drafts: DraftStore

    /// Turn-level hidden Git-ref checkpoints captured for this session.
    public private(set) var checkpoints: [TurnCheckpointRecord] = [] {
        didSet {
            if oldValue != checkpoints {
                recomputeSessionTurnSnapshots()
            }
        }
    }
    /// Most recent `beforeRestore` snapshot(s) allowing one-click Undo after restoring files.
    public private(set) var lastUndoCheckpoint: CheckpointSnapshot?
    public private(set) var lastUndoCheckpointsByDirectory: [String: CheckpointSnapshot]?
    @ObservationIgnored private var pendingTurnCheckpoint: TurnCheckpointRecord?

    public var checkpointSessionKey: String {
        sessionFile ?? sessionId ?? "ephemeral:\(projectPath)"
    }

    public private(set) var sessionFile: String?
    public private(set) var sessionId: String?
    public private(set) var sessionName: String?

    /// Called when Pi finishes a run that produced an answer. The dock badge is a
    /// window-level fact, so the controller reports the completion and `AppState`
    /// decides whether the badge is warranted.
    public var onAgentCompleted: (() -> Void)?
    /// Called when a turn, retry, compaction, or process exits with a failure.
    /// `AppState` checks whether this session is currently frontmost before
    /// raising background attention state.
    public var onAgentFailed: ((String) -> Void)?
    /// Called when an extension presents an interactive dialog awaiting user input.
    public var onExtensionDialog: ((ExtensionDialog) -> Void)?
    /// Called when a tool call requires inline owner permission approval.
    public var onPermissionRequest: ((PiPermissionApprovalRequest) -> Void)?
    /// Called when a `bash` tool emits a local development server URL.
    public var onDetectedLocalURLs: (([URL]) -> Void)?
    public var onSessionForked: (() -> Void)?
    public var onLegacyV3Blocked: ((String) -> Void)?
    /// Called whenever Pi reports a persisted `.jsonl` path for this session.
    public var onSessionFileDiscovered: ((String) -> Void)?
    /// Called when sidebar-visible session metadata changes on disk (e.g., first
    /// user message persisted, auto-generated title applied, or a non-completed turn settled).
    public var onSessionMetadataChanged: (() -> Void)?
    /// Called whenever this session discovers or updates background subagent metadata.
    public var onSubagentRegistryUpdated: (() -> Void)?
    /// Called whenever `get_state` reports a changed active workspace (e.g. `/workspace switch`).
    public var onWorkspaceChanged: ((SessionWorkspaceSnapshot) -> Void)?
    public var isChangingBranch = false

    /// Per-controller text insertion channel (e.g. `@path` or selection quote) so
    /// Main and Sidecar composers never cross-talk.
    public var composerInsertion: String?
    /// Structured one-shot linked main-session context carried on a fresh Sidecar's
    /// next outgoing prompt, rendered as a compact pill in the composer and cleared on send.
    public var pendingSidecarContext: PromptContext?
    /// Legacy string view of `pendingSidecarContext` kept for compatibility.
    public var pendingSidecarContextPrefix: String? {
        get { pendingSidecarContext?.content }
        set {
            if let newValue, !newValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                pendingSidecarContext = PromptContext.sidecarLinked(fromRawSummary: newValue)
            } else {
                pendingSidecarContext = nil
            }
        }
    }
    /// Tracks whether linked main context has already been sent in this Sidecar turn history.
    public var didInjectSidecarContext = false
    /// Carried prompt contexts (selection quotes, routed annotations, conclusions, browser captures)
    /// rendered as compact pills at the top of this controller's composer.
    public private(set) var composerContexts: [PromptContext] = []

    /// The background title run and the one-shot latch that keeps it to the first
    /// message. Nothing is retried: a chat that failed to earn a name is not worth
    /// another model call.
    private var titleTask: Task<Void, Never>?
    private var titleGenerationStarted = false

    /// Draft key: sessions Pi has not written to disk yet fall back to a
    /// project-scoped key so a draft survives process start. Sidecar drafts live
    /// in their own namespace so they never collide with Main drafts.
    public var draftKey: String {
        let scoped: String
        if isReadOnlySubagent {
            let suffix = readOnlySubagentID ?? sessionFile ?? projectPath
            scoped = "subagent:\(suffix)"
        } else if isSidecar {
            let suffix = sessionFile ?? sidecarThreadID?.uuidString ?? "new:\(projectPath)"
            scoped = "sidecar:\(suffix)"
        } else {
            scoped = sessionFile ?? "new:\(projectPath)"
        }
        return harness.id == .pi ? scoped : "\(harness.id.rawValue):\(scoped)"
    }

    // MARK: - Connection

    public private(set) var connection: ConnectionState = .idle
    public private(set) var runtime: AgentRuntimeState = .idle
    public private(set) var piVersion: String
    public private(set) var lastError: String?
    public private(set) var protocolWarnings: [String] = []
    private var client: (any AgentRuntime)?
    private var exitReason: String?
    @ObservationIgnored private var stderrBuffer = ""
    private var stderrDiagnostic: String?

    // MARK: - Transcript

    public let transcript = TranscriptStore()
    @ObservationIgnored private var baseRebuildGeneration: UInt64 = 0
    @ObservationIgnored private var baseMessages: [PiMessage] = []
    @ObservationIgnored private var localHistoryTask: Task<Void, Never>?
    /// The session file whose entries the local reader last filled `entries`
    /// from, so a resume reads it once — at init — instead of again once Pi
    /// has finished booting. A failed read clears it so the next start retries.
    @ObservationIgnored private var localHistoryFile: String?
    @ObservationIgnored private var optimisticUserItems: [TranscriptItem] = []

    public var items: [TranscriptItem] { transcript.items }
    public var turns: [ConversationTurn] { transcript.turns }
    public var renderEntries: [TranscriptRenderEntry] { transcript.renderEntries }
    public var hasTranscriptItems: Bool { transcript.hasItems }
    public var firstUserMessageText: String? { transcript.firstUserMessageText }
    public var hasEarlierTranscript: Bool { transcript.hasEarlierTranscript }
    public var isLoadingTranscriptHistory: Bool {
        get { transcript.isLoadingTranscriptHistory }
        set { transcript.isLoadingTranscriptHistory = newValue }
    }

    public private(set) var isStreaming = false {
        // Liveness is half of the fold's input: the same items lay out as a live
        // run (one line per step) or as a finished turn, so a transition that does
        // not otherwise touch `items` still updates the active turn projection.
        didSet {
            if oldValue != isStreaming { transcript.updateStreaming(isStreaming) }
        }
    }
    public private(set) var isCompacting = false
    public private(set) var isSubmittingPrompt = false
    public private(set) var isSuspending = false
    public private(set) var isSuspended = false
    public private(set) var suspendReason: PiSuspendReason?
    public private(set) var canContinueStopped = false
    public private(set) var pendingRecovery: PiPendingRecovery?
    public private(set) var supportsSuspend = false
    public private(set) var streamingModel: String?
    public private(set) var streamingStartedAt: Date?
    public private(set) var currentTurnStartedAt: Date?
    public private(set) var lastTurnDuration: TimeInterval?

    /// Monotonic token bumped on every run lifecycle boundary (new prompt submission,
    /// `agent_start`, resume/continue, `agent_settled`, abort) so stale `get_state`
    /// responses from an earlier turn can never overwrite a newly started turn.
    @ObservationIgnored private var runLifecycleEpoch: UInt64 = 0
    @ObservationIgnored private var postSettleRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var submissionAbortRequested = false
    @ObservationIgnored private var submissionPromptDispatched = false
    @ObservationIgnored private var submissionOptimisticBody: String?
    @ObservationIgnored private var submissionOriginalUserText: String?
    @ObservationIgnored private var pendingSuspendRequested = false
    @ObservationIgnored private var pendingSuspendReason: String?
    @ObservationIgnored private var hasReceivedAgentStartForCurrentRun = false

    private struct LiveToolCall {
        var id: String
        var name: String
        var argumentJSON: String = ""
    }

    private struct LiveTurn {
        var textByIndex: [Int: String] = [:]
        var thinkingByIndex: [Int: String] = [:]
        var toolCallsByIndex: [Int: LiveToolCall] = [:]
        var messageIndex: Int
        var model: String?
        var provider: String?
    }

    @ObservationIgnored private var liveTurn: LiveTurn?
    @ObservationIgnored private var decodedToolArgCache: [String: (utf8Count: Int, value: JSONValue?)] = [:]

    /// Streaming text, bash output and partial tool results arrive many times a
    /// second. Each recompose walks the transcript and re-folds it, so doing one
    /// per delta makes a long session pay its whole length on every token. These
    /// paths mark the transcript dirty and one scheduled task flushes at most once
    /// a frame; structural changes — a message boundary, a tool's status, an
    /// optimistic row — still recompose immediately, so nothing that changes what
    /// the transcript *is* waits a frame to appear.
    @ObservationIgnored private var pendingRecompose = false
    @ObservationIgnored private var recomposeTask: Task<Void, Never>?

    private struct ToolRuntime {
        var status: ToolStatus = .pending
        var output: String?
        var startedAt: Date?
        var endedAt: Date?
        var durationMs: Double?
        var details: JSONValue?
        var fullOutputPath: String?
        var arguments: JSONValue?
        var images: [PiContentBlock] = []
    }

    private struct BashRuntime {
        var id: String
        var command: String
        var output: String = ""
        var exitCode: Int?
        var isError = false
        var finished = false
    }

    @ObservationIgnored private var toolRuntime: [String: ToolRuntime] = [:]
    @ObservationIgnored private var bashRuntime: [String: BashRuntime] = [:]
    @ObservationIgnored private var bashURLScanOffsetByToolID: [String: Int] = [:]
    @ObservationIgnored private var turnMayHaveModifiedWorkspace = false
    @ObservationIgnored private var notifiedAgentCompletedInTurn = false
    @ObservationIgnored private var liveCompaction = false
    @ObservationIgnored private var optimisticCounter = 0

    // MARK: - Session data

    public private(set) var state: PiSessionState?
    public private(set) var entries: [PiSessionEntry] = []
    public private(set) var leafId: String?
    public private(set) var userBranchNavigationByEntryId: [String: UserBranchNavigation] = [:]
    /// Durable `pi-rs` runs reconstructed from v4 `kind: "record"` lines and/or `get_runs`.
    public private(set) var runsByID: [String: PiSessionRun] = [:]
    public private(set) var supportsRuns = false
    @ObservationIgnored private var entryRunID: [String: String] = [:]
    @ObservationIgnored private var toolStartTimesByCallID: [String: Date] = [:]
    @ObservationIgnored private var activeRunId: String?
    @ObservationIgnored private var lastSettledRunCursor: String?
    /// Last entry id PiCode has seen; the cursor for cheap incremental refreshes.
    @ObservationIgnored private var lastEntryId: String?
    /// True while Pi is walking a long session history.
    public private(set) var isLoadingEntries = false
    @ObservationIgnored private var entriesRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var entriesGapRepairTask: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherEntriesRefresh = false
    @ObservationIgnored private var entriesRefreshGeneration = 0
    public private(set) var stats: PiSessionStats?
    public private(set) var sessionInspect: PiSessionInspect?
    public private(set) var isLoadingSessionInspect = false
    public private(set) var sessionInspectError: String?
    public private(set) var isSessionInspectUnsupported = false
    public private(set) var sessionInspectUpdatedAt: Date?
    @ObservationIgnored private var lastSessionInspectKey: String?
    @ObservationIgnored public var cachedSessionInfoSnapshot: SessionInfoSnapshot?
    @ObservationIgnored public var cachedSessionInfoSignature: String?
    @ObservationIgnored public var sessionInfoSelectedSectionRaw: String = "overview"
    @ObservationIgnored public var sessionInfoPromptModeRaw: String = "sections"
    @ObservationIgnored public var sessionInfoExpandedPromptSections: Set<String> = ["preamble"]
    public private(set) var availableModels: [PiModel] = []
    public private(set) var modelCatalogError: String?
    public private(set) var thinkingLevels: [String] = []
    public private(set) var forkPoints: [PiForkPoint] = []
    public private(set) var commands: [PiCommand] = []
    public private(set) var queue = QueueSnapshot()
    public private(set) var lastAssistantText: String?

    public var model: PiModel? { state?.model }
    public var thinkingLevel: String? { state?.thinkingLevel }

    // MARK: - Workspace

    /// Aggregated Git state across all discovered repositories (explicit roots +
    /// shallow child repositories in non-Git parent folders).
    public private(set) var gitWorkspace = GitWorkspaceState() {
        didSet {
            if oldValue.repositories != gitWorkspace.repositories {
                recomputeSessionDiffCaches()
            }
        }
    }

    public private(set) var git = GitRepositoryState(isRepository: false) {
        didSet {
            if oldValue.changes != git.changes {
                recomputeSessionDiffCaches()
            }
        }
    }

    public var activeGitDirectory: String {
        gitWorkspace.activeRepository?.rootPath ?? git.root ?? projectPath
    }

    /// Selects the focused repository in a multi-repository workspace without
    /// mutating workspace roots or execution cwd.
    public func selectGitRepository(_ rootPath: String?) {
        let normalized = rootPath.map(CanonicalPath.of)
        guard gitWorkspace.selectedRepositoryRoot != normalized else { return }
        gitWorkspace.selectedRepositoryRoot = normalized
        if let active = gitWorkspace.activeRepository {
            git = active.state
        }
    }

    /// Resolves the canonical repository root owning `filePath`, falling back to
    /// `activeGitDirectory`.
    public func repositoryRoot(forFilePath filePath: String) -> String {
        if let matched = gitWorkspace.repository(containingPath: filePath, baseDirectory: projectPath) {
            return matched.rootPath
        }
        return activeGitDirectory
    }
    public private(set) var trustState: ProjectTrustState = .unknown
    /// Session-only trust override chosen in the UI; never persisted.
    public private(set) var trustOverride: Bool?
    private var gitRefreshTask: Task<Void, Never>?
    public private(set) var recentFileChanges: [FileChange] = [] {
        didSet {
            if oldValue != recentFileChanges {
                recomputeSessionDiffCaches()
            }
        }
    }
    /// Cached files Pi wrote during this session, merged with git metadata.
    /// Updated only when `recentFileChanges` or `git.changes` mutate so sidebar
    /// and Inspector views read it in O(1) instead of filtering/sorting per frame.
    public private(set) var sessionChanges: [GitFileChange] = []
    /// Cached per-turn file change and checkpoint snapshots for Review's `Session` turn selector.
    public private(set) var sessionTurnSnapshots: [SessionTurnDiffSnapshot] = []
    @ObservationIgnored private var sessionTurnItemsByID: [String: [TranscriptItem]] = [:]
    /// Cached aggregated line-count diff summary for files touched during this session.
    public private(set) var sessionDiffSummary: (additions: Int, deletions: Int)? = nil

    // MARK: - Unified review annotations pool

    public private(set) var reviewAnnotations: [ReviewAnnotation] = []

    /// Diff-anchored projection for inline DiffReviewView cards and Stage 2 compatibility.
    public var diffComments: [DiffReviewComment] {
        reviewAnnotations.compactMap(\.asDiffComment)
    }

    private struct ConsumedAnnotationsSnapshot {
        var annotations: [ReviewAnnotation]
        weak var targetController: PiSessionController?
        var targetDraftKey: String
        var addedContextID: UUID
    }

    private var lastConsumedAnnotationsSnapshot: ConsumedAnnotationsSnapshot?
    public private(set) var composerSyncTick = 0
    /// Programmatically injected composer attachments (e.g. browser screenshots)
    /// drained by `ComposerView` when `composerAttachmentSyncTick` advances.
    private var pendingInjectedAttachments: [Attachment] = []
    private var pendingRemovedAttachmentIDs: Set<UUID> = []
    public private(set) var composerAttachmentSyncTick = 0

    @discardableResult
    public func injectComposerAttachment(_ attachment: Attachment) -> () -> Void {
        pendingRemovedAttachmentIDs.remove(attachment.id)
        pendingInjectedAttachments.append(attachment)
        composerAttachmentSyncTick += 1
        let attachmentID = attachment.id
        return { [weak self] in
            guard let self else { return }
            self.pendingInjectedAttachments.removeAll { $0.id == attachmentID }
            self.pendingRemovedAttachmentIDs.insert(attachmentID)
            self.composerAttachmentSyncTick += 1
        }
    }

    public func consumeComposerAttachmentMutations() -> (added: [Attachment], removedIDs: Set<UUID>) {
        let added = pendingInjectedAttachments
        let removed = pendingRemovedAttachmentIDs
        pendingInjectedAttachments.removeAll()
        pendingRemovedAttachmentIDs.removeAll()
        return (added, removed)
    }

    public var canUndoLastConsumedAnnotations: Bool {
        lastConsumedAnnotationsSnapshot != nil
    }

    /// Latest non-empty assistant response text in this session (used by Sidecar's
    /// "Send Conclusion to Main" action).
    public var latestAssistantResponseText: String? {
        for item in items.reversed() where item.kind == .assistant {
            let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed
            }
        }
        return nil
    }

    /// Live runtime activity surfaced on the minimized Sidecar Liquid Glass capsule.
    public var liveSidecarActivity: SidecarPillActivity {
        guard hasPendingWork else { return .none }
        if isCompacting { return .compacting }
        if retryDescription != nil { return .retrying }

        // Prefer the most recent in-flight tool call so the capsule reflects live tool execution.
        if let runningTool = items.reversed().first(where: {
            $0.kind == .toolCall && ($0.toolStatus == .running || $0.toolStatus == .pending || $0.isStreaming)
        }) {
            let rawName = runningTool.toolName?.trimmingCharacters(in: .whitespacesAndNewlines)
            let name = (rawName?.isEmpty == false) ? rawName! : "tool"
            let args = runningTool.toolArguments
            let detail = SidecarPillSnapshot.formatToolDetail(
                name: name,
                path: args?.string("path") ?? args?.string("file_path") ?? args?.string("filePath"),
                command: args?.string("command") ?? args?.string("cmd"),
                query: args?.string("pattern") ?? args?.string("query")
            )
            return .tool(name: name, detail: detail)
        }

        // Otherwise surface live streaming assistant text if output has begun.
        if let streamingAssistant = items.reversed().first(where: { $0.kind == .assistant && $0.isStreaming }),
           let preview = SidecarPillSnapshot.sanitizePreview(streamingAssistant.text, maxLength: 40) {
            return .streamingReply(preview: preview)
        }

        return .thinking
    }

    /// Latest non-empty error summary for failed Sidecar status previews.
    public var latestErrorPreviewText: String? {
        for item in items.reversed() {
            if item.kind == .error {
                let raw = item.errorMessage ?? item.text
                if let clean = SidecarPillSnapshot.sanitizePreview(raw, maxLength: 36) {
                    return clean
                }
            } else if item.kind == .assistant, let err = item.errorMessage,
                      let clean = SidecarPillSnapshot.sanitizePreview(err, maxLength: 36) {
                return clean
            }
        }
        return nil
    }

    // MARK: - Attention

    private var storedAttention: SessionAttention = .none

    /// Live attention priority for sidebar badges. Pending extension dialogs or
    /// tool permission requests always take precedence over stored states.
    public var sessionAttention: SessionAttention {
        if activeDialog != nil || !pendingPermissionRequests.isEmpty { return .needsInput }
        return storedAttention
    }

    public func markAttentionRead() {
        if storedAttention == .unreadDone || storedAttention == .failed {
            storedAttention = .none
        }
    }

    public func recordAttention(_ attention: SessionAttention) {
        guard attention > storedAttention else { return }
        storedAttention = attention
    }

    // MARK: - Extension UI

    public private(set) var dialogs: [ExtensionDialog] = []
    public private(set) var extensionStatuses: [String: String] = [:]
    /// Pending local deadlines for dialogs Pi will resolve on its own.
    private var dialogTimeouts: [String: Task<Void, Never>] = [:]
    public private(set) var extensionWidgets: [WidgetPlacement: [String: [String]]] = [:]
    public private(set) var notifications: [ExtensionNotification] = []
    public private(set) var compatibilityNotices: [ExtensionCompatibilityNotice] = []
    public private(set) var windowTitle: String?
    public var composerPrefill: String?

    public var activeDialog: ExtensionDialog? { dialogs.first }

    // MARK: - Interactive Permissions

    /// True when the connected `pi` runtime advertises Stage 7 permission support.
    public private(set) var supportsPermissions = false
    /// True when the connected `pi` runtime advertises in-memory ephemeral MCP injection.
    public private(set) var supportsEphemeralMCP = false
    /// Active interactive permission mode for this session.
    public private(set) var permissionMode: PiPermissionMode = .bypass
    /// Declarative `allow` / `ask` / `deny` rules active for this session.
    public private(set) var permissionRules = PiPermissionRuleSet()
    /// FIFO queue of inline tool approval requests awaiting the user's decision.
    public private(set) var pendingPermissionRequests: [PiPermissionApprovalRequest] = []
    /// True when the previous turn finished cleanly in read-only `Plan` mode so
    /// the UI can offer a one-click "Execute Plan" transition bar.
    public private(set) var showsPlanExecuteBanner = false
    /// Empty-chat toggle opting this session into an isolated Git worktree when
    /// the user sends the first prompt.
    public var prefersWorktreeOnFirstSend = false

    public var activePermissionRequest: PiPermissionApprovalRequest? {
        pendingPermissionRequests.first
    }

    // MARK: - Activity

    public private(set) var activity: [ActivityEntry] = []
    private let activityLimit = 300
    public private(set) var retryDescription: String?
    public private(set) var summarizationNote: String?

    /// Live execution counters surfaced in the inspector header.
    public private(set) var toolCallCount = 0
    public private(set) var subagentCount = 0
    /// Background subagents spawned by this session, keyed by `agentId`.
    public private(set) var subagentsByID: [String: SubagentSessionSummary] = [:]

    public var orderedSubagents: [SubagentSessionSummary] {
        subagentsByID.values.sorted { lhs, rhs in
            let lDate = lhs.createdAt ?? .distantPast
            let rDate = rhs.createdAt ?? .distantPast
            if lDate != rDate { return lDate < rDate }
            return lhs.id < rhs.id
        }
    }

    // MARK: - Warm harness metadata cache (instant composer chrome on new/resumed sessions)

    private static var warmModelsByHarness: [HarnessID: [PiModel]] = [:]
    private static var warmSupportsPermissionsByHarness: [HarnessID: Bool] = [:]
    private static var warmPermissionModeByHarness: [HarnessID: PiPermissionMode] = [:]
    private static var warmCommandsByHarness: [HarnessID: [PiCommand]] = [:]

    /// Preserves a new session's pre-seeded default thinking level across the initial
    /// Wave 1 `get_state` response until `applyDefaultThinkingLevel()` commits it.
    @ObservationIgnored private var pendingInitialThinkingLevel: String?

    // MARK: - Init

    public init(projectPath: String,
                sessionFile: String?,
                sessionDirectory: String? = nil,
                workspacePresetName: String? = nil,
                workspaceRoots: [WorkspaceRootDescriptor] = [],
                workspaceConfineToRoots: Bool = false,
                additionalDirectories: [String] = [],
                workingDirectoryOverride: String? = nil,
                isSidecar: Bool = false,
                sidecarThreadID: UUID? = nil,
                isReadOnlySubagent: Bool = false,
                readOnlySubagentID: String? = nil,
                runtimeFactory: any SessionRuntimeFactory,
                workspaceBackend: any WorkspaceBackend,
                installation: PiInstallation? = nil,
                preferences: any SessionPreferencesPort,
                drafts: DraftStore,
                systemPrompt: String? = nil,
                modelOverride: String? = nil,
                initialTrustState: ProjectTrustState = .unknown,
                harness: HarnessDescriptor = HarnessDescriptor.descriptor(for: .pi)) {
        let isLocalWorkspace = workspaceBackend.capabilities.contains(.localFilesystem)
        let resolvedRemoteTarget = runtimeFactory.remoteTarget ?? workspaceBackend.remoteTarget
        self.projectPath = isLocalWorkspace ? CanonicalPath.of(projectPath) : projectPath
        self.worktreeIdentity = isLocalWorkspace ? GitWorktreeLocator.identity(for: self.projectPath) : nil
        self.sessionFile = sessionFile
        self.sessionDirectory = sessionDirectory
        self.workspacePresetName = workspacePresetName?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.workspaceRoots = workspaceRoots
        self.workspaceConfineToRoots = workspaceConfineToRoots
        self.launchAdditionalDirectories = additionalDirectories
        self.launchWorkingDirectoryOverride = workingDirectoryOverride
        self.isSidecar = isSidecar
        self.sidecarThreadID = sidecarThreadID
        self.isReadOnlySubagent = isReadOnlySubagent
        self.readOnlySubagentID = readOnlySubagentID
        self.runtimeFactory = runtimeFactory
        self.workspaceBackend = workspaceBackend
        self.sessionProfile = resolvedRemoteTarget?.initialProfile ?? .interactive
        self.harness = harness
        self.installation = installation
        self.preferences = preferences
        self.drafts = drafts
        self.systemPrompt = systemPrompt?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.modelOverride = modelOverride
        self.piVersion = installation?.version ?? resolvedRemoteTarget?.hostDisplayName ?? "remote"
        self.sessionId = resolvedRemoteTarget?.sessionID ?? sessionFile.flatMap { Self.sessionID(fromFile: $0) }
        self.trustState = initialTrustState
        if !isReadOnlySubagent, resolvedRemoteTarget == nil {
            seedWarmComposerMetadata()
        }
        if !isSidecar && !isReadOnlySubagent && workspaceBackend.capabilities.contains(.turnCheckpoints) {
            self.checkpoints = workspaceBackend.loadCheckpoints(sessionKey: self.checkpointSessionKey)
            recomputeSessionTurnSnapshots()
        }
        // The session file is on disk and Pi's process is not: reading it here
        // puts the transcript on screen immediately, while Pi is still booting.
        if sessionFile != nil, !isReadOnlySubagent, workspaceBackend.capabilities.contains(.localSessionHistory) {
            beginLocalHistoryLoad()
        }
    }

    /// Pre-populates composer metadata (model catalog, permissions capability,
    /// slash commands, and for brand-new sessions the expected default model &
    /// thinking level) from in-process warm caches so the composer renders
    /// immediately on Frame 0 while `pi --mode rpc` boots in the background.
    private func seedWarmComposerMetadata() {
        if let cachedModels = Self.warmModelsByHarness[harness.id], !cachedModels.isEmpty {
            self.availableModels = cachedModels
        }
        if let cachedCommands = Self.warmCommandsByHarness[harness.id], !cachedCommands.isEmpty {
            self.commands = cachedCommands
        }
        if let cachedSupportsPerm = Self.warmSupportsPermissionsByHarness[harness.id] {
            self.supportsPermissions = cachedSupportsPerm
        }
        if let cachedPermMode = Self.warmPermissionModeByHarness[harness.id] {
            self.permissionMode = cachedPermMode
        }
        guard sessionFile == nil else { return }
        let desiredModelID = modelOverride ?? preferences.defaultModelByHarness[harness.id.rawValue]
        let matchedModel = resolveWarmModel(qualifiedOrRawID: desiredModelID)
        let desiredThinking = preferences.defaultThinkingLevel?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard matchedModel != nil || (desiredThinking?.isEmpty == false) else { return }
        var seeded = PiSessionState(json: nil)
        seeded.model = matchedModel
        if let desiredThinking, !desiredThinking.isEmpty {
            seeded.thinkingLevel = desiredThinking
            pendingInitialThinkingLevel = desiredThinking
        }
        seeded.supportsPermissions = self.supportsPermissions
        seeded.permissionMode = self.supportsPermissions ? self.permissionMode : nil
        self.state = seeded
        if let efforts = matchedModel?.thinkingEfforts, !efforts.isEmpty {
            self.thinkingLevels = efforts
        }
    }

    private func resolveWarmModel(qualifiedOrRawID: String?) -> PiModel? {
        guard let raw = qualifiedOrRawID?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        if let exact = availableModels.first(where: { $0.qualifiedID == raw }) {
            return exact
        }
        return availableModels.first(where: { $0.id == raw })
    }

    #if DEBUG
    public func configureForPreview(
        sessionName: String? = nil,
        sessionId: String? = nil,
        connection: ConnectionState = .connected,
        runtime: AgentRuntimeState = .idle,
        model: PiModel? = nil,
        availableModels: [PiModel] = [],
        thinkingLevel: String? = "medium",
        thinkingLevels: [String] = ["off", "low", "medium", "high"],
        items: [TranscriptItem] = [],
        git: GitRepositoryState = GitRepositoryState(isRepository: false),
        recentFileChanges: [FileChange] = [],
        isStreaming: Bool = false,
        supportsPermissions: Bool = false,
        permissionMode: PiPermissionMode = .default,
        permissionRules: PiPermissionRuleSet = PiPermissionRuleSet(),
        pendingPermissionRequests: [PiPermissionApprovalRequest] = []
    ) {
        self.sessionName = sessionName
        if let sessionId { self.sessionId = sessionId }
        self.connection = connection
        self.runtime = runtime
        var sessionState = PiSessionState(json: nil)
        sessionState.model = model
        sessionState.thinkingLevel = thinkingLevel
        sessionState.sessionName = sessionName
        sessionState.sessionId = self.sessionId
        sessionState.isStreaming = isStreaming
        sessionState.messageCount = items.filter { $0.kind.isMessage }.count
        sessionState.supportsPermissions = supportsPermissions
        if supportsPermissions {
            sessionState.permissionMode = permissionMode
            sessionState.permissionRules = permissionRules
        }
        self.state = sessionState
        self.supportsPermissions = supportsPermissions
        self.permissionMode = permissionMode
        self.permissionRules = permissionRules
        self.pendingPermissionRequests = pendingPermissionRequests
        self.availableModels = availableModels
        self.thinkingLevels = thinkingLevels
        self.gitWorkspace = GitWorkspaceState.single(git, fallbackRoot: projectPath)
        self.git = self.gitWorkspace.activeRepository?.state ?? git
        self.recentFileChanges = recentFileChanges
        self.isStreaming = isStreaming
        transcript.setDirectItems(items, isStreaming: isStreaming)
        recomputeSessionTurnSnapshots()
        recomputeSubagents()
    }
    #endif

    /// Loads or refreshes a zero-process read-only subagent transcript directly from
    /// its isolated `.jsonl` session file, falling back cleanly to parent-side task &
    /// Incremental tail state for read-only subagent `.jsonl` files so live file-watcher
    /// updates only read newly appended bytes instead of re-parsing the whole file.
    @ObservationIgnored private var subagentTailPath: String?
    @ObservationIgnored private var subagentTailOffset: UInt64 = 0
    @ObservationIgnored private var subagentTailFormat: SessionFormatVersion = .unknown

    /// Populates a read-only subagent tab from its persisted child `.jsonl` file
    /// without launching any `pi` subprocess. Falls back to the parent's subagent
    /// event metadata before the child file exists on disk.
    public func loadReadOnlySubagentSession(
        summary: SubagentSessionSummary,
        fallbackEvents: [TranscriptItem] = []
    ) async {
        guard isReadOnlySubagent else { return }
        connection = .connected
        sessionName = summary.displayTitle
        sessionId = summary.childSessionId ?? summary.id
        sessionFile = summary.childPath
        isStreaming = summary.isLive
        runtime = summary.isLive ? .working : .idle

        var loadedItems: [TranscriptItem] = []
        if let path = summary.childPath, FileManager.default.fileExists(atPath: path) {
            if subagentTailPath != path {
                subagentTailPath = path
                subagentTailOffset = 0
                subagentTailFormat = .unknown
                entries = []
                runsByID = [:]
                entryRunID = [:]
                toolStartTimesByCallID = [:]
            }
            let delta = await PiSessionJSONLDecoder.readEntriesIncremental(
                at: path,
                fromOffset: subagentTailOffset,
                existingFormat: subagentTailFormat
            )
            guard !Task.isCancelled else { return }
            subagentTailFormat = delta.format
            subagentTailOffset = delta.nextOffset

            let newEntries: [PiSessionEntry]
            if delta.entries.isEmpty {
                newEntries = []
            } else {
                let rawNew = delta.entries
                newEntries = await Task.detached(priority: .userInitiated) {
                    rawNew.map(PiSessionEntry.init(json:))
                }.value
                guard !Task.isCancelled else { return }
            }

            if delta.didReset {
                entries = newEntries
                runsByID = [:]
                entryRunID = [:]
                toolStartTimesByCallID = [:]
            } else if !newEntries.isEmpty {
                entries.append(contentsOf: newEntries)
            } else if delta.runs.isEmpty && !entries.isEmpty && !transcript.allBaseItems.isEmpty {
                // No new complete JSONL lines since last read; skip rebuilding items.
                return
            }
            if !delta.runs.isEmpty {
                mergeSessionRuns(delta.runs)
            }

            if !entries.isEmpty {
                leafId = entries.last?.id
                lastEntryId = entries.last?.id
                let activeBranch = TranscriptBuilder.activeBranchEntries(entries: entries, leafId: entries.last?.id)
                let projected = TranscriptHistory.messagesWithEntryIDs(
                    activeBranch: activeBranch,
                    context: []
                )
                var filteredMessages: [PiMessage] = []
                var filteredEntryIds: [String?] = []
                for (msg, eid) in zip(projected.messages, projected.entryIds) where msg.role != "system" {
                    filteredMessages.append(msg)
                    filteredEntryIds.append(eid)
                }
                loadedItems = TranscriptBuilder.items(
                    messages: filteredMessages,
                    messageEntryIds: filteredEntryIds,
                    entryRunID: entryRunID,
                    toolStartTimes: toolStartTimesByCallID
                )
            }
        }

        if loadedItems.isEmpty {
            loadedItems = Self.synthesizeFallbackSubagentItems(
                summary: summary,
                events: fallbackEvents
            )
        }

        transcript.setDirectItems(loadedItems, isStreaming: isStreaming)
        if let lastAssistant = loadedItems.last(where: { $0.kind == .assistant && !$0.text.isEmpty }) {
            lastAssistantText = lastAssistant.text
        } else if let report = summary.lastReportSummary, !report.isEmpty {
            lastAssistantText = report
        }
    }

    private static func synthesizeFallbackSubagentItems(
        summary: SubagentSessionSummary,
        events: [TranscriptItem]
    ) -> [TranscriptItem] {
        var result: [TranscriptItem] = []
        if let task = summary.task?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty {
            result.append(TranscriptItem(
                id: "subagent-task-\(summary.id)",
                kind: .user,
                text: task,
                timestamp: summary.createdAt
            ))
        }
        var includedSettled = false
        for (idx, event) in events.enumerated() where !event.text.isEmpty {
            if event.subagentEventKind == .settled {
                includedSettled = true
            }
            result.append(TranscriptItem(
                id: "subagent-fallback-\(summary.id)-\(idx)",
                kind: .assistant,
                text: event.text,
                timestamp: event.timestamp
            ))
        }
        if !includedSettled,
           let report = summary.lastReportSummary?.trimmingCharacters(in: .whitespacesAndNewlines),
           !report.isEmpty {
            result.append(TranscriptItem(
                id: "subagent-report-\(summary.id)",
                kind: .assistant,
                text: report,
                timestamp: summary.updatedAt
            ))
        }
        return result
    }

    private static func sessionID(fromFile path: String) -> String? {
        let name = (path as NSString).lastPathComponent
        guard name.contains("_") else { return nil }
        return name.split(separator: "_").last.map { String($0).replacingOccurrences(of: ".jsonl", with: "") }
    }

    public var projectName: String {
        if let preset = workspacePresetName, !preset.isEmpty {
            return preset
        }
        return URL(fileURLWithPath: mainProjectPath).lastPathComponent
    }

    public var displayTitle: String {
        if let sessionName, !sessionName.isEmpty { return sessionName }
        return projectName
    }

    // MARK: - Lifecycle

    @ObservationIgnored private var clientGeneration: UInt64 = 0

    public func start() async {
        guard !isReadOnlySubagent else { return }
        #if DEBUG
        if ProcessInfo.processInfo.environment["XCODE_RUNNING_FOR_PREVIEWS"] == "1" { return }
        #endif
        guard !connection.isConnected, connection != .starting else { return }
        let startSignpost = PiPerfSignpost.begin("session.start")
        defer { PiPerfSignpost.end("session.start", startSignpost) }

        clientGeneration &+= 1
        let generation = clientGeneration
        connection = .starting
        runtime = .starting
        lastError = nil
        exitReason = nil
        stderrBuffer = ""
        stderrDiagnostic = nil

        if let remoteTarget {
            await startRemoteSession(target: remoteTarget, generation: generation)
            return
        }

        let backendSnapshot = workspaceBackend
        let cwdSnapshot = projectPath
        let mainProjectSnapshot = mainProjectPath
        let isWorktreeSnapshot = isWorktreeSession
        let overrideSnapshot = trustOverride
        let shouldProbeFormat = harness.id == .pi && sessionFile != nil && workspaceCapabilities.contains(.localSessionHistory)
        let sessionFileSnapshot = sessionFile

        // Resolve format detection, project trust state, and launch trust args in a
        // single detached task so session switching never runs synchronous stat/disk
        // walks on `@MainActor`.
        let preflight = await Task.detached(priority: .userInitiated) {
            () -> (format: SessionFormatVersion, trustState: ProjectTrustState, trustArgs: [String]) in
            let format: SessionFormatVersion = if shouldProbeFormat, let path = sessionFileSnapshot {
                PiSessionJSONLDecoder.detectFormat(fileURL: URL(fileURLWithPath: path))
            } else {
                .unknown
            }
            var resolvedTrustState = backendSnapshot.trustState(for: cwdSnapshot)
            var trustLookupPath = cwdSnapshot
            // Linked worktrees inherit an explicit trust decision from their main
            // repository when the worktree folder itself has no dedicated entry.
            if isWorktreeSnapshot,
               mainProjectSnapshot != cwdSnapshot,
               !resolvedTrustState.isDecided {
                let parentTrust = backendSnapshot.trustState(for: mainProjectSnapshot)
                if parentTrust.isDecided {
                    resolvedTrustState = parentTrust
                    trustLookupPath = mainProjectSnapshot
                }
            }
            let resolvedTrustArgs: [String]
            if let overrideSnapshot {
                resolvedTrustArgs = [overrideSnapshot ? "--approve" : "--no-approve"]
            } else {
                resolvedTrustArgs = backendSnapshot.trustLaunchArguments(cwd: trustLookupPath)
            }
            return (format, resolvedTrustState, resolvedTrustArgs)
        }.value

        guard clientGeneration == generation else { return }
        if Task.isCancelled {
            connection = .idle
            runtime = .idle
            return
        }
        if trustOverride == nil {
            trustState = preflight.trustState
        }
        if shouldProbeFormat, let sessionFile, preflight.format == .legacyV3 {
            connection = .idle
            runtime = .disconnected
            record(kind: .sessionChange,
                   title: PieCoreL10n.string("Skipped opening a legacy v3 session"),
                   detail: PieCoreL10n.string("Session format v3 is unsupported by pi-rs"))
            onLegacyV3Blocked?(sessionFile)
            return
        }
        let isNewSession = sessionFile == nil

        // Ensure no prior client leaks if a previous instance remained attached.
        if let existing = self.client {
            detachCallbacks(from: existing)
            existing.stop()
            self.client = nil
        }

        let parsedExtraArgs = PieCoreShell.parseShellArguments(preferences.extraLaunchArguments)
        let (launchEnvironment, envWarning) = await runtimeFactory.prepareLaunchEnvironment(
            base: [:],
            descriptor: harness,
            isReadOnlySubagent: isReadOnlySubagent,
            browserAutomationEnabled: preferences.browserAgentAutomationEnabled
        )
        guard clientGeneration == generation, !Task.isCancelled else {
            runtimeFactory.teardownRuntimeResources()
            return
        }
        if let envWarning {
            record(
                kind: .connection,
                title: PieCoreL10n.string("Browser automation bridge unavailable"),
                detail: envWarning
            )
        }

        let effectiveSystemPrompt = VisualReplyClassifier.composeSystemPrompt(
            base: systemPrompt,
            includeVisualHint: preferences.visualRepliesPromptHintEnabled
        )

        let launchContext = SessionRuntimeLaunchContext(
            descriptor: harness,
            installation: installation,
            projectPath: projectPath,
            sessionFile: sessionFile.map(URL.init(fileURLWithPath:)),
            sessionDirectory: sessionDirectory.map(URL.init(fileURLWithPath:)),
            workspacePreset: workspacePresetName,
            additionalDirectories: launchAdditionalDirectories,
            workingDirectoryOverride: launchWorkingDirectoryOverride,
            systemPrompt: effectiveSystemPrompt,
            model: sessionFile == nil
                ? modelOverride ?? preferences.defaultModelByHarness[harness.id.rawValue]
                : nil,
            trustArguments: preflight.trustArgs,
            extraArguments: parsedExtraArgs,
            environment: launchEnvironment,
            recordRPCPayloads: preferences.recordRPCPayloads
        )
        let client: any AgentRuntime
        do {
            client = try runtimeFactory.makeRuntime(context: launchContext)
        } catch {
            runtimeFactory.teardownRuntimeResources()
            connection = .failed(message: error.localizedDescription)
            runtime = .disconnected
            lastError = error.localizedDescription
            record(kind: .connection, title: PieCoreL10n.string("Could not start \(harness.displayName)"),
                   detail: error.localizedDescription, isError: true)
            return
        }
        client.recordsPayloads = preferences.recordRPCPayloads
        client.onEvent = { [weak self] event, raw in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handle(event: event, raw: raw)
            }
        }
        client.onDisconnect = { [weak self] reason in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handleDisconnect(reason)
            }
        }
        client.onConnectionStateChanged = { [weak self] state in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.remoteConnectionState = state
            }
        }
        client.onStderr = { [weak self] line in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handleStderr(line)
            }
        }
        client.onProtocolError = { [weak self] message in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handleProtocolError(message)
            }
        }
        client.onResponseWithoutID = { [weak self] response in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handleUnmatchedResponse(response)
            }
        }
        client.onPayloadRecord = { message in
            PiDiagnosticsLog.shared.append(message)
        }

        self.client = client
        await client.prepare()
        guard self.client === client, self.clientGeneration == generation else {
            detachCallbacks(from: client)
            client.stop()
            return
        }
        if Task.isCancelled {
            detachCallbacks(from: client)
            self.client = nil
            client.stop()
            connection = .idle
            runtime = .idle
            return
        }

        do {
            // Spawn the child process off `@MainActor` so `posix_spawn` never hitches UI animation frames.
            try await Task.detached(priority: .userInitiated) {
                try client.start()
            }.value
        } catch {
            detachCallbacks(from: client)
            if self.client === client { self.client = nil }
            connection = .failed(message: error.localizedDescription)
            runtime = .disconnected
            lastError = error.localizedDescription
            record(kind: .connection, title: PieCoreL10n.string("Could not start \(harness.displayName)"),
                   detail: error.localizedDescription, isError: true)
            return
        }

        guard self.client === client, self.clientGeneration == generation else {
            detachCallbacks(from: client)
            client.stop()
            return
        }
        if Task.isCancelled {
            detachCallbacks(from: client)
            self.client = nil
            client.stop()
            connection = .idle
            runtime = .idle
            return
        }

        connection = .connected
        runtime = .idle
        record(kind: .connection, title: PieCoreL10n.string("Connected to \(harness.displayName) \(piVersion)"))
        beginLocalHistoryLoad()
        // Fire git status concurrently off the critical open path so slow repos
        // never delay first paint or `sessionOpenCompletedRevision`.
        Task { [weak self] in
            await self?.refreshGit(immediately: true)
        }
        await refreshAll(applyDefaultThinking: isNewSession)
    }

    private func startRemoteSession(target: RemoteSessionTarget, generation: UInt64) async {
        if let existing = self.client {
            detachCallbacks(from: existing)
            existing.stop()
            self.client = nil
        }

        self.sessionProfile = target.initialProfile

        let launchContext = SessionRuntimeLaunchContext(
            descriptor: harness,
            installation: installation,
            projectPath: projectPath,
            recordRPCPayloads: preferences.recordRPCPayloads
        )
        let runtimeClient: any AgentRuntime
        do {
            runtimeClient = try runtimeFactory.makeRuntime(context: launchContext)
        } catch {
            connection = .failed(message: error.localizedDescription)
            runtime = .disconnected
            lastError = error.localizedDescription
            return
        }

        runtimeClient.recordsPayloads = preferences.recordRPCPayloads
        runtimeClient.onEvent = { [weak self] event, raw in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handle(event: event, raw: raw)
            }
        }
        runtimeClient.onDisconnect = { [weak self] reason in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handleDisconnect(reason)
            }
        }
        runtimeClient.onConnectionStateChanged = { [weak self] state in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.remoteConnectionState = state
                switch state {
                case .live:
                    self.connection = .connected
                case .connecting, .syncingSnapshot:
                    if !self.connection.isConnected { self.connection = .starting }
                case .reconnecting(_, let reason):
                    self.record(kind: .connection, title: PieCoreL10n.string("Reconnecting to \(target.hostDisplayName)"), detail: reason)
                case .disconnected:
                    break
                }
            }
        }
        runtimeClient.onProtocolError = { [weak self] message in
            Self.deliver {
                guard let self, self.clientGeneration == generation else { return }
                self.handleProtocolError(message)
            }
        }
        runtimeClient.onPayloadRecord = { message in
            PiDiagnosticsLog.shared.append(message)
        }

        if let remoteClient = runtimeClient as? RemotePiRPCClient {
            remoteClient.onInteractionResolved = { [weak self] interactionID, _ in
                Self.deliver {
                    guard let self, self.clientGeneration == generation else { return }
                    self.pendingPermissionRequests.removeAll { $0.id == interactionID }
                    self.dialogs.removeAll { $0.id == interactionID }
                }
            }
            remoteClient.onSnapshotSynced = { [weak self] profile, _, _, snapshot in
                Self.deliver {
                    guard let self, self.clientGeneration == generation else { return }
                    self.sessionProfile = profile
                    if profile == .background {
                        self.applyDaemonSnapshot(snapshot)
                    } else {
                        self.pendingDaemonApprovals = []
                        self.applyInteractiveSnapshotInteractions(snapshot)
                        Task { [weak self] in
                            await self?.refreshAll()
                        }
                    }
                }
            }
            remoteClient.onDaemonEvent = { [weak self] event in
                Self.deliver {
                    guard let self, self.clientGeneration == generation else { return }
                    self.applyDaemonEvent(event)
                }
            }
        }

        self.client = runtimeClient
        await runtimeClient.prepare()
        guard self.client === runtimeClient, self.clientGeneration == generation, !Task.isCancelled else {
            detachCallbacks(from: runtimeClient)
            runtimeClient.stop()
            return
        }

        do {
            try runtimeClient.start()
        } catch {
            detachCallbacks(from: runtimeClient)
            if self.client === runtimeClient { self.client = nil }
            connection = .failed(message: error.localizedDescription)
            runtime = .disconnected
            lastError = error.localizedDescription
            return
        }

        connection = .connected
        runtime = .idle
        record(kind: .connection, title: PieCoreL10n.string("Connected to remote host \(target.hostDisplayName)"))
        if canReadGit {
            Task { [weak self] in
                await self?.refreshGit(immediately: true)
            }
        }
        if sessionProfile == .interactive {
            await refreshAll()
        }
    }

    // MARK: - Dual-Profile Background Daemon Support

    /// Hydrates a `DaemonSessionSnapshot` for a `.background` daemon session without
    /// firing interactive `pi-rpc` requests.
    public func applyDaemonSnapshot(_ snapshot: JSONValue) {
        sessionProfile = .background
        backgroundTransientItems = []
        let rawMessages = snapshot["messages"]?.array("messages") ?? snapshot.array("messages") ?? []
        let parsedMessages = rawMessages.map { PiMessage(raw: $0) }
        baseMessages = parsedMessages
        let built = TranscriptBuilder.items(messages: parsedMessages)
        optimisticUserItems = []
        liveTurn = nil
        toolRuntime.removeAll()
        transcript.updateBaseItems(
            built,
            optimisticUserItems: [],
            liveItems: [],
            isStreaming: snapshot.bool("isRunning") ?? false
        )

        let rawApprovals = snapshot.array("pendingApprovals") ?? []
        pendingDaemonApprovals = rawApprovals
            .compactMap(RemotePendingApproval.init(json:))
            .filter(\.isPending)

        let running = snapshot.bool("isRunning") ?? false
        isStreaming = running
        runtime = running ? .working : .idle
    }

    /// Reduces one live `DaemonLiveEvent` frame (`event: "textDelta" | "thinkingDelta" | "messageAdded" | "toolStart" | "toolEnd" | "approvalRequested" | "approvalResolved" | "runStarted" | "runFinished"`)
    /// directly onto the unified `TranscriptItem` stream and `pendingDaemonApprovals`.
    public func applyDaemonEvent(_ event: JSONValue) {
        let kind = event.string("event") ?? event.string("kind") ?? event.string("type") ?? ""
        switch kind {
        case "runStarted", "run_started", "turn_started":
            isStreaming = true
            runtime = .working

        case "runFinished", "run_completed", "turn_completed", "run_failed":
            isStreaming = false
            runtime = .idle
            finalizeBackgroundStreamingItems()
            if let err = event.string("error"), !err.isEmpty {
                lastError = err
                backgroundTransientItems.append(TranscriptItem(
                    id: "bg-err-\(UUID().uuidString)",
                    kind: .error,
                    text: err,
                    timestamp: Date()
                ))
                recomposeBackgroundTranscript(isStreaming: false)
            } else if event.bool("deferredForApproval") == true {
                // Run paused awaiting an inline approval decision; no error to report.
                recomposeBackgroundTranscript(isStreaming: false)
            }

        case "textDelta", "assistant_delta", "text_delta":
            let delta = event.string("delta") ?? event.string("text") ?? ""
            guard !delta.isEmpty else { return }
            isStreaming = true
            runtime = .working
            if let idx = backgroundTransientItems.indices.last,
               backgroundTransientItems[idx].kind == .assistant,
               backgroundTransientItems[idx].isStreaming {
                backgroundTransientItems[idx].text += delta
            } else {
                backgroundTransientItems.append(TranscriptItem(
                    id: "bg-assistant-\(UUID().uuidString)",
                    kind: .assistant,
                    text: delta,
                    isStreaming: true,
                    timestamp: Date()
                ))
            }
            recomposeBackgroundTranscript(isStreaming: true)

        case "thinkingDelta", "thinking_delta":
            let delta = event.string("delta") ?? event.string("text") ?? ""
            guard !delta.isEmpty else { return }
            isStreaming = true
            runtime = .working
            if let idx = backgroundTransientItems.indices.last,
               backgroundTransientItems[idx].kind == .thinking,
               backgroundTransientItems[idx].isStreaming {
                backgroundTransientItems[idx].text += delta
            } else {
                backgroundTransientItems.append(TranscriptItem(
                    id: "bg-thinking-\(UUID().uuidString)",
                    kind: .thinking,
                    text: delta,
                    isStreaming: true,
                    timestamp: Date()
                ))
            }
            recomposeBackgroundTranscript(isStreaming: true)

        case "messageAdded":
            if let messageJSON = event["message"], !messageJSON.isNull {
                let message = PiMessage(raw: messageJSON)
                baseMessages.append(message)
                let built = TranscriptBuilder.items(messages: baseMessages)
                let coveredToolIDs = Set(built.compactMap(\.toolCallId).filter { !$0.isEmpty })
                // Drop transient streaming text/thinking deltas superseded by the committed message
                // and any tool calls now represented in `baseMessages`, while preserving live/recent
                // tool calls and errors not yet echoed into `baseMessages`.
                backgroundTransientItems.removeAll { item in
                    if item.kind == .assistant || item.kind == .thinking {
                        return true
                    }
                    if item.kind == .toolCall, let tcID = item.toolCallId, coveredToolIDs.contains(tcID) {
                        return true
                    }
                    return false
                }
                transcript.updateBaseItems(
                    built + backgroundTransientItems,
                    optimisticUserItems: [],
                    liveItems: [],
                    isStreaming: isStreaming
                )
            }

        case "toolStart":
            let toolCallID = event.string("toolCallId") ?? UUID().uuidString
            let toolName = event.string("toolName") ?? "tool"
            let args: JSONValue? = event.string("argsJson").flatMap { try? JSONValue.decode(from: Data($0.utf8)) }
            isStreaming = true
            runtime = .working
            if let idx = backgroundTransientItems.lastIndex(where: { $0.kind == .toolCall && $0.toolCallId == toolCallID }) {
                backgroundTransientItems[idx].toolName = toolName
                if let args { backgroundTransientItems[idx].toolArguments = args }
                backgroundTransientItems[idx].toolStatus = .running
            } else {
                backgroundTransientItems.append(TranscriptItem(
                    id: "bg-tool-\(toolCallID)",
                    kind: .toolCall,
                    isStreaming: true,
                    timestamp: Date(),
                    toolCallId: toolCallID,
                    toolName: toolName,
                    toolArguments: args,
                    toolStatus: .running,
                    toolStartedAt: Date()
                ))
            }
            recomposeBackgroundTranscript(isStreaming: true)

        case "toolEnd":
            let toolCallID = event.string("toolCallId") ?? ""
            let toolName = event.string("toolName") ?? "tool"
            let outputPreview = event.string("outputPreview") ?? ""
            let isError = event.bool("isError") ?? false
            if let idx = backgroundTransientItems.lastIndex(where: { $0.kind == .toolCall && $0.toolCallId == toolCallID }) {
                backgroundTransientItems[idx].isStreaming = false
                backgroundTransientItems[idx].toolOutput = outputPreview
                backgroundTransientItems[idx].toolStatus = isError ? .failure : .success
                backgroundTransientItems[idx].toolEndedAt = Date()
            } else {
                backgroundTransientItems.append(TranscriptItem(
                    id: "bg-tool-\(toolCallID.isEmpty ? UUID().uuidString : toolCallID)",
                    kind: .toolCall,
                    isStreaming: false,
                    timestamp: Date(),
                    toolCallId: toolCallID,
                    toolName: toolName,
                    toolOutput: outputPreview,
                    toolStatus: isError ? .failure : .success,
                    toolEndedAt: Date()
                ))
            }
            recomposeBackgroundTranscript(isStreaming: isStreaming)

        case "approvalRequested":
            let approvalJSON = event["approval"] ?? event
            if let approval = RemotePendingApproval(json: approvalJSON), approval.isPending {
                if let idx = pendingDaemonApprovals.firstIndex(where: { $0.id == approval.id }) {
                    pendingDaemonApprovals[idx] = approval
                } else {
                    pendingDaemonApprovals.append(approval)
                }
            }

        case "approvalResolved":
            let approvalJSON = event["approval"] ?? event
            let resolvedID = approvalJSON.string("approvalId") ?? approvalJSON.string("id") ?? event.string("approvalId") ?? ""
            if !resolvedID.isEmpty {
                pendingDaemonApprovals.removeAll { $0.id == resolvedID }
            }

        default:
            break
        }
    }

    private func recomposeBackgroundTranscript(isStreaming: Bool) {
        let built = TranscriptBuilder.items(messages: baseMessages)
        transcript.updateBaseItems(
            built + backgroundTransientItems,
            optimisticUserItems: [],
            liveItems: [],
            isStreaming: isStreaming
        )
    }

    private func finalizeBackgroundStreamingItems() {
        var changed = false
        for idx in backgroundTransientItems.indices where backgroundTransientItems[idx].isStreaming {
            backgroundTransientItems[idx].isStreaming = false
            changed = true
        }
        if changed {
            recomposeBackgroundTranscript(isStreaming: false)
        }
    }

    /// Hydrates any already-pending interactive tool permissions or extension UI
    /// dialogs delivered inside an initial/reconnected `RemoteInteractiveSnapshot`.
    public func applyInteractiveSnapshotInteractions(_ snapshot: JSONValue) {
        if let rawPerms = snapshot.array("pendingPermissions") {
            let parsed = rawPerms.compactMap(PiPermissionApprovalRequest.init(json:))
            pendingPermissionRequests = parsed
        }
        if let rawDialogs = snapshot.array("pendingExtensionUi") {
            var hydrated: [ExtensionDialog] = []
            for entry in rawDialogs {
                let req = ExtensionUIRequest(json: entry)
                guard req.isDialog else { continue }
                hydrated.append(ExtensionDialog(id: req.id, request: req))
            }
            dialogs = hydrated
        }
    }

    /// Triggers an immediate reconnect probe on the underlying remote supervisor
    /// and restarts the remote session stream if currently disconnected.
    public func retryRemoteConnection() async {
        guard let target = remoteTarget else { return }
        await target.supervisor.start()
        await target.supervisor.retryNow()
        if !connection.isConnected {
            await start()
        }
    }

    /// Resolves a pending background daemon approval (`"approve"`, `"approve_session"`, or `"reject"`).
    public func resolveDaemonApproval(id: String, action: String, note: String? = nil) async {
        guard canDecideApprovals, let target = remoteTarget else {
            lastError = PieCoreL10n.string("This device does not have permission to decide approvals.")
            return
        }
        do {
            _ = try await target.supervisor.resolveDaemonApproval(
                approvalID: id,
                action: action,
                note: note
            )
            pendingDaemonApprovals.removeAll { $0.id == id }
        } catch {
            report(error, context: "Resolving approval failed")
        }
    }

    /// Transitions a `.background` remote daemon session into a full `.interactive`
    /// `pi-rpc` session via `POST /v1/sessions/:id/takeover`, re-subscribes the
    /// WebSocket onto the interactive hub stream, then hydrates state.
    @discardableResult
    public func takeoverBackgroundSession() async -> Bool {
        guard canWriteSession, let target = remoteTarget else {
            lastError = PieCoreL10n.string("This device does not have permission to take over remote sessions.")
            return false
        }
        do {
            _ = try await workspaceBackend.takeoverSession(target.sessionID)
            sessionProfile = .interactive
            pendingDaemonApprovals = []
            backgroundTransientItems = []
            await client?.resubscribe()
            record(kind: .sessionChange, title: PieCoreL10n.string("Took over remote session"))
            await refreshAll()
            return true
        } catch {
            report(error, context: "Taking over session failed")
            return false
        }
    }

    private func detachCallbacks(from client: any AgentRuntime) {
        client.onEvent = nil
        client.onDisconnect = nil
        client.onConnectionStateChanged = nil
        client.onStderr = nil
        client.onProtocolError = nil
        client.onResponseWithoutID = nil
        client.onPayloadRecord = nil
        if let remoteClient = client as? RemotePiRPCClient {
            remoteClient.onSnapshotSynced = nil
            remoteClient.onDaemonEvent = nil
            remoteClient.onInteractionResolved = nil
        }
    }

    /// `--model` restores the last model, but no launch flag carries the
    /// effort, so a new chat would start at the harness default. Resumed chats
    /// keep their own level.
    private func applyDefaultThinkingLevel() async {
        defer { pendingInitialThinkingLevel = nil }
        guard let level = preferences.defaultThinkingLevel,
              !level.isEmpty,
              thinkingLevels.contains(level) else {
            // Re-sync if we held an optimistic thinking level that the chosen model doesn't support.
            if pendingInitialThinkingLevel != nil {
                pendingInitialThinkingLevel = nil
                await refreshState()
            }
            return
        }
        // `pendingInitialThinkingLevel` may have kept `state?.thinkingLevel` equal to `level`
        // while Pi actually booted at its own default; always commit when pending, or when mismatched.
        let needsRPC = (pendingInitialThinkingLevel != nil) || (level != thinkingLevel)
        guard needsRPC else { return }
        state?.thinkingLevel = level
        guard (try? await request(.setThinkingLevel(level: level))) != nil else {
            pendingInitialThinkingLevel = nil
            await refreshState()
            return
        }
        pendingInitialThinkingLevel = nil
        await refreshState()
    }

    public func stop() {
        clientGeneration &+= 1
        pendingInitialThinkingLevel = nil
        localHistoryTask?.cancel()
        localHistoryTask = nil
        recomposeTask?.cancel()
        recomposeTask = nil
        pendingRecompose = false
        titleTask?.cancel()
        titleTask = nil
        refreshTask?.cancel()
        refreshTask = nil
        catalogFollowUpTask?.cancel()
        catalogFollowUpTask = nil
        for task in dialogTimeouts.values { task.cancel() }
        dialogTimeouts = [:]
        pendingPermissionRequests = []
        entriesRefreshGeneration += 1
        entriesRefreshTask?.cancel()
        entriesRefreshTask = nil
        entriesGapRepairTask?.cancel()
        entriesGapRepairTask = nil
        needsAnotherEntriesRefresh = false
        isLoadingEntries = false
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
        if let activeClient = client {
            detachCallbacks(from: activeClient)
            activeClient.stop()
            client = nil
        }
        runtimeFactory.teardownRuntimeResources()
        PiSessionRenderHooks.onSessionStopped?(ObjectIdentifier(self))
        connection = .disconnected(reason: PieCoreL10n.string("Stopped"))
        runtime = .disconnected
    }

    private func stopBrowserMCPBridge() {
        runtimeFactory.teardownRuntimeResources()
    }

    public func restart() async {
        stop()
        try? await Task.sleep(nanoseconds: 250_000_000)
        toolRuntime.removeAll()
        bashRuntime.removeAll()
        liveTurn = nil
        liveCompaction = false
        isStreaming = false
        isCompacting = false
        // Pi may have appended to the file before it stopped; drop the cache
        // key so the load in `start` reads it again.
        localHistoryFile = nil
        await start()
    }

    /// Arguments that pin Pi's project trust behavior for this run so the loaded
    /// resources always match the trust state shown in the UI.
    private func trustLaunchArguments() -> [String] {
        if let trustOverride { return [trustOverride ? "--approve" : "--no-approve"] }
        return workspaceBackend.trustLaunchArguments(cwd: projectPath)
    }

    // MARK: - Trust

    public func setTrust(_ decision: Bool, remember: Bool) {
        guard workspaceCapabilities.contains(.localProjectTrust) else { return }
        trustOverride = decision
        if remember {
            do {
                trustState = try workspaceBackend.setTrustDecision(cwd: projectPath, decision: decision)
                record(kind: .sessionChange,
                       title: decision ? PieCoreL10n.string("Project trusted") : PieCoreL10n.string("Project not trusted"),
                       detail: PieCoreL10n.string("Saved to Pi's trust store"))
            } catch {
                lastError = PieCoreL10n.string("Could not update Pi's trust store: \(error.localizedDescription)")
                record(kind: .error, title: PieCoreL10n.string("Trust store not updated"),
                       detail: error.localizedDescription, isError: true)
            }
        } else {
            trustState = decision ? .trusted : .untrusted
            record(kind: .sessionChange,
                   title: decision ? PieCoreL10n.string("Trusted for this session") : PieCoreL10n.string("Not trusted for this session"))
        }
        Task { await self.restart() }
    }

    public func trustParentFolder() {
        guard workspaceCapabilities.contains(.localProjectTrust) else { return }
        do {
            trustState = try workspaceBackend.trustParentFolder(of: projectPath)
            trustOverride = nil
            record(kind: .sessionChange, title: PieCoreL10n.string("Parent folder trusted"))
        } catch {
            lastError = PieCoreL10n.string("Could not update Pi's trust store: \(error.localizedDescription)")
            return
        }
        Task { await self.restart() }
    }

    // MARK: - Sending prompts

    public enum PromptDelivery {
        case automatic
        case steer
        case followUp

        public var label: String {
            switch self {
            case .automatic: return PieCoreL10n.string("Send")
            case .steer: return PieCoreL10n.string("Queue as steering")
            case .followUp: return PieCoreL10n.string("Queue as follow-up")
            }
        }
    }

    /// Synchronously marks an idle controller as submitting before the composer's
    /// async `Task { await controller.send(...) }` begins, preventing even a single
    /// frame of disabled-Send (`↑`) flash between pressing Return and `send()` entry.
    public func beginPendingSubmissionIfIdle() {
        guard connection.isConnected, !runtime.isBusy else { return }
        beginRunLifecycleTransition()
        isSubmittingPrompt = true
        submissionAbortRequested = false
        submissionPromptDispatched = false
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        hasReceivedAgentStartForCurrentRun = false
        isSuspending = false
        isSuspended = false
        suspendReason = nil
        canContinueStopped = false
        pendingRecovery = nil
    }

    private func beginRunLifecycleTransition() {
        runLifecycleEpoch &+= 1
        refreshTask?.cancel()
        postSettleRefreshTask?.cancel()
    }

    private func cleanupAbortedPendingCheckpoint() {
        guard let aborted = pendingTurnCheckpoint else { return }
        pendingTurnCheckpoint = nil
        let backend = workspaceBackend
        let dir = aborted.directory
        let ref = aborted.beforeRef
        let repoSnaps = aborted.repoSnapshots
        Task {
            if let repoSnaps, !repoSnaps.isEmpty {
                for (repoDir, snap) in repoSnaps {
                    await backend.deleteCheckpointRef(directory: repoDir, refName: snap.refName)
                }
            } else {
                await backend.deleteCheckpointRef(directory: dir, refName: ref)
            }
        }
    }

    /// True whenever Pi is running a turn or a new prompt is actively being submitted.
    public var isActiveOrSubmitting: Bool { runtime.isBusy || isSubmittingPrompt }

    private func sendSuspendRequest(reason: String?, deferUntilAgentStartIfNotReady: Bool) async {
        do {
            let response = try await request(.suspend(reason: reason))
            if response.data?.bool("isSuspending") == true || response.data?.bool("accepted") == true {
                pendingSuspendRequested = false
                pendingSuspendReason = nil
                isSuspending = true
                record(kind: .agentEnd, title: PieCoreL10n.string("Pausing after current step…"))
            } else if deferUntilAgentStartIfNotReady
                        && (runtime.isBusy || isSubmittingPrompt)
                        && !hasReceivedAgentStartForCurrentRun {
                // `pi-rs` admitted the prompt (`disposition: "started"`) but has not
                // installed the agent's `active_run` yet; keep the pending pause armed
                // and retry automatically once `agent_start` arrives.
                pendingSuspendRequested = true
                pendingSuspendReason = reason
                isSuspending = true
            } else {
                pendingSuspendRequested = false
                pendingSuspendReason = nil
                isSuspending = false
            }
        } catch {
            pendingSuspendRequested = false
            pendingSuspendReason = nil
            isSuspending = false
            report(error, context: "Pausing failed")
        }
    }

    @discardableResult
    public func send(
        text: String,
        attachments: [Attachment] = [],
        contexts: [PromptContext]? = nil,
        delivery: PromptDelivery = .automatic,
        preservedImages: [PiImagePayload] = [],
        clearComposerDraft: Bool = true
    ) async -> Bool {
        guard canWriteSession else {
            lastError = PieCoreL10n.string("This device is read-only and cannot send prompts to this session.")
            return false
        }
        guard !isBackgroundDaemonSession else {
            lastError = PieCoreL10n.string("Take over this background session before sending a prompt.")
            return false
        }

        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let textParts = attachments.compactMap(\.promptSnippet)
        var userBody = trimmed
        if !textParts.isEmpty {
            let header = textParts.joined(separator: "\n\n")
            userBody = userBody.isEmpty ? header : userBody + "\n\n" + header
        }
        let optimisticImages = preservedImages + attachments.compactMap(\.imagePayload)
        let explicitContexts = contexts ?? composerContexts
        guard !userBody.isEmpty || !optimisticImages.isEmpty || !explicitContexts.isEmpty else {
            if !runtime.isBusy { isSubmittingPrompt = false }
            return false
        }

        let preparedImages: PreparedPromptImages
        do {
            preparedImages = try await workspaceBackend.preparePromptImages(attachments)
        } catch {
            if !runtime.isBusy { isSubmittingPrompt = false }
            report(error, context: "Uploading image attachment failed")
            return false
        }
        let outboundInlineImages = preservedImages + preparedImages.inlineImages
        let outboundBlobIds = preparedImages.blobIds

        let shouldInjectLinked = isSidecar
            && pendingSidecarContext != nil
            && !(explicitContexts.isEmpty && PromptContextCodec.isBareNonSkillSlashCommand(userBody))
        let injectedLinkedContext = shouldInjectLinked ? pendingSidecarContext : nil
        let previousComposerContexts = composerContexts

        var allContexts: [PromptContext] = []
        if let injectedLinkedContext {
            allContexts.append(injectedLinkedContext)
            pendingSidecarContext = nil
            didInjectSidecarContext = true
        }
        allContexts.append(contentsOf: explicitContexts)
        if clearComposerDraft, !composerContexts.isEmpty {
            composerContexts.removeAll()
        }

        let body = PromptContextCodec.compose(userText: userBody, contexts: allContexts)
        guard !body.isEmpty || !outboundInlineImages.isEmpty || !outboundBlobIds.isEmpty else {
            if !runtime.isBusy { isSubmittingPrompt = false }
            return false
        }

        if showsPlanExecuteBanner {
            showsPlanExecuteBanner = false
        }

        let busy = runtime.isBusy
        // A message that goes into the queue is *not* part of the conversation
        // yet: it has not been said, Pi has not seen it, and a transcript row for
        // it would claim otherwise. It is shown in the queue above the composer
        // until its turn comes, at which point Pi echoes it back and it enters the
        // transcript like any other message. An idle send still gets an optimistic
        // row, so pressing Return looks immediate.
        let queuesForLater = busy || delivery != .automatic
        let prevIsSuspended = isSuspended
        let prevSuspendReason = suspendReason
        let prevCanContinueStopped = canContinueStopped
        let prevPendingRecovery = pendingRecovery
        if !queuesForLater {
            let alreadyMarkedPending = isSubmittingPrompt
            if !alreadyMarkedPending {
                beginRunLifecycleTransition()
                submissionAbortRequested = false
                pendingSuspendRequested = false
                pendingSuspendReason = nil
                isSuspending = false
            }
            isSubmittingPrompt = true
            submissionPromptDispatched = false
            submissionOptimisticBody = body
            submissionOriginalUserText = userBody
            hasReceivedAgentStartForCurrentRun = false
            isSuspended = false
            suspendReason = nil
            canContinueStopped = false
            pendingRecovery = nil
            addOptimisticUserItem(text: body, images: optimisticImages)
            if workspaceCapabilities.contains(.turnCheckpoints) && !isSidecar && !isReadOnlySubagent && preferences.checkpointEnabled {
                await captureBeforeTurnCheckpoint(promptText: userBody)
            }
            if submissionAbortRequested {
                cleanupAbortedPendingCheckpoint()
                removeOptimisticUserItem(matching: body)
                isSubmittingPrompt = false
                submissionOptimisticBody = nil
                submissionOriginalUserText = nil
                return true
            }
        }
        defer {
            if !queuesForLater {
                isSubmittingPrompt = false
                submissionPromptDispatched = false
                submissionOptimisticBody = nil
                submissionOriginalUserText = nil
            }
        }

        do {
            let response: RPCResponse
            switch delivery {
            case .steer:
                response = try await request(.steer(message: body, images: outboundInlineImages, blobIds: outboundBlobIds))
            case .followUp:
                response = try await request(.followUp(message: body, images: outboundInlineImages, blobIds: outboundBlobIds))
            case .automatic:
                if !queuesForLater {
                    submissionPromptDispatched = true
                }
                response = try await request(.prompt(
                    message: body,
                    images: outboundInlineImages,
                    blobIds: outboundBlobIds,
                    behavior: busy ? .steer : nil
                ), timeout: promptTimeout(for: body))
            }
            if !queuesForLater, submissionAbortRequested {
                cleanupAbortedPendingCheckpoint()
                removeOptimisticUserItem(matching: body)
                return true
            }
            if !queuesForLater, response.data?.string("disposition") == "started" {
                if !runtime.isBusy {
                    runtime = .working
                    isStreaming = true
                }
                if pendingSuspendRequested {
                    let reason = pendingSuspendReason
                    Task { [weak self] in
                        await self?.sendSuspendRequest(reason: reason, deferUntilAgentStartIfNotReady: true)
                    }
                }
            } else if !queuesForLater {
                pendingSuspendRequested = false
                pendingSuspendReason = nil
                isSuspending = false
            }
            if clearComposerDraft {
                drafts.clear(for: draftKey)
            }
            if !isSidecar {
                let titleSource = PromptContextCodec.cleanPromptSummary(from: body, limit: 240) ?? userBody
                if !titleSource.isEmpty {
                    scheduleTitleGeneration(from: titleSource)
                }
            }
            return true
        } catch {
            if !queuesForLater, submissionAbortRequested {
                cleanupAbortedPendingCheckpoint()
                removeOptimisticUserItem(matching: body)
                pendingSuspendRequested = false
                pendingSuspendReason = nil
                isSuspending = false
                return true
            }
            if !queuesForLater {
                isSuspended = prevIsSuspended
                suspendReason = prevSuspendReason
                canContinueStopped = prevCanContinueStopped
                pendingRecovery = prevPendingRecovery
                pendingSuspendRequested = false
                pendingSuspendReason = nil
                isSuspending = false
            }
            if let injectedLinkedContext {
                pendingSidecarContext = injectedLinkedContext
                didInjectSidecarContext = false
            }
            if !previousComposerContexts.isEmpty, composerContexts.isEmpty {
                composerContexts = previousComposerContexts
                drafts.setContexts(composerContexts, for: draftKey)
            }
            removeOptimisticUserItem(matching: body)
            cleanupAbortedPendingCheckpoint()
            report(error, context: "Sending the prompt failed")
            return false
        }
    }

    /// Runs a slash command directly over RPC without adding an optimistic user
    /// bubble to the transcript (used for `/budget sync` from Settings).
    public func executeSilentSlashCommand(_ text: String, timeout: TimeInterval = 20) async throws -> String {
        guard let client, connection.isConnected else { throw AgentRuntimeError.notRunning }
        let startCount = notifications.count
        let response = try await client.send(
            .prompt(message: text, images: [], behavior: nil),
            timeout: timeout
        )
        // Let any queued extensionUIRequest notify delivery land on the main actor.
        try? await Task.sleep(for: .milliseconds(80))

        let emitted = notifications.dropFirst(min(startCount, notifications.count))
        let lastNotice = emitted.last
        if !response.success {
            throw AgentRuntimeError.failed(response.error ?? lastNotice?.message ?? PieCoreL10n.string("Command failed."))
        }
        if let lastNotice, lastNotice.level == .error {
            throw AgentRuntimeError.failed(lastNotice.message)
        }
        return lastNotice?.message ?? PieCoreL10n.string("Command completed.")
    }

    /// Pi answers `prompt` only once the text has been handled, and an extension
    /// command is handled *by its own handler* — which may legitimately sit there
    /// waiting for a dialog the user has not answered yet. A normal prompt keeps
    /// the 60s preflight budget; an extension command gets the patient budget
    /// `bash` uses, so a long dialog cannot fake a "prompt failed" error.
    private func promptTimeout(for text: String) -> TimeInterval {
        let name = text
            .drop(while: { $0 == "/" })
            .split(whereSeparator: \.isWhitespace)
            .first
            .map(String.init)
        guard let name,
              commands.contains(where: { $0.name == name && $0.source == .extension })
        else { return PiRPCDefaults.defaultTimeout }
        return 3600
    }

    private func addOptimisticUserItem(text: String, images: [PiImagePayload] = []) {
        optimisticCounter += 1
        optimisticUserItems.append(TranscriptItem(
            id: "optimistic-user-\(optimisticCounter)",
            kind: .user,
            text: text,
            isStreaming: true,
            timestamp: Date(),
            images: images.map { PiContentBlock(json: $0.json) }
        ))
        recomposeItems()
    }

    private func removeOptimisticUserItem(matching text: String) {
        guard let index = optimisticUserItems.firstIndex(where: { $0.text == text }) else { return }
        optimisticUserItems.remove(at: index)
        recomposeItems()
    }

    /// Drops everything Pi has queued without pulling it back into the composer.
    public func clearQueue() async {
        guard (try? await request(.clearQueue)) != nil else { return }
        queue = QueueSnapshot()
    }

    /// What the queue card can do to one message that is still waiting its turn.
    public enum QueueAction {
        /// Move it into the steering list, so Pi takes it as soon as the current
        /// tool finishes rather than after the whole turn.
        case steer
        /// Pull it out of the queue and back into the composer to be changed.
        case edit
        /// Drop it.
        case remove
    }

    /// Act on one queued message: steer it, edit it, or remove it.
    ///
    /// Pi has no per-message operation on its queue — `clear_queue` empties the
    /// whole thing and returns the text — so every one of these is a clear
    /// followed by a re-queue of the messages that are not the target. The
    /// survivors keep the order Pi reported, steering before follow-up; steering
    /// the target puts it at the end of the steering list, which is where it would
    /// have gone had it been sent with the keyboard while Pi was busy. The queue
    /// Pi returns is preferred over the local snapshot, so a message it had already
    /// taken is never re-queued.
    public func act(on action: QueueAction, message: String) async {
        let steering = queue.steering.map(\.text)
        let followUp = queue.followUp.map(\.text)
        guard steering.contains(message) || followUp.contains(message) else { return }

        guard let response = try? await request(.clearQueue) else { return }
        var remainingSteering = response.data?.array("steering")?.compactMap(\.stringValue) ?? steering
        var remainingFollowUp = response.data?.array("followUp")?.compactMap(\.stringValue) ?? followUp

        let found = removeFirst(message, from: &remainingSteering)
            || removeFirst(message, from: &remainingFollowUp)
        if action == .steer, found { remainingSteering.append(message) }

        for text in remainingSteering {
            _ = try? await request(.steer(message: text, images: []))
        }
        for text in remainingFollowUp {
            _ = try? await request(.followUp(message: text, images: []))
        }
        queue.update(steering: remainingSteering, followUp: remainingFollowUp)

        // If Pi had already taken the message, there is nothing left to edit or
        // steer; the survivors were still put back above.
        guard found else { return }

        if action == .edit {
            restoreRawPromptsIntoComposer([message])
        }
    }

    private func restoreRawPromptsIntoComposer(_ rawMessages: [String]) {
        var textParts: [String] = []
        let existing = drafts.text(for: draftKey)
        if !existing.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            textParts.append(existing)
        }
        var restoredContexts = composerContexts
        for raw in rawMessages {
            let parsed = PromptContextCodec.parse(raw)
            for ctx in parsed.contexts {
                if ctx.kind == .sidecarLinked, isSidecar {
                    if pendingSidecarContext == nil {
                        pendingSidecarContext = ctx
                        didInjectSidecarContext = false
                    }
                } else {
                    restoredContexts.append(ctx)
                }
            }
            if !parsed.userText.isEmpty {
                textParts.append(parsed.userText)
            }
        }
        composerContexts = restoredContexts
        let combined = textParts.joined(separator: "\n\n")
        drafts.setText(combined, for: draftKey, contexts: composerContexts)
        composerPrefill = combined
        composerSyncTick += 1
    }

    private func removeFirst(_ text: String, from list: inout [String]) -> Bool {
        guard let index = list.firstIndex(of: text) else { return false }
        list.remove(at: index)
        return true
    }

    /// Esc behavior from Pi's documentation: pull queued messages back into the
    /// composer, then abort.
    public func interrupt() async {
        if isSubmittingPrompt && !submissionPromptDispatched && !runtime.isBusy {
            await abort()
            return
        }
        var restored: [String] = []
        if let response = try? await request(.clearQueue) {
            let steering = response.data?.array("steering")?.compactMap(\.stringValue) ?? []
            let followUp = response.data?.array("followUp")?.compactMap(\.stringValue) ?? []
            restored = steering + followUp
        }
        if !restored.isEmpty {
            restoreRawPromptsIntoComposer(restored)
            queue = QueueSnapshot()
        }
        await abort()
    }

    public func abort() async {
        guard canWriteSession else { return }
        guard runtime.isBusy || isSubmittingPrompt || isStreaming else { return }
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        isSuspending = false

        // Pre-dispatch cancellation (e.g., during git checkpoint capture before
        // `.prompt` has been written to Pi): stop immediately without waiting.
        if isSubmittingPrompt && !submissionPromptDispatched && !runtime.isBusy {
            submissionAbortRequested = true
            beginRunLifecycleTransition()
            isSubmittingPrompt = false
            runtime = .idle
            isStreaming = false
            pendingPermissionRequests = []
            if let body = submissionOptimisticBody {
                removeOptimisticUserItem(matching: body)
            }
            if let originalText = submissionOriginalUserText, !originalText.isEmpty {
                restoreRawPromptsIntoComposer([originalText])
            }
            submissionOptimisticBody = nil
            submissionOriginalUserText = nil
            cleanupAbortedPendingCheckpoint()
            record(kind: .agentEnd, title: PieCoreL10n.string("Aborted by you"))
            return
        }

        submissionAbortRequested = true
        beginRunLifecycleTransition()
        runtime = .stopping
        pendingPermissionRequests = []
        do {
            try await request(.abort, timeout: 120)
            record(kind: .agentEnd, title: PieCoreL10n.string("Aborted by you"))
        } catch {
            report(error, context: "Aborting failed")
        }
        // Only refresh if the user has not already started a brand-new turn while
        // the abort settled, otherwise this refresh would race the new run.
        guard !runtime.isBusy && !isSubmittingPrompt else { return }
        await refreshAll()
        if !isSidecar && !isReadOnlySubagent {
            onSessionMetadataChanged?()
        }
    }

    public func pause(reason: String? = nil) async {
        guard canWriteSession else { return }
        guard (runtime.isBusy || isSubmittingPrompt), runtime != .stopping, supportsSuspend, !isSuspending else { return }
        isSuspending = true
        pendingSuspendReason = reason
        if isSubmittingPrompt && !runtime.isBusy {
            pendingSuspendRequested = true
            record(kind: .agentEnd, title: PieCoreL10n.string("Pausing after current step…"))
            return
        }
        await sendSuspendRequest(reason: reason, deferUntilAgentStartIfNotReady: !hasReceivedAgentStartForCurrentRun)
    }

    public func resumeSuspended() async {
        guard canWriteSession else { return }
        guard !runtime.isBusy else { return }
        beginRunLifecycleTransition()
        hasReceivedAgentStartForCurrentRun = false
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        do {
            let response = try await request(.continueSuspended)
            if response.data?.string("status") == "started" {
                isSuspended = false
                suspendReason = nil
                runtime = .working
                isStreaming = true
                record(kind: .agentStart, title: PieCoreL10n.string("Resumed paused run"))
            } else {
                await refreshState()
            }
        } catch {
            report(error, context: "Resuming paused run failed")
        }
    }

    public func continueStopped() async {
        guard canWriteSession else { return }
        guard !runtime.isBusy else { return }
        beginRunLifecycleTransition()
        hasReceivedAgentStartForCurrentRun = false
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        do {
            let response = try await request(.continueStopped)
            if response.data?.string("status") == "started" {
                canContinueStopped = false
                runtime = .working
                isStreaming = true
                record(kind: .agentStart, title: PieCoreL10n.string("Continued stopped run"))
            } else {
                await refreshState()
            }
        } catch {
            report(error, context: "Continuing run failed")
        }
    }

    public func resumeInterrupted() async {
        guard canWriteSession else { return }
        guard !runtime.isBusy else { return }
        beginRunLifecycleTransition()
        hasReceivedAgentStartForCurrentRun = false
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        runtime = .working
        isStreaming = true
        pendingRecovery = nil
        do {
            _ = try await request(.resumeInterrupted(restartLimit: nil), timeout: 600)
            await refreshState()
        } catch {
            runtime = .idle
            isStreaming = false
            await refreshState()
            report(error, context: "Resuming interrupted run failed")
        }
    }

    public func abandonInterrupted() async {
        guard canWriteSession else { return }
        guard !runtime.isBusy else { return }
        do {
            _ = try await request(.abandonInterrupted)
            pendingRecovery = nil
            await refreshState()
            await refreshMessages()
        } catch {
            report(error, context: "Discarding interrupted run failed")
        }
    }

    public func resumeOrContinue() async {
        if pendingRecovery != nil {
            await resumeInterrupted()
        } else if isSuspended {
            await resumeSuspended()
        } else if canContinueStopped {
            await continueStopped()
        }
    }

    public func pauseSubagent(agentID: String, reason: String? = nil) async -> Bool {
        guard connection.isConnected, !isReadOnlySubagent else { return false }
        var payload: [String: Any] = ["target": agentID]
        if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
            payload["reason"] = reason
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonArgs = String(data: data, encoding: .utf8) else {
            return false
        }
        do {
            _ = try await request(.prompt(message: "/subagents:suspend \(jsonArgs)", images: [], behavior: nil))
            await refreshEntries()
            return true
        } catch {
            report(error, context: "Pausing subagent failed")
            return false
        }
    }

    public func resumeSubagent(agentID: String, task: String? = nil) async -> Bool {
        guard connection.isConnected, !isReadOnlySubagent else { return false }
        var payload: [String: Any] = ["target": agentID]
        if let task = task?.trimmingCharacters(in: .whitespacesAndNewlines), !task.isEmpty {
            payload["task"] = task
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let jsonArgs = String(data: data, encoding: .utf8) else {
            return false
        }
        do {
            _ = try await request(.prompt(message: "/subagents:resume \(jsonArgs)", images: [], behavior: nil))
            await refreshEntries()
            return true
        } catch {
            report(error, context: "Resuming subagent failed")
            return false
        }
    }

    public func abortRetry() async {
        do {
            try await request(.abortRetry)
            record(kind: .retry, title: PieCoreL10n.string("Retry cancelled"))
        } catch {
            report(error, context: "Cancelling the retry failed")
        }
    }

    // MARK: - Session commands

    public func newSession() async {
        guard canWriteSession else { return }
        do {
            let response = try await request(.newSession(parentSession: sessionFile))
            if response.data?.bool("cancelled") == true {
                record(kind: .sessionChange, title: PieCoreL10n.string("New session cancelled by an extension"))
                return
            }
            resetSessionState()
            record(kind: .sessionChange, title: PieCoreL10n.string("Started a new session"))
            await refreshAll()
        } catch {
            report(error, context: "Starting a new session failed")
        }
    }

    public func cloneSession() async {
        guard canWriteSession else { return }
        do {
            let response = try await request(.clone)
            if response.data?.bool("cancelled") == true {
                record(kind: .sessionChange, title: PieCoreL10n.string("Clone cancelled by an extension"))
                return
            }
            resetSessionState()
            record(kind: .sessionChange, title: PieCoreL10n.string("Cloned the current branch"))
            await refreshState()
            onSessionForked?()
            await refreshAll()
        } catch {
            report(error, context: "Cloning the session failed")
        }
    }

    @discardableResult
    public func fork(fromEntryId entryId: String, prefill: Bool = true, editedText: String? = nil) async -> Bool {
        guard !runtime.isBusy, !isChangingBranch else { return false }
        isChangingBranch = true
        defer { isChangingBranch = false }
        do {
            let response = try await request(.fork(entryId: entryId))
            if response.data?.bool("cancelled") == true {
                record(kind: .sessionChange, title: PieCoreL10n.string("Fork cancelled by an extension"))
                return false
            }
            let forkedText = response.data?.string("text")
            resetSessionState()

            // Forking changes Pi's active session. Resolve that new identity before
            // storing the returned prompt; otherwise it is written under the old
            // draft key and ComposerView immediately replaces it with the new
            // session's empty draft.
            await refreshState()
            onSessionForked?()
            if let text = editedText ?? (prefill ? forkedText : nil), !text.isEmpty {
                if editedText == nil {
                    restoreRawPromptsIntoComposer([text])
                } else {
                    drafts.setText(text, for: draftKey)
                }
            }
            record(kind: .sessionChange, title: PieCoreL10n.string("Forked from an earlier message"))
            if let editedText {
                await refreshMessages()
                let sent = await send(text: editedText, contexts: [])
                if !sent { restoreRawPromptsIntoComposer([editedText]) }
                Task { await self.refreshAll() }
                return sent
            }
            await refreshAll()
            return true
        } catch {
            report(error, context: "Forking failed")
            return false
        }
    }

    /// Checks out `targetLeafId` inside the *same* session via `navigate_tree`
    /// without spawning a new sidebar session file.
    @discardableResult
    public func navigateInSessionBranch(toLeafEntryId targetLeafId: String) async -> Bool {
        guard !runtime.isBusy, !isChangingBranch, !targetLeafId.isEmpty else { return false }
        isChangingBranch = true
        defer { isChangingBranch = false }
        do {
            let response = try await request(.navigateTree(entryId: targetLeafId, summarize: false))
            if response.data?.bool("cancelled") == true {
                record(kind: .sessionChange, title: PieCoreL10n.string("Branch switch cancelled by an extension"))
                return false
            }
            applyInSessionCheckoutReset(newLeafId: targetLeafId)
            rebuildBaseItems()
            async let messagesTask: Void = refreshMessages()
            async let entriesTask: Void = refreshEntries()
            async let forkTask: Void = refreshForkPoints()
            async let statsTask: Void = refreshStats()
            _ = await (messagesTask, entriesTask, forkTask, statsTask)
            return true
        } catch {
            report(error, context: "Switching branch failed")
            return false
        }
    }

    /// Rewinds the active session leaf to the parent entry before `entryId` via
    /// `navigate_tree` and immediately sends `newText` in the *same* session.
    /// Falls back to `fork(fromEntryId:)` only if the entry has no parent anchor.
    @discardableResult
    public func editUserMessageInSession(entryId: String, newText: String) async -> Bool {
        guard !runtime.isBusy, !isChangingBranch else { return false }
        let trimmed = newText.trimmingCharacters(in: .whitespacesAndNewlines)
        if entries.isEmpty {
            await refreshEntries()
        }
        let sourceEntry = entries.first(where: { $0.id == entryId })
        let preservedImages = Self.imagePayloads(from: sourceEntry?.message)
        guard !trimmed.isEmpty || !preservedImages.isEmpty else { return false }

        guard let anchorId = Self.branchAnchorParentId(forEntryId: entryId, entries: entries) else {
            return await fork(fromEntryId: entryId, prefill: false, editedText: newText)
        }

        isChangingBranch = true
        do {
            let response = try await request(.navigateTree(entryId: anchorId, summarize: false))
            if response.data?.bool("cancelled") == true {
                isChangingBranch = false
                record(kind: .sessionChange, title: PieCoreL10n.string("Branch switch cancelled by an extension"))
                return false
            }
            applyInSessionCheckoutReset(newLeafId: anchorId)
            await refreshMessages()
            isChangingBranch = false
        } catch {
            isChangingBranch = false
            report(error, context: "Navigating to earlier message failed")
            return false
        }

        let sent = await send(
            text: newText,
            contexts: [],
            preservedImages: preservedImages,
            clearComposerDraft: false
        )
        Task {
            await self.refreshEntries()
            await self.refreshForkPoints()
        }
        return sent
    }

    /// One-click resend of an existing user turn (`entryId`) in the same session.
    @discardableResult
    public func resendUserMessageInSession(entryId: String) async -> Bool {
        guard !runtime.isBusy, !isChangingBranch else { return false }
        if entries.isEmpty {
            await refreshEntries()
        }
        let rawText = entries.first(where: { $0.id == entryId })?.message?.textContent
            ?? items.first(where: { $0.kind == .user && $0.forkEntryId == entryId })?.text
            ?? ""
        return await editUserMessageInSession(entryId: entryId, newText: rawText)
    }

    public func switchSession(to path: String) async {
        if harness.id == .pi,
           PiSessionJSONLDecoder.detectFormat(fileURL: URL(fileURLWithPath: path)) == .legacyV3 {
            record(kind: .sessionChange,
                   title: PieCoreL10n.string("Skipped opening a legacy v3 session"),
                   detail: PieCoreL10n.string("Session format v3 is unsupported by pi-rs"))
            onLegacyV3Blocked?(path)
            return
        }
        do {
            let response = try await request(.switchSession(path: path))
            if response.data?.bool("cancelled") == true {
                record(kind: .sessionChange, title: PieCoreL10n.string("Session switch cancelled by an extension"))
                return
            }
            resetSessionState()
            sessionFile = path
            sessionId = Self.sessionID(fromFile: path)
            record(kind: .sessionChange, title: PieCoreL10n.string("Opened \(URL(fileURLWithPath: path).lastPathComponent)"))
            await refreshAll()
        } catch {
            report(error, context: "Switching sessions failed")
        }
    }

    public func setSessionName(_ name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            try await request(.setSessionName(name: trimmed))
            sessionName = trimmed.isEmpty ? nil : trimmed
            record(kind: .sessionChange,
                   title: trimmed.isEmpty ? PieCoreL10n.string("Cleared the session name") : PieCoreL10n.string("Named the session \(trimmed)"))
            await refreshState()
            if !isSidecar && !isReadOnlySubagent {
                onSessionMetadataChanged?()
            }
        } catch {
            report(error, context: "Naming the session failed")
        }
    }

    /// A new chat has no name until its first message gives it one. Pi writes one
    /// only when asked, so PiCode asks: one background `pi --print` run summarizes
    /// the opening message and the answer is written back with `set_session_name`.
    /// Only the first send, and only while the session is still unnamed — a name
    /// that changed under the user's cursor would be worse than no name.
    private func scheduleTitleGeneration(from prompt: String) {
        guard !titleGenerationStarted, sessionName == nil else { return }
        titleGenerationStarted = true
        let installation = installation
        let harness = harness
        let directory = projectPath
        let factory = runtimeFactory
        let model = state?.model?.qualifiedID
            ?? preferences.defaultModelByHarness[harness.id.rawValue]
        titleTask = Task { [weak self] in
            let generated = await factory.generateSessionTitle(
                for: prompt,
                installation: installation,
                harness: harness,
                directory: directory,
                model: model
            )
            // A manual rename while the run was in flight wins: a name is the
            // user's to choose, and this one is only a convenience.
            guard let self, !Task.isCancelled, self.sessionName == nil else { return }
            guard let title = generated ?? SessionTitleFallback.fallback(for: prompt) else { return }
            await self.setSessionName(title)
        }
    }

    public func compact(customInstructions: String? = nil) async {
        let trimmed = customInstructions?.trimmingCharacters(in: .whitespacesAndNewlines)
        isCompacting = true
        runtime = .compacting
        do {
            let response = try await request(
                .compact(customInstructions: (trimmed?.isEmpty ?? true) ? nil : trimmed),
                timeout: 3600
            )
            if let data = response.data {
                let result = PiCompactionResult(json: data)
                record(kind: .compaction, title: PieCoreL10n.string("Compacted context"),
                       detail: PieCoreL10n.string("\(PieCoreFormat.tokens(result.tokensBefore ?? 0)) → \(PieCoreFormat.tokens(result.estimatedTokensAfter ?? 0)) tokens"))
            }
        } catch {
            report(error, context: "Compaction failed")
        }
        isCompacting = false
        runtime = .idle
        await refreshEntries()
        await refreshAll()
        if !isSidecar && !isReadOnlySubagent {
            onSessionMetadataChanged?()
        }
    }

    public func exportHTML(to path: String? = nil) async -> String? {
        do {
            let response = try await request(.exportHTML(outputPath: path), timeout: 600)
            let outputPath = response.data?.string("path")
            if let outputPath {
                record(kind: .sessionChange, title: PieCoreL10n.string("Exported the session"), detail: outputPath)
            }
            return outputPath
        } catch {
            report(error, context: "Exporting the session failed")
            return nil
        }
    }

    public func runBash(_ command: String) async {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let key = "bash-\(UUID().uuidString.prefix(8))"
        bashRuntime[key] = BashRuntime(id: key, command: trimmed)
        recomposeItems()
        do {
            let response = try await request(.bash(command: trimmed), timeout: 3600)
            let data = response.data
            bashRuntime[key]?.output = data?.string("output") ?? ""
            bashRuntime[key]?.exitCode = data?.int("exitCode")
            bashRuntime[key]?.isError = (data?.int("exitCode") ?? 0) != 0
            bashRuntime[key]?.finished = true
            appendSynthesizedBashMessage(key: key, data: data)
        } catch {
            bashRuntime[key]?.output = error.localizedDescription
            bashRuntime[key]?.isError = true
            bashRuntime[key]?.finished = true
            report(error, context: "Running the command failed")
        }
        recomposeItems()
        checkExternalChangesForProjectBuffers()
    }

    public func abortBash() async {
        do {
            try await request(.abortBash)
        } catch {
            report(error, context: "Aborting the command failed")
        }
    }

    /// Direct `bash` RPC results become `bashExecution` messages in Pi's session,
    /// so PiCode mirrors one into the local list instead of inventing a separate
    /// transcript concept.
    private func appendSynthesizedBashMessage(key: String, data: JSONValue?) {
        guard let runtime = bashRuntime[key] else { return }
        var object: [String: JSONValue] = [
            "role": .string("bashExecution"),
            "command": .string(runtime.command),
            "output": .string(runtime.output),
            "exitCode": .number(Double(runtime.exitCode ?? 0)),
            "cancelled": .bool(false),
            "truncated": .bool(data?.bool("truncated") ?? false),
            "timestamp": .number(Date().timeIntervalSince1970 * 1000)
        ]
        if let full = data?.string("fullOutputPath") { object["fullOutputPath"] = .string(full) }
        baseMessages.append(PiMessage(raw: .object(object)))
        bashRuntime[key] = nil
        rebuildBaseItems()
    }

    // MARK: - Model and thinking

    public func setModel(_ model: PiModel) async {
        guard canWriteSession else { return }
        let previousState = state
        let previousThinkingLevels = thinkingLevels
        pendingInitialThinkingLevel = nil

        // Optimistically update composer model & effort options so selection feels immediate.
        if state == nil {
            var nextState = PiSessionState(json: nil)
            nextState.model = model
            state = nextState
        } else {
            state?.model = model
        }
        if !model.thinkingEfforts.isEmpty {
            thinkingLevels = model.thinkingEfforts
        }

        do {
            try await request(.setModel(provider: model.provider, modelId: model.id))
            preferences.defaultModelByHarness[harness.id.rawValue] = model.qualifiedID
            // Keep the old Pi-only key during migration for code outside the
            // harness-aware session path. It must never receive an OMP model.
            if harness.id == .pi { preferences.defaultModelQualifiedID = model.qualifiedID }
            preferences.persist()
            record(kind: .sessionChange, title: PieCoreL10n.string("Model set to \(model.displayName)"))
            async let stateTask: Void = refreshState()
            async let statsTask: Void = refreshStats()
            _ = await (stateTask, statsTask)
            await refreshThinkingLevels()
        } catch {
            state = previousState
            thinkingLevels = previousThinkingLevels
            report(error, context: "Switching models failed")
        }
    }

    public func setModel(provider: String, modelID: String) async {
        if let matched = availableModels.first(where: { $0.provider == provider && $0.id == modelID }) {
            await setModel(matched)
            return
        }
        let fallback = PiModel(
            id: modelID,
            name: modelID,
            provider: provider,
            reasoning: false,
            thinkingEfforts: thinkingLevels,
            input: ["text"]
        )
        await setModel(fallback)
    }

    public func cycleModel() async {
        do {
            let response = try await request(.cycleModel)
            if let modelJSON = response.data?["model"], let model = PiModel(json: modelJSON) {
                state?.model = model
                record(kind: .sessionChange, title: PieCoreL10n.string("Model cycled to \(model.displayName)"))
            } else if response.data?["model"]?.isNull ?? true {
                record(kind: .sessionChange, title: PieCoreL10n.string("Only one model is available"))
            }
            async let stateTask: Void = refreshState()
            async let statsTask: Void = refreshStats()
            _ = await (stateTask, statsTask)
            await refreshThinkingLevels()
        } catch {
            report(error, context: "Cycling models failed")
        }
    }

    public func setThinkingLevel(_ level: String) async {
        guard canWriteSession else { return }
        let previousLevel = state?.thinkingLevel
        pendingInitialThinkingLevel = nil
        state?.thinkingLevel = level
        do {
            try await request(.setThinkingLevel(level: level))
            preferences.defaultThinkingLevel = level
            preferences.persist()
            await refreshState()
            record(kind: .sessionChange, title: PieCoreL10n.string("Thinking level set to \(level.localizedReasoningEffort)"))
        } catch {
            state?.thinkingLevel = previousLevel
            report(error, context: "Setting the thinking level failed")
        }
    }

    public func cycleThinkingLevel() async {
        do {
            let response = try await request(.cycleThinkingLevel)
            if let level = response.data?.string("level") {
                record(kind: .sessionChange, title: PieCoreL10n.string("Thinking level cycled to \(level.localizedReasoningEffort)"))
            }
            await refreshState()
        } catch {
            report(error, context: "Cycling thinking levels failed")
        }
    }

    public func setSteeringMode(_ mode: String) async {
        do {
            try await request(.setSteeringMode(mode: mode))
            await refreshState()
        } catch {
            report(error, context: "Changing the steering mode failed")
        }
    }

    public func setFollowUpMode(_ mode: String) async {
        do {
            try await request(.setFollowUpMode(mode: mode))
            await refreshState()
        } catch {
            report(error, context: "Changing the follow-up mode failed")
        }
    }

    public func setAutoCompaction(_ enabled: Bool) async {
        do {
            try await request(.setAutoCompaction(enabled: enabled))
            await refreshState()
            await refreshStats()
            record(
                kind: .sessionChange,
                title: enabled ? PieCoreL10n.string("Auto-compaction enabled") : PieCoreL10n.string("Auto-compaction disabled")
            )
        } catch {
            report(error, context: "Changing auto-compaction failed")
        }
    }

    public func setAutoRetry(_ enabled: Bool) async {
        do {
            try await request(.setAutoRetry(enabled: enabled))
            await refreshState()
            record(
                kind: .sessionChange,
                title: enabled ? PieCoreL10n.string("Auto-retry enabled") : PieCoreL10n.string("Auto-retry disabled")
            )
        } catch {
            report(error, context: "Changing auto-retry failed")
        }
    }

    // MARK: - Interactive permissions

    public func setPermissionMode(_ mode: PiPermissionMode) async {
        guard canChangePermissionMode else { return }
        guard supportsPermissions else { return }
        let previousMode = permissionMode
        let previousShowsPlanBanner = showsPlanExecuteBanner
        permissionMode = mode
        if mode != .plan {
            showsPlanExecuteBanner = false
        }
        do {
            let response = try await request(.setPermissionMode(mode: mode))
            if let confirmed = response.data?.string("mode").flatMap(PiPermissionMode.init(wireValue:)) {
                permissionMode = confirmed
            } else {
                permissionMode = mode
            }
            if permissionMode != .plan {
                showsPlanExecuteBanner = false
            }
            if !isReadOnlySubagent, remoteTarget == nil {
                Self.warmPermissionModeByHarness[harness.id] = permissionMode
            }
            record(
                kind: .permission,
                title: PieCoreL10n.string("Permission mode set to \(permissionMode.title)")
            )
        } catch {
            permissionMode = previousMode
            showsPlanExecuteBanner = previousShowsPlanBanner
            report(error, context: "Changing the permission mode failed")
        }
    }

    public func dismissPlanExecuteBanner() {
        showsPlanExecuteBanner = false
    }

    /// Switches out of read-only `Plan` mode into an execution mode (`acceptEdits`
    /// or `auto`) and immediately dispatches the follow-up execution prompt.
    @discardableResult
    public func executeCurrentPlan(mode: PiPermissionMode) async -> Bool {
        guard supportsPermissions, mode != .plan else { return false }
        showsPlanExecuteBanner = false
        await setPermissionMode(mode)
        guard permissionMode == mode else { return false }
        return await send(text: PlanExecutePolicy.defaultExecutionPrompt)
    }

    public func cyclePermissionMode() async {
        guard supportsPermissions else { return }
        await setPermissionMode(permissionMode.nextCycledMode)
    }

    public func refreshPermissionRules() async {
        guard supportsPermissions else { return }
        guard let response = try? await request(.getPermissionRules) else { return }
        if let mode = response.data?.string("mode").flatMap(PiPermissionMode.init(wireValue:)) {
            permissionMode = mode
        }
        if let rulesJSON = response.data?.object("rules") {
            permissionRules = PiPermissionRuleSet(json: rulesJSON)
        }
    }

    @discardableResult
    public func addPermissionRule(
        _ rule: String,
        to bucket: PiPermissionRuleBucket,
        persist: Bool = true
    ) async -> Bool {
        guard canChangePermissionMode else { return false }
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard supportsPermissions, !trimmed.isEmpty else { return false }
        do {
            let response = try await request(.addPermissionRule(bucket: bucket, rule: trimmed, persist: persist))
            if let rulesJSON = response.data?.object("rules") {
                permissionRules = PiPermissionRuleSet(json: rulesJSON)
            } else {
                permissionRules.add(trimmed, to: bucket)
            }
            record(
                kind: .permission,
                title: PieCoreL10n.string("Added \(bucket.title) permission rule"),
                detail: trimmed
            )
            return response.data?.bool("added") ?? true
        } catch {
            report(error, context: "Updating permission rules failed")
            return false
        }
    }

    @discardableResult
    public func removePermissionRule(
        _ rule: String,
        from bucket: PiPermissionRuleBucket,
        persist: Bool = true
    ) async -> Bool {
        guard canChangePermissionMode else { return false }
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard supportsPermissions, !trimmed.isEmpty else { return false }
        do {
            let response = try await request(.removePermissionRule(bucket: bucket, rule: trimmed, persist: persist))
            if let rulesJSON = response.data?.object("rules") {
                permissionRules = PiPermissionRuleSet(json: rulesJSON)
            } else {
                permissionRules.remove(trimmed, from: bucket)
            }
            record(
                kind: .permission,
                title: PieCoreL10n.string("Removed \(bucket.title) permission rule"),
                detail: trimmed
            )
            return response.data?.bool("removed") ?? true
        } catch {
            report(error, context: "Updating permission rules failed")
            return false
        }
    }

    /// Sends an inline, non-blocking approval decision to `pi --mode rpc` and pops the prompt.
    public func respondToPermission(_ request: PiPermissionApprovalRequest, decision: PiPermissionDecision) {
        guard canDecideApprovals else {
            lastError = PieCoreL10n.string("This device does not have permission to decide approvals.")
            return
        }
        client?.sendRaw(decision.responseJSON(requestId: request.id))
        pendingPermissionRequests.removeAll { $0.id == request.id }

        let actionTitle: String
        switch decision {
        case .allowOnce:
            actionTitle = PieCoreL10n.string("Allowed `\(request.toolName)` once")
        case .allowSession:
            actionTitle = PieCoreL10n.string("Allowed `\(request.toolName)` for this session")
        case .allowAlways(let rule):
            let resolvedRule = rule ?? request.suggestedRule ?? request.toolName
            actionTitle = PieCoreL10n.string("Always allowed `\(resolvedRule)`")
            permissionRules.add(resolvedRule, to: .allow)
            Task { [weak self] in
                await self?.refreshPermissionRules()
            }
        case .reject(let reason):
            if let reason, !reason.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                actionTitle = PieCoreL10n.string("Denied `\(request.toolName)`: \(reason)")
            } else {
                actionTitle = PieCoreL10n.string("Denied `\(request.toolName)`")
            }
        }
        record(kind: .permission, title: actionTitle, detail: request.summary)
    }

    // MARK: - Extension dialog responses

    public func respond(to dialog: ExtensionDialog, value: String) {
        guard canWriteSession else { return }
        client?.sendRaw(dialog.request.valueResponse(value))
        dismiss(dialog.id)
    }

    public func confirm(_ dialog: ExtensionDialog, confirmed: Bool) {
        guard canWriteSession else { return }
        client?.sendRaw(dialog.request.confirmResponse(confirmed))
        dismiss(dialog.id)
    }

    public func cancel(_ dialog: ExtensionDialog) {
        guard canWriteSession else { return }
        client?.sendRaw(dialog.request.cancelResponse())
        dismiss(dialog.id)
    }

    private func dismiss(_ id: String) {
        dialogTimeouts.removeValue(forKey: id)?.cancel()
        dialogs.removeAll { $0.id == id }
    }

    /// Pi resolves a timed dialog itself but never says so, so a dialog left on
    /// screen would invite the user to answer a question that no longer exists —
    /// Pi has already continued with the default. Mirror the deadline locally, a
    /// quarter second early so the answer PiCode would send can never race Pi's
    /// own resolution, and say in the activity timeline why it disappeared.
    private func scheduleDialogTimeout(id: String, seconds: TimeInterval) {
        dialogTimeouts[id]?.cancel()
        let delay = max(0.4, seconds - 0.25)
        dialogTimeouts[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expireDialog(id: id, seconds: seconds)
        }
    }

    private func expireDialog(id: String, seconds: TimeInterval) {
        dialogTimeouts.removeValue(forKey: id)
        guard dialogs.contains(where: { $0.id == id }) else { return }
        dialogs.removeAll { $0.id == id }
        record(kind: .extensionRequest,
               title: PieCoreL10n.string("Extension request expired"),
               detail: PieCoreL10n.string("Nobody answered, so Pi resolved it after \(PieCoreFormat.duration(seconds))."))
    }

    public func dismissNotification(_ id: UUID) {
        notifications.removeAll { $0.id == id }
    }

    public func dismissAllNotifications() {
        notifications.removeAll()
    }

    // MARK: - Refresh

    private var refreshTask: Task<Void, Never>?
    private var catalogFollowUpTask: Task<Void, Never>?

    /// Refreshes everything the UI needs after a launch, a session switch, or a
    /// fork using two priority-tiered concurrent waves:
    ///   Wave 1 (lightweight composer & chrome metadata, 1–20 KB): `get_state`,
    ///           `get_session_stats`, `get_available_models`, `get_commands`,
    ///           followed immediately by `refreshThinkingLevels` (and default
    ///           thinking level for brand-new sessions) so the composer never
    ///           blocks behind multi-MB transcript history payloads.
    ///   Wave 2 (heavy durable history): `get_messages`, `get_fork_messages`,
    ///           `get_entries`, `get_runs`.
    public func refreshAll(applyDefaultThinking: Bool = false) async {
        guard connection.isConnected, client != nil else { return }
        if !applyDefaultThinking {
            pendingInitialThinkingLevel = nil
        }
        let sp = PiPerfSignpost.begin("session.refreshAll")
        defer { PiPerfSignpost.end("session.refreshAll", sp) }
        refreshTask?.cancel()
        let task = Task { [weak self] in
            guard let self else { return }
            async let stateTask: Void = self.refreshState()
            async let statsTask: Void = self.refreshStats()
            async let modelsTask: Void = self.refreshModels()
            async let commandsTask: Void = self.refreshCommands()
            _ = await (stateTask, statsTask, modelsTask, commandsTask)

            guard !Task.isCancelled else { return }
            await self.refreshThinkingLevels()
            if applyDefaultThinking {
                await self.applyDefaultThinkingLevel()
            }

            guard !Task.isCancelled else { return }
            async let messagesTask: Void = self.refreshMessages()
            async let forkTask: Void = self.refreshForkPoints()
            async let entriesTask: Void = self.refreshEntries()
            async let runsTask: Void = self.refreshRuns()
            _ = await (messagesTask, forkTask, entriesTask, runsTask)
        }
        refreshTask = task
        await task.value
        scheduleCatalogFollowUps()
    }

    /// Pi's RPC mode answers `get_available_models` from its startup snapshot
    /// (often empty) and refreshes provider catalogs in the background for up
    /// to 15s, without notifying. Re-fetch across that window so remotely
    /// listed models (e.g. new DeepInfra ones) appear.
    private func scheduleCatalogFollowUps() {
        catalogFollowUpTask?.cancel()
        catalogFollowUpTask = Task { [weak self] in
            for delay in [2, 6, 16] as [UInt64] {
                try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
                guard !Task.isCancelled, let self, self.connection.isConnected else { return }
                await self.refreshModels()
            }
        }
    }

    public func refreshState() async {
        let requestEpoch = runLifecycleEpoch
        guard let response = try? await request(.getState) else { return }
        guard requestEpoch == runLifecycleEpoch else { return }
        var newState = PiSessionState(json: response.data)
        let previousSessionFile = sessionFile
        let prevStreaming = isStreaming
        let prevCompacting = isCompacting
        if let pendingThinking = pendingInitialThinkingLevel,
           newState.thinkingLevel != pendingThinking {
            newState.thinkingLevel = pendingThinking
        }
        state = newState
        if !isReadOnlySubagent, remoteTarget == nil {
            Self.warmSupportsPermissionsByHarness[harness.id] = newState.supportsPermissions
            if let mode = newState.permissionMode {
                Self.warmPermissionModeByHarness[harness.id] = mode
            }
        }
        sessionFile = newState.sessionFile ?? sessionFile
        if let discovered = sessionFile, discovered != previousSessionFile, !discovered.isEmpty {
            onSessionFileDiscovered?(discovered)
        }
        sessionId = newState.sessionId ?? sessionId
        sessionName = newState.sessionName
        supportsPermissions = newState.supportsPermissions
        supportsEphemeralMCP = newState.supportsEphemeralMCP
        supportsRuns = newState.supportsRuns
        supportsSuspend = newState.supportsSuspend
        if let ws = newState.workspace {
            let rootsChanged = ws.roots != workspaceRoots || ws.presetName != workspacePresetName
            workspacePresetName = ws.presetName ?? workspacePresetName
            if !ws.roots.isEmpty {
                workspaceRoots = ws.roots
            }
            workspaceConfineToRoots = ws.confineToRoots
            if rootsChanged {
                onWorkspaceChanged?(ws)
                Task { await refreshGit(immediately: true) }
            }
        }
        if let mode = newState.permissionMode {
            permissionMode = mode
        }
        if let rules = newState.permissionRules {
            permissionRules = rules
        }
        // Never let a `get_state` snapshot overwrite live run-status fields while a
        // prompt is actively being submitted or awaiting `agent_start` (when older
        // runtimes may still report `isStreaming: false`).
        if !isSubmittingPrompt {
            let awaitingAgentStartAfterAdmission = (runtime == .working) && !hasReceivedAgentStartForCurrentRun
            if !(awaitingAgentStartAfterAdmission && !newState.isStreaming) {
                isStreaming = newState.isStreaming
                isCompacting = newState.isCompacting
                if !pendingSuspendRequested {
                    isSuspending = newState.isSuspending
                }
                isSuspended = newState.isSuspended
                suspendReason = newState.isSuspended || newState.isSuspending ? (newState.suspendReason ?? suspendReason) : nil
                canContinueStopped = newState.canContinueStopped
                pendingRecovery = newState.pendingRecovery
                if !newState.isStreaming, case .working = runtime {
                    runtime = .idle
                } else if newState.isStreaming, case .idle = runtime {
                    runtime = .working
                }
            }
        }
        // `isStreaming.didSet` already re-projects the active turn when liveness flips;
        // avoid redundant full recompose on cold-open steady state when nothing changed.
        if prevCompacting != isCompacting
            || (prevStreaming != isStreaming && (!optimisticUserItems.isEmpty || liveTurn != nil)) {
            recomposeItems()
        }
    }

    public func refreshMessages() async {
        guard let response = try? await request(.getMessages) else { return }
        let rawMessages = response.data?.array("messages") ?? []
        let messages: [PiMessage]
        if rawMessages.count > 24 {
            messages = await Task.detached(priority: .userInitiated) {
                rawMessages.map(PiMessage.init(raw:))
            }.value
        } else {
            messages = rawMessages.map(PiMessage.init(raw:))
        }
        guard !Task.isCancelled else { return }
        await applyAuthoritativeMessagesAsync(messages)
    }

    /// Replaces the message list with Pi's authoritative copy. Streaming state is
    /// cleared only when Pi reports nothing in flight, so a refresh mid-stream
    /// cannot erase an in-progress row.
    private func applyAuthoritativeMessages(_ messages: [PiMessage]) {
        let messagesUnchanged = messages == baseMessages
        baseMessages = messages
        if !isStreaming { liveTurn = nil }
        let hadOptimistic = !optimisticUserItems.isEmpty
        dropSatisfiedOptimisticItems()
        let optimisticChanged = hadOptimistic && optimisticUserItems.isEmpty
        if messagesUnchanged && !optimisticChanged && !transcript.allBaseItems.isEmpty {
            return
        }
        pruneSettledToolRuntimePayloads(from: messages)
        rebuildBaseItems()
    }

    /// Offloads heavy `rebuildBaseItems` computation off `@MainActor` during cold
    /// open / RPC refreshes and skips redundant `transcript.updateBaseItems` bumps
    /// when local JSONL history already produced the exact same durable items.
    private func applyAuthoritativeMessagesAsync(_ messages: [PiMessage]) async {
        let messagesUnchanged = messages == baseMessages
        baseMessages = messages
        if !isStreaming { liveTurn = nil }
        let hadOptimistic = !optimisticUserItems.isEmpty
        dropSatisfiedOptimisticItems()
        let optimisticChanged = hadOptimistic && optimisticUserItems.isEmpty
        if messagesUnchanged && !optimisticChanged && !transcript.allBaseItems.isEmpty {
            return
        }
        pruneSettledToolRuntimePayloads(from: messages)
        await rebuildBaseItemsOffMainIfLarge(forceUpdateOnIdenticalItems: optimisticChanged)
    }

    /// Releases bulky transient `output`, `details`, `images`, and `arguments` from
    /// `toolRuntime` once a tool's durable `toolResult` message has been folded into
    /// `baseMessages`, retaining only lightweight timing/status fields.
    private func pruneSettledToolRuntimePayloads(from messages: [PiMessage]) {
        guard !toolRuntime.isEmpty else { return }
        var settledIDs = Set<String>()
        for message in messages where message.role == "toolResult" {
            if let callId = message.toolCallId {
                settledIDs.insert(callId)
            }
        }
        guard !settledIDs.isEmpty else { return }
        for id in settledIDs {
            guard var rt = toolRuntime[id], rt.status.isTerminal else { continue }
            if rt.output != nil || rt.details != nil || !rt.images.isEmpty || rt.arguments != nil {
                rt.output = nil
                rt.details = nil
                rt.images = []
                rt.arguments = nil
                toolRuntime[id] = rt
            }
        }
    }

    /// Optimistic rows exist only until Pi echoes the same user message back.
    /// Matching is by text so a refresh cannot leave a duplicate on screen.
    private func dropSatisfiedOptimisticItems() {
        guard !optimisticUserItems.isEmpty else { return }
        var remaining: [TranscriptItem] = []
        for item in optimisticUserItems {
            let satisfied = baseMessages.contains { $0.isUser && $0.textContent == item.text }
            if !satisfied { remaining.append(item) }
        }
        optimisticUserItems = remaining
    }

    public func refreshModels() async {
        do {
            let response = try await request(.getAvailableModels)
            let fetched = response.data?.array("models")?.compactMap(PiModel.init(json:)) ?? []
            availableModels = fetched
            if !fetched.isEmpty, !isReadOnlySubagent, remoteTarget == nil {
                Self.warmModelsByHarness[harness.id] = fetched
            }
            modelCatalogError = nil
        } catch {
            modelCatalogError = error.localizedDescription
            record(kind: .connection, title: PieCoreL10n.string("Could not load \(harness.displayName) models"),
                   detail: error.localizedDescription, isError: true)
        }
    }

    public func refreshThinkingLevels() async {
        // Several harnesses expose supported efforts in model metadata instead
        // of implementing Pi's `get_available_thinking_levels` command.
        let activeModel = state?.model
        let catalogModel = activeModel.flatMap { selected in
            availableModels.first { $0.qualifiedID == selected.qualifiedID }
        }
        let modelEfforts = activeModel?.thinkingEfforts.isEmpty == false
            ? activeModel?.thinkingEfforts ?? []
            : catalogModel?.thinkingEfforts ?? []
        if !modelEfforts.isEmpty {
            thinkingLevels = modelEfforts
            return
        }

        guard let response = try? await request(.getAvailableThinkingLevels) else { return }
        thinkingLevels = response.data?.array("levels")?.compactMap(\.stringValue) ?? []
    }

    public func refreshCommands() async {
        guard let response = try? await request(.getCommands) else { return }
        let fetched = response.data?.array("commands")?.map(PiCommand.init(json:)) ?? []
        commands = fetched
        if !fetched.isEmpty, !isReadOnlySubagent, remoteTarget == nil {
            Self.warmCommandsByHarness[harness.id] = fetched
        }
    }

    public func refreshStats() async {
        guard let response = try? await request(.getSessionStats) else { return }
        stats = PiSessionStats(json: response.data)
    }

    public func refreshSessionInspect(force: Bool = false) async {
        if isLoadingSessionInspect { return }
        if !force, isSessionInspectUnsupported { return }
        guard connection.isConnected else { return }

        let currentKey = "\(sessionId ?? sessionFile ?? "")|\(model?.qualifiedID ?? "")|\(thinkingLevel ?? "")"
        if !force, sessionInspect != nil, lastSessionInspectKey == currentKey {
            return
        }

        isLoadingSessionInspect = true
        sessionInspectError = nil
        defer { isLoadingSessionInspect = false }

        do {
            let response = try await request(.getSessionInspect, timeout: 15)
            if let decoded = PiSessionInspect(json: response.data) {
                sessionInspect = decoded
                lastSessionInspectKey = currentKey
                isSessionInspectUnsupported = false
                sessionInspectUpdatedAt = Date()
            }
        } catch {
            let message = error.localizedDescription
            if message.localizedCaseInsensitiveContains("Unknown command")
                || message.localizedCaseInsensitiveContains("get_session_inspect") {
                isSessionInspectUnsupported = true
                sessionInspectError = nil
            } else {
                sessionInspectError = message
            }
        }
    }

    /// Loads the session's entries and active leaf id.
    ///
    /// PiCode deliberately never calls `get_tree`: `get_tree` walks the whole
    /// session and took ~32s on a 787-entry session, and because Pi answers one
    /// request at a time that stall also delays the user's next prompt.
    ///
    /// A *full* `get_entries` is expensive too (~20s for the same 787 entries,
    /// and Pi does not cache it), so it only happens once per session — after
    /// that the durable cursor from the last entry id makes each refresh
    /// effectively free (measured at 0.01s). That matters because this runs after
    /// every settled turn. If the cursor is rejected, the full fetch is retried.
    public func refreshEntries() async {
        await localHistoryTask?.value
        if let existing = entriesRefreshTask {
            needsAnotherEntriesRefresh = true
            await existing.value
            return
        }

        let generation = entriesRefreshGeneration
        let task = Task { [weak self] in
            guard let self else { return }
            self.isLoadingEntries = true
            defer {
                if self.entriesRefreshGeneration == generation {
                    self.isLoadingEntries = false
                    self.entriesRefreshTask = nil
                    self.needsAnotherEntriesRefresh = false
                }
            }
            repeat {
                self.needsAnotherEntriesRefresh = false
                await self.performEntriesRefresh(generation: generation)
            } while self.needsAnotherEntriesRefresh
                && !Task.isCancelled
                && self.entriesRefreshGeneration == generation
        }
        entriesRefreshTask = task
        await task.value
    }

    private func performEntriesRefresh(generation: Int) async {
        if let cursor = lastEntryId, !entries.isEmpty {
            if let response = try? await request(.getEntries(since: cursor), timeout: 120),
               let data = response.data {
                guard entriesRefreshGeneration == generation, !Task.isCancelled else { return }
                let rawNew = data.array("entries") ?? []
                let newEntries: [PiSessionEntry]
                if rawNew.count > 24 {
                    newEntries = await Task.detached(priority: .userInitiated) {
                        rawNew.map(PiSessionEntry.init(json:))
                    }.value
                } else {
                    newEntries = rawNew.map(PiSessionEntry.init(json:))
                }
                guard entriesRefreshGeneration == generation, !Task.isCancelled else { return }
                let nextLeafId = data.string("leafId") ?? leafId
                let leafChanged = nextLeafId != leafId
                if !newEntries.isEmpty {
                    let incomingIDs = Set(newEntries.map(\.id))
                    entries.removeAll { incomingIDs.contains($0.id) }
                    entries.append(contentsOf: newEntries)
                    lastEntryId = newEntries.last?.id
                }
                leafId = nextLeafId
                if TranscriptBuilder.hasCompleteActiveBranch(entries: entries, leafId: leafId) {
                    if !newEntries.isEmpty || leafChanged || transcript.allBaseItems.isEmpty {
                        await rebuildBaseItemsOffMainIfLarge()
                    }
                    return
                }
                // Active branch has a missing ancestor (e.g. out-of-order events or
                // compacted history); fall through to a full reload to self-heal.
            }
            // The cursor failed (for example Pi restarted with a different
            // session); fall through to a full reload.
        }
        await loadAllEntries(generation: generation)
    }

    /// One full read of the session history. Called once per session, then kept
    /// up to date with `get_entries(since:)`.
    private func loadAllEntries(generation: Int) async {
        guard let response = try? await request(.getEntries(since: nil), timeout: 120) else { return }
        guard entriesRefreshGeneration == generation, !Task.isCancelled else { return }
        let rawEntries = response.data?.array("entries") ?? []
        let decoded: [PiSessionEntry]
        if rawEntries.count > 24 {
            decoded = await Task.detached(priority: .userInitiated) {
                rawEntries.map(PiSessionEntry.init(json:))
            }.value
        } else {
            decoded = rawEntries.map(PiSessionEntry.init(json:))
        }
        guard entriesRefreshGeneration == generation, !Task.isCancelled else { return }
        entries = decoded
        leafId = response.data?.string("leafId")
        lastEntryId = entries.last?.id
        await rebuildBaseItemsOffMainIfLarge()
    }

    public func refreshRuns() async {
        guard supportsRuns else { return }
        await localHistoryTask?.value
        var response: RPCResponse?
        if let cursor = lastSettledRunCursor {
            response = try? await request(.getRuns(since: cursor), timeout: 30)
        }
        if response?.success != true {
            response = try? await request(.getRuns(since: nil), timeout: 30)
        }
        guard let rawRuns = response?.data?.array("runs"), !rawRuns.isEmpty else { return }
        let decoded = rawRuns.compactMap(PiSessionRun.init(json:))
        guard !decoded.isEmpty else { return }
        let changed = mergeSessionRuns(decoded)
        if changed, !transcript.allBaseItems.isEmpty {
            await rebuildBaseItemsOffMainIfLarge()
        }
    }

    public nonisolated static func indexRuns(
        _ runs: [PiSessionRun]
    ) -> (byID: [String: PiSessionRun], entryRunID: [String: String], toolStartTimes: [String: Date]) {
        var byID: [String: PiSessionRun] = [:]
        var entryMap: [String: String] = [:]
        var toolStarts: [String: Date] = [:]
        byID.reserveCapacity(runs.count)
        for run in runs {
            if var existing = byID[run.runId] {
                if existing.startedAt == nil { existing.startedAt = run.startedAt }
                if let fin = run.finishedAt { existing.finishedAt = fin }
                if run.outcome.isTerminal || !existing.outcome.isTerminal {
                    existing.outcome = run.outcome
                }
                if existing.sourceLeafId == nil { existing.sourceLeafId = run.sourceLeafId }
                if !run.entryIds.isEmpty {
                    var seen = Set(existing.entryIds)
                    for eid in run.entryIds where seen.insert(eid).inserted {
                        existing.entryIds.append(eid)
                    }
                }
                for (callId, date) in run.toolStartTimes where existing.toolStartTimes[callId] == nil {
                    existing.toolStartTimes[callId] = date
                }
                byID[run.runId] = existing
            } else {
                byID[run.runId] = run
            }
            for eid in run.entryIds where !eid.isEmpty {
                entryMap[eid] = run.runId
            }
            for (callId, date) in run.toolStartTimes where toolStarts[callId] == nil {
                toolStarts[callId] = date
            }
        }
        return (byID, entryMap, toolStarts)
    }

    @discardableResult
    public func mergeSessionRuns(_ incoming: [PiSessionRun]) -> Bool {
        guard !incoming.isEmpty else { return false }
        var changed = false
        for run in incoming {
            var merged: PiSessionRun
            if var existing = runsByID[run.runId] {
                if existing.startedAt == nil { existing.startedAt = run.startedAt }
                if let fin = run.finishedAt { existing.finishedAt = fin }
                if run.outcome.isTerminal || !existing.outcome.isTerminal {
                    existing.outcome = run.outcome
                }
                if existing.sourceLeafId == nil { existing.sourceLeafId = run.sourceLeafId }
                if !run.entryIds.isEmpty {
                    var seen = Set(existing.entryIds)
                    for eid in run.entryIds where seen.insert(eid).inserted {
                        existing.entryIds.append(eid)
                    }
                }
                for (callId, date) in run.toolStartTimes where existing.toolStartTimes[callId] == nil {
                    existing.toolStartTimes[callId] = date
                }
                merged = existing
            } else {
                merged = run
            }
            if runsByID[run.runId] != merged {
                runsByID[run.runId] = merged
                changed = true
            }
            for eid in merged.entryIds where !eid.isEmpty {
                if entryRunID[eid] != merged.runId {
                    entryRunID[eid] = merged.runId
                    changed = true
                }
            }
            for (callId, date) in merged.toolStartTimes where toolStartTimesByCallID[callId] == nil {
                toolStartTimesByCallID[callId] = date
                changed = true
            }
        }
        if let last = incoming.last, last.outcome.isTerminal {
            let hasRunning = runsByID.values.contains { !$0.outcome.isTerminal }
            if !hasRunning {
                lastSettledRunCursor = last.runId
            }
        }
        return changed
    }

    public func refreshForkPoints() async {
        guard let response = try? await request(.getForkMessages) else { return }
        let raw = response.data?.array("messages") ?? []
        let next: [PiForkPoint]
        if raw.count > 40 {
            next = await Task.detached(priority: .userInitiated) {
                raw.map(PiForkPoint.init(json:))
            }.value
        } else {
            next = raw.map(PiForkPoint.init(json:))
        }
        guard !Task.isCancelled else { return }
        guard next != forkPoints || transcript.allBaseItems.isEmpty else { return }
        forkPoints = next
        // `visibleUserEntryIDs` resolves user entry IDs directly from `activeBranch`
        // and only falls back to `forkPoints` when an item lacks a resolved `forkEntryId`.
        // Skip rebuilding the whole transcript when every user row is already resolved.
        let needsForkResolution = transcript.allBaseItems.isEmpty
            || transcript.allBaseItems.contains(where: { $0.kind == .user && $0.forkEntryId == nil })
        guard needsForkResolution else { return }
        await rebuildBaseItemsOffMainIfLarge()
    }

    public func refreshLastAssistantText() async {
        guard let response = try? await request(.getLastAssistantText) else { return }
        lastAssistantText = response.data?.string("text")
    }

    // MARK: - Git & Remote Workspace I/O

    public func branches(in directory: String? = nil) async -> [String] {
        await workspaceBackend.branches(directory: directory ?? activeGitDirectory).branches
    }

    public func branchInventory(in directory: String? = nil) async -> (branches: [String], defaultBaseRef: String?) {
        await workspaceBackend.branches(directory: directory ?? activeGitDirectory)
    }

    /// Returns git's error text when the switch fails.
    public func switchBranch(to branch: String, in directory: String? = nil, create: Bool = false) async -> String? {
        guard workspaceCapabilities.contains(.gitBranchSwitchAndCommits) else {
            return PieCoreL10n.string("Switching branches is not supported on this workspace.")
        }
        let targetDir = directory ?? activeGitDirectory
        let error = await workspaceBackend.switchBranch(directory: targetDir, to: branch, create: create)
        await refreshGit(immediately: true)
        return error
    }

    /// Commits changes on the active workspace (local or remote) and refreshes Git status.
    /// Returns the commit summary or SHA on success, or throws on failure.
    @discardableResult
    public func commitChanges(
        message: String,
        stageAll: Bool,
        amend: Bool = false,
        repositoryRoot: String? = nil
    ) async throws -> String? {
        guard canWriteGit && workspaceCapabilities.contains(.gitCommit) else {
            throw WorkspaceBackendError.permissionDenied(
                PieCoreL10n.string("This device does not have permission to commit changes on this workspace.")
            )
        }
        let targetDir = repositoryRoot ?? activeGitDirectory
        let result = await workspaceBackend.commitChanges(
            directory: targetDir,
            message: message,
            stageAll: stageAll,
            amend: amend
        )
        await refreshGit(immediately: true)
        guard result.success else {
            throw AgentRuntimeError.failed(result.errorMessage ?? PieCoreL10n.string("Commit failed."))
        }
        return result.commitSHA ?? (result.output.isEmpty ? nil : result.output)
    }

    public func listFileTree(
        relativePath: String? = nil,
        depth: Int? = nil,
        includeHidden: Bool = false
    ) async throws -> RemoteFileTreeResponse {
        let response = try await workspaceBackend.listFileTree(
            path: relativePath,
            maxDepth: depth,
            maxEntries: nil
        )
        guard !includeHidden else { return response }
        let filtered = response.entries.filter { !$0.name.hasPrefix(".") }
        return RemoteFileTreeResponse(
            workspaceId: response.workspaceId,
            basePath: response.basePath,
            entries: filtered,
            truncated: response.truncated
        )
    }

    public func readFileContent(
        relativePath: String,
        startLine: Int? = nil,
        endLine: Int? = nil,
        maxBytes: Int? = nil
    ) async throws -> RemoteFileContentResponse {
        try await workspaceBackend.readFileContent(
            path: relativePath,
            startLine: startLine,
            endLine: endLine,
            maxBytes: maxBytes
        )
    }

    public func searchWorkspaceFiles(query: String, limit: Int = 50) async -> [WorkspaceFileSearchMatch] {
        guard canReadFiles && workspaceCapabilities.contains(.fileSearch) else { return [] }
        return (try? await workspaceBackend.searchFiles(query: query, limit: limit)) ?? []
    }

    public func refreshGit(immediately: Bool = false) async {
        guard canReadGit && workspaceCapabilities.contains(.gitStatusAndDiff) else { return }
        gitRefreshTask?.cancel()
        let roots = effectiveWorkspaceRoots
        let preferredRoot = gitWorkspace.selectedRepositoryRoot
        let backend = workspaceBackend
        let cwd = projectPath
        let task = Task { [weak self] in
            if !immediately {
                try? await Task.sleep(nanoseconds: 1_200_000_000)
                if Task.isCancelled { return }
            }
            let workspace = await backend.fetchWorkspaceGitState(
                projectPath: cwd,
                workspaceRoots: roots,
                previousSelectedRoot: preferredRoot
            )
            if Task.isCancelled { return }
            guard let self else { return }
            let previousEntries = self.gitWorkspace.repositories
            self.gitWorkspace = workspace
            let activeState = workspace.activeRepository?.state ?? GitRepositoryState(isRepository: false)
            self.git = activeState

            let previousByRoot = Dictionary(uniqueKeysWithValues: previousEntries.map { ($0.rootPath, $0.state) })
            for repo in workspace.repositories {
                let prev = previousByRoot[repo.rootPath]
                if prev?.changes != repo.state.changes || prev?.branch != repo.state.branch {
                    let rootToInvalidate = repo.rootPath
                    Task { await backend.invalidateFileIndex(root: rootToInvalidate) }
                }
            }
            self.checkExternalChangesForProjectBuffers()
        }
        gitRefreshTask = task
        await task.value
    }

    /// Applies an already-fetched repository snapshot (e.g., deduplicated across sibling
    /// sessions sharing the same git root) without spawning redundant `git` processes.
    public func applyExternalGitState(_ state: GitRepositoryState) {
        gitRefreshTask?.cancel()
        gitRefreshTask = nil
        if gitWorkspace.isMultiRepository, let stateRoot = state.root.map(CanonicalPath.of),
           let idx = gitWorkspace.repositories.firstIndex(where: { $0.rootPath == stateRoot }) {
            var stamped = state
            stamped.root = stateRoot
            stamped.changes = state.changes.map { change in
                var copy = change
                copy.repositoryRoot = stateRoot
                return copy
            }
            gitWorkspace.repositories[idx].state = stamped
            gitWorkspace.lastUpdated = state.lastUpdated
            if gitWorkspace.activeRepository?.rootPath == stateRoot {
                git = stamped
            }
        } else {
            gitWorkspace = GitWorkspaceState.single(state, fallbackRoot: projectPath)
            git = gitWorkspace.activeRepository?.state ?? state
        }
        checkExternalChangesForProjectBuffers()
    }

    private static let fileModifyingToolNames: Set<String> = [
        "write", "edit", "hashline_edit", "multiedit", "patch", "apply_patch"
    ]

    /// Re-checks open `SharedDocumentStore` buffers belonging to this project
    /// (plus optional explicit `touchedPaths`, which may lie outside cwd).
    private func checkExternalChangesForProjectBuffers(touchedPath: String? = nil) {
        checkExternalChangesForProjectBuffers(touchedPaths: touchedPath.map { [$0] } ?? [])
    }

    private func checkExternalChangesForProjectBuffers(touchedPaths: [String]) {
        guard workspaceCapabilities.contains(.localFilesystem) else { return }
        let backend = workspaceBackend
        let root = projectPath
        var resolvedPaths: [String] = []
        for touchedPath in touchedPaths where !touchedPath.isEmpty {
            let expanded = touchedPath.expandedTildePath
            let absolute = expanded.isAbsolutePath
                ? expanded
                : (projectPath as NSString).appendingPathComponent(expanded)
            resolvedPaths.append(CanonicalPath.of(absolute))
        }
        Task { @MainActor in
            await backend.notifyExternalDocumentChanges(paths: resolvedPaths, projectRoot: root)
        }
    }

    private func toolFilePath(for toolCallId: String) -> String? {
        let args = toolRuntime[toolCallId]?.arguments
            ?? liveTurn?.toolCallsByIndex.values
                .first(where: { $0.id == toolCallId })
                .flatMap { decodeArguments(id: $0.id, text: $0.argumentJSON) }
        for key in ["file_path", "path", "filePath"] {
            if let path = args?.string(key), !path.isEmpty {
                return path
            }
        }
        return nil
    }

    public func diff(for change: GitFileChange) async -> String {
        let source: DiffSource = (change.hasStagedChanges && !change.hasUnstagedChanges) ? .staged : .workingTree
        return await diff(for: change, source: source)
    }

    public func diff(
        for change: GitFileChange,
        source: DiffSource,
        ignoreWhitespace: Bool = false
    ) async -> String {
        switch source {
        case .sessionWrite:
            return SessionWriteDiffBuilder.combinedDiff(for: change.path, in: transcript.allBaseItems)
        case .workingTree, .staged:
            let dir = change.repositoryRoot ?? activeGitDirectory
            return await workspaceBackend.diff(
                directory: dir,
                path: change.path,
                source: source,
                status: change.status,
                ignoreWhitespace: ignoreWhitespace
            )
        case .branchDiff, .commitDiff:
            return ""
        }
    }

    public func sessionTurnDiff(for path: String, turnIDs: Set<String>) -> String {
        guard !turnIDs.isEmpty else { return "" }
        var scopedItems: [TranscriptItem] = []
        for turn in sessionTurnSnapshots where turnIDs.contains(turn.id) {
            if let body = sessionTurnItemsByID[turn.id] {
                scopedItems.append(contentsOf: body)
            }
        }
        guard !scopedItems.isEmpty else { return "" }
        return SessionWriteDiffBuilder.combinedDiff(for: path, in: scopedItems)
    }

    public func refRangeChanges(
        fromRef: String,
        toRef: String,
        repositoryRoot: String? = nil
    ) async -> [GitFileChange]? {
        let dir = repositoryRoot ?? activeGitDirectory
        guard let changes = await workspaceBackend.refRangeChanges(directory: dir, fromRef: fromRef, toRef: toRef) else {
            return nil
        }
        return changes.map { change in
            var copy = change
            copy.repositoryRoot = dir
            return copy
        }
    }

    public func refRangeDiff(
        fromRef: String,
        toRef: String,
        path: String,
        repositoryRoot: String? = nil,
        ignoreWhitespace: Bool = false
    ) async -> String {
        let dir = repositoryRoot ?? activeGitDirectory
        return await workspaceBackend.refRangeDiff(
            directory: dir,
            path: path,
            fromRef: fromRef,
            toRef: toRef,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    public func resolveDefaultBaseRef(in repositoryRoot: String? = nil) async -> String {
        await workspaceBackend.resolveDefaultBaseRef(directory: repositoryRoot ?? activeGitDirectory) ?? "HEAD"
    }

    public func branchChanges(baseRef: String, in repositoryRoot: String? = nil) async -> [GitFileChange] {
        let dir = repositoryRoot ?? activeGitDirectory
        return await workspaceBackend.branchChanges(directory: dir, baseRef: baseRef).map { change in
            var copy = change
            copy.repositoryRoot = dir
            return copy
        }
    }

    public func branchDiff(
        baseRef: String,
        path: String,
        repositoryRoot: String? = nil,
        ignoreWhitespace: Bool = false
    ) async -> String {
        let dir = repositoryRoot ?? activeGitDirectory
        return await workspaceBackend.branchDiff(
            directory: dir,
            path: path,
            baseRef: baseRef,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    public func recentCommits(limit: Int = 100, in repositoryRoot: String? = nil) async -> [GitCommitSummary] {
        await workspaceBackend.recentCommits(directory: repositoryRoot ?? activeGitDirectory, limit: limit)
    }

    public func commitChanges(sha: String, in repositoryRoot: String? = nil) async -> [GitFileChange] {
        let dir = repositoryRoot ?? activeGitDirectory
        return await workspaceBackend.commitChanges(directory: dir, sha: sha).map { change in
            var copy = change
            copy.repositoryRoot = dir
            return copy
        }
    }

    public func commitDiff(
        sha: String,
        path: String,
        repositoryRoot: String? = nil,
        ignoreWhitespace: Bool = false
    ) async -> String {
        let dir = repositoryRoot ?? activeGitDirectory
        return await workspaceBackend.commitDiff(
            directory: dir,
            path: path,
            sha: sha,
            ignoreWhitespace: ignoreWhitespace
        )
    }

    public func diffFileLines(for path: String, atRef ref: String, repositoryRoot: String? = nil) async -> [String]? {
        await workspaceBackend.fileLines(directory: repositoryRoot ?? activeGitDirectory, path: path, atRef: ref)
    }

    public func diffFileLines(for path: String, source: DiffSource, repositoryRoot: String? = nil) async -> [String]? {
        await workspaceBackend.fileLines(directory: repositoryRoot ?? activeGitDirectory, path: path, source: source)
    }

    public func applyDiffHunkPatch(
        _ patch: String,
        cached: Bool,
        reverse: Bool,
        repositoryRoot: String? = nil
    ) async -> String? {
        guard canWriteGit && workspaceCapabilities.contains(.gitHunkWrite) else {
            return PieCoreL10n.string("This device does not have permission to modify Git changes on the remote host.")
        }
        let dir = repositoryRoot ?? activeGitDirectory
        let error = await workspaceBackend.applyHunk(
            directory: dir,
            patch: patch,
            cached: cached,
            reverse: reverse
        )
        if error == nil {
            await refreshGit()
        }
        return error
    }

    public func fullGitDiff(in repositoryRoot: String? = nil) async -> String {
        await workspaceBackend.fullDiff(directory: repositoryRoot ?? activeGitDirectory)
    }

    private func recomputeSessionDiffCaches() {
        let writes = recentFileChanges.filter { $0.kind != .read }
        var gitByCanonicalPath: [String: GitFileChange] = [:]
        var gitByRelativePath: [String: GitFileChange] = [:]
        for repo in gitWorkspace.repositories {
            for change in repo.changes {
                let abs = change.path.isAbsolutePath
                    ? change.path
                    : (repo.rootPath as NSString).appendingPathComponent(change.path)
                gitByCanonicalPath[CanonicalPath.of(abs)] = change
                if gitByRelativePath[change.path] == nil {
                    gitByRelativePath[change.path] = change
                }
            }
        }
        for change in git.changes where gitByRelativePath[change.path] == nil {
            gitByRelativePath[change.path] = change
        }

        var seen: Set<String> = []
        var result: [GitFileChange] = []
        result.reserveCapacity(writes.count)
        for fileChange in writes.reversed() {
            guard !seen.contains(fileChange.path) else { continue }
            seen.insert(fileChange.path)
            let abs = fileChange.path.isAbsolutePath
                ? fileChange.path
                : (projectPath as NSString).appendingPathComponent(fileChange.path)
            let canonical = CanonicalPath.of(abs)
            if let match = gitByCanonicalPath[canonical] ?? gitByRelativePath[fileChange.path] {
                var merged = match
                if merged.additions == nil { merged.additions = fileChange.additions }
                if merged.deletions == nil { merged.deletions = fileChange.deletions }
                result.append(merged)
            } else {
                let owningRepo = gitWorkspace.repository(containingPath: canonical)?.rootPath
                result.append(GitFileChange(
                    path: fileChange.path,
                    oldPath: nil,
                    repositoryRoot: owningRepo,
                    status: fileChange.kind.gitStatus,
                    isStaged: false,
                    hasStagedChanges: false,
                    hasUnstagedChanges: true,
                    additions: fileChange.additions,
                    deletions: fileChange.deletions
                ))
            }
        }
        let sorted = result.sorted { $0.path < $1.path }
        if sessionChanges != sorted {
            sessionChanges = sorted
        }

        let adds = sorted.compactMap(\.additions)
        let dels = sorted.compactMap(\.deletions)
        let nextSummary: (additions: Int, deletions: Int)?
        if !adds.isEmpty || !dels.isEmpty {
            let totalAdditions = adds.reduce(0, +)
            let totalDeletions = dels.reduce(0, +)
            nextSummary = (totalAdditions > 0 || totalDeletions > 0)
                ? (additions: totalAdditions, deletions: totalDeletions)
                : nil
        } else {
            nextSummary = nil
        }
        let summaryChanged = sessionDiffSummary?.additions != nextSummary?.additions
            || sessionDiffSummary?.deletions != nextSummary?.deletions
        if summaryChanged {
            sessionDiffSummary = nextSummary
        }
        recomputeSessionTurnSnapshots()
    }

    private func recomputeSessionTurnSnapshots() {
        let sourceItems = transcript.allBaseItems.isEmpty ? transcript.items : transcript.allBaseItems
        let built = SessionTurnDiffBuilder.buildSnapshots(
            from: sourceItems,
            checkpoints: checkpoints,
            gitChanges: git.changes
        )
        sessionTurnItemsByID = built.itemsByTurnID
        if sessionTurnSnapshots != built.snapshots {
            sessionTurnSnapshots = built.snapshots
        }
    }

    // MARK: - Unified review annotation pool

    @discardableResult
    public func addAnnotation(
        source: AnnotationSource,
        linePreview: String = "",
        quote: String? = nil,
        body: String
    ) -> ReviewAnnotation {
        let annotation = ReviewAnnotation(
            source: source,
            linePreview: linePreview,
            quote: quote,
            body: body
        )
        reviewAnnotations.append(annotation)
        return annotation
    }

    public func updateAnnotation(id: UUID, body: String) {
        guard let index = reviewAnnotations.firstIndex(where: { $0.id == id }) else { return }
        reviewAnnotations[index].body = body
    }

    public func deleteAnnotation(id: UUID) {
        reviewAnnotations.removeAll { $0.id == id }
    }

    public func clearAnnotations() {
        reviewAnnotations.removeAll()
    }

    @discardableResult
    public func addDiffComment(
        filePath: String,
        source: DiffSource,
        side: DiffReviewComment.Side,
        lineNumber: Int,
        endLineNumber: Int? = nil,
        linePreview: String,
        codeSnippet: String? = nil,
        body: String
    ) -> DiffReviewComment {
        let comment = DiffReviewComment(
            filePath: filePath,
            source: source,
            side: side,
            lineNumber: lineNumber,
            endLineNumber: endLineNumber,
            linePreview: linePreview,
            codeSnippet: codeSnippet,
            body: body
        )
        reviewAnnotations.append(ReviewAnnotation(diffComment: comment))
        return comment
    }

    public func updateDiffComment(id: UUID, body: String) {
        updateAnnotation(id: id, body: body)
    }

    public func deleteDiffComment(id: UUID) {
        deleteAnnotation(id: id)
    }

    /// Appends a formatted block cleanly to this controller's composer draft without
    /// overwriting existing user text or auto-sending, returning an Undo closure.
    @discardableResult
    public func appendBlockToComposerDraft(_ block: String) -> (() -> Void)? {
        let trimmedBlock = block.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedBlock.isEmpty else { return nil }

        let targetDraftKey = draftKey
        let existingDraft = drafts.text(for: targetDraftKey)
        let existingPrefill = composerPrefill
        let base: String
        if let existingPrefill, !existingPrefill.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            base = existingPrefill
        } else {
            base = existingDraft
        }

        let combined: String
        if base.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            combined = trimmedBlock
        } else {
            var trimmedBase = base
            while trimmedBase.hasSuffix("\n") || trimmedBase.hasSuffix("\r") {
                trimmedBase.removeLast()
            }
            combined = trimmedBase + "\n\n" + trimmedBlock
        }

        drafts.setTextPreservingAttachments(combined, for: targetDraftKey)
        composerPrefill = combined
        composerSyncTick += 1

        return { [weak self] in
            guard let self else { return }
            if self.drafts.text(for: targetDraftKey) == combined || self.composerPrefill == combined {
                self.drafts.setTextPreservingAttachments(existingDraft, for: targetDraftKey)
                self.composerPrefill = existingPrefill
                self.composerSyncTick += 1
            }
        }
    }

    /// Appends a structured carried context pill to this controller's composer
    /// (plus an optional user note into the editor), returning an Undo closure.
    @discardableResult
    public func appendComposerContext(_ context: PromptContext, note: String? = nil) -> (() -> Void) {
        let targetDraftKey = draftKey
        composerContexts.append(context)
        drafts.setContexts(composerContexts, for: targetDraftKey)

        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let undoNote: (() -> Void)? = (trimmedNote?.isEmpty == false)
            ? appendBlockToComposerDraft(trimmedNote!)
            : nil

        let contextID = context.id
        return { [weak self] in
            guard let self else { return }
            self.composerContexts.removeAll { $0.id == contextID }
            self.drafts.setContexts(self.composerContexts, for: targetDraftKey)
            undoNote?()
        }
    }

    public func removeComposerContext(id: UUID) {
        composerContexts.removeAll { $0.id == id }
        drafts.setContexts(composerContexts, for: draftKey)
    }

    public func dismissPendingSidecarContext() {
        pendingSidecarContext = nil
    }

    /// Removes a context pill and returns its full Markdown payload so the user
    /// can expand and edit it directly in the composer text view if desired.
    public func takeComposerContextContentForExpansion(id: UUID) -> String? {
        guard let idx = composerContexts.firstIndex(where: { $0.id == id }) else { return nil }
        let removed = composerContexts.remove(at: idx)
        drafts.setContexts(composerContexts, for: draftKey)
        return removed.content
    }

    public func restoreComposerContextsFromDraftIfNeeded() {
        guard composerContexts.isEmpty else { return }
        let saved = drafts.contexts(for: draftKey)
        if !saved.isEmpty {
            composerContexts = saved
        }
    }

    /// Formats all pending review annotations into a carried context chip on `target`'s
    /// composer (defaulting to `self`) without overwriting existing input or calling `send`.
    /// Stores a snapshot so Undo restores both the annotations pool and removes the chip.
    @discardableResult
    public func consumeAnnotations(to target: PiSessionController? = nil) -> Int {
        guard !reviewAnnotations.isEmpty,
              let context = PromptContext.annotations(reviewAnnotations) else { return 0 }

        let destination = target ?? self
        let targetDraftKey = destination.draftKey
        let consumed = reviewAnnotations

        lastConsumedAnnotationsSnapshot = ConsumedAnnotationsSnapshot(
            annotations: consumed,
            targetController: destination,
            targetDraftKey: targetDraftKey,
            addedContextID: context.id
        )
        reviewAnnotations.removeAll()
        destination.composerContexts.append(context)
        destination.drafts.setContexts(destination.composerContexts, for: targetDraftKey)
        return consumed.count
    }

    public func undoLastConsumedAnnotations() {
        guard let snapshot = lastConsumedAnnotationsSnapshot else { return }
        lastConsumedAnnotationsSnapshot = nil

        let existingIds = Set(reviewAnnotations.map(\.id))
        let restored = snapshot.annotations.filter { !existingIds.contains($0.id) }
        reviewAnnotations = restored + reviewAnnotations

        if let destination = snapshot.targetController {
            destination.composerContexts.removeAll { $0.id == snapshot.addedContextID }
            destination.drafts.setContexts(destination.composerContexts, for: snapshot.targetDraftKey)
        }
    }

    // MARK: - Request plumbing

    @discardableResult
    private func request(_ command: RPCCommand,
                         timeout: TimeInterval = PiRPCDefaults.defaultTimeout) async throws -> RPCResponse {
        guard let client, connection.isConnected else { throw AgentRuntimeError.notRunning }
        return try await client.send(command, timeout: timeout)
    }

    /// Delivers work to the main actor in the order the process emitted it.
    private static func deliver(_ body: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async {
            MainActor.assumeIsolated { body() }
        }
    }

    // MARK: - Process-level failures

    private func handleDisconnect(_ reason: RuntimeDisconnectReason) {
        let (reasonText, isError): (String, Bool) = switch reason {
        case .normalExit(let code):
            (exitReason ?? PieCoreL10n.string("exit code \(code)"), code != 0)
        case .uncaughtSignal(let code):
            (exitReason ?? PieCoreL10n.string("signal"), code != 0)
        case .hostStopped:
            (PieCoreL10n.string("remote daemon stopped"), false)
        case .leaseReleased:
            (PieCoreL10n.string("session lease released"), false)
        case .authRevoked:
            (PieCoreL10n.string("device credentials revoked"), true)
        case .networkLost(let detail):
            (detail.isEmpty ? PieCoreL10n.string("connection lost") : detail, true)
        }
        connection = .disconnected(reason: reasonText)
        beginRunLifecycleTransition()
        runtime = .disconnected
        isStreaming = false
        isCompacting = false
        isSubmittingPrompt = false
        isSuspending = false
        submissionAbortRequested = false
        submissionPromptDispatched = false
        submissionOptimisticBody = nil
        submissionOriginalUserText = nil
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        hasReceivedAgentStartForCurrentRun = false
        liveTurn = nil
        liveCompaction = false
        pendingPermissionRequests = []
        stopBrowserMCPBridge()
        recomposeItems()
        record(kind: .connection, title: PieCoreL10n.string("\(harness.displayName) stopped (\(reasonText))"),
               detail: stderrDiagnostic ?? exitReason, isError: isError)
        if isError {
            onAgentFailed?(stderrDiagnostic ?? reasonText)
        }
    }

    public static func diagnosticHint(forStderr stderr: String) -> String? {
        PiRuntimeDiagnostics.diagnosticHint(forStderr: stderr)
    }

    private func handleStderr(_ line: String) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if !stderrBuffer.isEmpty { stderrBuffer.append("\n") }
        stderrBuffer.append(trimmed)
        if stderrBuffer.count > 4096 {
            stderrBuffer = String(stderrBuffer.suffix(4096))
        }
        if stderrDiagnostic == nil, let hint = Self.diagnosticHint(forStderr: stderrBuffer) {
            stderrDiagnostic = hint
            exitReason = hint
            lastError = hint
            return
        }
        guard stderrDiagnostic == nil else { return }
        if trimmed.localizedCaseInsensitiveContains("error") || trimmed.localizedCaseInsensitiveContains("fatal") {
            exitReason = trimmed
            lastError = trimmed.oneLinePreview(limit: 300)
        } else if exitReason == nil {
            // Preserve the first useful line instead of replacing an actual
            // error with a trailing hint such as “Run `omp --help`”.
            exitReason = trimmed
        }
    }

    private func handleProtocolError(_ message: String) {
        protocolWarnings.append(message)
        if protocolWarnings.count > 40 { protocolWarnings.removeFirst() }
        record(kind: .error, title: PieCoreL10n.string("Protocol problem"), detail: message, isError: true)
    }

    private func handleUnmatchedResponse(_ response: RPCResponse) {
        if !response.success {
            record(kind: .error, title: PieCoreL10n.string("`\(response.command)` failed"),
                   detail: response.error, isError: true)
        }
    }

    private func appendNotification(_ notification: ExtensionNotification) {
        notifications.append(notification)
        if notifications.count > 200 {
            notifications.removeFirst(notifications.count - 200)
        }
    }

    private func report(_ error: Error, context: String.LocalizationValue) {
        let localizedContext = PieCoreL10n.string(context)
        let message = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        lastError = message
        record(kind: .error, title: localizedContext, detail: message, isError: true)
        appendNotification(ExtensionNotification(message: "\(localizedContext): \(message)", level: .error))
        onAgentFailed?(message)
    }

    // MARK: - Turn Checkpoints

    public func checkpoint(id: String) -> TurnCheckpointRecord? {
        checkpoints.first { $0.id == id }
    }

    /// Resolves the checkpoint associated with a user prompt row in the transcript.
    public func checkpointID(forUserPromptItem item: TranscriptItem, turnIndex: Int) -> String? {
        guard !checkpoints.isEmpty else { return nil }
        if let entryId = item.forkEntryId,
           let exact = checkpoints.last(where: { $0.forkEntryId == entryId }) {
            return exact.id
        }
        if let byIndex = checkpoints.last(where: { $0.forkEntryId == nil && $0.turnIndex == turnIndex }) {
            return byIndex.id
        }
        return nil
    }

    private var checkpointTargetDirectories: [String] {
        let discovered = gitWorkspace.repositories.map(\.rootPath)
        if !discovered.isEmpty {
            return discovered
        }
        return [projectPath]
    }

    private var repoDisplayNamesByRoot: [String: String] {
        Dictionary(
            gitWorkspace.repositories.map { ($0.rootPath, $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    private func captureBeforeTurnCheckpoint(promptText: String) async {
        guard workspaceCapabilities.contains(.turnCheckpoints) else { return }
        let currentKey = checkpointSessionKey
        let turnIdx = transcript.turns.count
        let checkpointID = String(UUID().uuidString.prefix(8)).lowercased()
        let preview = promptText.oneLinePreview(limit: 80)
        let targetDirs = checkpointTargetDirectories
        let label = "t\(turnIdx)-\(checkpointID)-before"

        if targetDirs.count > 1 {
            let captured = await workspaceBackend.captureCheckpointSnapshots(
                directories: targetDirs,
                sessionKey: currentKey,
                label: label
            )
            guard !captured.isEmpty else {
                pendingTurnCheckpoint = nil
                return
            }
            let primaryDir = captured[activeGitDirectory] != nil
                ? activeGitDirectory
                : (captured[CanonicalPath.of(projectPath)] != nil ? CanonicalPath.of(projectPath) : captured.keys.sorted()[0])
            guard let primarySnap = captured[primaryDir] else {
                pendingTurnCheckpoint = nil
                return
            }
            let allSkipped = Array(Set(captured.values.flatMap(\.skippedLargeUntrackedPaths))).sorted()
            pendingTurnCheckpoint = TurnCheckpointRecord(
                id: checkpointID,
                sessionKey: currentKey,
                directory: primaryDir,
                turnIndex: turnIdx,
                forkEntryId: nil,
                promptPreview: preview,
                beforeRef: primarySnap.refName,
                beforeTreeSHA: primarySnap.treeSHA,
                beforeHeadSHA: primarySnap.headSHA,
                afterRef: nil,
                afterTreeSHA: nil,
                afterHeadSHA: nil,
                skippedLargeUntrackedPaths: allSkipped,
                createdAt: Date(),
                repoSnapshots: captured,
                afterRepoSnapshots: nil
            )
            return
        }

        let targetDir = targetDirs.first ?? projectPath
        do {
            let snap = try await workspaceBackend.captureCheckpointSnapshot(
                directory: targetDir,
                sessionKey: currentKey,
                label: label
            )
            pendingTurnCheckpoint = TurnCheckpointRecord(
                id: checkpointID,
                sessionKey: currentKey,
                directory: targetDir,
                turnIndex: turnIdx,
                forkEntryId: nil,
                promptPreview: preview,
                beforeRef: snap.refName,
                beforeTreeSHA: snap.treeSHA,
                beforeHeadSHA: snap.headSHA,
                afterRef: nil,
                afterTreeSHA: nil,
                afterHeadSHA: nil,
                skippedLargeUntrackedPaths: snap.skippedLargeUntrackedPaths,
                createdAt: Date()
            )
        } catch {
            // Non-git folders or unborn error states silently skip checkpointing.
            pendingTurnCheckpoint = nil
        }
    }

    private func finalizePendingTurnCheckpoint(didModifyWorkspace: Bool) async {
        guard var pending = pendingTurnCheckpoint else { return }
        pendingTurnCheckpoint = nil

        let currentKey = checkpointSessionKey
        if pending.sessionKey != currentKey {
            workspaceBackend.migrateCheckpoints(from: pending.sessionKey, to: currentKey)
        }
        pending = TurnCheckpointRecord(
            id: pending.id,
            sessionKey: currentKey,
            directory: pending.directory,
            turnIndex: pending.turnIndex,
            forkEntryId: forkPoints.last?.entryId ?? pending.forkEntryId,
            promptPreview: pending.promptPreview,
            beforeRef: pending.beforeRef,
            beforeTreeSHA: pending.beforeTreeSHA,
            beforeHeadSHA: pending.beforeHeadSHA,
            afterRef: pending.afterRef,
            afterTreeSHA: pending.afterTreeSHA,
            afterHeadSHA: pending.afterHeadSHA,
            skippedLargeUntrackedPaths: pending.skippedLargeUntrackedPaths,
            createdAt: pending.createdAt,
            repoSnapshots: pending.repoSnapshots,
            afterRepoSnapshots: pending.afterRepoSnapshots
        )

        if let beforeMap = pending.repoSnapshots, beforeMap.count > 1 {
            if didModifyWorkspace {
                let afterMap = await workspaceBackend.captureCheckpointSnapshots(
                    directories: Array(beforeMap.keys),
                    sessionKey: currentKey,
                    label: "t\(pending.turnIndex)-\(pending.id)-after"
                )
                if !afterMap.isEmpty {
                    pending.afterRepoSnapshots = afterMap
                    if let primaryAfter = afterMap[pending.directory] ?? afterMap.values.first {
                        pending.afterRef = primaryAfter.refName
                        pending.afterTreeSHA = primaryAfter.treeSHA
                        pending.afterHeadSHA = primaryAfter.headSHA
                    }
                    let extraSkipped = afterMap.values.flatMap(\.skippedLargeUntrackedPaths)
                    if !extraSkipped.isEmpty {
                        pending.skippedLargeUntrackedPaths = Array(
                            Set(pending.skippedLargeUntrackedPaths + extraSkipped)
                        ).sorted()
                    }
                }
            } else {
                pending.afterRepoSnapshots = beforeMap
                pending.afterTreeSHA = pending.beforeTreeSHA
                pending.afterHeadSHA = pending.beforeHeadSHA
            }
        } else if didModifyWorkspace {
            if let afterSnap = try? await workspaceBackend.captureCheckpointSnapshot(
                directory: pending.directory,
                sessionKey: currentKey,
                label: "t\(pending.turnIndex)-\(pending.id)-after"
            ) {
                pending.afterRef = afterSnap.refName
                pending.afterTreeSHA = afterSnap.treeSHA
                pending.afterHeadSHA = afterSnap.headSHA
                if !afterSnap.skippedLargeUntrackedPaths.isEmpty {
                    let merged = Array(Set(pending.skippedLargeUntrackedPaths + afterSnap.skippedLargeUntrackedPaths)).sorted()
                    pending.skippedLargeUntrackedPaths = merged
                }
            }
        } else {
            pending.afterTreeSHA = pending.beforeTreeSHA
            pending.afterHeadSHA = pending.beforeHeadSHA
        }

        checkpoints.append(pending)
        let pruned = workspaceBackend.saveCheckpoints(checkpoints, for: currentKey)
        if !pruned.isEmpty {
            let backend = workspaceBackend
            Task {
                for old in pruned {
                    if let beforeMap = old.repoSnapshots, !beforeMap.isEmpty {
                        for (repoDir, snap) in beforeMap {
                            await backend.deleteCheckpointRef(directory: repoDir, refName: snap.refName)
                        }
                        if let afterMap = old.afterRepoSnapshots {
                            for (repoDir, snap) in afterMap {
                                await backend.deleteCheckpointRef(directory: repoDir, refName: snap.refName)
                            }
                        }
                    } else {
                        await backend.deleteCheckpointRef(directory: old.directory, refName: old.beforeRef)
                        if let after = old.afterRef {
                            await backend.deleteCheckpointRef(directory: old.directory, refName: after)
                        }
                    }
                }
            }
        }
    }

    public func previewRestore(
        checkpoint: TurnCheckpointRecord,
        concurrentActiveSessionCount: Int
    ) async throws -> CheckpointRestorePreview {
        try await workspaceBackend.previewCheckpointRestore(
            checkpoint: checkpoint,
            concurrentActiveSessionCount: concurrentActiveSessionCount,
            repoDisplayNames: repoDisplayNamesByRoot
        )
    }

    /// Restores working tree files to the checkpoint's `beforeTreeSHA` (across one
    /// or all repositories in a multi-repo workspace), synchronizes open buffers,
    /// refreshes Git state, and optionally forks the conversation.
    public func restoreFiles(
        to checkpoint: TurnCheckpointRecord,
        forkConversation: Bool
    ) async throws -> CheckpointRestoreResult {
        let result = try await workspaceBackend.restoreCheckpoint(
            checkpoint,
            sessionKey: checkpointSessionKey,
            captureUndoSnapshot: true,
            repoDisplayNames: repoDisplayNamesByRoot
        )
        if let undoMap = result.undoSnapshotsByDirectory, !undoMap.isEmpty {
            lastUndoCheckpointsByDirectory = undoMap
            lastUndoCheckpoint = result.undoSnapshot
        } else if let undo = result.undoSnapshot {
            lastUndoCheckpoint = undo
            lastUndoCheckpointsByDirectory = [CanonicalPath.of(checkpoint.directory): undo]
        }
        await syncDocumentsAndGitAfterRestore(
            touchedPathsByDirectory: result.touchedPathsByDirectory
                ?? [CanonicalPath.of(checkpoint.directory): result.allTouchedPaths]
        )
        if forkConversation, let entryId = checkpoint.forkEntryId {
            _ = await fork(fromEntryId: entryId, prefill: true)
        }
        return result
    }

    public func undoLastCheckpointRestore() async throws -> CheckpointRestoreResult {
        if let undoMap = lastUndoCheckpointsByDirectory, !undoMap.isEmpty {
            let result = try await workspaceBackend.restoreCheckpointSnapshots(
                undoMap,
                sessionKey: checkpointSessionKey,
                deleteSourceRefs: true,
                repoDisplayNames: repoDisplayNamesByRoot
            )
            lastUndoCheckpointsByDirectory = nil
            lastUndoCheckpoint = nil
            await syncDocumentsAndGitAfterRestore(
                touchedPathsByDirectory: result.touchedPathsByDirectory ?? [:]
            )
            return result
        }
        guard let undo = lastUndoCheckpoint else {
            return CheckpointRestoreResult(restoredPaths: [], removedPaths: [], undoSnapshot: nil)
        }
        let targetDir = activeGitDirectory
        let result = try await workspaceBackend.restoreCheckpointToTree(
            directory: targetDir,
            sessionKey: checkpointSessionKey,
            targetTreeSHA: undo.treeSHA,
            captureUndoSnapshot: false
        )
        await workspaceBackend.deleteCheckpointRef(directory: targetDir, refName: undo.refName)
        lastUndoCheckpoint = nil
        await syncDocumentsAndGitAfterRestore(
            touchedPathsByDirectory: [CanonicalPath.of(targetDir): result.allTouchedPaths]
        )
        return result
    }

    private func syncDocumentsAndGitAfterRestore(touchedPathsByDirectory: [String: [String]]) async {
        if workspaceCapabilities.contains(.localFilesystem) {
            var absolutePaths: [String] = []
            for (directory, relativePaths) in touchedPathsByDirectory where !relativePaths.isEmpty {
                let rootURL = URL(fileURLWithPath: CanonicalPath.of(directory))
                absolutePaths.append(contentsOf: relativePaths.map {
                    rootURL.appendingPathComponent($0).standardizedFileURL.path
                })
            }
            if !absolutePaths.isEmpty {
                await workspaceBackend.notifyExternalDocumentChanges(paths: absolutePaths, projectRoot: projectPath)
            }
        }
        await refreshGit(immediately: true)
    }

    // MARK: - Event handling

    private func handle(event: PiEvent, raw: JSONValue) {
        switch event {
        case .agentStart(let runId):
            beginRunLifecycleTransition()
            hasReceivedAgentStartForCurrentRun = true
            runtime = .working
            isStreaming = true
            if !pendingSuspendRequested {
                isSuspending = false
                suspendReason = nil
            }
            isSuspended = false
            canContinueStopped = false
            pendingRecovery = nil
            turnMayHaveModifiedWorkspace = false
            notifiedAgentCompletedInTurn = false
            bashURLScanOffsetByToolID.removeAll(keepingCapacity: true)
            let now = Date()
            currentTurnStartedAt = now
            if let runId, !runId.isEmpty {
                activeRunId = runId
                var run = runsByID[runId] ?? PiSessionRun(runId: runId)
                run.startedAt = run.startedAt ?? now
                run.outcome = .running
                runsByID[runId] = run
            }
            beginLiveTurn()
            showsPlanExecuteBanner = false
            record(kind: .agentStart, title: PieCoreL10n.string("Agent started"))
            if pendingSuspendRequested {
                let reason = pendingSuspendReason
                Task { [weak self] in
                    await self?.sendSuspendRequest(reason: reason, deferUntilAgentStartIfNotReady: false)
                }
            }

        case .agentEnd(let messages, let willRetry, let runId):
            lastTurnDuration = currentTurnStartedAt.map { Date().timeIntervalSince($0) }
            currentTurnStartedAt = nil
            let effectiveRunId = runId ?? activeRunId
            if let effectiveRunId, !willRetry {
                var run = runsByID[effectiveRunId] ?? PiSessionRun(runId: effectiveRunId)
                run.finishedAt = run.finishedAt ?? Date()
                runsByID[effectiveRunId] = run
            }
            if !willRetry {
                isStreaming = false
            }
            if !messages.isEmpty {
                let stamped: [PiMessage] = messages.map { msg in
                    guard msg.runId == nil, let effectiveRunId else { return msg }
                    var copy = msg
                    copy.runId = effectiveRunId
                    return copy
                }
                mergeAgentEndMessages(stamped)
            }
            record(kind: .agentEnd, title: PieCoreL10n.string("Agent finished"),
                   detail: willRetry ? PieCoreL10n.string("A retry will follow") : nil)
            // A finished turn that ended on Pi's own words is the “message
            // completed” the dock badge counts. A retry is not finished, and a
            // turn that ended on a tool result has no answer to announce.
            if !willRetry, messages.last?.isAssistant == true {
                notifiedAgentCompletedInTurn = true
                onAgentCompleted?()
            }
            if PlanExecutePolicy.shouldOfferExecutionAfterTurn(
                isSidecar: isSidecar,
                isReadOnlySubagent: isReadOnlySubagent,
                supportsPermissions: supportsPermissions,
                permissionMode: permissionMode,
                willRetry: willRetry,
                endedWithAssistantMessage: messages.last?.isAssistant == true
            ) {
                showsPlanExecuteBanner = true
            }

        case .suspendRequested(let reason, _):
            isSuspending = true
            if let reason { suspendReason = reason }
            record(kind: .agentEnd, title: PieCoreL10n.string("Pausing after current step…"), detail: reason?.summary)

        case .sessionSuspended(let reason, let runId):
            isSuspending = false
            isSuspended = true
            canContinueStopped = false
            suspendReason = reason ?? suspendReason ?? PiSuspendReason()
            if let settledRunId = runId ?? activeRunId {
                var run = runsByID[settledRunId] ?? PiSessionRun(runId: settledRunId)
                run.outcome = .suspended
                runsByID[settledRunId] = run
            }
            record(kind: .settled, title: PieCoreL10n.string("Paused"), detail: suspendReason?.summary)

        case .agentSettled(let aborted, let runId):
            let settledRunId = runId ?? activeRunId
            if let settledRunId {
                var run = runsByID[settledRunId] ?? PiSessionRun(runId: settledRunId)
                run.finishedAt = run.finishedAt ?? Date()
                if !run.outcome.isTerminal {
                    run.outcome = aborted ? .aborted : (isSuspended ? .suspended : .completed)
                }
                runsByID[settledRunId] = run
            }
            activeRunId = nil
            hasReceivedAgentStartForCurrentRun = false
            pendingSuspendRequested = false
            pendingSuspendReason = nil
            submissionAbortRequested = false
            runLifecycleEpoch &+= 1
            runtime = .idle
            isStreaming = false
            isSuspending = false
            if aborted {
                isSuspended = false
                suspendReason = nil
            }
            liveTurn = nil
            streamingModel = nil
            streamingStartedAt = nil
            liveCompaction = false
            isCompacting = false
            retryDescription = nil
            summarizationNote = nil
            bashURLScanOffsetByToolID.removeAll(keepingCapacity: true)
            let shouldRefreshGit = turnMayHaveModifiedWorkspace || git.lastUpdated == nil
            turnMayHaveModifiedWorkspace = false
            let needsPostSettleIndexRefresh = !notifiedAgentCompletedInTurn && !isSidecar && !isReadOnlySubagent
            notifiedAgentCompletedInTurn = false
            record(kind: .settled, title: PieCoreL10n.string("Session settled"))
            recomposeItems()
            postSettleRefreshTask?.cancel()
            postSettleRefreshTask = Task { [weak self] in
                guard let self else { return }
                // Wave 1: Tiny metadata RPCs first so context budget % and composer state
                // update immediately without queuing behind multi-MB `get_messages` decoding.
                async let stateTask: Void = self.refreshState()
                async let statsTask: Void = self.refreshStats()
                _ = await (stateTask, statsTask)
                guard !Task.isCancelled else { return }

                // Wave 2: Heavy durable history sync.
                async let messagesTask: Void = self.refreshMessages()
                async let entriesTask: Void = self.refreshEntries()
                async let runsTask: Void = self.refreshRuns()
                async let forkTask: Void = self.refreshForkPoints()
                _ = await (messagesTask, entriesTask, runsTask, forkTask)
                guard !Task.isCancelled else { return }
                if needsPostSettleIndexRefresh {
                    self.onSessionMetadataChanged?()
                }
                if let latest = self.baseMessages.last(where: { $0.isAssistant })?.textContent, !latest.isEmpty {
                    self.lastAssistantText = latest
                }
                if shouldRefreshGit {
                    await self.refreshGit()
                }
                await self.finalizePendingTurnCheckpoint(didModifyWorkspace: shouldRefreshGit)
            }

        case .turnStart(let runId):
            if let runId, !runId.isEmpty {
                activeRunId = runId
            }
            currentTurnStartedAt = currentTurnStartedAt ?? Date()
            record(kind: .turn, title: PieCoreL10n.string("Turn started"))

        case .turnEnd(_, let toolResults, let runId):
            if let runId, !runId.isEmpty {
                activeRunId = runId
            }
            lastTurnDuration = currentTurnStartedAt.map { Date().timeIntervalSince($0) }
            record(kind: .turn, title: PieCoreL10n.string("Turn finished"),
                   detail: toolResults.isEmpty ? nil : PieCoreL10n.string("\(toolResults.count) tool result(s)"))

        case .messageStart(let message, let runId):
            if let runId, !runId.isEmpty {
                activeRunId = runId
            }
            if message.isAssistant {
                if case .idle = runtime { runtime = .working }
                if !isStreaming { isStreaming = true }
                beginLiveTurn()
                streamingModel = message.model
                streamingStartedAt = streamingStartedAt ?? Date()
            }

        case .messageUpdate(let usage, let delta):
            apply(delta: delta, usage: usage)

        case .messageEnd(let message, let runId):
            if let runId, !runId.isEmpty {
                activeRunId = runId
            }
            var stamped = message
            if stamped.runId == nil {
                stamped.runId = runId ?? activeRunId
            }
            fold(message: stamped)

        case .bashExecutionUpdate(let id, let delta):
            // Mutate in-place to keep unique CoW ownership of `output`.
            guard let id, bashRuntime[id] != nil else { break }
            bashRuntime[id]?.output.append(delta)
            scheduleRecompose()

        case .toolExecutionStart(let toolCallId, let toolName, let args, let runId):
            if let runId, !runId.isEmpty {
                activeRunId = runId
            }
            toolCallCount += 1
            let lowerTool = toolName.lowercased()
            if lowerTool.contains("agent") || lowerTool == "task" {
                subagentCount += 1
            }
            if lowerTool == "bash"
                || Self.fileModifyingToolNames.contains(lowerTool)
                || CodemodeNestedParser.isProgramTool(toolName) {
                turnMayHaveModifiedWorkspace = true
            }
            var runtime = toolRuntime[toolCallId] ?? ToolRuntime()
            runtime.status = .running
            runtime.startedAt = Date()
            if let args { runtime.arguments = args }
            toolRuntime[toolCallId] = runtime
            ensureLiveToolCall(id: toolCallId, name: toolName, arguments: args)
            recomposeItems()

        case .toolExecutionUpdate(let toolCallId, let toolName, let partialResult):
            var runtime = toolRuntime[toolCallId] ?? ToolRuntime()
            runtime.status = .running
            runtime.startedAt = runtime.startedAt ?? Date()
            if !partialResult.text.isEmpty {
                runtime.output = partialResult.text
            }
            if let details = partialResult.details, !details.isNull {
                runtime.details = details
            }
            let partialImages = partialResult.content.filter { $0.kind == .image }
            if !partialImages.isEmpty {
                runtime.images = partialImages
            }
            if let truncation = partialResult.truncation, truncation.truncated {
                runtime.fullOutputPath = truncation.fullOutputPath
            }
            toolRuntime[toolCallId] = runtime
            ensureLiveToolCall(id: toolCallId, name: toolName, arguments: nil)
            if toolName.lowercased() == "bash", let output = runtime.output, !output.isEmpty {
                // Scan only the newly appended suffix (+256 B overlap for split URLs)
                // instead of re-running two full-buffer regexes on every chunk.
                let utf8Count = output.utf8.count
                let prevScanned = bashURLScanOffsetByToolID[toolCallId] ?? 0
                if utf8Count > prevScanned {
                    let scanStartByte = max(0, prevScanned - 256)
                    let startIdx = output.utf8.index(output.utf8.startIndex, offsetBy: scanStartByte)
                    let slice = String(output[startIdx...])
                    bashURLScanOffsetByToolID[toolCallId] = utf8Count
                    let detected = PieCoreLocalDevURLScanner.extractURLs(from: slice)
                    if !detected.isEmpty {
                        onDetectedLocalURLs?(detected)
                    }
                }
            }
            scheduleRecompose()

        case .toolExecutionEnd(let toolCallId, let toolName, let result, let isError, let durationMs, let runId):
            if let runId, !runId.isEmpty {
                activeRunId = runId
            }
            var runtime = toolRuntime[toolCallId] ?? ToolRuntime()
            runtime.status = (isError || (result?.isError ?? false)) ? .failure : .success
            runtime.endedAt = Date()
            runtime.startedAt = runtime.startedAt ?? runtime.endedAt
            if let durationMs, durationMs.isFinite, durationMs >= 0 {
                runtime.durationMs = durationMs
            }
            if let result {
                runtime.output = result.text.isEmpty ? runtime.output : result.text
                if let details = result.details, !details.isNull {
                    runtime.details = details
                }
                let resultImages = result.content.filter { $0.kind == .image }
                if !resultImages.isEmpty {
                    runtime.images = resultImages
                }
                if let truncation = result.truncation, truncation.truncated {
                    runtime.fullOutputPath = truncation.fullOutputPath
                }
            }
            toolRuntime[toolCallId] = runtime
            ensureLiveToolCall(id: toolCallId, name: toolName, arguments: nil)
            let lowerEndedTool = toolName.lowercased()
            if lowerEndedTool == "bash", let output = runtime.output, !output.isEmpty {
                let prevScanned = bashURLScanOffsetByToolID.removeValue(forKey: toolCallId) ?? 0
                let utf8Count = output.utf8.count
                if utf8Count > prevScanned {
                    let scanStartByte = max(0, prevScanned - 256)
                    let startIdx = output.utf8.index(output.utf8.startIndex, offsetBy: scanStartByte)
                    let slice = String(output[startIdx...])
                    let detected = PieCoreLocalDevURLScanner.extractURLs(from: slice)
                    if !detected.isEmpty {
                        onDetectedLocalURLs?(detected)
                    }
                }
            } else {
                bashURLScanOffsetByToolID.removeValue(forKey: toolCallId)
            }
            recomposeItems()
            if Self.fileModifyingToolNames.contains(lowerEndedTool) {
                turnMayHaveModifiedWorkspace = true
                checkExternalChangesForProjectBuffers(touchedPath: toolFilePath(for: toolCallId))
            } else if CodemodeNestedParser.isProgramTool(toolName),
                      let nested = CodemodeNestedParser.parse(details: runtime.details) {
                turnMayHaveModifiedWorkspace = true
                let mutatedPaths = nested.calls.compactMap { call -> String? in
                    guard Self.fileModifyingToolNames.contains(call.name.lowercased()) else { return nil }
                    return call.filePath
                }
                if !mutatedPaths.isEmpty {
                    checkExternalChangesForProjectBuffers(touchedPaths: mutatedPaths)
                }
                if nested.calls.contains(where: { SubagentSessionParser.isSubagentToolName($0.name) }) {
                    recomputeSubagents()
                }
            } else if lowerEndedTool == "bash" {
                turnMayHaveModifiedWorkspace = true
            }
            if SubagentSessionParser.isSubagentToolName(toolName) {
                recomputeSubagents()
            }

        case .queueUpdate(let steering, let followUp):
            queue.update(steering: steering, followUp: followUp)
            record(kind: .queue, title: PieCoreL10n.string("Queue changed"),
                   detail: PieCoreL10n.string("\(steering.count) steering, \(followUp.count) follow-up"))

        case .compactionStart(let reason):
            isCompacting = true
            liveCompaction = true
            runtime = .compacting
            record(kind: .compaction, title: PieCoreL10n.string("Compacting context"), detail: PieCoreL10n.string("Reason: \(reason)"))
            recomposeItems()

        case .compactionEnd(let reason, let result, let aborted, let errorMessage, let willRetry):
            isCompacting = false
            liveCompaction = false
            runtime = willRetry ? .working : .idle
            if let errorMessage {
                record(kind: .error, title: PieCoreL10n.string("Compaction failed"), detail: errorMessage, isError: true)
                appendNotification(ExtensionNotification(message: PieCoreL10n.string("Compaction failed: \(errorMessage)"), level: .error))
                onAgentFailed?(errorMessage)
            } else if aborted {
                record(kind: .compaction, title: PieCoreL10n.string("Compaction aborted"), detail: PieCoreL10n.string("Reason: \(reason)"))
            } else if let result {
                record(kind: .compaction, title: PieCoreL10n.string("Compacted context"),
                       detail: PieCoreL10n.string("\(PieCoreFormat.tokens(result.tokensBefore ?? 0)) → \(PieCoreFormat.tokens(result.estimatedTokensAfter ?? 0)) tokens"))
            }
            recomposeItems()
            Task { [weak self] in
                guard let self else { return }
                await self.refreshEntries()
                await self.refreshMessages()
                await self.refreshStats()
                await self.refreshState()
            }

        case .autoRetryStart(let attempt, let maxAttempts, let delayMs, let errorMessage):
            let until = Date().addingTimeInterval(Double(delayMs) / 1000)
            runtime = .retrying(attempt: attempt, maxAttempts: maxAttempts, until: until)
            retryDescription = PieCoreL10n.string("Attempt \(attempt) of \(maxAttempts) in \(PieCoreFormat.duration(Double(delayMs) / 1000))")
            record(kind: .retry, title: PieCoreL10n.string("Retrying after a transient error"),
                   detail: errorMessage?.oneLinePreview(limit: 240))
            if let errorMessage {
                appendNotification(ExtensionNotification(
                    message: PieCoreL10n.string("Retrying (\(attempt)/\(maxAttempts)): \(errorMessage.oneLinePreview(limit: 160))"),
                    level: .warning
                ))
            }

        case .autoRetryEnd(let success, let attempt, let finalError):
            retryDescription = nil
            if success {
                runtime = .working
                record(kind: .retry, title: PieCoreL10n.string("Retry succeeded"), detail: PieCoreL10n.string("Attempt \(attempt)"))
            } else {
                runtime = .idle
                isStreaming = false
                let detail = finalError ?? PieCoreL10n.string("Pi stopped retrying.")
                record(kind: .error, title: PieCoreL10n.string("Retry failed"), detail: detail, isError: true)
                appendNotification(ExtensionNotification(message: detail, level: .error))
                onAgentFailed?(detail)
            }

        case .summarizationRetryScheduled(let attempt, let maxAttempts, let delayMs, let errorMessage):
            summarizationNote = PieCoreL10n.string("Summarization retry \(attempt)/\(maxAttempts) in \(PieCoreFormat.duration(Double(delayMs) / 1000))")
            record(kind: .summarizationRetry, title: PieCoreL10n.string("Summarization retry scheduled"),
                   detail: errorMessage?.oneLinePreview(limit: 240))

        case .summarizationRetryAttemptStart(let source, let reason):
            let target = source ?? PieCoreL10n.string("summarization")
            if let reason {
                summarizationNote = PieCoreL10n.string("Retrying \(target) (\(reason))")
            } else {
                summarizationNote = PieCoreL10n.string("Retrying \(target)")
            }
            record(kind: .summarizationRetry, title: PieCoreL10n.string("Summarization retry started"),
                   detail: [source, reason].compactMap { $0 }.joined(separator: " • "))

        case .summarizationRetryFinished:
            summarizationNote = nil
            record(kind: .summarizationRetry, title: PieCoreL10n.string("Summarization retry finished"))

        case .extensionError(let extensionPath, let event, let error):
            let name = extensionPath.map { ($0 as NSString).lastPathComponent } ?? PieCoreL10n.string("extension")
            record(kind: .extensionError, title: PieCoreL10n.string("\(name) reported an error"),
                   detail: "\(event ?? PieCoreL10n.string("unknown event")): \(error)", isError: true)
            appendNotification(ExtensionNotification(
                message: "\(name): \(error.oneLinePreview(limit: 200))",
                level: .error,
                extensionPath: extensionPath
            ))

        case .extensionUIRequest(let request):
            handleExtensionRequest(request)

        case .permissionRequest(let request):
            supportsPermissions = true
            permissionMode = request.mode
            if !pendingPermissionRequests.contains(where: { $0.id == request.id }) {
                pendingPermissionRequests.append(request)
                record(
                    kind: .permission,
                    title: request.isSubagent
                        ? PieCoreL10n.string("Subagent requested permission for `\(request.toolName)`")
                        : PieCoreL10n.string("Permission requested for `\(request.toolName)`"),
                    detail: request.summary
                )
                onPermissionRequest?(request)
            }

        case .permissionModeChanged(let mode, _):
            supportsPermissions = true
            if permissionMode != mode {
                permissionMode = mode
                record(
                    kind: .permission,
                    title: PieCoreL10n.string("Permission mode switched to \(mode.title)")
                )
            }

        case .entryAppended(let entry):
            ingestAppendedEntry(entry)

        case .unknown(let type):
            protocolWarnings.append("Unhandled event type `\(type)`")
            if protocolWarnings.count > 40 { protocolWarnings.removeFirst() }
        }
    }

    // MARK: - Live streaming assembly

    private func beginLiveTurn() {
        if liveTurn == nil {
            liveTurn = LiveTurn(messageIndex: baseMessages.count, model: nil, provider: nil)
        }
    }

    private func apply(delta: AssistantDelta, usage: PiUsage?) {
        beginLiveTurn()
        guard liveTurn != nil else { return }

        // Mutate `liveTurn` strictly in-place so dictionaries and accumulated
        // strings maintain unique CoW ownership (O(1) amortized append instead of O(N^2)).
        switch delta {
        case .textStart:
            break
        case .textDelta(let index, let text):
            liveTurn?.textByIndex[index, default: ""].append(text)
        case .textEnd(let index, let content):
            if !content.isEmpty { liveTurn?.textByIndex[index] = content }
        case .thinkingStart:
            break
        case .thinkingDelta(let index, let text):
            liveTurn?.thinkingByIndex[index, default: ""].append(text)
        case .thinkingEnd(let index, let content):
            if !content.isEmpty { liveTurn?.thinkingByIndex[index] = content }
        case .toolCallStart(let index, let id, let name):
            liveTurn?.toolCallsByIndex[index] = LiveToolCall(id: id, name: name)
        case .toolCallDelta(let index, let fragment):
            liveTurn?.toolCallsByIndex[index]?.argumentJSON.append(fragment)
        case .toolCallEnd(let index, let block):
            if let id = block.toolCallId {
                let existing = liveTurn?.toolCallsByIndex[index]
                liveTurn?.toolCallsByIndex[index] = LiveToolCall(
                    id: id,
                    name: block.toolName ?? existing?.name ?? "tool",
                    argumentJSON: existing?.argumentJSON ?? ""
                )
            }
        case .other:
            break
        }

        if let usage, !usage.isEmpty {
            // Usage arrives before the authoritative message; the transcript row
            // picks it up on `message_end`, so nothing to store here.
            _ = usage
        }

        if case .idle = runtime { runtime = .working }
        if isStreaming == false { isStreaming = true }
        scheduleRecompose()
    }

    private func ensureLiveToolCall(id: String, name: String, arguments: JSONValue?) {
        beginLiveTurn()
        guard var turn = liveTurn else { return }
        if turn.toolCallsByIndex.values.contains(where: { $0.id == id }) { return }
        let nextIndex = (turn.toolCallsByIndex.keys.max() ?? -1) + 1
        turn.toolCallsByIndex[nextIndex] = LiveToolCall(id: id, name: name)
        liveTurn = turn
    }

    /// Folds an authoritative message into the transcript and clears any live
    /// rows it replaces.
    private func fold(message: PiMessage) {
        switch message.role {
        case "assistant":
            liveTurn = nil
            streamingModel = nil
            streamingStartedAt = nil
            appendIfNew(message)
        case "user":
            if let index = optimisticUserItems.firstIndex(where: { $0.text == message.textContent }) {
                optimisticUserItems.remove(at: index)
                baseMessages.append(message)
                rebuildBaseItems()
            } else {
                appendIfNew(message)
            }
            // `pi-rs` commits & materializes deferred `.jsonl` journals before
            // emitting `message_end` for the user prompt, so notifying here lets
            // the sidebar index the newly persisted chat immediately after Send.
            if !isSidecar && !isReadOnlySubagent {
                onSessionMetadataChanged?()
            }
        default:
            appendIfNew(message)
        }
    }

    private func appendIfNew(_ message: PiMessage) {
        if message.isToolResult, let id = message.toolCallId,
           baseMessages.contains(where: { $0.isToolResult && $0.toolCallId == id }) {
            rebuildBaseItems()
            return
        }
        if let last = baseMessages.last,
           last.role == message.role,
           last.timestamp == message.timestamp,
           last.textContent == message.textContent {
            rebuildBaseItems()
            return
        }
        baseMessages.append(message)
        rebuildBaseItems()
    }

    /// Merges the messages reported by `agent_end` into `baseMessages` without
    /// discarding earlier session history (`pi-rs` emits only the current run's
    /// new messages in `agent_end`, not the full conversation context).
    private func mergeAgentEndMessages(_ incoming: [PiMessage]) {
        var toolResultIndexByID: [String: Int] = [:]
        var byIdentity: [TranscriptMessageIdentity: [Int]] = [:]
        var withoutTimestamp: [JSONValue: [Int]] = [:]
        for index in baseMessages.indices.reversed() {
            let existing = baseMessages[index]
            if existing.isToolResult, let toolCallId = existing.toolCallId {
                toolResultIndexByID[toolCallId] = index
            } else if existing.timestamp != nil {
                let key = TranscriptMessageIdentity(
                    role: existing.role,
                    timestamp: existing.timestamp,
                    text: existing.textContent
                )
                byIdentity[key, default: []].append(index)
            } else {
                withoutTimestamp[existing.raw, default: []].append(index)
            }
        }

        for message in incoming {
            let matchedIndex: Int?
            if message.isToolResult, let toolCallId = message.toolCallId {
                matchedIndex = toolResultIndexByID[toolCallId]
            } else if message.timestamp != nil {
                let key = TranscriptMessageIdentity(
                    role: message.role,
                    timestamp: message.timestamp,
                    text: message.textContent
                )
                matchedIndex = byIdentity[key]?.popLast()
            } else {
                matchedIndex = withoutTimestamp[message.raw]?.popLast()
            }

            if let matchedIndex {
                baseMessages[matchedIndex] = message
            } else {
                baseMessages.append(message)
            }
        }
        dropSatisfiedOptimisticItems()
        rebuildBaseItems()
    }

    /// Ingests an unsolicited `entry_appended` event without allowing `lastEntryId`
    /// or `leafId` to leap over unfetched ancestors (such as intervening agent-origin
    /// entries or a still-running initial local history load).
    private func ingestAppendedEntry(_ entry: PiSessionEntry) {
        let alreadyHasEntry = entries.contains(where: { $0.id == entry.id })
        if alreadyHasEntry && lastEntryId == entry.id {
            leafId = entry.id
            return
        }
        if !alreadyHasEntry {
            entries.append(entry)
        }

        // While the initial local JSONL history load is still in flight, buffer
        // unsolicited `entry_appended` records so `beginLocalHistoryLoad()` merges
        // them in one pass instead of triggering premature 5MB `get_entries` gap
        // repairs or repeated main-thread `recomputeSubagents()` scans.
        if isLoadingTranscriptHistory {
            return
        }

        let parentPresent: Bool
        if let parentId = entry.parentId {
            parentPresent = entries.contains(where: { $0.id == parentId })
        } else {
            parentPresent = true
        }

        let contiguousWithCursor: Bool
        if let parentId = entry.parentId {
            contiguousWithCursor = parentPresent && lastEntryId == parentId
        } else {
            contiguousWithCursor = lastEntryId == nil
        }

        if contiguousWithCursor {
            lastEntryId = entry.id
            leafId = entry.id
        } else if parentPresent,
                  TranscriptBuilder.hasCompleteActiveBranch(entries: entries, leafId: entry.id) {
            leafId = entry.id
            scheduleEntriesGapRepair()
        } else {
            scheduleEntriesGapRepair()
        }

        if entry.type == "custom_message" {
            rebuildBaseItems()
        } else if entry.type == "message" || entry.type == "custom" {
            recomputeSubagents()
        }
    }

    private func scheduleEntriesGapRepair() {
        if entriesRefreshTask != nil {
            needsAnotherEntriesRefresh = true
        }
        guard connection.isConnected, client != nil, entriesGapRepairTask == nil else { return }
        let generation = entriesRefreshGeneration
        entriesGapRepairTask = Task { [weak self] in
            defer {
                if let self, self.entriesRefreshGeneration == generation {
                    self.entriesGapRepairTask = nil
                }
            }
            guard let self, self.entriesRefreshGeneration == generation else { return }
            await self.refreshEntries()
        }
    }

    // MARK: - Extension UI requests

    private func handleExtensionRequest(_ request: ExtensionUIRequest) {
        switch request.method {
        case .select, .confirm, .input, .editor:
            var dialog = ExtensionDialog(id: request.id, request: request)
            dialog.draftText = request.prefill ?? ""
            if request.method == .select, let first = request.options.first {
                dialog.selection = first
            }
            if let last = dialogs.last { dialog.queuedBehind = last.id }
            dialogs.append(dialog)
            if let seconds = request.timeoutSeconds, seconds > 0 {
                scheduleDialogTimeout(id: request.id, seconds: seconds)
            }
            onExtensionDialog?(dialog)
            record(kind: .extensionRequest,
                   title: PieCoreL10n.string("\(dialog.title) requested by an extension"),
                   detail: request.timeoutSeconds.map { PieCoreL10n.string("Pi will resolve this itself after \(PieCoreFormat.duration($0)) if nobody answers.") })

        case .notify:
            let level = ExtensionNotification.Level(rawValue: request.notifyType ?? "info") ?? .info
            let message = request.message ?? request.text ?? ""
            guard !message.isEmpty else { break }
            appendNotification(ExtensionNotification(message: message, level: level))
            record(kind: .notify, title: message.oneLinePreview(limit: 160))

        case .setStatus:
            guard let key = request.statusKey else { break }
            if let text = request.statusText, !text.isEmpty {
                extensionStatuses[key] = text
            } else {
                extensionStatuses.removeValue(forKey: key)
            }

        case .setWidget:
            guard let key = request.widgetKey else { break }
            let placement = WidgetPlacement(rawValue: request.widgetPlacement ?? "") ?? .aboveEditor
            let lines = request.widgetLines ?? []
            if lines.isEmpty || lines.allSatisfy({ $0.trimmingCharacters(in: .whitespaces).isEmpty }) {
                extensionWidgets[placement]?.removeValue(forKey: key)
            } else {
                var byKey = extensionWidgets[placement] ?? [:]
                byKey[key] = lines
                extensionWidgets[placement] = byKey
            }

        case .setTitle:
            windowTitle = request.title

        case .setEditorText:
            composerPrefill = request.text

        case .unsupported(let name):
            if !compatibilityNotices.contains(where: { $0.surface == name }) {
                compatibilityNotices.append(ExtensionCompatibilityNotice(
                    surface: name,
                    detail: PieCoreL10n.string("Pi sent an extension UI request PiCode does not render yet. The extension keeps running; this request was ignored.")
                ))
            }
            record(kind: .extensionError, title: PieCoreL10n.string("Unsupported extension request `\(name)`"),
                   detail: PieCoreL10n.string("Ignored. Pi's TUI may support this surface."), isError: false)
        }
    }

    // MARK: - Transcript composition

    @ObservationIgnored private var transcriptMessageOffset = 0

    private func rebuildBaseItems() {
        baseRebuildGeneration &+= 1
        let activeBranch = TranscriptBuilder.activeBranchEntries(entries: entries, leafId: leafId)
        let nextBranchNav = Self.computeUserBranchNavigation(entries: entries, activeBranch: activeBranch)
        if userBranchNavigationByEntryId != nextBranchNav {
            userBranchNavigationByEntryId = nextBranchNav
        }
        let projected = TranscriptHistory.messagesWithEntryIDs(activeBranch: activeBranch, context: baseMessages)
        let history = projected.messages
        transcriptMessageOffset = history.count - baseMessages.count
        let userIds = Self.visibleUserEntryIDs(messages: history, activeBranch: activeBranch, forkPoints: forkPoints)
        var built = TranscriptBuilder.items(
            messages: history,
            userEntryIds: userIds,
            messageEntryIds: projected.entryIds,
            entryRunID: entryRunID,
            toolStartTimes: toolStartTimesByCallID
        )
        applyToolRuntime(to: &built)
        transcript.updateBaseItems(
            built,
            optimisticUserItems: optimisticUserItems,
            liveItems: composedLiveItems(),
            isStreaming: isStreaming
        )
        // File changes are derived from the durable items' arguments, so they
        // change exactly when `baseItems` does — not on every live delta. Kept out
        // of `recomposeItems` so the streaming hot path does not re-aggregate the
        // whole session for a value that cannot have moved.
        recentFileChanges = aggregateFileChanges()
        recomputeSessionTurnSnapshots()
        recomputeSubagents()
    }

    /// Runs `rebuildBaseItems` off `@MainActor` for non-trivial sessions and skips
    /// redundant transcript/WebView notifications when the rebuilt items match the
    /// items already on screen (e.g., after `beginLocalHistoryLoad` on cold open).
    private func rebuildBaseItemsOffMainIfLarge(forceUpdateOnIdenticalItems: Bool = false) async {
        let workSize = entries.count + baseMessages.count
        guard workSize > 32 else {
            rebuildBaseItems()
            return
        }
        baseRebuildGeneration &+= 1
        let generation = baseRebuildGeneration
        let snapshotEntries = entries
        let snapshotLeafId = leafId
        let snapshotBaseMessages = baseMessages
        let snapshotForkPoints = forkPoints
        let snapshotSessionFile = sessionFile
        let snapshotEntryRunID = entryRunID
        let snapshotToolStartTimes = toolStartTimesByCallID
        let isSubagent = isReadOnlySubagent

        let prepared = await Task.detached(priority: .userInitiated) {
            let activeBranch = TranscriptBuilder.activeBranchEntries(entries: snapshotEntries, leafId: snapshotLeafId)
            let branchNavigation = PiSessionController.computeUserBranchNavigation(
                entries: snapshotEntries,
                activeBranch: activeBranch
            )
            let projected = TranscriptHistory.messagesWithEntryIDs(activeBranch: activeBranch, context: snapshotBaseMessages)
            let history = projected.messages
            let offset = history.count - snapshotBaseMessages.count
            let userIds = PiSessionController.visibleUserEntryIDs(
                messages: history,
                activeBranch: activeBranch,
                forkPoints: snapshotForkPoints
            )
            let built = TranscriptBuilder.items(
                messages: history,
                userEntryIds: userIds,
                messageEntryIds: projected.entryIds,
                entryRunID: snapshotEntryRunID,
                toolStartTimes: snapshotToolStartTimes
            )
            let fileChanges = PiSessionController.aggregateFileChanges(from: built)
            let subagents = isSubagent
                ? [:]
                : SubagentSessionParser.extractSessions(
                    from: snapshotEntries,
                    parentSessionFile: snapshotSessionFile,
                    fallbackItems: built
                )
            return (
                messageOffset: offset,
                items: built,
                fileChanges: fileChanges,
                subagents: subagents,
                branchNavigation: branchNavigation
            )
        }.value

        guard !Task.isCancelled, self.baseRebuildGeneration == generation else { return }
        self.transcriptMessageOffset = prepared.messageOffset
        if self.userBranchNavigationByEntryId != prepared.branchNavigation {
            self.userBranchNavigationByEntryId = prepared.branchNavigation
        }
        var built = prepared.items
        self.applyToolRuntime(to: &built)

        if !forceUpdateOnIdenticalItems && !self.transcript.allBaseItems.isEmpty && built == self.transcript.allBaseItems {
            if self.recentFileChanges != prepared.fileChanges {
                self.recentFileChanges = prepared.fileChanges
            }
            if !isSubagent, prepared.subagents != self.subagentsByID {
                self.subagentsByID = prepared.subagents
                self.onSubagentRegistryUpdated?()
            }
            return
        }

        self.transcript.updateBaseItems(
            built,
            optimisticUserItems: self.optimisticUserItems,
            liveItems: self.composedLiveItems(),
            isStreaming: self.isStreaming
        )
        if self.recentFileChanges != prepared.fileChanges {
            self.recentFileChanges = prepared.fileChanges
        }
        recomputeSessionTurnSnapshots()
        if !isSubagent, prepared.subagents != self.subagentsByID {
            self.subagentsByID = prepared.subagents
            self.onSubagentRegistryUpdated?()
        }
    }

    private func recomputeSubagents() {
        guard !isReadOnlySubagent else { return }
        let sourceItems = transcript.allBaseItems.isEmpty ? items : transcript.allBaseItems
        let next = SubagentSessionParser.extractSessions(
            from: entries,
            parentSessionFile: sessionFile,
            fallbackItems: sourceItems
        )
        if next != subagentsByID {
            subagentsByID = next
            onSubagentRegistryUpdated?()
        }
    }

    public func loadEarlierTranscript() {
        transcript.loadEarlierTranscript(
            optimisticUserItems: optimisticUserItems,
            liveItems: composedLiveItems(),
            isStreaming: isStreaming
        )
    }

    private func beginLocalHistoryLoad() {
        guard harness.id == .pi else { return }
        guard let path = sessionFile, localHistoryFile != path else { return }
        localHistoryTask?.cancel()
        localHistoryFile = path
        isLoadingTranscriptHistory = true
        let snapshotBaseMessages = baseMessages
        let snapshotForkPoints = forkPoints
        let isSubagent = isReadOnlySubagent
        localHistoryTask = Task { [weak self] in
            guard let self else { return }
            defer { self.isLoadingTranscriptHistory = false }
            let decoded = await PiSessionJSONLDecoder.readEntriesAndRuns(at: path)
            // Decode entries, reconstruct active branch messages, build transcript
            // items, aggregate file changes, and scan subagents completely off the
            // main actor so opening huge sessions never blocks UI responsiveness.
            let prepared = await Task.detached(priority: .userInitiated) {
                let loaded = decoded.entries.map(PiSessionEntry.init(json:))
                let loadedRuns = decoded.runs
                guard !loaded.isEmpty else {
                    return (
                        entries: [PiSessionEntry](),
                        runs: [PiSessionRun](),
                        leafId: String?.none,
                        messageOffset: 0,
                        items: [TranscriptItem](),
                        fileChanges: [FileChange](),
                        subagents: [String: SubagentSessionSummary](),
                        lastModel: (provider: String, modelId: String)?.none,
                        lastThinkingLevel: String?.none
                    )
                }
                let indexedRuns = PiSessionController.indexRuns(loadedRuns)
                let leaf = loaded.last?.id
                let activeBranch = TranscriptBuilder.activeBranchEntries(entries: loaded, leafId: leaf)
                var lastModel: (provider: String, modelId: String)?
                var lastThinkingLevel: String?
                for entry in activeBranch.reversed() {
                    if lastModel == nil {
                        if entry.type == "model_change",
                           let provider = entry.provider, !provider.isEmpty,
                           let modelId = entry.modelId, !modelId.isEmpty {
                            lastModel = (provider: provider, modelId: modelId)
                        } else if entry.type == "message",
                                  entry.message?.isAssistant == true,
                                  let provider = entry.message?.provider, !provider.isEmpty,
                                  let modelId = entry.message?.model, !modelId.isEmpty {
                            lastModel = (provider: provider, modelId: modelId)
                        }
                    }
                    if lastThinkingLevel == nil,
                       entry.type == "thinking_level_change",
                       let level = entry.thinkingLevel, !level.isEmpty {
                        lastThinkingLevel = level
                    }
                    if lastModel != nil && lastThinkingLevel != nil { break }
                }
                let projected = TranscriptHistory.messagesWithEntryIDs(activeBranch: activeBranch, context: snapshotBaseMessages)
                let history = projected.messages
                let offset = history.count - snapshotBaseMessages.count
                let userIds = PiSessionController.visibleUserEntryIDs(
                    messages: history,
                    activeBranch: activeBranch,
                    forkPoints: snapshotForkPoints
                )
                let built = TranscriptBuilder.items(
                    messages: history,
                    userEntryIds: userIds,
                    messageEntryIds: projected.entryIds,
                    entryRunID: indexedRuns.entryRunID,
                    toolStartTimes: indexedRuns.toolStartTimes
                )
                let fileChanges = PiSessionController.aggregateFileChanges(from: built)
                let subagents = isSubagent
                    ? [:]
                    : SubagentSessionParser.extractSessions(
                        from: loaded,
                        parentSessionFile: path,
                        fallbackItems: built
                    )
                return (
                    entries: loaded,
                    runs: loadedRuns,
                    leafId: leaf,
                    messageOffset: offset,
                    items: built,
                    fileChanges: fileChanges,
                    subagents: subagents,
                    lastModel: lastModel,
                    lastThinkingLevel: lastThinkingLevel
                )
            }.value
            guard !Task.isCancelled, !prepared.entries.isEmpty, self.sessionFile == path else {
                self.localHistoryFile = nil
                return
            }
            // Pre-seed composer model & thinking level from the local JSONL while
            // `pi --mode rpc` is still booting, unless authoritative `get_state` has already arrived.
            if self.state == nil, (prepared.lastModel != nil || prepared.lastThinkingLevel != nil) {
                var seeded = PiSessionState(json: nil)
                if let lastModel = prepared.lastModel {
                    let qualified = "\(lastModel.provider)/\(lastModel.modelId)"
                    if let cached = self.resolveWarmModel(qualifiedOrRawID: qualified) {
                        seeded.model = cached
                        if !cached.thinkingEfforts.isEmpty, self.thinkingLevels.isEmpty {
                            self.thinkingLevels = cached.thinkingEfforts
                        }
                    } else {
                        seeded.model = PiModel(json: .object([
                            "id": .string(lastModel.modelId),
                            "provider": .string(lastModel.provider),
                            "name": .string(lastModel.modelId)
                        ]))
                    }
                }
                seeded.thinkingLevel = prepared.lastThinkingLevel
                seeded.supportsPermissions = self.supportsPermissions
                seeded.permissionMode = self.supportsPermissions ? self.permissionMode : nil
                self.state = seeded
            }
            if !prepared.runs.isEmpty {
                self.mergeSessionRuns(prepared.runs)
            }
            let diskIDs = Set(prepared.entries.map(\.id))
            let liveTail = self.entries.filter { !diskIDs.contains($0.id) }
            var mergedEntries = prepared.entries
            mergedEntries.append(contentsOf: liveTail)
            self.entries = mergedEntries

            var resolvedCursor = prepared.leafId
            var resolvedLeafId = prepared.leafId
            var hasUnlinkedLiveTail = false
            for liveEntry in liveTail {
                if liveEntry.parentId == resolvedCursor {
                    resolvedCursor = liveEntry.id
                    resolvedLeafId = liveEntry.id
                } else {
                    hasUnlinkedLiveTail = true
                }
            }
            self.leafId = resolvedLeafId
            self.lastEntryId = resolvedCursor

            let stateChangedDuringLoad = !liveTail.isEmpty
                || self.baseMessages != snapshotBaseMessages
                || self.forkPoints != snapshotForkPoints
            if stateChangedDuringLoad {
                self.rebuildBaseItems()
            } else {
                self.transcriptMessageOffset = prepared.messageOffset
                var built = prepared.items
                self.applyToolRuntime(to: &built)
                self.transcript.updateBaseItems(
                    built,
                    optimisticUserItems: self.optimisticUserItems,
                    liveItems: self.composedLiveItems(),
                    isStreaming: self.isStreaming
                )
                self.recentFileChanges = prepared.fileChanges
                self.recomputeSessionTurnSnapshots()
                if !isSubagent, prepared.subagents != self.subagentsByID {
                    self.subagentsByID = prepared.subagents
                    self.onSubagentRegistryUpdated?()
                }
            }
            if hasUnlinkedLiveTail {
                self.scheduleEntriesGapRepair()
            }
        }
    }

    private func composedLiveItems() -> [TranscriptItem] {
        var live = liveItems()
        applyToolRuntime(to: &live)
        return live
    }

    private func recomposeItems() {
        // An immediate recompose satisfies any coalesced flush that is waiting.
        pendingRecompose = false
        transcript.recompose(
            optimisticUserItems: optimisticUserItems,
            liveItems: composedLiveItems(),
            isStreaming: isStreaming
        )
    }

    /// Re-projects the active turn without rebuilding durable items.
    private func recomputeRows() {
        transcript.updateStreaming(isStreaming)
    }

    /// Marks the transcript dirty and arranges one recompose on the next frame.
    /// Extra calls inside the same frame join the flush that is already scheduled
    /// instead of starting their own, so a burst of tokens costs one recompose.
    private func scheduleRecompose() {
        pendingRecompose = true
        guard recomposeTask == nil else { return }
        recomposeTask = Task { [weak self] in
            // Coalesce high-frequency streaming deltas to ~30 Hz (33ms) so the
            // WebView transcript receives smooth incremental block patches without
            // excessive main-thread churn.
            try? await Task.sleep(nanoseconds: 33_000_000)
            guard let self else { return }
            self.recomposeTask = nil
            guard self.pendingRecompose else { return }
            self.pendingRecompose = false
            self.recomposeItems()
        }
    }

    private func applyToolRuntime(to items: inout [TranscriptItem]) {
        guard !toolRuntime.isEmpty else { return }
        for index in items.indices {
            guard let id = items[index].toolCallId, let runtime = toolRuntime[id] else { continue }
            items[index].toolStatus = runtime.status
            if let output = runtime.output, !output.isEmpty { items[index].toolOutput = output }
            items[index].toolStartedAt = runtime.startedAt
            items[index].toolEndedAt = runtime.endedAt
            if let durationMs = runtime.durationMs { items[index].toolDurationMs = durationMs }
            if let details = runtime.details { items[index].toolDetails = details }
            if !runtime.images.isEmpty { items[index].images = runtime.images }
            if let path = runtime.fullOutputPath { items[index].fullOutputPath = path }
            if items[index].toolArguments == nil, let arguments = runtime.arguments {
                items[index].toolArguments = arguments
            }
        }
    }

    /// Rows assembled from streaming deltas. The assistant message index is
    /// predicted so ids match the durable rows `message_end` produces and SwiftUI
    /// keeps row identity across the handoff (no scroll jump, no flicker).
    private func liveItems() -> [TranscriptItem] {
        var result: [TranscriptItem] = []

        if liveCompaction {
            var item = TranscriptItem(id: "live-compaction", kind: .compaction)
            item.text = "Compacting conversation context…"
            item.isStreaming = true
            result.append(item)
        }

        if let turn = liveTurn {
            for (index, text) in turn.thinkingByIndex.sorted(by: { $0.key < $1.key }) where !text.isEmpty {
                var item = TranscriptItem(id: "msg-\(turn.messageIndex + transcriptMessageOffset)-thinking-\(index)", kind: .thinking)
                item.text = text
                item.isStreaming = true
                item.timestamp = streamingStartedAt
                item.runId = activeRunId
                item.modelName = turn.model
                item.provider = turn.provider
                result.append(item)
            }

            for (index, text) in turn.textByIndex.sorted(by: { $0.key < $1.key }) where !text.isEmpty {
                var item = TranscriptItem(id: "msg-\(turn.messageIndex + transcriptMessageOffset)-assistant-\(index)", kind: .assistant)
                item.text = text
                item.isStreaming = true
                item.timestamp = streamingStartedAt
                item.runId = activeRunId
                item.modelName = turn.model
                item.provider = turn.provider
                result.append(item)
            }

            for (_, call) in turn.toolCallsByIndex.sorted(by: { $0.key < $1.key }) {
                var item = TranscriptItem(id: "tool-\(call.id)", kind: .toolCall)
                item.text = call.name
                item.runId = activeRunId
                item.toolCallId = call.id
                item.toolName = call.name
                item.toolArguments = toolRuntime[call.id]?.arguments ?? decodeArguments(id: call.id, text: call.argumentJSON)
                item.toolStatus = toolRuntime[call.id]?.status ?? .pending
                item.toolStartedAt = toolRuntime[call.id]?.startedAt
                item.isStreaming = !(item.toolStatus.isTerminal)
                result.append(item)
            }
        } else if !decodedToolArgCache.isEmpty {
            decodedToolArgCache.removeAll(keepingCapacity: true)
        }

        for runtime in bashRuntime.values.sorted(by: { $0.id < $1.id }) {
            var item = TranscriptItem(id: runtime.id, kind: .toolCall)
            item.text = runtime.command
            item.toolCallId = runtime.id
            item.toolName = "bash"
            item.toolArguments = .object(["command": .string(runtime.command)])
            item.toolOutput = runtime.output
            item.toolStatus = runtime.finished ? (runtime.isError ? .failure : .success) : .running
            item.isStreaming = !runtime.finished
            result.append(item)
        }

        return result
    }

    private func decodeArguments(id: String, text: String) -> JSONValue? {
        let count = text.utf8.count
        guard count > 0 else { return nil }
        if let cached = decodedToolArgCache[id], cached.utf8Count == count {
            return cached.value
        }
        // Skip doomed JSONDecoder attempts while streaming incomplete JSON chunks.
        guard let last = text.last(where: { !$0.isWhitespace }),
              last == "}" || last == "]" else {
            return decodedToolArgCache[id]?.value
        }
        let decoded: JSONValue? = try? JSONCoding.decode(Data(text.utf8))
        decodedToolArgCache[id] = (utf8Count: count, value: decoded)
        return decoded
    }

    private func aggregateFileChanges() -> [FileChange] {
        Self.aggregateFileChanges(from: transcript.allBaseItems)
    }

    public nonisolated static func aggregateFileChanges(from items: [TranscriptItem]) -> [FileChange] {
        var order: [String: Int] = [:]
        var result: [FileChange] = []
        for item in items {
            for change in item.fileChanges {
                if let index = order[change.path] {
                    result[index] = change
                } else {
                    order[change.path] = result.count
                    result.append(change)
                }
            }
        }
        return result
    }

    // MARK: - Activity log

    private func record(kind: ActivityEntry.Kind,
                        title: String,
                        detail: String? = nil,
                        isError: Bool = false) {
        activity.append(ActivityEntry(kind: kind, title: title, detail: detail, isError: isError))
        if activity.count > activityLimit {
            activity.removeFirst(activity.count - activityLimit)
        }
        if isError {
            lastError = detail ?? title
        }
    }

    // MARK: - Reset

    /// Clears everything that belongs to the previous session so a new, cloned,
    /// forked, or switched session cannot inherit stale rows.
    private func resetSessionState() {
        baseRebuildGeneration &+= 1
        transcriptMessageOffset = 0
        baseMessages = []
        transcript.reset()
        PiSessionRenderHooks.onTranscriptReset?(ObjectIdentifier(self))
        localHistoryTask?.cancel()
        localHistoryTask = nil
        localHistoryFile = nil
        entriesRefreshGeneration += 1
        entriesRefreshTask?.cancel()
        entriesRefreshTask = nil
        entriesGapRepairTask?.cancel()
        entriesGapRepairTask = nil
        needsAnotherEntriesRefresh = false
        isLoadingEntries = false
        optimisticUserItems = []
        toolRuntime.removeAll()
        bashRuntime.removeAll()
        liveTurn = nil
        liveCompaction = false
        entries = []
        leafId = nil
        userBranchNavigationByEntryId = [:]
        runsByID = [:]
        entryRunID = [:]
        toolStartTimesByCallID = [:]
        activeRunId = nil
        lastSettledRunCursor = nil
        lastEntryId = nil
        stats = nil
        sessionInspect = nil
        isLoadingSessionInspect = false
        sessionInspectError = nil
        isSessionInspectUnsupported = false
        sessionInspectUpdatedAt = nil
        lastSessionInspectKey = nil
        cachedSessionInfoSnapshot = nil
        cachedSessionInfoSignature = nil
        sessionInfoExpandedPromptSections = ["preamble"]
        forkPoints = []
        queue = QueueSnapshot()
        lastAssistantText = nil
        beginRunLifecycleTransition()
        isStreaming = false
        isCompacting = false
        isSubmittingPrompt = false
        isSuspending = false
        submissionAbortRequested = false
        submissionPromptDispatched = false
        submissionOptimisticBody = nil
        submissionOriginalUserText = nil
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        hasReceivedAgentStartForCurrentRun = false
        streamingModel = nil
        streamingStartedAt = nil
        currentTurnStartedAt = nil
        lastTurnDuration = nil
        retryDescription = nil
        summarizationNote = nil
        extensionWidgets = [:]
        extensionStatuses = [:]
        titleTask?.cancel()
        titleTask = nil
        titleGenerationStarted = false
        for task in dialogTimeouts.values { task.cancel() }
        dialogTimeouts = [:]
        dialogs = []
        pendingPermissionRequests = []
        runtime = .idle
        recentFileChanges = []
        reviewAnnotations = []
        lastConsumedAnnotationsSnapshot = nil
        pendingSidecarContext = nil
        didInjectSidecarContext = false
        storedAttention = .none
        subagentsByID = [:]
    }

    /// Clears active-branch message state when `navigate_tree` checks out another
    /// node inside the *same* session, while preserving `entries` and `lastEntryId`
    /// so sibling branch metadata and O(1) incremental `get_entries(since:)` stay hot.
    public func applyInSessionCheckoutReset(newLeafId: String) {
        baseRebuildGeneration &+= 1
        transcriptMessageOffset = 0
        baseMessages = []
        PiSessionRenderHooks.onCheckoutReset?(ObjectIdentifier(self))
        optimisticUserItems = []
        liveTurn = nil
        liveCompaction = false
        lastAssistantText = nil
        beginRunLifecycleTransition()
        isStreaming = false
        isCompacting = false
        isSubmittingPrompt = false
        isSuspending = false
        submissionAbortRequested = false
        submissionPromptDispatched = false
        submissionOptimisticBody = nil
        submissionOriginalUserText = nil
        pendingSuspendRequested = false
        pendingSuspendReason = nil
        hasReceivedAgentStartForCurrentRun = false
        streamingModel = nil
        streamingStartedAt = nil
        currentTurnStartedAt = nil
        lastTurnDuration = nil
        retryDescription = nil
        summarizationNote = nil
        leafId = newLeafId
    }

    // MARK: - Presentation helpers

    /// Only true while Pi says a request is in flight; used by the composer to
    /// decide between Send and Queue.
    public var canSendImmediately: Bool { runtime.canAcceptPrompt }

    public var resolvedContextWindow: Int? {
        if let window = model?.contextWindow, window > 0 { return window }
        if let active = model,
           let catalog = availableModels.first(where: { $0.qualifiedID == active.qualifiedID }),
           let window = catalog.contextWindow, window > 0 {
            return window
        }
        return nil
    }

    public var contextBudgetSnapshot: ContextBudgetSnapshot? {
        ContextBudgetSnapshot.resolve(
            stats: stats,
            modelContextWindow: resolvedContextWindow
        )
    }

    public var sessionInfoSnapshot: SessionInfoSnapshot {
        SessionInfoSnapshot.build(
            inspect: sessionInspect,
            state: state,
            stats: stats,
            budget: contextBudgetSnapshot,
            commands: commands,
            items: items,
            subagents: Array(subagentsByID.values),
            projectPath: projectPath,
            fallbackSessionId: sessionId,
            fallbackSessionFile: sessionFile,
            fallbackSessionName: sessionName,
            modelDisplayName: model?.displayName,
            permissionMode: supportsPermissions ? permissionMode : state?.permissionMode,
            permissionRules: supportsPermissions ? permissionRules : state?.permissionRules
        )
    }

    public var hasPendingWork: Bool { isStreaming || isCompacting || runtime.isBusy || isSubmittingPrompt }
}

#if DEBUG
public extension PiSessionController {
    /// Clears process-wide warm metadata caches for deterministic unit tests.
    static func debugResetWarmMetadataCache() {
        warmModelsByHarness.removeAll()
        warmSupportsPermissionsByHarness.removeAll()
        warmPermissionModeByHarness.removeAll()
        warmCommandsByHarness.removeAll()
    }

    /// Attaches a mock runtime for unit tests without spawning a child process.
    func debugAttachMockRuntime(_ runtime: any AgentRuntime) {
        self.client = runtime
        self.connection = .connected
        self.runtime = .idle
    }

    /// Drives the production event handler directly in unit tests.
    func debugHandleEvent(_ event: PiEvent, raw: JSONValue = .null) {
        handle(event: event, raw: raw)
    }

    /// Awaits any in-flight `beginLocalHistoryLoad()` task so tests can assert
    /// deterministic post-load state.
    func debugWaitForLocalHistoryLoad() async {
        await localHistoryTask?.value
    }

    /// Exposes the incremental `get_entries(since:)` cursor for regression tests.
    var debugLastEntryId: String? { lastEntryId }

    /// Seeds `entries`, `leafId`, and `lastEntryId` directly to test self-healing
    /// refresh behavior on corrupted/gapped entry caches.
    func debugSeedEntries(_ seededEntries: [PiSessionEntry], leafId: String?, lastEntryId: String?) {
        self.entries = seededEntries
        self.leafId = leafId
        self.lastEntryId = lastEntryId
        rebuildBaseItems()
    }

    /// Grows the last reply as a stream would, through the same recompose path a
    /// live delta takes. Used by the streaming benchmark only.
    func debugGrowLastAssistant(by chunk: String) {
        transcript.debugGrowLastAssistant(
            by: chunk,
            optimisticUserItems: optimisticUserItems,
            liveItems: composedLiveItems(),
            isStreaming: isStreaming
        )
    }

    /// Times the model half of a transcript update — what a message boundary
    /// (`rebuildBaseItems`) and a streaming flush (`recomposeItems`) cost
    /// before SwiftUI sees anything. Used by the streaming benchmark only.
    func debugTimeModelPipeline(repeats: Int = 10) -> String {
        func time(_ body: () -> Void) -> Double {
            let start = ProcessInfo.processInfo.systemUptime
            for _ in 0..<repeats { body() }
            return (ProcessInfo.processInfo.systemUptime - start) * 1000 / Double(repeats)
        }
        let rebuild = time { rebuildBaseItems() }
        let recompose = time { recomposeItems() }
        let rows = time { recomputeRows() }
        return String(format: "messages %d items %d visible %d turns %d entries %d  rebuildBaseItems %.2fms  recomposeItems %.2fms  recomputeRows %.2fms",
                      baseMessages.count, transcript.allBaseItems.count, items.count, turns.count, renderEntries.count, rebuild, recompose, rows)
    }
}
#endif
