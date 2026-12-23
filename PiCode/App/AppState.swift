//
//  AppState.swift
//  PiCode
//
//  Root application state: Pi discovery, the project/session index, open
//  session controllers, and window-level presentation flags.
//
//  PiCode keeps Pi as the runtime. This object never writes Pi configuration; it
//  reads Pi's session directory and hands each open session to exactly one
//  `PiSessionController`.
//

import AppKit
import Foundation
import Observation
import PieCore
import SwiftUI
import UniformTypeIdentifiers

/// Intercepted open request for a legacy v3 session that `pi-rs` cannot resume.
struct LegacyV3Notice: Identifiable, Equatable {
    var session: SessionRef
    var id: String { session.controllerKey }
}

@Observable
@MainActor
final class AppState {
    enum LaunchPhase: Equatable {
        case starting
        case needsPi(detail: String?)
        case ready

        var isReady: Bool { self == .ready }
    }

    // MARK: - Dependencies

    let preferences: PreferencesStore
    let drafts: DraftStore
    /// App-wide shared editor buffers keyed by canonical absolute file path.
    let sharedDocuments = SharedDocumentStore(maxEditableBytes: 2 * 1024 * 1024)
    /// Independent per-session interactive PTY shells (never pruned with RPC controllers).
    let terminalSessions = TerminalSessionManager()
    /// Independent per-session keep-alive embedded browser tabs (`WKWebView`).
    let browserSessions = BrowserSessionManager()
    /// Native Apple Speech offline voice dictation controller shared across all editors.
    let speechDictation = SpeechDictationController()
    /// Focused domain coordinators owned by `AppState`.
    let inspector = InspectorCoordinator()
    let sidecar: SidecarCoordinator
    let browser: BrowserCoordinator
    let subagents = SubagentCoordinator()
    /// Tab ID currently popped out into the standalone `BrowserWindowScene`, or `nil` when docked.
    var poppedOutBrowserTabID: UUID? {
        get { browser.poppedOutTabID }
        set { browser.poppedOutTabID = newValue }
    }
    /// Whether the popped-out standalone Browser window floats above other windows.
    var isBrowserAlwaysOnTop: Bool {
        get { preferences.browserAlwaysOnTop }
        set {
            preferences.browserAlwaysOnTop = newValue
            preferences.persist()
        }
    }
    /// Bundle-guarded macOS system notification delivery service.
    let systemNotifications = SystemNotificationService()
    /// Persistent registry of paired remote `pi-daemon` hosts and live supervisors.
    let remoteHosts: RemoteHostStore
    /// Shared observable snapshot of remote hosts' workspaces, sessions, and approvals.
    let remoteCatalog = RemoteHostsCatalog()
    /// Bridge controlling this Mac's local `pi-daemon` Remote Gateway & multi-device pairing.
    let localDaemon = LocalDaemonBridge()
    /// Single-channel scene router for main, standalone Settings, and popped-out Sidecar windows.
    let sceneRouter: AppSceneRouter
    /// Persisted per-main-session Sidecar bindings (`mainKey -> SidecarBinding`).
    let sidecarStore: SidecarSessionStore
    /// Tracks active Tier 1 structured editors and Tier 2 readable text surfaces
    /// for universal selection capture across Diff, Editor, Transcript, Tools, and Terminal.
    let annotationSurfaces = AnnotationSurfaceRegistry()
    /// Controller key from a notification click received before launch finished.
    private var pendingNotificationControllerKey: String?
    /// Detects and remembers every coding-agent harness on this Mac.
    let harnesses = HarnessRegistry()
    /// Runs user-initiated harness installs and streams their output.
    let installs = HarnessInstallService()
    /// Newest published versions of the installed harnesses.
    let harnessUpdates = HarnessUpdateChecker()
    /// Checks GitHub Releases for a newer PiCode and installs it in place.
    let updater = AppUpdater()
    /// Harnesses with an app-owned update in flight. Updates run in tasks owned
    /// by `AppState`, not by a view, so leaving Settings never interrupts them.
    var updatingHarnesses: Set<HarnessID> = []
    /// When each provider's model list was last fetched from its endpoint, this launch.
    var providerModelRefreshes: [String: Date] = [:]
    var providersRefreshing: Set<String> = []
    var updateTasks: [HarnessID: Task<Void, Never>] = [:]
    private let index: SessionIndex
    /// Fast, rebuildable cache of the session list. The sidebar reads it at
    /// launch so chats appear before the disk scan finishes.
    private let catalog: SessionCatalogDatabase

    // MARK: - Launch

    private(set) var phase: LaunchPhase = .starting
    /// The harness new sessions use and whose version the UI reports.
    private(set) var activeHarness: HarnessDescriptor = .descriptor(for: .pi)
    /// The active harness's executable, when it is installed.
    var installation: PiInstallation? { harnesses.installation(for: activeHarness.id) }
    private(set) var discoveryDetail: String?

    // MARK: - Index

    private(set) var projects: [ProjectGroup] = []
    /// Named multi-root workspaces loaded from `<agent_dir>/workspaces.json`.
    private(set) var workspacePresets: [WorkspacePreset] = []
    /// Non-nil when `<agent_dir>/workspaces.json` exists on disk but failed validation.
    private(set) var workspacesLoadError: String?
    @ObservationIgnored private var lastWorkspacesFileMTime: Date?
    private(set) var isIndexing = false
    private(set) var lastIndexedAt: Date?
    private(set) var controllers: [String: PiSessionController] = [:]
    var sidecarThreadsByMainKey: [String: [SidecarThread]] { sidecar.threadsByMainKey }
    var activeSidecarIDByMainKey: [String: UUID] { sidecar.activeIDByMainKey }
    var mainSidecarIDByMainKey: [String: UUID] { sidecar.mainIDByMainKey }
    var sidecarTabOverlaysByMainKey: [String: [String: TabSidecarOverlayState]] { sidecar.tabOverlaysByMainKey }
    private var lastAccess: [String: Date] = [:]
    /// Redirects retired controller keys (ephemeral or pre-fork) to their latest key
    /// so clicks on previously delivered notifications still resolve after migration.
    private var migratedControllerKeys: [String: String] = [:]

    /// Selected project ID (`canonicalPath` for folders or `"workspace:<name>"` for presets).
    var selectedProjectID: String?
    /// Filesystem directory of the selected project (primary root for multi-root workspaces).
    /// Kept synchronized so directory-oriented surfaces (`SkillsSettingsView`, `GitSettingsView`,
    /// `NSSavePanel`, `BrowserCoordinator`) always receive a real local folder path.
    var selectedProjectPath: String?
    private(set) var selectedSessionKey: String?
    private(set) var sessionOpenRevision = 0
    private(set) var sessionOpenCompletedRevision = 0
    private(set) var sessionOpeningKey: String?
    /// Tracks the active cold-start activation task so rapid sidebar clicking
    /// cancels superseded child-process launches instead of spawning them in parallel.
    @ObservationIgnored private var activeOpenStartTask: Task<Void, Never>?

    // MARK: - Navigation history

    /// A chat the user was looking at, so Back / Forward can return to it.
    struct NavigationEntry: Equatable {
        var key: String
        var projectPath: String?
    }

    private(set) var navigationBack: [NavigationEntry] = []
    private(set) var navigationForward: [NavigationEntry] = []
    private var isNavigatingHistory = false
    var canGoBack: Bool { !navigationBack.isEmpty }
    var canGoForward: Bool { !navigationForward.isEmpty }

    /// Remember the chat on screen before the selection moves to `key`.
    private func recordNavigation(to key: String) {
        guard !isNavigatingHistory, let current = selectedSessionKey, current != key else { return }
        navigationBack.append(NavigationEntry(key: current, projectPath: selectedProjectPath))
        if navigationBack.count > 50 { navigationBack.removeFirst() }
        navigationForward.removeAll()
    }

    func goBack() async { await navigate(from: \.navigationBack, to: \.navigationForward) }
    func goForward() async { await navigate(from: \.navigationForward, to: \.navigationBack) }

    /// Pops entries off `source` until one still resolves to a chat, pushing the
    /// chat being left onto `destination`.
    private func navigate(
        from source: ReferenceWritableKeyPath<AppState, [NavigationEntry]>,
        to destination: ReferenceWritableKeyPath<AppState, [NavigationEntry]>
    ) async {
        let leaving = selectedSessionKey.map { NavigationEntry(key: $0, projectPath: selectedProjectPath) }
        while let entry = self[keyPath: source].popLast() {
            isNavigatingHistory = true
            defer { isNavigatingHistory = false }
            if let session = projects.lazy.flatMap(\.sessions).first(where: { $0.controllerKey == entry.key }) {
                await open(session: session)
            } else if controllers[entry.key] != nil {
                selectedSessionKey = entry.key
                if NSApp.isActive { controllers[entry.key]?.markAttentionRead() }
                if let path = entry.projectPath { selectProject(path) }
                lastAccess[entry.key] = Date()
            } else {
                continue
            }
            if let leaving { self[keyPath: destination].append(leaving) }
            return
        }
    }

    // MARK: - Search

    var paletteQuery = ""
    var isPalettePresented = false
    private(set) var paletteResults: [(project: ProjectGroup, session: SessionRef)] = []
    /// Projects whose name (or path) matches the palette query. Kept beside the
    /// session results so a project with no chats — or one whose name is what the
    /// user remembers — is still reachable from the palette.
    private(set) var paletteProjectResults: [ProjectGroup] = []
    private var paletteTask: Task<Void, Never>?

    // MARK: - Presentation

    /// Whether the right panel is open for the current window (forwarded to `inspector`).
    var isInspectorVisible: Bool {
        get { inspector.isVisible }
        set { inspector.isVisible = newValue }
    }

    /// Window pane dimensions shared between `RootView` and split-diff width
    /// negotiation so narrow windows can auto-collapse the sidebar cleanly.
    /// Widths are `@ObservationIgnored` so dragging split dividers or resizing
    /// the window never triggers per-pixel SwiftUI body invalidation storms in
    /// `RootView` or `InspectorView`.
    var isSidebarVisible = true
    @ObservationIgnored var sidebarWidth: CGFloat = 268
    var inspectorWidth: CGFloat {
        get { inspector.width }
        set { inspector.width = newValue }
    }
    var inspectorPreferredWidth: CGFloat {
        get { inspector.preferredWidth }
        set { inspector.preferredWidth = newValue }
    }
    var splitDiffExpandRevision: Int { inspector.splitDiffExpandRevision }
    /// Set when an external trigger (menu bar or global hotkey) wants composer focus
    /// once the main window mounts or finishes opening a new chat.
    var pendingComposerFocus = false
    @ObservationIgnored var windowWidth: CGFloat = 1280

    static let minInspectorWidth = InspectorCoordinator.minWidth
    static let minCenterColumnWidth = InspectorCoordinator.minCenterColumnWidth
    static let minSplitDiffRenderWidth = InspectorCoordinator.minSplitDiffRenderWidth
    static let minSplitDiffInspectorWidth = InspectorCoordinator.minSplitDiffWidth
    static let idealBrowserInspectorWidth = InspectorCoordinator.idealBrowserWidth
    static let idealReviewInspectorWidth = InspectorCoordinator.idealReviewWidth

    var isBrowserTabActiveInInspector: Bool { inspector.isBrowserTabActive }
    var isReviewTabActiveInInspector: Bool { inspector.isReviewTabActive }
    var currentInspectorMaxWidthCap: CGFloat { inspector.currentMaxWidthCap }
    var inspectorExpandTargetWidth: CGFloat { inspector.expandTargetWidth }

    static func maxInspectorWidth(
        windowWidth: CGFloat,
        sidebarVisible: Bool,
        sidebarWidth: CGFloat,
        isBrowserActive: Bool = false,
        isReviewActive: Bool = false
    ) -> CGFloat {
        InspectorCoordinator.maxWidth(
            windowWidth: windowWidth,
            sidebarVisible: sidebarVisible,
            sidebarWidth: sidebarWidth,
            isBrowserActive: isBrowserActive,
            isReviewActive: isReviewActive
        )
    }

    var isInspectorPresentedInDetail: Bool { inspector.isPresentedInDetail }

    func updateSidebarWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0, abs(width - sidebarWidth) > 0.5 else { return }
        sidebarWidth = width
        inspector.clampWidth()
        inspector.syncMaxThicknessToSplitView()
    }

    func updateWindowWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0, abs(width - windowWidth) > 0.5 else { return }
        windowWidth = width
        inspector.clampWidth()
        inspector.syncMaxThicknessToSplitView()
    }

    func recordMeasuredInspectorWidth(_ newWidth: CGFloat) { inspector.recordMeasuredWidth(newWidth) }
    func clampInspectorWidth() { inspector.clampWidth() }
    @discardableResult func requestSplitDiffRoom() -> Bool { inspector.requestSplitDiffRoom() }
    func requestReviewInspectorRoom() { inspector.requestReviewRoom() }

    var fileJumpRevision: Int { inspector.fileJumpRevision }
    var pendingDirtyClose: PendingDirtyFileClose? {
        get { inspector.pendingDirtyClose }
        set { inspector.pendingDirtyClose = newValue }
    }

    var isNotificationsVisible: Bool {
        get { inspector.isNotificationsVisible }
        set { inspector.isNotificationsVisible = newValue }
    }
    /// Notification ids the user has already looked at. In-memory only: a badge
    /// means "new since you last opened the bell", not a fact stored about Pi.
    private var readNotificationIDs: Set<UUID> = []

    var selectedChangePath: String? {
        get { inspector.selectedChangePath }
        set { inspector.selectedChangePath = newValue }
    }

    func requestComposerFocus() {
        pendingComposerFocus = true
        run(.focusComposer)
    }

    @discardableResult
    func consumePendingComposerFocus() -> Bool {
        guard pendingComposerFocus else { return false }
        pendingComposerFocus = false
        return true
    }

    /// Brings the main window to front and opens the requested session from
    /// an external entry point (e.g., MenuBarExtra popover).
    func openSessionFromExternalTrigger(controllerKey: String) {
        sceneRouter.showMainWindow()
        guard phase.isReady else { return }
        Task { await openSession(forControllerKey: controllerKey) }
    }

    /// Brings the main window to front, starts a new chat in the current/last
    /// project, and focuses the composer. Before launch completes (or when Pi
    /// is missing), reveals the main window without attempting to start a session.
    func startNewChatFromExternalTrigger() {
        sceneRouter.showMainWindow()
        guard phase.isReady else { return }
        pendingComposerFocus = true
        Task {
            await newChatInCurrentProject()
            requestComposerFocus()
        }
    }

    struct MenuBarStatusIndicator: Equatable, Sendable {
        var attentionCount: Int = 0
        var runningCount: Int = 0

        var hasAttention: Bool { attentionCount > 0 }
        var hasRunning: Bool { runningCount > 0 }

        var badgeText: String? {
            if attentionCount > 0 { return "\(attentionCount)" }
            if runningCount > 0 { return "\(runningCount)" }
            return nil
        }
    }

    /// Lightweight O(active controllers) status indicator for `MenuBarStatusLabel`.
    /// Never scans disk projects or subscribes to `TranscriptStore.items`, so
    /// 30 Hz token streaming causes zero MenuBar body invalidations.
    var menuBarStatusIndicator: MenuBarStatusIndicator {
        var attentionCount = 0
        var runningCount = 0
        for controller in controllers.values {
            if controller.sessionAttention != .none {
                attentionCount += 1
            } else if controller.hasPendingWork {
                runningCount += 1
            }
        }
        return MenuBarStatusIndicator(attentionCount: attentionCount, runningCount: runningCount)
    }

    /// One active/attention session surfaced in the dynamic sidebar `Active (N)` inbox.
    struct ActiveSidebarEntry: Identifiable {
        var id: String { session.controllerKey }
        var session: SessionRef
        var isEphemeral: Bool
    }

    /// Prioritized list of active/attention sessions across ALL projects (including
    /// collapsed projects and sessions past the per-project 10-row cap) for the
    /// active harness. Returns empty when everything is idle/read so the section
    /// takes zero vertical space.
    var activeSidebarEntries: [ActiveSidebarEntry] {
        let harnessID = preferences.defaultHarnessID
        var entryByKey: [String: ActiveSidebarEntry] = [:]
        var candidateByKey: [String: AttentionCandidate] = [:]

        // 1. Persisted sessions across all projects (including collapsed / capped ones)
        for project in projects {
            for session in project.sessions where session.harnessID == harnessID {
                let att = attention(for: session)
                let running = isRunning(session)
                guard att != .none || running else { continue }
                let key = session.controllerKey
                entryByKey[key] = ActiveSidebarEntry(session: session, isEphemeral: false)
                candidateByKey[key] = AttentionCandidate(
                    controllerKey: key,
                    attention: att,
                    isRunning: running,
                    updatedAt: lastAccess[key] ?? session.updatedAt
                )
            }
        }

        // 2. Live ephemeral controllers not yet indexed on disk
        for (key, controller) in controllers {
            guard key.hasPrefix("new:"), controller.harness.id == harnessID else { continue }
            let att = controller.sessionAttention
            let running = controller.hasPendingWork
            guard att != .none || running else { continue }
            let effectiveKey: String
            if controller.harness.id == .pi, let sessionFile = controller.sessionFile {
                effectiveKey = AppState.key(forSessionPath: sessionFile)
            } else {
                effectiveKey = key
            }
            if entryByKey[effectiveKey] != nil { continue }
            let timestamp = lastAccess[key] ?? Date()
            let ephemeral = SessionRef(
                id: key,
                sessionId: controller.sessionId,
                filePath: nil,
                name: controller.sessionName,
                cwd: controller.projectPath,
                createdAt: timestamp,
                updatedAt: timestamp,
                messageCount: controller.hasTranscriptItems ? 1 : 0,
                firstUserMessage: controller.firstUserMessageText,
                parentSession: nil,
                isPinned: false,
                isEphemeral: true,
                harnessID: controller.harness.id,
                mainRepositoryRoot: controller.worktreeIdentity?.mainRepositoryRoot,
                worktreeBranch: controller.worktreeIdentity?.branch,
                workspacePresetName: controller.workspacePresetName,
                workspaceRoots: controller.workspaceRoots
            )
            entryByKey[effectiveKey] = ActiveSidebarEntry(session: ephemeral, isEphemeral: true)
            candidateByKey[effectiveKey] = AttentionCandidate(
                controllerKey: effectiveKey,
                attention: att,
                isRunning: running,
                updatedAt: timestamp
            )
        }

        let ordered = AttentionNavigationResolver.prioritizedActive(Array(candidateByKey.values))
        return ordered.compactMap { entryByKey[$0.controllerKey] }
    }

    /// Jumps straight to the next session requiring user attention (`.needsInput` >
    /// `.failed` > `.unreadDone`, falling back to running sessions), cycling cleanly
    /// past the currently active session.
    func jumpToNextAttentionSession() async {
        let candidates: [AttentionCandidate] = activeSidebarEntries.map { entry in
            AttentionCandidate(
                controllerKey: entry.session.controllerKey,
                attention: attention(for: entry.session),
                isRunning: isRunning(entry.session),
                updatedAt: lastAccess[entry.session.controllerKey] ?? entry.session.updatedAt
            )
        }
        let currentKey: String? = {
            if let controller = activeController,
               controller.harness.id == .pi,
               let file = controller.sessionFile {
                return AppState.key(forSessionPath: file)
            }
            return selectedSessionKey
        }()
        guard let targetKey = AttentionNavigationResolver.nextTargetKey(
            from: candidates,
            currentSessionKey: currentKey
        ) else {
            showToast(L10n.string("All sessions are caught up."))
            return
        }
        await openSession(forControllerKey: targetKey)
    }

    /// Promotes an empty main session whose `Local ⇄ Worktree` toggle was armed
    /// into a fresh isolated Git worktree, preserves its model/thinking/permission
    /// choices, retires the unused local controller, and immediately sends the first prompt.
    @discardableResult
    func promoteEmptySessionToWorktreeAndSend(
        from sourceController: PiSessionController,
        text: String,
        attachments: [Attachment],
        contexts: [PromptContext],
        delivery: PiSessionController.PromptDelivery
    ) async -> Bool {
        let sourceKey = controllerKey(for: sourceController)
        let projectPath = sourceController.mainProjectPath
        let workspacePresetName = sourceController.workspacePresetName
        let workspaceRoots = sourceController.workspaceRoots
        let harness = sourceController.harness
        let desiredModel = sourceController.state?.model
        let desiredThinking = sourceController.thinkingLevel
        let desiredPermissionMode = sourceController.supportsPermissions ? sourceController.permissionMode : nil

        let created = await startNewWorktreeSession(
            projectPath: projectPath,
            workspacePresetName: workspacePresetName,
            workspaceRoots: workspaceRoots,
            harnessOverride: harness
        )
        guard created, let newController = activeController, newController !== sourceController else {
            return false
        }

        // Clean up the unused empty local controller so no idle `pi` process leaks.
        if let sourceKey, sourceKey.hasPrefix("new:") {
            sourceController.stop()
            controllers.removeValue(forKey: sourceKey)
            lastAccess.removeValue(forKey: sourceKey)
        }

        if let desiredModel, newController.state?.model != desiredModel {
            await newController.setModel(desiredModel)
        }
        if let desiredThinking, newController.thinkingLevel != desiredThinking {
            await newController.setThinkingLevel(desiredThinking)
        }
        if let desiredPermissionMode,
           newController.supportsPermissions,
           newController.permissionMode != desiredPermissionMode {
            await newController.setPermissionMode(desiredPermissionMode)
        }

        return await newController.send(
            text: text,
            attachments: attachments,
            contexts: contexts,
            delivery: delivery
        )
    }

    /// Aggregated, prioritized session snapshot for `MenuBarExtra`.
    var menuBarSummary: MenuBarSummary {
        var items: [MenuBarSessionItem] = []
        var sessionsByKey: [String: SessionRef] = [:]
        for project in projects {
            for session in project.sessions {
                sessionsByKey[session.controllerKey] = session
            }
        }

        for (key, controller) in controllers {
            let effectiveKey: String
            if controller.harness.id == .pi, let sessionFile = controller.sessionFile {
                effectiveKey = AppState.key(forSessionPath: sessionFile)
            } else {
                effectiveKey = key
            }
            let updatedAt = lastAccess[key] ?? Date()
            let title = resolvedMenuBarTitle(
                for: controller,
                matchingSession: sessionsByKey[effectiveKey] ?? sessionsByKey[key]
            )
            let pendingPermission: MenuBarPermissionPreview? = controller.activePermissionRequest.map { req in
                MenuBarPermissionPreview(
                    requestID: req.id,
                    toolName: req.toolName,
                    summary: (req.primaryDetail ?? req.summary).oneLinePreview(limit: 80),
                    risk: req.risk
                )
            }
            items.append(
                MenuBarSessionItem(
                    controllerKey: effectiveKey,
                    title: title,
                    projectName: controller.projectName,
                    attention: controller.sessionAttention,
                    isRunning: controller.hasPendingWork,
                    isPaused: controller.isSuspended,
                    updatedAt: updatedAt,
                    isEphemeral: key.hasPrefix("new:") && sessionsByKey[effectiveKey] == nil,
                    pendingPermission: pendingPermission
                )
            )
        }

        for project in projects {
            for session in project.sessions {
                let key = session.controllerKey
                items.append(
                    MenuBarSessionItem(
                        controllerKey: key,
                        title: session.displayName,
                        projectName: project.name,
                        attention: attention(for: session),
                        isRunning: isRunning(session),
                        updatedAt: session.updatedAt,
                        isEphemeral: session.isEphemeral
                    )
                )
            }
        }

        return MenuBarSummary.build(from: items)
    }

    private func resolvedMenuBarTitle(
        for controller: PiSessionController,
        matchingSession: SessionRef?
    ) -> String {
        if let name = controller.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        if let session = matchingSession,
           session.isNamed || session.firstUserMessage?.isEmpty == false {
            return session.displayName
        }
        if let firstPrompt = controller.firstUserMessageText,
           let clean = PromptContextCodec.cleanPromptSummary(from: firstPrompt, limit: 48),
           !clean.isEmpty {
            return clean
        }
        return controller.projectName
    }

    // MARK: - Sidecar & Quick Annotation Facade

    var sidecarPresentation: SidecarPresentation {
        get { sidecar.presentation }
        set { sidecar.presentation = newValue }
    }
    var sidecarPresentationTransition: SidecarPresentationTransition { sidecar.lastTransition }
    var lastExpandedSidecarPresentation: SidecarPresentation { sidecar.lastExpandedPresentation }
    var isSidecarAlwaysOnTop: Bool {
        get { preferences.sidecarAlwaysOnTop }
        set {
            preferences.sidecarAlwaysOnTop = newValue
            preferences.persist()
        }
    }
    var sidecarPanelSize: CGSize {
        get { sidecar.panelSize }
        set { sidecar.panelSize = newValue }
    }
    var sidecarPanelOffset: CGSize {
        get { sidecar.panelOffset }
        set { sidecar.panelOffset = newValue }
    }
    var sidecarPillOffset: CGSize {
        get { sidecar.pillOffset }
        set { sidecar.pillOffset = newValue }
    }
    var inspectorSidecarPanelSize: CGSize {
        get { sidecar.inspectorPanelSize }
        set { sidecar.inspectorPanelSize = newValue }
    }
    var inspectorSidecarPanelOffset: CGSize {
        get { sidecar.inspectorPanelOffset }
        set { sidecar.inspectorPanelOffset = newValue }
    }
    var inspectorSidecarPillOffset: CGSize {
        get { sidecar.inspectorPillOffset }
        set { sidecar.inspectorPillOffset = newValue }
    }
    var sidecarComposerFocusTick: Int { sidecar.composerFocusTick }
    var transcriptScrollTargetMessageID: String? { sidecar.transcriptScrollTargetMessageID }
    var transcriptScrollRevision: Int { sidecar.transcriptScrollRevision }
    private(set) var transcriptFindRequestTick = 0

    func requestTranscriptFind() {
        transcriptFindRequestTick += 1
    }
    var activeQuickAnnotation: TextSelectionSnapshot? {
        get { sidecar.activeQuickAnnotation }
        set { sidecar.activeQuickAnnotation = newValue }
    }

    func presentQuickAnnotation(for snapshot: TextSelectionSnapshot) { sidecar.presentQuickAnnotation(for: snapshot) }
    func dismissQuickAnnotation() { sidecar.dismissQuickAnnotation() }

    func captureActiveSelection(in window: NSWindow? = NSApp.keyWindow) -> TextSelectionSnapshot? {
        guard let window else { return nil }
        return annotationSurfaces.captureCurrentSelection(
            in: window,
            pointerScreenPoint: nil,
            allowClipboardProbe: true
        )
    }

    var activeSidecarThreads: [SidecarThread] { sidecar.activeThreads }
    var activeSidecarID: UUID? { sidecar.activeID }
    func sidecarThread(for id: UUID) -> SidecarThread? { sidecar.thread(for: id) }
    func sidecarController(for id: UUID) -> PiSessionController? { sidecar.controller(for: id) }
    func sidecarTitle(for id: UUID) -> String { sidecar.title(for: id) }
    var activeSidecarController: PiSessionController? { sidecar.activeController }
    var anySidecarBusyForActiveSession: Bool { sidecar.anyBusyForActiveSession }
    var anySidecarAttentionForActiveSession: Bool { sidecar.anyAttentionForActiveSession }
    var showsMainPaneSidecarOverlay: Bool { sidecar.showsMainPaneOverlay }
    func sidecarTabOverlay(for tabID: String) -> TabSidecarOverlayState? { sidecar.tabOverlay(for: tabID) }
    func sidecarOverlayPresentation(for host: SidecarOverlayHost) -> SidecarPresentation { sidecar.overlayPresentation(for: host) }
    func sidecarOverlayTransition(for host: SidecarOverlayHost) -> SidecarPresentationTransition { sidecar.overlayTransition(for: host) }
    func inspectorTabSidecarOverlayPresentation(for tabID: String?) -> SidecarPresentation { sidecar.inspectorTabOverlayPresentation(for: tabID) }
    func showsInspectorTabSidecarOverlay(for tabID: String) -> Bool { sidecar.showsInspectorTabOverlay(for: tabID) }
    func sidecarThreads(anchoredToInspectorTabID tabID: String) -> [SidecarThread] { sidecar.threads(anchoredToInspectorTabID: tabID) }
    func sidecarOverlayThreadID(for host: SidecarOverlayHost) -> UUID? { sidecar.overlayThreadID(for: host) }
    func isSidecarDisplayedOnScreen(_ id: UUID) -> Bool { sidecar.isDisplayedOnScreen(id) }
    var isActiveSidecarDisplayedOnScreen: Bool { sidecar.isActiveDisplayedOnScreen }
    func sidecarPillStatus(for id: UUID?) -> SidecarPillStatus { sidecar.pillStatus(for: id) }
    var activeSidecarPillStatus: SidecarPillStatus { sidecar.activePillStatus }
    func sidecarPillSnapshot(for id: UUID?) -> SidecarPillSnapshot { sidecar.pillSnapshot(for: id) }
    func sidecarPillSnapshot(for host: SidecarOverlayHost) -> SidecarPillSnapshot { sidecar.pillSnapshot(for: host) }
    var activeSidecarPillSnapshot: SidecarPillSnapshot { sidecar.activePillSnapshot }
    var activePendingAnnotationCount: Int { activeController?.reviewAnnotations.count ?? 0 }
    func isSidecarLinkedToMain(for id: UUID?) -> Bool { sidecar.isLinkedToMain(for: id) }
    var isActiveSidecarLinkedToMain: Bool { sidecar.isActiveLinkedToMain }
    var canOpenSidecarForActiveSession: Bool { sidecar.isAvailableForActiveSession }
    func canPromoteSidecar(for id: UUID?) -> Bool { sidecar.canPromote(for: id) }
    func sidecarLatestConclusion(for id: UUID?) -> String? { sidecar.latestConclusion(for: id) }

    // MARK: - Inspector Facade

    var currentWorkspaceKey: String? {
        selectedSessionKey ?? (activeController != nil ? "active" : nil)
    }

    var activeInspectorWorkspaceKey: String? { currentWorkspaceKey }
    func inspectorWorkspace(for key: String) -> InspectorWorkspace { inspector.workspace(for: key) }
    var activeInspectorWorkspace: InspectorWorkspace { inspector.activeWorkspace }
    func openInspectorTab(_ tab: InspectorTab, line: Int? = nil) { inspector.openTab(tab, line: line) }
    func switchDiffTabSource(path: String, from oldSource: DiffSource, to newSource: DiffSource) {
        inspector.switchDiffTabSource(path: path, from: oldSource, to: newSource)
    }
    @discardableResult func openSharedDocument(path: String) throws -> DocumentBuffer { try inspector.openSharedDocument(path: path) }
    func saveSharedDocument(path: String) throws { try inspector.saveSharedDocument(path: path) }
    func refreshGitForControllersMatching(filePath canonicalPath: String) { inspector.refreshGitForControllersMatching(filePath: canonicalPath) }
    func checkExternalChangesForOpenDocuments() { inspector.checkExternalChangesForOpenDocuments() }
    func checkActiveInspectorFileForExternalChange() { inspector.checkActiveFileForExternalChange() }
    func clearPendingHighlightLine(for path: String) { inspector.clearPendingHighlightLine(for: path) }
    static func inspectorTerminalSessionKey(for tabID: UUID) -> String { InspectorCoordinator.terminalSessionKey(for: tabID) }
    func inspectorTerminalTitle(for tabID: UUID) -> String { inspector.terminalTitle(for: tabID) }
    @discardableResult func openTerminalTab() -> UUID { inspector.openTerminalTab() }
    func openReviewTab() { inspector.openReviewTab() }
    func openFilesTab() { inspector.openFilesTab() }
    func closeInspectorTab(_ tab: InspectorTab) { inspector.closeTab(tab) }
    func moveInspectorTab(_ source: InspectorTab, to target: InspectorTab) { inspector.moveTab(source, to: target) }
    func closeOtherInspectorTabs(except keptTab: InspectorTab) { inspector.closeOtherTabs(except: keptTab) }
    func closeInspectorTabsToRight(of anchorTab: InspectorTab) { inspector.closeTabsToRight(of: anchorTab) }
    func closeAllDynamicInspectorTabs() { inspector.closeAllDynamicTabs() }
    @discardableResult func closeActiveDynamicInspectorTab() -> Bool { inspector.closeActiveDynamicTab() }
    @discardableResult func selectDynamicInspectorTab(at zeroBasedIndex: Int) -> Bool {
        inspector.selectDynamicTab(atZeroBasedIndex: zeroBasedIndex)
    }
    @discardableResult func selectAdjacentDynamicInspectorTab(delta: Int) -> Bool {
        inspector.selectAdjacentDynamicTab(delta: delta)
    }
    func confirmDirtyCloseSave(_ explicitPending: PendingDirtyFileClose? = nil) { inspector.confirmDirtyCloseSave(explicitPending) }
    func confirmDirtyCloseDiscard(_ explicitPending: PendingDirtyFileClose? = nil) { inspector.confirmDirtyCloseDiscard(explicitPending) }
    func handleDirtyCloseAlertDismissed() { inspector.handleDirtyCloseAlertDismissed() }
    func cancelDirtyClose() { inspector.cancelDirtyClose() }
    func openInInspector(path: String, line: Int? = nil) { inspector.openFile(path: path, line: line) }
    func openInChanges(path: String) { inspector.openChanges(path: path) }
    func openTurnReview(paths: [String], prompt: String? = nil) { inspector.openTurnReview(paths: paths, prompt: prompt) }
    func openInInspector(toolId: String) { inspector.openTool(itemId: toolId) }
    func openToolDiff(itemId: String, nestedCallId: String? = nil) { inspector.openToolDiff(itemId: itemId, nestedCallId: nestedCallId) }
    func resolveToolScopedDiff(itemId: String, nestedCallId: String?, in mainController: PiSessionController) -> ToolScopedDiff? {
        inspector.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: mainController)
    }
    func resolveToolItem(id itemId: String, in mainController: PiSessionController) -> TranscriptItem? {
        inspector.resolveToolItem(id: itemId, in: mainController)
    }
    func toggleInspector() { inspector.toggle() }
    func setInspectorVisible(_ visible: Bool, animated: Bool = true) { inspector.setVisible(visible, animated: animated) }

    // MARK: - Notifications

    /// Whether the right panel is actually on screen and showing notifications.
    /// `isNotificationsVisible` alone can be true while the panel itself is closed,
    /// so this is the fact the bell's tint and the badge read.
    var isShowingNotifications: Bool { isInspectorVisible && isNotificationsVisible }

    /// Show or hide the notification list in the right panel. Showing it also opens
    /// the panel — otherwise the bell would flip a flag on a closed column and
    /// appear to do nothing. Opening marks everything read, which clears the badge.
    func toggleNotifications() {
        if isShowingNotifications {
            markNotificationsRead()
            withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                isNotificationsVisible = false
                isInspectorVisible = false
            }
        } else {
            withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                isNotificationsVisible = true
                isInspectorVisible = true
            }
            markNotificationsRead()
        }
    }

    /// Mark every notification in memory as read. Not just the active session's:
    /// while the list is open the user is looking at notifications, and a switch
    /// between sessions must not make a seen message look new again. Ids are
    /// session-independent UUIDs, so one set covers them all.
    func markNotificationsRead() {
        for controller in controllers.values {
            for notification in controller.notifications {
                readNotificationIDs.insert(notification.id)
            }
        }
    }

    /// How many notifications the bell should badge. While the list is on screen
    /// every message counts as read, so one that arrives during a visit does not
    /// badge the bell the user is already looking at.
    var unreadNotificationCount: Int {
        guard !isShowingNotifications, let controller = activeController else { return 0 }
        return controller.notifications.filter { !readNotificationIDs.contains($0.id) }.count
    }

    // MARK: - Terminal panel

    /// Whether the terminal panel is open under the conversation. Like the two
    /// panels above it, this is a remembered window-layout fact.
    ///
    /// The panel supports two surfaces: an interactive login-shell PTY (`Shell`,
    /// managed independently by `terminalSessions`) and Pi's integrated `bash`
    /// tool (`Pi bash`, rendered by `TerminalPane`).
    var isTerminalVisible: Bool {
        get { preferences.showTerminal }
        set { preferences.showTerminal = newValue; preferences.persist() }
    }

    /// Active surface inside the bottom terminal panel. In-memory only:
    /// defaults to interactive `Shell` on launch and stays on the user's pick
    /// while hiding and reopening the panel.
    var terminalPanelMode: TerminalPanelMode = .shell

    /// The open terminal panel's height in points. Not persisted: it is a
    /// per-visit adjustment, and the default is the measured comfortable size.
    var terminalHeight: CGFloat = 220

    func setTerminalVisible(_ visible: Bool, animated: Bool = true) {
        guard isTerminalVisible != visible else { return }
        if animated {
            withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                isTerminalVisible = visible
            }
        } else {
            isTerminalVisible = visible
        }
    }

    func toggleTerminal() { setTerminalVisible(!isTerminalVisible) }

    /// Opens the standalone macOS Settings window on a specific tab.
    func openSettings(tab: SettingsTab) {
        settingsTab = tab
        sceneRouter.openSettings()
    }

    /// Opens Settings → Projects pre-focused on a specific project or multi-root workspace.
    func openProjectInsights(for project: ProjectGroup) {
        settingsInspectedProjectID = project.id
        openSettings(tab: .projects)
    }

    /// Pi reads `models.json` and its model catalog when a process starts, so a
    /// provider change only takes effect in a new `pi` process. Restarting is
    /// explicit because it interrupts whatever the session was doing.
    func restartSessionsForConfigurationChange() {
        let connected = controllers.values.filter { $0.connection.isConnected }
        guard !connected.isEmpty else {
            showToast(L10n.string("No running session to restart. New sessions pick this up already."))
            return
        }
        for controller in connected {
            Task { await controller.restart() }
        }
        showToast(L10n.string("Restarting \(connected.count) session(s) to apply the provider change."))
    }

    /// Applies a provider-catalog change end to end: mirror the neutral registry
    /// into every installed harness that needs a native file, then restart all
    /// provider-aware sessions. Each adapter either reads its catalog at process
    /// startup or supplies provider-specific launch configuration.
    func providersDidChange() {
        synchronizeProviders()
        let affected: Set<HarnessID> = [.pi]
        let connected = controllers.values.filter {
            $0.connection.isConnected && affected.contains($0.harness.id)
        }
        guard !connected.isEmpty else { return }
        for controller in connected {
            Task { await controller.restart() }
        }
        showToast(L10n.string("Restarting \(connected.count) session(s) so the new providers appear."))
    }
    /// Which settings tab is showing, so a command can open the relevant one.
    var settingsTab: SettingsTab = .general
    /// Active sub-section inside Settings → Devices & Remote (`This Mac & Devices` vs `Remote Hosts`).
    var settingsRemoteSection: RemoteSettingsSection = .thisMac
    /// Optional project ID requested when jumping directly into Settings → Projects.
    var settingsInspectedProjectID: String?
    var isOnboardingPresented = false
    struct PendingCheckpointRestore: Identifiable, Equatable {
        let id = UUID()
        let checkpoint: TurnCheckpointRecord
        let controllerKey: String
    }

    var sessionPendingDeletion: SessionRef?
    var pendingNewWorktreeProject: ProjectGroup?
    var pendingWorktreeCleanup: SessionRef?
    var pendingCheckpointRestore: PendingCheckpointRestore?
    var pendingWorkOnPRProject: ProjectGroup?
    var pendingProjectScriptsProject: ProjectGroup?
    let projectScriptsService = ProjectScriptsService()
    var legacyV3Notice: LegacyV3Notice?
    var errorBanner: String?
    struct ToastAction {
        var title: String
        var perform: @MainActor () -> Void
    }

    var toast: String?
    var toastAction: ToastAction?
    private var toastTask: Task<Void, Never>?

    // MARK: - Dock badge

    /// Completions that arrived while the app was not frontmost. The red dock
    /// badge is the one signal that reaches the user when PiCode is behind another
    /// window, and it is cleared the moment the app comes back to the front — the
    /// badge is a nudge, not an inbox.
    private(set) var completionBadgeCount = 0
    /// Held for the lifetime of `AppState` to clear the dock badge on activation.
    @ObservationIgnored nonisolated(unsafe) private var activationObserver: NSObjectProtocol?

    /// Incremented whenever a menu command should reach the focused view.
    private(set) var commandTick = 0
    private(set) var lastCommand: PaletteCommand?

    init(
        preferences: PreferencesStore = PreferencesStore(),
        drafts: DraftStore = DraftStore(),
        catalog: SessionCatalogDatabase = SessionCatalogDatabase(),
        sceneRouter: AppSceneRouter = AppSceneRouter(),
        sidecarStore: SidecarSessionStore = SidecarSessionStore(),
        index: SessionIndex = SessionIndex(),
        remoteHosts: RemoteHostStore? = nil
    ) {
        self.preferences = preferences
        self.drafts = drafts
        self.catalog = catalog
        self.sceneRouter = sceneRouter
        self.sidecarStore = sidecarStore
        self.index = index
        let defaultRemoteHostsURL = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first?
            .appendingPathComponent("PiCode", isDirectory: true)
            .appendingPathComponent("remote-hosts.json")
        self.remoteHosts = remoteHosts ?? RemoteHostStore(storageURL: defaultRemoteHostsURL)
        self.sidecar = SidecarCoordinator(
            store: sidecarStore,
            defaultMainPresentation: preferences.sidecarMainDefaultPresentation.presentation
        )
        self.browser = BrowserCoordinator(sessions: browserSessions)
        self.inspector.app = self
        self.sidecar.app = self
        self.browser.app = self
        self.subagents.app = self
        self.browser.installCallbacks()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.clearCompletionBadge()
                self?.checkExternalChangesForOpenDocuments()
                self?.remoteHosts.notifyApplicationDidBecomeActive()
                await self?.refreshWorkspacesIfModifiedExternally()
            }
        }
    }

    // MARK: - Orthogonal Runtime + Workspace Backend Composition

    /// Resolves the orthogonal `(SessionRuntimeFactory, WorkspaceBackend)` pair for any
    /// session topology:
    /// 1. Pure local (`host == nil`): `LocalMacRuntimeFactory` + `LocalMacWorkspaceBackend`.
    /// 2. Local Managed Daemon (`isLocalManagedHost(host)`): `RemoteRuntimeFactory` + `LocalMacWorkspaceBackend`
    ///    so Mac IDE capabilities (editing, Checkpoints, multi-repo Git, PR, local Sidecar) never downgrade.
    /// 3. External remote host: `RemoteRuntimeFactory` + `RemoteWorkspaceBackend` (zero local disk touch).
    func resolveSessionBackends(
        for host: HostDescriptor?,
        cwd: String,
        sessionID: String?,
        initialProfile: RemoteSessionProfile = .interactive,
        workspaceRoots: [WorkspaceRootDescriptor] = [],
        browserMCPToolExecutor: (any BrowserMCPToolExecutor)? = nil
    ) -> (runtimeFactory: any SessionRuntimeFactory, workspaceBackend: any WorkspaceBackend) {
        guard let host, let sessionID, let supervisor = remoteHosts.supervisor(for: host.id) else {
            let runtimeFactory = LocalMacRuntimeFactory(browserMCPToolExecutor: browserMCPToolExecutor)
            let workspaceBackend = LocalMacWorkspaceBackend(
                projectPath: cwd,
                workspaceRoots: workspaceRoots,
                preferences: preferences,
                sharedDocuments: sharedDocuments,
                remoteTarget: nil
            )
            return (runtimeFactory, workspaceBackend)
        }

        let isLocalManaged = isLocalManagedHost(host)
        let matchedWorkspaceID = RemoteWorkspaceBackend.resolveWorkspaceID(
            for: cwd,
            in: remoteCatalog.projects(for: host.id)
        )
        let target = RemoteSessionTarget(
            hostID: host.id,
            hostDisplayName: host.displayName,
            sessionID: sessionID,
            workspaceID: matchedWorkspaceID,
            cwd: cwd,
            initialProfile: initialProfile,
            isLocalManagedDaemon: isLocalManaged,
            grantedScopes: Set(host.scopes),
            hostCapabilities: host.capabilities,
            supervisor: supervisor
        )
        let runtimeFactory = RemoteRuntimeFactory(target: target)
        if isLocalManaged {
            let workspaceBackend = LocalMacWorkspaceBackend(
                projectPath: cwd,
                workspaceRoots: workspaceRoots,
                preferences: preferences,
                sharedDocuments: sharedDocuments,
                remoteTarget: target
            )
            return (runtimeFactory, workspaceBackend)
        } else {
            let workspaceBackend = RemoteWorkspaceBackend(target: target)
            return (runtimeFactory, workspaceBackend)
        }
    }

    // MARK: - Remote Sessions

    /// Opens or focuses a remote `pi-daemon` session using `RemotePiRPCClient`.
    func openRemoteSession(
        host: HostDescriptor,
        sessionID: String,
        cwd: String,
        initialProfile: RemoteSessionProfile? = nil
    ) async {
        guard let supervisor = remoteHosts.supervisor(for: host.id) else { return }
        await supervisor.start()
        let key = "remote:\(host.id):\(sessionID)"
        recordNavigation(to: key)
        if let existing = controllers[key] {
            selectedSessionKey = key
            selectedProjectPath = cwd
            lastAccess[key] = Date()
            if !existing.connection.isConnected {
                await existing.start()
            }
            sceneRouter.showMainWindow()
            return
        }

        let resolvedProfile = initialProfile
            ?? remoteCatalog.sessions(for: host.id).first(where: { $0.sessionId == sessionID })?.profile
            ?? .interactive
        let backends = resolveSessionBackends(
            for: host,
            cwd: cwd,
            sessionID: sessionID,
            initialProfile: resolvedProfile
        )

        let placeholderInstall = installation ?? PiInstallation(
            executableURL: URL(fileURLWithPath: "/usr/bin/env"),
            version: host.serverVersion,
            shellPath: nil,
            origin: "remote:\(host.id)"
        )
        let controller = PiSessionController(
            projectPath: cwd,
            sessionFile: nil,
            runtimeFactory: backends.runtimeFactory,
            workspaceBackend: backends.workspaceBackend,
            installation: placeholderInstall,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controllers[key] = controller
        selectedSessionKey = key
        selectedProjectPath = cwd
        lastAccess[key] = Date()
        sceneRouter.showMainWindow()
        await controller.start()
    }

    /// Creates a new interactive session on a remote `pi-daemon` host and opens it immediately.
    func createAndOpenRemoteSession(host: HostDescriptor, cwd: String) async throws {
        guard let supervisor = remoteHosts.supervisor(for: host.id) else {
            throw RemoteSupervisorError.notConnected
        }
        await supervisor.start()
        let client = try await supervisor.makeRestClient()
        let created = try await client.createSession(CreateRemoteSessionRequest(cwd: cwd))
        await openRemoteSession(host: host, sessionID: created.sessionId, cwd: cwd, initialProfile: .interactive)
    }

    /// Takes over a background daemon session as interactive and opens it immediately.
    func takeoverAndOpenRemoteSession(host: HostDescriptor, session: RemoteUnifiedSessionSummary) async {
        let key = "remote:\(host.id):\(session.sessionId)"
        if let existing = controllers[key] {
            selectedSessionKey = key
            selectedProjectPath = session.cwd
            lastAccess[key] = Date()
            sceneRouter.showMainWindow()
            await existing.takeoverBackgroundSession()
            await remoteCatalog.refresh(host: host, remoteHosts: remoteHosts)
            return
        }
        guard let supervisor = remoteHosts.supervisor(for: host.id) else { return }
        await supervisor.start()
        do {
            let client = try await supervisor.makeRestClient()
            _ = try await client.takeoverSession(session.sessionId)
            await remoteCatalog.refresh(host: host, remoteHosts: remoteHosts)
            await openRemoteSession(
                host: host,
                sessionID: session.sessionId,
                cwd: session.cwd,
                initialProfile: .interactive
            )
        } catch {
            present(error: L10n.string("Could not take over remote session: \(error.localizedDescription)"))
        }
    }

    /// Deletes a session on a remote `pi-daemon` host, tears down any local controller
    /// and associated Sidecar threads, and refreshes `remoteCatalog`.
    func deleteRemoteSession(host: HostDescriptor, session: RemoteUnifiedSessionSummary) async {
        guard let supervisor = remoteHosts.supervisor(for: host.id) else { return }
        await supervisor.start()
        do {
            let client = try await supervisor.makeRestClient()
            _ = try await client.deleteSession(session.sessionId)
            let key = "remote:\(host.id):\(session.sessionId)"
            sidecar.teardown(for: key, deleteBinding: true)
            closeSession(key: key)
            await remoteCatalog.refresh(host: host, remoteHosts: remoteHosts)
        } catch {
            present(error: L10n.string("Could not delete remote session: \(error.localizedDescription)"))
        }
    }

    /// Returns the paired `HostDescriptor` corresponding to this Mac's local
    /// managed `pi-daemon`, if attached. Never falls back to arbitrary loopback
    /// (`127.0.0.1` / `localhost` / `::1`) routes so SSH-tunneled external remote
    /// hosts remain strictly isolated on `RemoteWorkspaceBackend`.
    var localManagedDaemonHost: HostDescriptor? {
        if let persistedID = preferences.localManagedDaemonHostID, !persistedID.isEmpty,
           let matched = remoteHosts.hosts.first(where: { $0.id == persistedID }) {
            return matched
        }
        if let activeID = localDaemon.activePairReport?.hostId,
           let matched = remoteHosts.hosts.first(where: { $0.id == activeID }) {
            return matched
        }
        if let localPin = localDaemon.status?.remoteGateway?.certSpkiFingerprint, !localPin.isEmpty,
           let matched = remoteHosts.hosts.first(where: { $0.certSPKIFingerprint == localPin }) {
            return matched
        }
        return remoteHosts.hosts.first { host in
            host.displayName == "This Mac (Managed Daemon)"
                && host.deviceName.hasSuffix("(Local Pie)")
        }
    }

    /// Returns whether `host` corresponds to this Mac's own local managed `pi-daemon` attachment.
    func isLocalManagedHost(_ host: HostDescriptor) -> Bool {
        localManagedDaemonHost?.id == host.id
    }

    /// Paired remote hosts representing other machines (excluding this Mac's local managed sync attachment).
    var externalRemoteHosts: [HostDescriptor] {
        remoteHosts.hosts.filter { !isLocalManagedHost($0) }
    }

    /// Unpairs a remote host (revoking credentials remotely when reachable) and clears its cached catalog state.
    func unpairRemoteHost(_ host: HostDescriptor) async {
        await remoteHosts.removeHost(id: host.id, revokeRemotely: true)
        remoteCatalog.clear(hostID: host.id)
    }

    /// Ensures this Mac's local `pi-daemon` Remote Gateway is running and attached
    /// as a paired host in `remoteHosts` so new macOS sessions sync live to iPhone/iPad.
    @discardableResult
    func ensureLocalDaemonAttachedForSync() async -> HostDescriptor? {
        await localDaemon.refreshStatus(installation: installation)
        if localDaemon.status?.remoteGateway == nil {
            await localDaemon.startLocalGateway(installation: installation)
        }
        guard localDaemon.status?.remoteGateway != nil else { return nil }
        if let existing = localManagedDaemonHost {
            if preferences.localManagedDaemonHostID != existing.id {
                preferences.localManagedDaemonHostID = existing.id
                preferences.persist()
            }
            return existing
        }
        let attached = await localDaemon.attachThisMac(installation: installation, remoteHosts: remoteHosts)
        if let attached {
            preferences.localManagedDaemonHostID = attached.id
            preferences.persist()
        }
        return attached
    }

    func openRemoteHostsSettings(section: RemoteSettingsSection = .thisMac) {
        settingsRemoteSection = section
        openSettings(tab: .remoteHosts)
    }

    #if DEBUG
    func configureForPreview(
        phase: LaunchPhase = .ready,
        activeHarness: HarnessDescriptor = .descriptor(for: .pi),
        projects: [ProjectGroup],
        expandedProjects: Set<String>,
        selectedProjectPath: String?,
        selectedSessionKey: String?,
        controllers: [String: PiSessionController]
    ) {
        self.phase = phase
        self.activeHarness = activeHarness
        self.projects = projects
        self.preferences.expandedProjects = expandedProjects
        self.selectedProjectID = selectedProjectPath
        self.selectedProjectPath = selectedProjectPath
        self.selectedSessionKey = selectedSessionKey
        self.controllers = controllers
        self.lastIndexedAt = Date()
    }
    #endif

    deinit {
        if let activationObserver {
            NotificationCenter.default.removeObserver(activationObserver)
        }
    }

    // MARK: - Launch sequence

    func launch() async {
        let launchSignpost = PiPerfSignpost.begin("app.coldLaunch")
        defer { PiPerfSignpost.end("app.coldLaunch", launchSignpost) }

        phase = .starting
        updater.startChecking()

        // Fast path: restore cached harness installations (<1ms stat check) so
        // the cached sidebar and last session open immediately without blocking
        // on login-shell initialization (`zsh -lc`).
        let restoredFromCache = harnesses.restoreCachedInstallations()
        if !restoredFromCache {
            await harnesses.refresh()
        }

        if let descriptor = preferredHarness() {
            activeHarness = descriptor
            // Older builds allowed an installed harness with no adapter to be
            // saved as the default, then silently launched Pi instead.  Repair
            // that stale preference so Settings and new chats agree.
            if preferences.defaultHarnessID != descriptor.id,
               !harnesses.usableHarnesses.contains(where: { $0.id == preferences.defaultHarnessID }) {
                preferences.defaultHarnessID = descriptor.id
                preferences.persist()
            }
            discoveryDetail = nil
            phase = .ready
            isOnboardingPresented = false
            installCachedIndex()

            // Refresh session index and (if booted from cache) verify harness
            // discovery + providers asynchronously so first paint & session
            // restore never stall behind full-disk scans or login shells.
            Task { [weak self] in
                await self?.refreshIndex()
            }
            if restoredFromCache {
                Task { [weak self] in
                    guard let self else { return }
                    await self.harnesses.refresh()
                    self.synchronizeProviders()
                }
            } else {
                Task { [weak self] in
                    self?.synchronizeProviders()
                }
            }

            if let key = pendingNotificationControllerKey {
                pendingNotificationControllerKey = nil
                await openSession(forControllerKey: key)
                if selectedSessionKey == nil {
                    restoreLastSession()
                }
            } else {
                restoreLastSession()
            }
        } else {
            synchronizeProviders()
            let detail = harnesses.missingDetail[.pi]
                ?? L10n.string("No coding-agent harness with a PiCode adapter is installed.")
            discoveryDetail = detail
            phase = .needsPi(detail: detail)
            isOnboardingPresented = true
        }
    }

    /// The harness new sessions should use: the user's default when it is
    /// installed with a working adapter, otherwise Pi, otherwise any usable one.
    private func preferredHarness() -> HarnessDescriptor? {
        let usable = harnesses.usableHarnesses
        if let preferred = usable.first(where: { $0.id == preferences.defaultHarnessID }) {
            return preferred
        }
        if let pi = usable.first(where: { $0.id == .pi }) { return pi }
        return usable.first
    }

    /// The harness a new chat in `projectPath` should run on, honouring a
    /// project override when that harness is installed.
    func harness(forProject path: String) -> HarnessDescriptor? {
        let settings = preferences.projectSettings(for: CanonicalPath.of(path))
        let desired = settings.harness ?? preferences.defaultHarnessID
        let usable = harnesses.usableHarnesses
        if let match = usable.first(where: { $0.id == desired }) { return match }
        return preferredHarness()
    }

    func retryDiscovery() async {
        isOnboardingPresented = true
        await launch()
    }

    /// Re-export the neutral provider registry whenever installed harnesses
    /// change. A newly installed runtime receives every existing provider.
    func synchronizeProviders() {
        do {
            try ProviderRegistry.synchronize(
                ProviderRegistry.providers(),
                with: harnesses.installedHarnessIDs
            )
        } catch {
            present(error: L10n.string("Provider sync failed: \(error.localizedDescription)"))
        }
    }

    /// The project's chosen model as a `provider/model` id. A model picked from a
    /// custom provider arrives unqualified and is paired with its provider; a
    /// qualified id is passed through untouched.
    func qualifiedModel(for projectKey: String, harness: HarnessDescriptor) -> String? {
        let settings = preferences.projectSettings(for: ProjectIdentity.normalizeProjectKey(projectKey))
        guard let model = settings.modelID, !model.isEmpty else { return nil }
        if model.contains("/") { return model }
        guard let provider = settings.providerID, !provider.isEmpty else { return model }
        guard HarnessProviderCatalog.supports(providerID: provider, on: harness.id) else { return nil }
        return "\(provider)/\(model)"
    }

    // MARK: - Index maintenance

    @ObservationIgnored private var indexRefreshInFlight = false
    @ObservationIgnored private var needsAnotherIndexRefresh = false

    func refreshIndex() async {
        guard phase.isReady else { return }
        if indexRefreshInFlight {
            needsAnotherIndexRefresh = true
            return
        }
        indexRefreshInFlight = true
        defer { indexRefreshInFlight = false }

        repeat {
            needsAnotherIndexRefresh = false
            isIndexing = true
            let cachedByPath = await catalog.loadCachedRefsByPath()
            let loaded = await index.loadAllProjects(cachedByPath: cachedByPath)
            // Reconcile newly persisted sessions with their existing controllers.
            // Native IDs and file paths are different for Claude Code and Codex.
            for session in loaded.flatMap(\.sessions) {
                let canonicalResume = session.resumeIdentifier.map(CanonicalPath.of)
                guard let oldKey = controllers.first(where: {
                    $0.value.harness.id == session.harnessID
                        && ($0.value.sessionFile == session.resumeIdentifier
                            || (canonicalResume != nil
                                && $0.value.sessionFile.map(CanonicalPath.of) == canonicalResume)
                            || (session.sessionId != nil && $0.value.sessionId == session.sessionId))
                })?.key, oldKey != session.controllerKey else { continue }
                controllers[session.controllerKey] = controllers.removeValue(forKey: oldKey)
                lastAccess[session.controllerKey] = lastAccess.removeValue(forKey: oldKey)
                migrateSessionResources(from: oldKey, to: session.controllerKey)
                if selectedSessionKey == oldKey { selectedSessionKey = session.controllerKey }
            }
            projects = sort(decorate(loaded))
            catalog.save(projects: projects)
            isIndexing = false
            lastIndexedAt = Date()
        } while needsAnotherIndexRefresh && phase.isReady
    }

    private func migrateSessionResources(from oldKey: String, to newKey: String) {
        inspector.migrateWorkspace(from: oldKey, to: newKey)
        terminalSessions.migrate(from: oldKey, to: newKey)
        browserSessions.migrate(from: oldKey, to: newKey)
        sidecar.migrate(from: oldKey, to: newKey)
        subagents.migrate(from: oldKey, to: newKey)
        recordControllerKeyMigration(from: oldKey, to: newKey)
    }

    /// Draws the last persisted list the instant a disk scan begins. The scan
    /// replaces it moments later, so this only removes the empty sidebar that
    /// used to sit there while `refreshIndex()` read every file.
    private func installCachedIndex() {
        let cached = catalog.loadProjects()
        guard !cached.isEmpty else { return }
        projects = sort(decorate(cached))
    }

    /// Reloads the project index when `<agent_dir>/workspaces.json` changed outside Pie.
    func refreshWorkspacesIfModifiedExternally() async {
        guard phase.isReady else { return }
        let url = PiWorkspacesService.fileURL()
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let currentMTime = attrs?[.modificationDate] as? Date
        if currentMTime != lastWorkspacesFileMTime {
            await refreshIndex()
        }
    }

    /// Applies PiCode-owned decorations (pins, hidden flags, renames, launch
    /// folder, trust) to a freshly loaded or cached session list, and merges any
    /// named `workspaces.json` presets and explicitly added empty folders.
    private func decorate(_ loaded: [ProjectGroup]) -> [ProjectGroup] {
        let loadedWorkspaces = PiWorkspacesService.loadBestEffort()
        workspacePresets = loadedWorkspaces.document.workspaces
        workspacesLoadError = loadedWorkspaces.error
        let wsAttrs = try? FileManager.default.attributesOfItem(atPath: PiWorkspacesService.fileURL().path)
        lastWorkspacesFileMTime = wsAttrs?[.modificationDate] as? Date
        let presetByName = Dictionary(
            workspacePresets.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let trustService = ProjectTrustService()

        var result = loaded
            .filter { !preferences.hiddenProjects.contains(ProjectIdentity.normalizeProjectKey($0.id)) }
            .map { project in
            var project = project
            if let presetName = project.workspacePresetName, let preset = presetByName[presetName] {
                project.path = preset.resolvedPrimaryRoot()
                project.roots = preset.resolvedRoots()
                project.name = preset.name
            }
            let key = project.settingsKey
            project.isPinned = preferences.pinnedProjects.contains(key)
            project.trustState = trustService.state(for: project.path)
            project.addedAt = preferences.addedProjectDates[key]
            let settings = preferences.projectSettings(for: key)
            if !settings.name.isEmpty { project.name = settings.name }
            if !project.isWorkspace, !settings.directory.isEmpty {
                project.workingDirectory = CanonicalPath.of(settings.directory)
            }
            var sessions = project.sessions.filter { !preferences.hiddenSessions.contains($0.id) }
            for sessionIndex in sessions.indices {
                sessions[sessionIndex].isPinned = preferences.pinnedSessions.contains(sessions[sessionIndex].id)
            }
            project.sessions = sessions
            return project
        }

        let existingIDs = Set(result.map(\.id))
        let fm = FileManager.default

        // Merge named multi-root workspaces declared in `<agent_dir>/workspaces.json`
        // even before they have any recorded sessions on disk.
        for preset in workspacePresets {
            let wsID = ProjectIdentity.workspaceProjectID(for: preset.name)
            guard !existingIDs.contains(wsID),
                  !preferences.hiddenProjects.contains(wsID) else { continue }
            let primaryPath = preset.resolvedPrimaryRoot()
            let settings = preferences.projectSettings(for: wsID)
            result.append(ProjectGroup(
                id: wsID,
                path: primaryPath,
                name: settings.name.isEmpty ? preset.name : settings.name,
                sessions: [],
                kind: .workspace(presetName: preset.name),
                roots: preset.resolvedRoots(),
                isPinned: preferences.pinnedProjects.contains(wsID),
                trustState: trustService.state(for: primaryPath),
                workingDirectory: nil,
                addedAt: preferences.addedProjectDates[wsID]
            ))
        }

        let mergedIDs = Set(result.map(\.id))
        for (rawKey, addedAt) in preferences.addedProjectDates
            where !ProjectIdentity.isWorkspaceProjectID(rawKey)
                && !mergedIDs.contains(rawKey)
                && !preferences.hiddenProjects.contains(CanonicalPath.of(rawKey)) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: rawKey, isDirectory: &isDir), isDir.boolValue else { continue }
            let settings = preferences.projectSettings(for: rawKey)
            result.append(ProjectGroup(
                id: rawKey,
                path: rawKey,
                name: settings.name.isEmpty ? URL(fileURLWithPath: rawKey).lastPathComponent : settings.name,
                sessions: [],
                kind: .folder,
                roots: [],
                isPinned: preferences.pinnedProjects.contains(rawKey),
                trustState: trustService.state(for: rawKey),
                workingDirectory: settings.directory.isEmpty ? nil : CanonicalPath.of(settings.directory),
                addedAt: addedAt
            ))
        }
        return result
    }

    private func sort(_ projects: [ProjectGroup]) -> [ProjectGroup] {
        projects
            .map { project -> ProjectGroup in
                var copy = project
                copy.sessions.sort { lhs, rhs in
                    if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                    return lhs.updatedAt > rhs.updatedAt
                }
                return copy
            }
            .sorted { lhs, rhs in
                if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
                return lhs.mostRecentActivity > rhs.mostRecentActivity
            }
    }

    func project(for idOrPath: String) -> ProjectGroup? {
        let normalized = ProjectIdentity.normalizeProjectKey(idOrPath)
        if let exactID = projects.first(where: { $0.id == normalized }) {
            return exactID
        }
        guard !ProjectIdentity.isWorkspaceProjectID(normalized) else { return nil }
        return projects.first { $0.path == normalized }
    }

    var selectedProject: ProjectGroup? {
        if let selectedProjectID, let hit = project(for: selectedProjectID) {
            return hit
        }
        return selectedProjectPath.flatMap(project(for:))
    }

    var activeController: PiSessionController? {
        selectedSessionKey.flatMap { controllers[$0] }
    }

    var isActiveSessionBusy: Bool { activeController?.hasPendingWork ?? false }

    /// Returns in-memory `"new:..."` sessions belonging to `projectID` that have
    /// already started (have transcript items or work in flight) and have not yet
    /// appeared in `persistedSessions`.
    ///
    /// Empty, unsent `"new:..."` drafts are intentionally omitted from the sidebar
    /// so landing on the empty composer or clicking "New chat" does not show a
    /// placeholder `"New session · in memory"` row before a session actually exists.
    ///
    /// `pi-rs` allocates a deferred `sessionFile` path at process startup before the
    /// `.jsonl` file is materialized on disk, so ephemerality must be determined by
    /// whether the session is already present in `persistedSessions` rather than
    /// `controller.sessionFile == nil`.
    func ephemeralSessions(
        forProjectID projectID: String,
        projectPath: String,
        persistedSessions: [SessionRef]
    ) -> [SessionRef] {
        let harnessID = preferences.defaultHarnessID
        var result: [SessionRef] = []
        for (key, controller) in controllers {
            guard key.hasPrefix("new:"),
                  controller.harness.id == harnessID,
                  controller.groupingProjectID == projectID else { continue }
            guard controller.hasTranscriptItems || controller.hasPendingWork else {
                continue
            }
            if Self.isControllerIndexed(controller, in: persistedSessions) {
                continue
            }
            let timestamp = lastAccess[key] ?? Date()
            result.append(SessionRef(
                id: key,
                sessionId: controller.sessionId,
                filePath: nil,
                name: controller.sessionName,
                cwd: controller.projectPath.isEmpty ? projectPath : controller.projectPath,
                createdAt: timestamp,
                updatedAt: timestamp,
                messageCount: controller.hasTranscriptItems ? 1 : 0,
                firstUserMessage: controller.firstUserMessageText,
                parentSession: nil,
                isPinned: false,
                isEphemeral: true,
                harnessID: controller.harness.id,
                mainRepositoryRoot: controller.worktreeIdentity?.mainRepositoryRoot,
                worktreeBranch: controller.worktreeIdentity?.branch,
                workspacePresetName: controller.workspacePresetName,
                workspaceRoots: controller.workspaceRoots
            ))
        }
        result.sort { lhs, rhs in
            if lhs.updatedAt != rhs.updatedAt { return lhs.updatedAt > rhs.updatedAt }
            return lhs.id < rhs.id
        }
        return result
    }

    private static func isControllerIndexed(
        _ controller: PiSessionController,
        in persistedSessions: [SessionRef]
    ) -> Bool {
        let canonicalFile = controller.sessionFile.flatMap { $0.isEmpty ? nil : CanonicalPath.of($0) }
        let sessionId = controller.sessionId.flatMap { $0.isEmpty ? nil : $0 }
        guard canonicalFile != nil || sessionId != nil else { return false }
        return persistedSessions.contains { session in
            guard session.harnessID == controller.harness.id else { return false }
            if let canonicalFile,
               let resume = session.resumeIdentifier, !resume.isEmpty,
               CanonicalPath.of(resume) == canonicalFile {
                return true
            }
            if let sessionId, session.sessionId == sessionId {
                return true
            }
            return false
        }
    }

    // MARK: - Session lifecycle

    /// Draft key used before a session file exists.
    static func ephemeralKey(projectPath: String, id: String) -> String {
        "new:\(CanonicalPath.of(projectPath)):\(id)"
    }

    static func key(forSessionPath path: String) -> String { "session:\(path)" }

    func open(session: SessionRef) async {
        if session.isEphemeral {
            if let existing = controllers[session.controllerKey] {
                guard selectedSessionKey != session.controllerKey else { return }
                recordNavigation(to: session.controllerKey)
                selectedProjectID = existing.groupingProjectID
                selectedProjectPath = CanonicalPath.of(existing.mainProjectPath)
                selectedSessionKey = session.controllerKey
                if NSApp.isActive { existing.markAttentionRead() }
                lastAccess[session.controllerKey] = Date()
                return
            }
            if activeController?.harness.id == session.harnessID { return }
        }
        let switchSP = PiPerfSignpost.begin("session.open")
        defer { PiPerfSignpost.end("session.open", switchSP) }

        if await isLegacyV3SessionAsync(session) {
            presentLegacyV3Notice(for: session)
            return
        }
        let harness = HarnessDescriptor.descriptor(for: session.harnessID)
        guard harnesses.isInstalled(harness.id) else {
            present(error: L10n.string("Install \(harness.displayName) to resume this session."))
            return
        }
        let path = session.resumeIdentifier
        let key = session.controllerKey
        let canonicalCWD = CanonicalPath.of(session.cwd)
        guard FileManager.default.fileExists(atPath: canonicalCWD) else {
            if session.isWorktreeSession {
                present(error: L10n.string("This session's worktree folder (\(canonicalCWD.abbreviatingHomeDirectory)) no longer exists on disk."))
            } else {
                present(error: L10n.string("Project folder (\(canonicalCWD.abbreviatingHomeDirectory)) no longer exists on disk."))
            }
            return
        }
        migratedControllerKeys.removeValue(forKey: key)
        activeOpenStartTask?.cancel()
        activeOpenStartTask = nil
        sessionOpenRevision += 1
        let openingRevision = sessionOpenRevision
        sessionOpeningKey = key
        let groupingProjectID = session.groupingProjectID
        let groupingProjectPath = CanonicalPath.of(session.mainRepositoryRoot ?? session.cwd)
        let resolvedWorkspaceRoots: [WorkspaceRootDescriptor]
        if !session.workspaceRoots.isEmpty {
            resolvedWorkspaceRoots = session.workspaceRoots
        } else if let presetName = session.workspacePresetName,
                  let preset = workspacePresets.first(where: { $0.name == presetName }) {
            resolvedWorkspaceRoots = preset.resolvedRoots()
        } else {
            resolvedWorkspaceRoots = []
        }
        recordNavigation(to: key)
        // An existing session keeps the folder it was created in. Only the
        // system prompt is a property of the project rather than of the session,
        // so it follows the session when it is resumed.
        let settings = preferences.projectSettings(for: groupingProjectID)
        selectedProjectID = groupingProjectID
        selectedProjectPath = groupingProjectPath
        selectedSessionKey = key
        controllers[key]?.markAttentionRead()
        if preferences.lastProjectPath != groupingProjectID {
            preferences.lastProjectPath = groupingProjectID
            preferences.persist()
        }
        await activate(key: key,
                       projectPath: session.cwd,
                       settingsProjectPath: groupingProjectID,
                       sessionFile: path,
                       workspacePresetName: session.workspacePresetName,
                       workspaceRoots: resolvedWorkspaceRoots,
                       workspaceConfineToRoots: session.workspaceConfineToRoots,
                       systemPrompt: settings.systemPrompt,
                       harness: harness,
                       cancellableAsActiveOpen: true)
        if sessionOpenRevision == openingRevision, selectedSessionKey == key {
            sessionOpenCompletedRevision = openingRevision
        }
    }

    func handleNotificationSelection(controllerKey key: String) {
        guard phase.isReady else {
            pendingNotificationControllerKey = key
            return
        }
        Task { await openSession(forControllerKey: key) }
    }

    /// Resolves a tool permission prompt directly from a macOS notification banner
    /// action without activating or foregrounding the main window.
    func handleNotificationPermissionAction(
        controllerKey key: String,
        requestID: String,
        allow: Bool
    ) {
        respondToPermissionFromExternalTrigger(
            controllerKey: key,
            requestID: requestID,
            decision: allow ? .allowOnce : .reject(reason: nil)
        )
    }

    /// Resolves a pending permission prompt on a live controller (used by
    /// MenuBarExtra inline buttons and macOS actionable notifications).
    @discardableResult
    func respondToPermissionFromExternalTrigger(
        controllerKey key: String,
        requestID: String,
        decision: PiPermissionDecision
    ) -> Bool {
        let resolvedKey = resolveControllerKey(key)
        let controller = controllers[resolvedKey]
            ?? controllers[key]
            ?? controllers.values.first(where: { candidate in
                candidate.harness.id == .pi
                    && candidate.sessionFile.map(AppState.key(forSessionPath:)) == resolvedKey
            })
            ?? controllers.values.first(where: { candidate in
                candidate.pendingPermissionRequests.contains(where: { $0.id == requestID })
            })
        guard let controller,
              let request = controller.pendingPermissionRequests.first(where: { $0.id == requestID }) else {
            return false
        }
        controller.respondToPermission(request, decision: decision)
        return true
    }

    private func recordControllerKeyMigration(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        let target = resolveControllerKey(newKey)
        guard target != oldKey else { return }
        migratedControllerKeys[oldKey] = target
    }

    private func resolveControllerKey(_ key: String) -> String {
        var current = key
        var visited: Set<String> = [current]
        while let next = migratedControllerKeys[current], visited.insert(next).inserted {
            current = next
        }
        return current
    }

    func openSession(forControllerKey key: String) async {
        let resolvedKey = resolveControllerKey(key)
        isPalettePresented = false
        if let session = projects.lazy.flatMap(\.sessions).first(where: { $0.controllerKey == resolvedKey }) {
            await open(session: session)
        } else if let controller = controllers[resolvedKey]
            ?? controllers.values.first(where: { $0.harness.id == .pi && $0.sessionFile.map(AppState.key(forSessionPath:)) == resolvedKey }) {
            let activeKey = controllerKey(for: controller) ?? resolvedKey
            recordNavigation(to: activeKey)
            selectedSessionKey = activeKey
            selectedProjectID = controller.groupingProjectID
            selectedProjectPath = CanonicalPath.of(controller.mainProjectPath)
            controller.markAttentionRead()
            lastAccess[activeKey] = Date()
        }
    }

    var worktreeService: GitWorktreeService {
        GitWorktreeService(executable: preferences.resolvedGitExecutableURL)
    }

    /// Starts a new chat in `project` (either a single-folder project or a named
    /// multi-root workspace backed by `<agent_dir>/workspaces.json`).
    func startNewSession(
        project: ProjectGroup,
        harnessOverride: HarnessDescriptor? = nil,
        workspaceModeOverride: NewSessionWorkspaceMode? = nil
    ) async {
        await startNewSession(
            projectPath: project.id,
            harnessOverride: harnessOverride,
            workspaceModeOverride: workspaceModeOverride
        )
    }

    /// Starts a new chat. `projectPath` may be either a canonical folder path or
    /// a named workspace project ID (`"workspace:<name>"`).
    func startNewSession(
        projectPath: String,
        harnessOverride: HarnessDescriptor? = nil,
        workspaceModeOverride: NewSessionWorkspaceMode? = nil
    ) async {
        let projectKey = ProjectIdentity.normalizeProjectKey(projectPath)
        let workspacePresetName = ProjectIdentity.workspacePresetName(fromProjectID: projectKey)
        let matchedPreset = workspacePresetName.flatMap { name in
            workspacePresets.first(where: { $0.name == name })
        }
        let matchedProject = project(for: projectKey)

        let canonicalPrimaryDir: String
        let workspaceRoots: [WorkspaceRootDescriptor]
        let confineToRoots: Bool
        if let matchedPreset {
            canonicalPrimaryDir = matchedPreset.resolvedPrimaryRoot()
            workspaceRoots = matchedPreset.resolvedRoots()
            confineToRoots = matchedPreset.confineToRoots
        } else if let matchedProject, matchedProject.isWorkspace {
            canonicalPrimaryDir = CanonicalPath.of(matchedProject.path)
            workspaceRoots = matchedProject.effectiveRoots
            confineToRoots = false
        } else {
            canonicalPrimaryDir = CanonicalPath.of(projectPath)
            workspaceRoots = []
            confineToRoots = false
        }

        guard let harness = harnessOverride ?? harness(forProject: projectKey) else { return }
        let settings = preferences.projectSettings(for: projectKey)
        // New chats honour the project's chosen folder; named workspaces always launch
        // in their declared `primaryRoot`.
        let launchDirectory = (workspacePresetName == nil && !settings.directory.isEmpty)
            ? CanonicalPath.of(settings.directory)
            : canonicalPrimaryDir

        let effectiveMode = workspaceModeOverride ?? preferences.defaultNewSessionWorkspaceMode
        if effectiveMode == .worktree,
           let mainRoot = await worktreeService.resolveMainRepositoryRoot(for: launchDirectory) {
            await startNewWorktreeSession(
                projectPath: mainRoot,
                workspacePresetName: workspacePresetName,
                workspaceRoots: workspaceRoots,
                branchName: nil,
                baseRef: nil,
                harnessOverride: harness
            )
            return
        }

        // Managed Local Daemon Mode: route new Pi sessions through this Mac's local
        // `pi-daemon` so iPhone/iPad can watch, approve, and hand off live.
        if preferences.syncNewSessionsViaLocalDaemon,
           harness.id == .pi,
           workspacePresetName == nil {
            if let daemonHost = await ensureLocalDaemonAttachedForSync() {
                do {
                    try await createAndOpenRemoteSession(host: daemonHost, cwd: launchDirectory)
                    return
                } catch {
                    showToast(L10n.string("Local daemon unavailable (\(error.localizedDescription)); opened local session instead."))
                }
            } else {
                showToast(L10n.string("Local daemon gateway is stopped; opened local session instead."))
            }
        }

        let key = AppState.ephemeralKey(projectPath: projectKey, id: UUID().uuidString.prefix(8).description)
        activeOpenStartTask?.cancel()
        activeOpenStartTask = nil
        recordNavigation(to: key)
        selectedProjectID = projectKey
        selectedProjectPath = canonicalPrimaryDir
        selectedSessionKey = key
        controllers[key]?.markAttentionRead()
        var preferencesChanged = false
        if preferences.expandedProjects.insert(projectKey).inserted {
            preferencesChanged = true
        }
        if preferences.lastProjectPath != projectKey {
            preferences.lastProjectPath = projectKey
            preferencesChanged = true
        }
        if preferencesChanged {
            preferences.persist()
        }
        if project(for: projectKey) == nil {
            await refreshIndex()
        }
        await activate(key: key,
                       projectPath: launchDirectory,
                       settingsProjectPath: projectKey,
                       sessionFile: nil,
                       workspacePresetName: workspacePresetName,
                       workspaceRoots: workspaceRoots,
                       workspaceConfineToRoots: confineToRoots,
                       systemPrompt: settings.systemPrompt,
                       harness: harness,
                       cancellableAsActiveOpen: true)
    }

    /// Creates an isolated Git worktree for `projectPath` and starts a new session
    /// inside it while keeping the JSONL file in the parent project's session bucket
    /// so sidebar grouping and CLI `pi --resume` stay unified.
    @discardableResult
    func startNewWorktreeSession(
        projectPath: String,
        workspacePresetName: String? = nil,
        workspaceRoots: [WorkspaceRootDescriptor] = [],
        branchName: String? = nil,
        baseRef: String? = nil,
        harnessOverride: HarnessDescriptor? = nil,
        runSetupScripts: Bool = true
    ) async -> Bool {
        let canonical = CanonicalPath.of(projectPath)
        let projectKey = workspacePresetName.map(ProjectIdentity.workspaceProjectID(for:)) ?? canonical
        guard let harness = harnessOverride ?? harness(forProject: projectKey) else { return false }

        let result: GitWorktreeCreationResult
        do {
            result = try await worktreeService.createWorktree(
                repoDirectory: canonical,
                branchName: branchName,
                baseRef: baseRef,
                checkoutSubmodules: preferences.worktreeCheckoutSubmodules
            )
        } catch {
            present(error: error.localizedDescription)
            return false
        }

        let mainRoot = result.mainRepositoryRoot
        let resolvedProjectKey = workspacePresetName.map(ProjectIdentity.workspaceProjectID(for:)) ?? mainRoot
        let settings = preferences.projectSettings(for: resolvedProjectKey)
        let bucketURL: URL
        if let workspacePresetName, !workspacePresetName.isEmpty {
            bucketURL = PiPaths.workspacePresetSessionBucketDirectory(for: workspacePresetName)
        } else {
            bucketURL = PiPaths.sessionBucketDirectory(for: mainRoot)
        }
        try? FileManager.default.createDirectory(at: bucketURL, withIntermediateDirectories: true)

        var effectiveRoots = workspaceRoots
        if !effectiveRoots.isEmpty {
            if let primaryIdx = effectiveRoots.firstIndex(where: \.isPrimary) {
                effectiveRoots[primaryIdx].path = result.worktreePath
            }
        }

        let key = AppState.ephemeralKey(projectPath: result.worktreePath, id: UUID().uuidString.prefix(8).description)
        activeOpenStartTask?.cancel()
        activeOpenStartTask = nil
        recordNavigation(to: key)
        selectedProjectID = resolvedProjectKey
        selectedProjectPath = mainRoot
        selectedSessionKey = key
        preferences.expandedProjects.insert(resolvedProjectKey)
        if preferences.lastProjectPath != resolvedProjectKey {
            preferences.lastProjectPath = resolvedProjectKey
        }
        preferences.persist()
        if project(for: resolvedProjectKey) == nil {
            await refreshIndex()
        }
        await activate(
            key: key,
            projectPath: result.worktreePath,
            settingsProjectPath: resolvedProjectKey,
            sessionFile: nil,
            sessionDirectory: bucketURL.path,
            workspacePresetName: workspacePresetName,
            workspaceRoots: effectiveRoots,
            workingDirectoryOverride: workspacePresetName != nil ? result.worktreePath : nil,
            systemPrompt: settings.systemPrompt,
            harness: harness,
            cancellableAsActiveOpen: true
        )
        showToast(L10n.string("Worktree ready: \(result.branch)"))

        if runSetupScripts {
            let scriptsConfig = projectScriptsService.loadConfiguration(projectRoot: mainRoot)
            let setupScripts = scriptsConfig.worktree.autoRunSetup ? scriptsConfig.setupScripts : []
            if !setupScripts.isEmpty {
                if projectScriptsService.isTrustedToRunScripts(projectRoot: mainRoot) {
                    let terminal = terminalSessions.session(for: key, workingDirectory: result.worktreePath)
                    setTerminalVisible(true)
                    let combined = setupScripts.map {
                        ProjectScriptsService.buildTerminalCommandLine(
                            for: $0,
                            mainRepositoryRoot: mainRoot,
                            workingDirectory: result.worktreePath,
                            branch: result.branch
                        )
                    }.joined(separator: " && ")
                    terminal.sendCommand(combined)
                    let names = setupScripts.map(\.name).joined(separator: ", ")
                    showToast(L10n.string("Running worktree setup: \(names)"), duration: 3.0)
                } else {
                    showToast(
                        L10n.string("Skipped worktree setup script because this project is not trusted yet."),
                        duration: 3.5
                    )
                }
            }
        }
        return true
    }

    var worktreeGroupStore: WorktreeGroupCatalogStore {
        WorktreeGroupCatalogStore()
    }

    /// Creates isolated linked worktrees across one or more selected repositories in a
    /// multi-repo workspace (or non-Git parent folder), mounts unselected roots at their
    /// original paths, persists the `WorktreeGroupRecord` for unified cleanup, and starts
    /// a new session grouped under the project.
    @discardableResult
    func startNewMultiRepoWorktreeSession(
        project: ProjectGroup,
        targets: [GitWorktreeService.MultiRepoWorktreeTarget],
        allProjectRoots: [WorkspaceRootDescriptor],
        harnessOverride: HarnessDescriptor? = nil,
        runSetupScripts: Bool = true
    ) async -> Bool {
        guard !targets.isEmpty else { return false }

        // Single-repo fast path: preserve exact `--workspace <preset> --cwd <worktree>` semantics
        // when isolating ONLY the primary root of a workspace preset or a single-repo folder.
        if targets.count == 1 {
            let only = targets[0]
            let primaryCanonical = CanonicalPath.of(project.launchDirectory)
            let onlyCanonical = CanonicalPath.of(only.repoDirectory)
            let isPrimaryOnly = onlyCanonical == primaryCanonical
            if !project.isMultiRoot && isPrimaryOnly {
                return await startNewWorktreeSession(
                    projectPath: only.repoDirectory,
                    workspacePresetName: project.workspacePresetName,
                    workspaceRoots: project.effectiveRoots,
                    branchName: only.branchName,
                    baseRef: only.baseRef,
                    harnessOverride: harnessOverride,
                    runSetupScripts: runSetupScripts
                )
            }
            if project.isWorkspace && isPrimaryOnly {
                return await startNewWorktreeSession(
                    projectPath: only.repoDirectory,
                    workspacePresetName: project.workspacePresetName,
                    workspaceRoots: project.effectiveRoots,
                    branchName: only.branchName,
                    baseRef: only.baseRef,
                    harnessOverride: harnessOverride,
                    runSetupScripts: runSetupScripts
                )
            }
        }

        let resolvedProjectKey = project.id
        guard let harness = harnessOverride ?? harness(forProject: resolvedProjectKey) else { return false }

        let members: [WorktreeGroupMember]
        do {
            members = try await worktreeService.createWorktreeGroup(
                targets: targets,
                checkoutSubmodules: preferences.worktreeCheckoutSubmodules
            )
        } catch {
            present(error: error.localizedDescription)
            return false
        }
        guard let firstMember = members.first else { return false }

        let worktreeByMainRoot = Dictionary(
            members.map { ($0.mainRepositoryRoot, $0.worktreePath) },
            uniquingKeysWith: { first, _ in first }
        )

        // Build final mounted roots: isolated repos point to their new worktrees,
        // non-isolated repos remain at their existing paths.
        var effectiveRoots: [WorkspaceRootDescriptor] = []
        var seenPaths: Set<String> = []
        let primaryMainCanonical = CanonicalPath.of(project.launchDirectory)
        let primaryCWD: String
        if let isolatedPrimary = worktreeByMainRoot[primaryMainCanonical] {
            primaryCWD = isolatedPrimary
        } else {
            primaryCWD = firstMember.worktreePath
        }

        // First add primaryCWD as the primary root descriptor.
        seenPaths.insert(primaryCWD)
        let primaryLabel = URL(fileURLWithPath: primaryCWD).lastPathComponent
        effectiveRoots.append(WorkspaceRootDescriptor(
            id: "primary",
            name: primaryLabel.isEmpty ? "primary" : primaryLabel,
            path: primaryCWD,
            isPrimary: true
        ))

        for root in allProjectRoots {
            let canonical = CanonicalPath.of(root.path)
            let mapped = worktreeByMainRoot[canonical] ?? canonical
            if seenPaths.insert(mapped).inserted {
                effectiveRoots.append(WorkspaceRootDescriptor(
                    id: root.id,
                    name: root.name,
                    path: mapped,
                    description: root.description,
                    isPrimary: false
                ))
            }
        }
        for member in members {
            if seenPaths.insert(member.worktreePath).inserted {
                effectiveRoots.append(WorkspaceRootDescriptor(
                    id: ProjectIdentity.sanitizeRootID(member.repoDisplayName),
                    name: member.repoDisplayName,
                    path: member.worktreePath,
                    isPrimary: false
                ))
            }
        }

        let additionalDirs = effectiveRoots
            .filter { !$0.isPrimary }
            .map(\.path)

        let bucketURL: URL
        if let presetName = project.workspacePresetName, !presetName.isEmpty {
            bucketURL = PiPaths.workspacePresetSessionBucketDirectory(for: presetName)
        } else {
            bucketURL = PiPaths.sessionBucketDirectory(for: primaryMainCanonical)
        }
        try? FileManager.default.createDirectory(at: bucketURL, withIntermediateDirectories: true)

        worktreeGroupStore.save(WorktreeGroupRecord(
            primaryWorktreePath: primaryCWD,
            workspacePresetName: project.workspacePresetName,
            members: members,
            createdAt: Date()
        ))

        let settings = preferences.projectSettings(for: resolvedProjectKey)
        let key = AppState.ephemeralKey(projectPath: primaryCWD, id: UUID().uuidString.prefix(8).description)
        activeOpenStartTask?.cancel()
        activeOpenStartTask = nil
        recordNavigation(to: key)
        selectedProjectID = resolvedProjectKey
        selectedProjectPath = primaryMainCanonical
        selectedSessionKey = key
        preferences.expandedProjects.insert(resolvedProjectKey)
        if preferences.lastProjectPath != resolvedProjectKey {
            preferences.lastProjectPath = resolvedProjectKey
        }
        preferences.persist()
        if self.project(for: resolvedProjectKey) == nil {
            await refreshIndex()
        }

        // Launch with `--cwd <primaryCWD>` + repeated `--add-dir <otherRoot>` (omitting
        // `--workspace <preset>` so supplemental worktrees override the preset's main checkouts),
        // while keeping `--session-dir` in the workspace's bucket so sidebar grouping stays unified.
        await activate(
            key: key,
            projectPath: primaryCWD,
            settingsProjectPath: resolvedProjectKey,
            sessionFile: nil,
            sessionDirectory: bucketURL.path,
            workspacePresetName: nil,
            workspaceRoots: effectiveRoots,
            additionalDirectories: additionalDirs,
            workingDirectoryOverride: primaryCWD,
            systemPrompt: settings.systemPrompt,
            harness: harness,
            cancellableAsActiveOpen: true
        )

        let summary = members.count == 1
            ? L10n.string("Worktree ready: \(firstMember.branch)")
            : L10n.string("Created \(members.count) worktrees (\(firstMember.branch))")
        showToast(summary)

        if runSetupScripts {
            var commands: [String] = []
            for member in members {
                let scriptsConfig = projectScriptsService.loadConfiguration(projectRoot: member.mainRepositoryRoot)
                let setupScripts = scriptsConfig.worktree.autoRunSetup ? scriptsConfig.setupScripts : []
                if !setupScripts.isEmpty,
                   projectScriptsService.isTrustedToRunScripts(projectRoot: member.mainRepositoryRoot) {
                    for script in setupScripts {
                        let cmd = ProjectScriptsService.buildTerminalCommandLine(
                            for: script,
                            mainRepositoryRoot: member.mainRepositoryRoot,
                            workingDirectory: member.worktreePath,
                            branch: member.branch
                        )
                        commands.append("(cd \(shellEscaped(member.worktreePath)) && \(cmd))")
                    }
                }
            }
            if !commands.isEmpty {
                let terminal = terminalSessions.session(for: key, workingDirectory: primaryCWD)
                setTerminalVisible(true)
                terminal.sendCommand(commands.joined(separator: " && "))
            }
        }
        return true
    }

    private func shellEscaped(_ path: String) -> String {
        "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    func newWorktreeChatInCurrentProject() async {
        if let project = selectedProject {
            pendingNewWorktreeProject = project
        } else if let path = selectedProjectPath ?? activeController?.mainProjectPath ?? landingProjectPath {
            _ = await startNewWorktreeSession(projectPath: path)
        } else {
            await addProject()
        }
    }

    func presentNewWorktree(for project: ProjectGroup) {
        pendingNewWorktreeProject = project
    }

    func presentWorkOnPR(for project: ProjectGroup) {
        pendingWorkOnPRProject = project
    }

    func presentProjectScripts(for project: ProjectGroup) {
        pendingProjectScriptsProject = project
    }

    @discardableResult
    func runProjectScript(
        _ script: ProjectScriptDefinition,
        in workingDirectory: String,
        mainRepositoryRoot: String,
        branch: String? = nil,
        sessionKey: String? = nil
    ) -> Bool {
        guard projectScriptsService.isTrustedToRunScripts(projectRoot: mainRepositoryRoot) else {
            present(error: ProjectScriptError.untrustedProject(mainRepositoryRoot).localizedDescription)
            return false
        }
        let resolvedKey = sessionKey ?? selectedSessionKey ?? "scripts::\(CanonicalPath.of(workingDirectory))"
        let terminal = terminalSessions.session(for: resolvedKey, workingDirectory: workingDirectory)
        setTerminalVisible(true)
        let commandLine = ProjectScriptsService.buildTerminalCommandLine(
            for: script,
            mainRepositoryRoot: mainRepositoryRoot,
            workingDirectory: workingDirectory,
            branch: branch
        )
        terminal.sendCommand(commandLine)
        showToast(L10n.string("Running script: \(script.name)"), duration: 2.5)
        return true
    }

    func presentRemoveWorktree(for session: SessionRef) {
        pendingWorktreeCleanup = session
    }

    func presentRestoreCheckpoint(checkpointID: String, in controller: PiSessionController) {
        guard let checkpoint = controller.checkpoint(id: checkpointID),
              let key = controllerKey(for: controller) ?? selectedSessionKey else { return }
        pendingCheckpointRestore = PendingCheckpointRestore(checkpoint: checkpoint, controllerKey: key)
    }

    func toggleSpeechDictation() {
        if !speechDictation.triggerActiveShortcut() {
            showToast(L10n.string("Open a chat or text editor to start voice dictation."))
        }
    }

    /// Counts other running sessions (excluding `excludingKey`) operating in any of
    /// `directories` so checkpoint restore can warn against clobbering parallel work.
    func concurrentActiveSessions(sharingDirectory directory: String, excluding excludingKey: String) -> Int {
        concurrentActiveSessions(sharingDirectories: [directory], excluding: excludingKey)
    }

    func concurrentActiveSessions(sharingDirectories directories: [String], excluding excludingKey: String) -> Int {
        let targets = Set(directories.map(CanonicalPath.of))
        guard !targets.isEmpty else { return 0 }
        return controllers.reduce(into: 0) { count, pair in
            guard pair.key != excludingKey, pair.value.runtime.isBusy else { return }
            let controllerDirs = Set(
                [CanonicalPath.of(pair.value.projectPath)]
                    + pair.value.effectiveWorkspaceRoots.map(\.path)
                    + pair.value.gitWorkspace.repositories.map(\.rootPath)
            )
            if !targets.isDisjoint(with: controllerDirs) {
                count += 1
            }
        }
    }

    /// Safely tears down any active controller/terminal/browser tied to `session`'s
    /// worktree (or multi-repo worktree group), runs configured trusted cleanup scripts
    /// while folders still exist, and removes all linked worktrees from Git.
    func removeWorktree(
        for session: SessionRef,
        force: Bool,
        deleteBranch: Bool,
        runCleanupScripts: Bool = true
    ) async -> String? {
        let worktreePath = CanonicalPath.of(session.cwd)
        let groupRecord = worktreeGroupStore.load(primaryWorktreePath: worktreePath)
        let memberWorktreePaths: Set<String>
        if let groupRecord, !groupRecord.members.isEmpty {
            memberWorktreePaths = Set(groupRecord.members.map { CanonicalPath.of($0.worktreePath) }).union([worktreePath])
        } else {
            memberWorktreePaths = [worktreePath]
        }

        let matchingKeys = controllers
            .filter { _, controller in
                let controllerPaths = Set(
                    [CanonicalPath.of(controller.projectPath)] + controller.effectiveWorkspaceRoots.map(\.path)
                )
                return !controllerPaths.isDisjoint(with: memberWorktreePaths)
            }
            .map(\.key)
        for key in matchingKeys {
            guard confirmExclusiveDirtyBuffers(
                forSessionKey: key,
                singleFileDetail: { name in
                    L10n.string("“\(name)” has unsaved changes. Save before removing this worktree?")
                },
                multipleFilesDetail: { summary in
                    L10n.string("Save changes to \(summary) before removing this worktree?")
                }
            ) else {
                return L10n.string("Worktree removal cancelled.")
            }
        }

        if let groupRecord, groupRecord.members.count > 1 {
            if runCleanupScripts {
                for member in groupRecord.members where FileManager.default.fileExists(atPath: member.worktreePath) {
                    let scriptsConfig = projectScriptsService.loadConfiguration(projectRoot: member.mainRepositoryRoot)
                    let cleanupScripts = scriptsConfig.worktree.autoRunCleanup ? scriptsConfig.cleanupScripts : []
                    guard !cleanupScripts.isEmpty,
                          projectScriptsService.isTrustedToRunScripts(projectRoot: member.mainRepositoryRoot) else {
                        continue
                    }
                    for script in cleanupScripts {
                        do {
                            let result = try await projectScriptsService.runScript(
                                script,
                                in: member.worktreePath,
                                mainRepositoryRoot: member.mainRepositoryRoot,
                                branch: member.branch,
                                timeoutSeconds: 60
                            )
                            if !result.succeeded && !force {
                                let detail = result.combinedOutput.isEmpty
                                    ? L10n.string("Exit code \(result.exitCode)")
                                    : result.combinedOutput
                                return L10n.string("Cleanup script “\(script.name)” failed in \(member.repoDisplayName): \(detail)")
                            }
                        } catch {
                            if !force {
                                return error.localizedDescription
                            }
                        }
                    }
                }
            }

            for key in matchingKeys {
                closeSession(key: key)
                sidecar.teardown(for: key, deleteBinding: false)
            }

            do {
                try await worktreeService.removeWorktreeGroup(
                    members: groupRecord.members,
                    force: force,
                    deleteBranch: deleteBranch
                )
            } catch {
                return error.localizedDescription
            }

            worktreeGroupStore.remove(primaryWorktreePath: worktreePath)
            showToast(L10n.string("Removed \(groupRecord.members.count) worktrees"))
            await refreshIndex()
            return nil
        }

        if runCleanupScripts, FileManager.default.fileExists(atPath: worktreePath) {
            let mainRoot = session.mainRepositoryRoot ?? worktreePath
            let scriptsConfig = projectScriptsService.loadConfiguration(projectRoot: mainRoot)
            let cleanupScripts = scriptsConfig.worktree.autoRunCleanup ? scriptsConfig.cleanupScripts : []
            if !cleanupScripts.isEmpty,
               projectScriptsService.isTrustedToRunScripts(projectRoot: mainRoot) {
                for script in cleanupScripts {
                    do {
                        let result = try await projectScriptsService.runScript(
                            script,
                            in: worktreePath,
                            mainRepositoryRoot: mainRoot,
                            branch: session.worktreeBranch,
                            timeoutSeconds: 60
                        )
                        if !result.succeeded && !force {
                            let detail = result.combinedOutput.isEmpty
                                ? L10n.string("Exit code \(result.exitCode)")
                                : result.combinedOutput
                            return L10n.string("Cleanup script “\(script.name)” failed: \(detail)")
                        }
                    } catch {
                        if !force {
                            return error.localizedDescription
                        }
                    }
                }
            }
        }

        for key in matchingKeys {
            closeSession(key: key)
            sidecar.teardown(for: key, deleteBinding: false)
        }

        do {
            try await worktreeService.removeWorktree(
                worktreePath: worktreePath,
                mainRepositoryRoot: session.mainRepositoryRoot,
                force: force,
                deleteBranch: deleteBranch
            )
        } catch {
            return error.localizedDescription
        }

        worktreeGroupStore.remove(primaryWorktreePath: worktreePath)
        showToast(L10n.string("Removed worktree \(session.worktreeBranch ?? URL(fileURLWithPath: worktreePath).lastPathComponent)"))
        await refreshIndex()
        return nil
    }

    /// Start a chat in the project the user is already working in. The project
    /// *identity* comes first (the path the sidebar groups by), not the running
    /// controller's folder: a project can be pointed at a different launch folder,
    /// and the next chat must still be the same project. Only when there is no
    /// project at all does this fall back to the folder picker, because a picker is
    /// a different action than the button promises.
    func newChatInCurrentProject() async {
        if let key = selectedProject?.id ?? selectedProjectID ?? activeController?.groupingProjectID
            ?? selectedProjectPath ?? landingProjectPath {
            await startNewSession(projectPath: key)
        } else {
            await addProject()
        }
    }

    /// Opening a project from the palette: go to its most recent chat, or start a
    /// new one when the project has none yet. Selecting the project first means the
    /// sidebar and header follow even if the chat open fails.
    func open(project: ProjectGroup) async {
        selectProject(project.id)
        if let mostRecent = project.sessions.first {
            await open(session: mostRecent)
        } else {
            await startNewSession(project: project)
        }
    }

    private func activate(key: String,
                          projectPath: String,
                          settingsProjectPath: String? = nil,
                          sessionFile: String?,
                          sessionDirectory: String? = nil,
                          workspacePresetName: String? = nil,
                          workspaceRoots: [WorkspaceRootDescriptor] = [],
                          workspaceConfineToRoots: Bool = false,
                          additionalDirectories: [String] = [],
                          workingDirectoryOverride: String? = nil,
                          systemPrompt: String?,
                          harness: HarnessDescriptor,
                          cancellableAsActiveOpen: Bool = false) async {
        if let existing = controllers[key] {
            wireAttentionCallbacks(for: existing)
            if selectedSessionKey == key && NSApp.isActive {
                existing.markAttentionRead()
            }
            existing.onLegacyV3Blocked = { [weak self] path in
                self?.presentLegacyV3Notice(forFilePath: path, fallbackProjectPath: projectPath, harnessID: harness.id)
            }
            lastAccess[key] = Date()
            // An already-connected controller stays synchronized via its live
            // RPC event stream; avoid re-running an 8-RPC waterfall on every
            // sidebar switch unless it hasn't started or loaded its transcript yet.
            if existing.connection == .idle {
                let startTask = Task<Void, Never> { @MainActor [weak existing] in
                    guard let existing else { return }
                    await existing.start()
                }
                if cancellableAsActiveOpen {
                    activeOpenStartTask = startTask
                }
                await startTask.value
                if cancellableAsActiveOpen && activeOpenStartTask == startTask {
                    activeOpenStartTask = nil
                }
            } else if !existing.connection.isConnected || (!existing.hasTranscriptItems && existing.sessionFile != nil) {
                await existing.refreshAll()
            } else {
                Task { [weak existing] in
                    await existing?.refreshGit(immediately: false)
                }
            }
            pruneControllers()
            return
        }
        guard let installation = harnesses.installation(for: harness.id) else {
            present(error: L10n.string("\(harness.displayName) is not installed."))
            return
        }
        let resolvedSettingsPath = settingsProjectPath ?? projectPath
        let cachedTrustState = project(for: resolvedSettingsPath)?.trustState ?? .unknown
        let backends = resolveSessionBackends(
            for: nil,
            cwd: projectPath,
            sessionID: nil,
            workspaceRoots: workspaceRoots
        )
        let controller = PiSessionController(
            projectPath: projectPath,
            sessionFile: sessionFile,
            sessionDirectory: sessionDirectory,
            workspacePresetName: workspacePresetName,
            workspaceRoots: workspaceRoots,
            workspaceConfineToRoots: workspaceConfineToRoots,
            additionalDirectories: additionalDirectories,
            workingDirectoryOverride: workingDirectoryOverride,
            runtimeFactory: backends.runtimeFactory,
            workspaceBackend: backends.workspaceBackend,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            systemPrompt: systemPrompt,
            modelOverride: qualifiedModel(for: resolvedSettingsPath, harness: harness),
            initialTrustState: cachedTrustState,
            harness: harness
        )
        wireAttentionCallbacks(for: controller)
        controller.onWorkspaceChanged = { [weak self] _ in
            guard let self else { return }
            Task { await self.refreshIndex() }
        }
        controller.onSubagentRegistryUpdated = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.subagents.refreshOpenTabs(for: controller)
        }
        controllers[key] = controller
        controller.onSessionForked = { [weak self, weak controller] in
            guard let self, let controller, let path = controller.sessionFile else { return }
            let newKey = AppState.key(forSessionPath: path)
            let oldKeys = self.controllers.filter { $0.value === controller }.map(\.key)
            let wasSelected = oldKeys.contains { $0 == self.selectedSessionKey }
            for oldKey in oldKeys where oldKey != newKey {
                self.controllers.removeValue(forKey: oldKey)
                self.lastAccess.removeValue(forKey: oldKey)
                self.migrateSessionResources(from: oldKey, to: newKey)
            }
            self.controllers[newKey] = controller
            self.lastAccess[newKey] = Date()
            if wasSelected { self.selectedSessionKey = newKey }
            self.showToast(L10n.string("Branched — you are now in the new chat"))
            Task { await self.refreshIndex() }
        }
        controller.onLegacyV3Blocked = { [weak self] path in
            self?.presentLegacyV3Notice(forFilePath: path, fallbackProjectPath: projectPath, harnessID: harness.id)
        }
        lastAccess[key] = Date()
        let startTask = Task<Void, Never> { @MainActor [weak controller] in
            guard let controller else { return }
            await controller.start()
        }
        if cancellableAsActiveOpen {
            activeOpenStartTask = startTask
        }
        await startTask.value
        if cancellableAsActiveOpen && activeOpenStartTask == startTask {
            activeOpenStartTask = nil
        }
        pruneControllers()
    }

    func selectProject(_ idOrPath: String) {
        let normalized = ProjectIdentity.normalizeProjectKey(idOrPath)
        selectedProjectID = normalized
        if let matched = project(for: normalized) {
            selectedProjectPath = matched.path
        } else if let presetName = ProjectIdentity.workspacePresetName(fromProjectID: normalized),
                  let preset = workspacePresets.first(where: { $0.name == presetName }) {
            selectedProjectPath = preset.resolvedPrimaryRoot()
        } else if !ProjectIdentity.isWorkspaceProjectID(normalized) {
            selectedProjectPath = normalized
        }
        preferences.lastProjectPath = normalized
        preferences.persist()
    }

    // MARK: - Project settings

    /// Project a settings sheet was requested for. The sidebar owns the request
    /// (it is where the menu lives) and the window owns the sheet, so the two
    /// meet here rather than one reaching into the other's view state.
    var pendingProjectSettings: ProjectGroup?

    /// Project a deletion confirmation sheet was requested for from the sidebar
    /// or command palette.
    var pendingProjectDeletion: ProjectGroup?

    /// Modal sheet for creating or editing a named multi-root workspace synced with
    /// `<agent_dir>/workspaces.json`.
    var pendingWorkspaceEditor: PendingWorkspaceEditor?

    func presentWorkspaceEditor(_ request: PendingWorkspaceEditor) {
        pendingWorkspaceEditor = request
    }

    func presentEditWorkspace(for project: ProjectGroup) {
        if let presetName = project.workspacePresetName {
            pendingWorkspaceEditor = PendingWorkspaceEditor(
                editingPresetName: presetName,
                openAfterSave: false
            )
        } else {
            pendingWorkspaceEditor = PendingWorkspaceEditor(
                promotingSourceProject: project,
                initialName: project.name,
                initialPrimaryRoot: project.launchDirectory,
                openAfterSave: true
            )
        }
    }

    func projectSettings(for project: ProjectGroup) -> ProjectSettings {
        preferences.projectSettings(for: project.settingsKey)
    }

    func presentProjectSettings(_ project: ProjectGroup) {
        pendingProjectSettings = project
    }

    func presentDeleteProject(_ project: ProjectGroup) {
        pendingProjectDeletion = project
    }

    /// Saves the project's PiCode-only settings and rebuilds the index so the
    /// sidebar and header pick up the new name at once.
    func updateProjectSettings(_ settings: ProjectSettings, for project: ProjectGroup) async {
        preferences.setProjectSettings(settings, for: project.settingsKey)
        await refreshIndex()
    }

    /// Creates or updates a named multi-root workspace preset inside
    /// `<agent_dir>/workspaces.json` and optionally opens it right away.
    @discardableResult
    func saveWorkspacePreset(
        _ preset: WorkspacePreset,
        replacingName: String? = nil,
        openAfterSave: Bool = false
    ) async throws -> ProjectGroup? {
        let updatedDoc = try PiWorkspacesService.upsert(
            preset,
            replacingName: replacingName
        )
        let savedName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let newID = ProjectIdentity.workspaceProjectID(for: savedName)
        if let replacingName, replacingName != savedName {
            let oldID = ProjectIdentity.workspaceProjectID(for: replacingName)
            let oldSettings = preferences.projectSettings(for: oldID)
            if !oldSettings.isEmpty {
                preferences.setProjectSettings(oldSettings, for: newID)
                preferences.setProjectSettings(ProjectSettings(), for: oldID)
            }
            if preferences.pinnedProjects.remove(oldID) != nil {
                preferences.pinnedProjects.insert(newID)
            }
            if preferences.expandedProjects.remove(oldID) != nil {
                preferences.expandedProjects.insert(newID)
            }
            preferences.forgetAddedProject(oldID)
        }
        preferences.rememberAddedProject(newID)
        preferences.expandedProjects.insert(newID)
        preferences.persist()
        workspacePresets = updatedDoc.workspaces
        await refreshIndex()
        let group = project(for: newID)
        if openAfterSave {
            selectProject(newID)
            await startNewSession(projectPath: newID)
        }
        return group
    }

    /// Promotes a single-folder project (e.g., after adding additional folders or
    /// auto-discovering sub-repositories) into a named `workspaces.json` preset.
    /// Removes the original folder entry only if it had no historical sessions so
    /// existing single-folder history is never lost.
    @discardableResult
    func promoteFolderToWorkspace(
        sourceProject: ProjectGroup,
        preset: WorkspacePreset,
        openAfterSave: Bool = true
    ) async throws -> ProjectGroup? {
        let group = try await saveWorkspacePreset(
            preset,
            replacingName: nil,
            openAfterSave: openAfterSave
        )
        if !sourceProject.isWorkspace && sourceProject.sessions.isEmpty {
            preferences.forgetAddedProject(sourceProject.path)
            await refreshIndex()
        }
        showToast(L10n.string("Saved workspace “\(preset.name)” to workspaces.json"))
        return group
    }

    // MARK: - Session rename

    /// Session a rename was requested for. The sidebar owns the request — its
    /// context menu is where the action lives — and the window owns the sheet, so
    /// the two meet here rather than one reaching into the other's view state.
    var pendingSessionRename: SessionRef?

    func presentRename(session: SessionRef) {
        pendingSessionRename = session
    }

    /// Ask Pi to name a session. A chat that is not on screen is opened just far
    /// enough to talk to it: `set_session_name` acts on the session Pi has loaded,
    /// so a controller has to exist (it is pruned like any other idle one
    /// afterwards). Pi owns the session file, so the name is Pi's write; PiCode
    /// never edits the file itself.
    func rename(session: SessionRef, to name: String) async {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if isLegacyV3Session(session) {
            presentLegacyV3Notice(for: session)
            return
        }
        let harness = HarnessDescriptor.descriptor(for: session.harnessID)
        guard !trimmed.isEmpty, harnesses.isInstalled(harness.id) else { return }

        let controller: PiSessionController?
        if let path = session.resumeIdentifier {
            let key = session.controllerKey
            if controllers[key] == nil {
                let canonical = CanonicalPath.of(session.cwd)
                let settings = preferences.projectSettings(for: canonical)
                await activate(key: key,
                               projectPath: session.cwd,
                               sessionFile: path,
                               systemPrompt: settings.systemPrompt,
                               harness: harness)
            }
            controller = controllers[key]
        } else {
            // A session that exists only in memory may be active or running in the background.
            controller = controllers[session.controllerKey] ?? activeController
        }
        await controller?.setSessionName(trimmed)
        await refreshIndex()
    }

    private func isLegacyV3Session(_ session: SessionRef) -> Bool {
        if session.formatVersion == .legacyV3 { return true }
        guard session.formatVersion == .unknown,
              session.harnessID == .pi,
              let filePath = session.filePath else { return false }
        return PiSessionJSONLDecoder.detectFormat(fileURL: URL(fileURLWithPath: filePath)) == .legacyV3
    }

    private func isLegacyV3SessionAsync(_ session: SessionRef) async -> Bool {
        if session.formatVersion == .legacyV3 { return true }
        guard session.formatVersion == .unknown,
              session.harnessID == .pi,
              let filePath = session.filePath else { return false }
        let format = await Task.detached(priority: .userInitiated) {
            PiSessionJSONLDecoder.detectFormat(fileURL: URL(fileURLWithPath: filePath))
        }.value
        return format == .legacyV3
    }

    private func presentLegacyV3Notice(for session: SessionRef) {
        var flagged = session
        flagged.formatVersion = .legacyV3
        legacyV3Notice = LegacyV3Notice(session: flagged)
    }

    private func presentLegacyV3Notice(forFilePath path: String, fallbackProjectPath: String, harnessID: HarnessID) {
        let existing = projects.lazy.flatMap(\.sessions).first(where: { $0.filePath == path })
            ?? PiSessionJSONLDecoder.parseMetadata(fileURL: URL(fileURLWithPath: path))
            ?? SessionRef(
                id: path,
                sessionId: nil,
                filePath: path,
                name: nil,
                cwd: fallbackProjectPath,
                createdAt: Date(),
                updatedAt: Date(),
                messageCount: 0,
                firstUserMessage: nil,
                parentSession: nil,
                harnessID: harnessID,
                formatVersion: .legacyV3
            )
        presentLegacyV3Notice(for: existing)
    }

    /// Keeps at most `limit` child processes alive so idle sessions do not
    /// accumulate `pi` processes. A session with work in flight is never pruned:
    /// switching away from a running task must not stop it.
    ///
    /// Interactive PTY shells in `terminalSessions` are intentionally untouched
    /// here so pruning idle RPC controllers never kills running dev servers.
    private func pruneControllers(limit: Int = 6) {
        if controllers.count > limit {
            let ordered = lastAccess.sorted { $0.value < $1.value }
            for (key, _) in ordered where key != selectedSessionKey {
                if controllers.count <= limit { break }
                guard controllers[key]?.hasPendingWork != true else { continue }
                controllers[key]?.stop()
                controllers[key] = nil
                lastAccess[key] = nil
            }
        }

        // Coordinated LRU eviction across companion Sidecar processes, read-only
        // subagent tabs, background Browser WebViews, and clean editor buffers.
        sidecar.pruneIdleControllers(limit: 3, keepingMainKey: selectedSessionKey)
        subagents.pruneIdleControllers(keepingMainKey: selectedSessionKey, limit: 4)

        var protectedBrowserIDs = Set<UUID>()
        if let popped = browser.poppedOutTabID {
            protectedBrowserIDs.insert(popped)
        }
        if case .browser(let activeBrowserID) = inspector.activeWorkspace.activeTab {
            protectedBrowserIDs.insert(activeBrowserID)
        }
        browserSessions.hibernateBackgroundTabs(keepingTabIDs: protectedBrowserIDs, maxLiveWebViews: 4)

        var activeReferrers = Set(controllers.keys)
        if let currentKey = currentWorkspaceKey {
            activeReferrers.insert(currentKey)
        }
        activeReferrers.insert("active")
        sharedDocuments.pruneCleanBuffers(keepingReferrers: activeReferrers, limit: 16)
    }

    /// Whether the Pi process for a session has work in flight, even when that
    /// session is not the one on screen. The process is not stopped on a switch,
    /// so the sidebar can say "still working" from any tab.
    ///
    /// A session on disk only runs while a controller for *it* is alive. Sessions
    /// whose process was never started — or was pruned — have no work, however busy
    /// the one on screen is, which is what stops every unloaded row from showing a
    /// spinner whenever any one session runs.
    private func liveController(for session: SessionRef) -> PiSessionController? {
        if let direct = controllers[session.controllerKey] { return direct }
        return session.isEphemeral ? activeController : nil
    }

    func isRunning(_ session: SessionRef) -> Bool {
        liveController(for: session)?.hasPendingWork ?? false
    }

    func attention(for session: SessionRef) -> SessionAttention {
        liveController(for: session)?.sessionAttention ?? .none
    }

    func hasActiveController(for session: SessionRef) -> Bool {
        liveController(for: session) != nil
    }

    func diffSummary(for session: SessionRef) -> (additions: Int, deletions: Int)? {
        liveController(for: session)?.sessionDiffSummary
    }

    func exclusiveDirtyBuffers(forSessionKey key: String) -> [DocumentBuffer] {
        sharedDocuments.dirtyBuffers(forReferrer: key).filter { buffer in
            buffer.referrerKeys.subtracting([key]).isEmpty
        }
    }

    func closeSession(key: String) {
        controllers[key]?.stop()
        controllers[key] = nil
        lastAccess[key] = nil
        sidecar.teardown(for: key, deleteBinding: false)
        subagents.teardownAll(for: key)
        inspector.releaseWorkspace(for: key)
        terminalSessions.terminate(key: key)
        browser.closeTabs(forSessionKey: key)
        if selectedSessionKey == key {
            selectedSessionKey = nil
        }
    }

    func stopAllSessions() {
        for controller in controllers.values { controller.stop() }
        controllers.removeAll()
        sidecar.stopAll()
        subagents.stopAll()
        lastAccess.removeAll()
        inspector.releaseAllWorkspaces()
    }

    /// Synchronously flushes all debounced/async local stores before termination.
    func flushPersistence() {
        preferences.persist()
        drafts.flush()
        sidecarStore.flush()
        browserSessions.flushHistorySynchronously()
        catalog.flush()
    }

    // MARK: - Read-Only Subagent Facade

    func subagentSummary(for agentID: String, in explicitController: PiSessionController? = nil) -> SubagentSessionSummary? {
        subagents.summary(for: agentID, in: explicitController)
    }
    func subagentTitle(for agentID: String) -> String { subagents.title(for: agentID) }
    func subagentController(for agentID: String) -> PiSessionController? { subagents.controller(for: agentID) }
    func openSubagentSession(_ agentID: String) { subagents.openSession(agentID) }
    func refreshSubagentSession(_ agentID: String) { subagents.refreshSession(agentID) }
    func sendSubagentReportToMain(_ explicitText: String? = nil, from agentID: String) {
        subagents.sendReportToMain(explicitText, from: agentID)
    }
    func pauseSubagent(_ agentID: String) async {
        guard let controller = activeController else { return }
        if await controller.pauseSubagent(agentID: agentID) {
            subagents.refreshSession(agentID)
            showToast(L10n.string("Subagent pause requested"), duration: 2.5)
        }
    }
    func resumeSubagent(_ agentID: String) async {
        guard let controller = activeController else { return }
        if await controller.resumeSubagent(agentID: agentID) {
            subagents.refreshSession(agentID)
            showToast(L10n.string("Subagent resumed"), duration: 2.5)
        }
    }

    func visualArtifact(for id: String) -> VisualReplyArtifact? {
        inspector.visualArtifact(for: id)
    }

    func openVisualPreview(_ artifact: VisualReplyArtifact) {
        inspector.openVisualPreview(artifact)
    }

    func saveVisualArtifact(_ artifact: VisualReplyArtifact) {
        let panel = NSSavePanel()
        panel.canCreateDirectories = true
        panel.nameFieldStringValue = artifact.suggestedFilename
        panel.allowedContentTypes = artifact.suggestedFileExtension == "svg" ? [.svg] : [.html]
        if let projectPath = activeController?.projectPath ?? selectedProjectPath {
            panel.directoryURL = URL(fileURLWithPath: projectPath, isDirectory: true)
        }
        let response = panel.runModal()
        guard response == .OK, let destination = panel.url else { return }

        let content = VisualReplyClassifier.exportableDocument(
            code: artifact.code,
            language: artifact.language
        )
        do {
            try content.write(to: destination, atomically: true, encoding: .utf8)
            showToast(L10n.string("Saved \(destination.lastPathComponent)"))
        } catch {
            showToast(L10n.string("Could not save file: \(error.localizedDescription)"))
        }
    }

    func insertBlockIntoMainComposer(
        _ block: String,
        in mainController: PiSessionController,
        toastMessage: String,
        duration: TimeInterval = 5.0,
        revealMainWindow: Bool = true
    ) {
        let undo = mainController.appendBlockToComposerDraft(block)
        requestComposerFocus()
        if revealMainWindow {
            sceneRouter.showMainWindow()
        }
        showToast(toastMessage, actionTitle: L10n.string("Undo"), duration: duration) {
            undo?()
        }
    }

    func insertContextIntoMainComposer(
        _ context: PromptContext,
        note: String? = nil,
        in mainController: PiSessionController,
        toastMessage: String,
        duration: TimeInterval = 5.0,
        revealMainWindow: Bool = true
    ) {
        let undo = mainController.appendComposerContext(context, note: note)
        requestComposerFocus()
        if revealMainWindow {
            sceneRouter.showMainWindow()
        }
        showToast(toastMessage, actionTitle: L10n.string("Undo"), duration: duration) {
            undo()
        }
    }

    // MARK: - Sidecar Companion Chat & Dual Annotation Facade

    #if DEBUG
    var sidecarControllerFactoryForTesting: ((_ mainKey: String, _ threadID: UUID) -> PiSessionController)? {
        get { sidecar.controllerFactoryForTesting }
        set { sidecar.controllerFactoryForTesting = newValue }
    }

    @discardableResult
    func registerSidecarControllerForTesting(
        _ controller: PiSessionController,
        forMainKey key: String,
        threadID: UUID? = nil,
        title: String? = nil
    ) -> UUID {
        sidecar.registerControllerForTesting(controller, forMainKey: key, threadID: threadID, title: title)
    }
    #endif

    func defaultSidecarPresentation(for origin: SidecarTriggerOrigin) -> SidecarPresentation {
        sidecar.defaultPresentation(for: origin)
    }
    func inferredSidecarTriggerOrigin(in window: NSWindow? = NSApp.keyWindow) -> SidecarTriggerOrigin {
        sidecar.inferredTriggerOrigin(in: window)
    }
    @discardableResult
    func startNewSidecarThread(
        title: String? = nil,
        origin: SidecarTriggerOrigin = .mainSession,
        anchorTabID: String? = nil,
        source: AnnotationSource? = nil,
        preferredPresentation: SidecarPresentation? = nil,
        focusComposer: Bool = true
    ) async -> PiSessionController? {
        await sidecar.startNewThread(
            title: title,
            origin: origin,
            anchorTabID: anchorTabID,
            source: source,
            preferredPresentation: preferredPresentation,
            focusComposer: focusComposer
        )
    }
    @discardableResult
    func ensureSidecarController(for explicitThreadID: UUID? = nil) async -> PiSessionController? {
        await sidecar.ensureController(for: explicitThreadID)
    }
    func selectSidecarThread(
        _ threadID: UUID,
        in host: SidecarOverlayHost? = nil,
        focusComposer: Bool = true
    ) {
        sidecar.selectThread(threadID, in: host, focusComposer: focusComposer)
    }
    func openSidecar(origin: SidecarTriggerOrigin = .mainSession, focusComposer: Bool = true) {
        sidecar.open(origin: origin, focusComposer: focusComposer)
    }
    func expandSidecarOverlay(in host: SidecarOverlayHost, focusComposer: Bool = true) {
        sidecar.expandOverlay(in: host, focusComposer: focusComposer)
    }
    func dockSidecarInInspector(threadID: UUID? = nil, focusComposer: Bool = true) {
        sidecar.dockInInspector(threadID: threadID, focusComposer: focusComposer)
    }
    func minimizeSidecar(in host: SidecarOverlayHost = .mainPane) { sidecar.minimize(in: host) }
    func toggleSidecar() { sidecar.toggle() }
    func closeSidecar(in host: SidecarOverlayHost = .mainPane) { sidecar.close(in: host) }
    func popOutSidecar(threadID: UUID? = nil) { sidecar.popOut(threadID: threadID) }
    func dockSidecar(threadID: UUID? = nil) { sidecar.dock(threadID: threadID) }
    func handleSidecarWindowDidClose() { sidecar.handleWindowDidClose() }
    func toggleSidecarAlwaysOnTop() { sidecar.toggleAlwaysOnTop() }
    func toggleSidecarLinkedContext(for threadID: UUID? = nil) { sidecar.toggleLinkedContext(for: threadID) }
    func syncMainContextToSidecar(for threadID: UUID? = nil) { sidecar.syncMainContext(for: threadID) }
    func closeSidecarThread(_ threadID: UUID) { sidecar.closeThread(threadID) }
    func promoteActiveSidecarToMainSession(threadID: UUID? = nil) async {
        await sidecar.promoteActiveToMainSession(threadID: threadID)
    }
    func interruptActiveSidecar(threadID: UUID? = nil) async { await sidecar.interruptActive(threadID: threadID) }
    func sendSidecarConclusionToMain(_ explicitText: String? = nil, from threadID: UUID? = nil) {
        sidecar.sendConclusionToMain(explicitText, from: threadID)
    }
    @discardableResult
    func routePendingAnnotations(
        to target: AnnotationRouteTarget,
        from sourceController: PiSessionController,
        origin: SidecarTriggerOrigin = .mainSession
    ) async -> Int {
        await sidecar.routePendingAnnotations(to: target, from: sourceController, origin: origin)
    }
    func sendSelection(
        _ snapshot: TextSelectionSnapshot,
        note: String? = nil,
        to target: AnnotationRouteTarget
    ) async {
        await sidecar.sendSelection(snapshot, note: note, to: target)
    }
    func sendFileImage(
        filePath: String,
        relativePath: String,
        to target: AnnotationRouteTarget
    ) async {
        await sidecar.sendFileImage(filePath: filePath, relativePath: relativePath, to: target)
    }
    func sendFilePreviewSnapshotPNG(
        _ pngData: Data,
        filePath: String,
        relativePath: String,
        to target: AnnotationRouteTarget
    ) async {
        await sidecar.sendFilePreviewSnapshotPNG(
            pngData,
            filePath: filePath,
            relativePath: relativePath,
            to: target
        )
    }
    func jumpToAnnotation(_ annotation: ReviewAnnotation) { sidecar.jumpToAnnotation(annotation) }

    /// Removes a session by first asking Pi to end it, then deleting the file.
    /// Session files are never modified by the indexer; deletion is the only
    /// mutation and only after explicit confirmation.
    ///
    /// The answer is the whole decision, so it takes effect at once: the session
    /// leaves the index the sidebar draws — and the sheet that asked the question
    /// closes with it — before the disk is asked anything. Only the rescan that
    /// follows runs in the background, because that is the part that takes as
    /// long as Pi's session folder takes to walk, and a delete still in flight is
    /// not something the user has to sit and watch. The file itself is unlinked
    /// here, on the main actor, so that no later rescan can disagree with the row
    /// already gone; a failure reports itself in the window's banner instead of a
    /// sheet that is no longer on screen, and the row returns by itself, because
    /// the rescan only drops what the file system no longer has.
    private func resolvedControllerKey(for session: SessionRef) -> String {
        if session.isEphemeral {
            if controllers[session.controllerKey] != nil { return session.controllerKey }
            return selectedSessionKey ?? session.controllerKey
        }
        return session.controllerKey
    }

    private func confirmExclusiveDirtyBuffers(
        forSessionKeys keys: Set<String>,
        singleFileDetail: (String) -> String,
        multipleFilesDetail: (String) -> String
    ) -> Bool {
        var exclusiveDirty: [DocumentBuffer] = []
        var seenDirtyPaths: Set<String> = []
        for key in keys {
            for buffer in sharedDocuments.dirtyBuffers(forReferrer: key) {
                if buffer.referrerKeys.subtracting(keys).isEmpty,
                   seenDirtyPaths.insert(buffer.canonicalPath).inserted {
                    exclusiveDirty.append(buffer)
                }
            }
        }
        guard !exclusiveDirty.isEmpty else { return true }

        let message: String
        let detail: String
        if exclusiveDirty.count == 1 {
            let name = (exclusiveDirty[0].canonicalPath as NSString).lastPathComponent
            message = L10n.string("Unsaved changes")
            detail = singleFileDetail(name)
        } else {
            message = L10n.string("You have \(exclusiveDirty.count) unsaved files")
            let summary = DirtyBufferGuard.fileListSummary(for: exclusiveDirty)
            detail = multipleFilesDetail(summary)
        }

        return DirtyBufferGuard.confirmAndResolve(
            buffers: exclusiveDirty,
            in: sharedDocuments,
            message: message,
            informativeText: detail,
            onSavedPaths: { [weak self] paths in
                for path in paths {
                    self?.refreshGitForControllersMatching(filePath: path)
                }
            },
            onError: { [weak self] error in self?.present(error: error) }
        )
    }

    private func confirmExclusiveDirtyBuffers(
        forSessionKey key: String,
        singleFileDetail: (String) -> String,
        multipleFilesDetail: (String) -> String
    ) -> Bool {
        confirmExclusiveDirtyBuffers(
            forSessionKeys: [key],
            singleFileDetail: singleFileDetail,
            multipleFilesDetail: multipleFilesDetail
        )
    }

    func delete(session: SessionRef) {
        let key = resolvedControllerKey(for: session)
        guard confirmExclusiveDirtyBuffers(
            forSessionKey: key,
            singleFileDetail: { name in
                L10n.string("“\(name)” has unsaved changes. Save before deleting this session?")
            },
            multipleFilesDetail: { summary in
                L10n.string("Save changes to \(summary) before deleting “\(session.displayName)”?")
            }
        ) else { return }

        if let path = session.filePath {
            let cwd = session.cwd
            let checkpointService = GitCheckpointService(executable: preferences.resolvedGitExecutableURL)
            let catalogStore = CheckpointCatalogStore()
            closeSession(key: key)
            sidecar.teardown(for: key, deleteBinding: true)
            dropFromIndex(session.id)
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                present(error: L10n.string("Could not delete \(session.displayName): \(error.localizedDescription)"))
            }
            let checkpointDirs = Set(
                [cwd]
                    + session.workspaceRoots.map(\.path)
                    + catalogStore.load(sessionKey: path).flatMap(\.trackedDirectories)
            )
            Task {
                await checkpointService.deleteSessionRefs(directories: Array(checkpointDirs), sessionKey: path)
                catalogStore.remove(sessionKey: path)
                await refreshIndex()
            }
        } else {
            closeSession(key: key)
            if session.isEphemeral, session.controllerKey != key {
                inspector.releaseWorkspace(for: session.controllerKey)
                terminalSessions.terminate(key: session.controllerKey)
                browserSessions.closeTabs(forSessionKey: session.controllerKey)
            }
            if !session.isEphemeral {
                preferences.hiddenSessions.insert(session.id)
                preferences.persist()
            }
            dropFromIndex(session.id)
            Task { await refreshIndex() }
        }
    }

    /// Takes a session out of the index the sidebar draws, without touching disk.
    /// A project keeps its row: its folder is still there, and that is what the
    /// rescan finds a moment later.
    private func dropFromIndex(_ sessionID: String) {
        guard let projectIndex = projects.firstIndex(where: { project in
            project.sessions.contains { $0.id == sessionID }
        }) else { return }
        projects[projectIndex].sessions.removeAll { $0.id == sessionID }
    }

    func hide(session: SessionRef) async {
        let key = resolvedControllerKey(for: session)
        guard confirmExclusiveDirtyBuffers(
            forSessionKey: key,
            singleFileDetail: { name in
                L10n.string("“\(name)” has unsaved changes. Save before hiding this session?")
            },
            multipleFilesDetail: { summary in
                L10n.string("Save changes to \(summary) before hiding “\(session.displayName)”?")
            }
        ) else { return }
        closeSession(key: key)
        preferences.hiddenSessions.insert(session.id)
        preferences.persist()
        await refreshIndex()
    }

    /// Projects whose chats the sidebar shows. Directly backed by `@Observable PreferencesStore`.
    var expandedProjects: Set<String> {
        preferences.expandedProjects
    }

    func isCollapsed(project: ProjectGroup) -> Bool {
        !preferences.expandedProjects.contains(project.settingsKey)
    }

    /// Fold a project's chats away, or bring them back. The sidebar is a
    /// projection of Pi's session directory, so this hides rows and nothing else:
    /// no session file is read, written or deleted, and the project row stays put.
    func toggleCollapsed(project: ProjectGroup) {
        let key = project.settingsKey
        if preferences.expandedProjects.contains(key) {
            preferences.expandedProjects.remove(key)
        } else {
            preferences.expandedProjects.insert(key)
        }
        preferences.persist()
    }

    /// Whether a project's chats are on screen. A fold is a fold: clicking a
    /// project always hides or shows its chats. The sidebar no longer filters in
    /// place — search lives in the palette, which searches names *and* transcript
    /// text — so a click can never be turned into a no-op by a query.
    func showsChats(of project: ProjectGroup) -> Bool {
        !isCollapsed(project: project)
    }

    func togglePin(project: ProjectGroup) {
        let key = project.settingsKey
        if preferences.pinnedProjects.contains(key) {
            preferences.pinnedProjects.remove(key)
        } else {
            preferences.pinnedProjects.insert(key)
        }
        preferences.persist()
        projects = sort(projects.map { current in
            var copy = current
            if copy.id == project.id { copy.isPinned = preferences.pinnedProjects.contains(key) }
            return copy
        })
    }

    func togglePin(session: SessionRef) {
        if preferences.pinnedSessions.contains(session.id) {
            preferences.pinnedSessions.remove(session.id)
        } else {
            preferences.pinnedSessions.insert(session.id)
        }
        preferences.persist()
        projects = sort(projects.map { project in
            var copy = project
            for index in copy.sessions.indices where copy.sessions[index].id == session.id {
                copy.sessions[index].isPinned = preferences.pinnedSessions.contains(session.id)
            }
            return copy
        })
    }

    /// Default parent directory suggested by `CreateProjectSheet`: the last
    /// parent folder the user created a project in, falling back to the current
    /// project's parent folder, `~/Documents`, or `~`.
    var defaultNewProjectParentDirectory: String {
        let fm = FileManager.default
        func existingDir(_ candidate: String?) -> String? {
            guard let candidate, !candidate.isEmpty else { return nil }
            let canonical = CanonicalPath.of(candidate)
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: canonical, isDirectory: &isDir), isDir.boolValue else { return nil }
            return canonical
        }
        if let saved = existingDir(preferences.defaultNewProjectParentPath) {
            return saved
        }
        if let current = selectedProjectPath {
            let parent = URL(fileURLWithPath: current).deletingLastPathComponent().path
            if let validParent = existingDir(parent) {
                return validParent
            }
        }
        let documents = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Documents").path
        if let validDocuments = existingDir(documents) {
            return validDocuments
        }
        return CanonicalPath.of(NSHomeDirectory())
    }

    func createNewProject(name: String, parentDirectory: String, initializeGit: Bool) async throws -> CreatedProject {
        let created = try await ProjectCreatorService.create(
            name: name,
            parentDirectory: parentDirectory,
            initializeGit: initializeGit
        )
        preferences.defaultNewProjectParentPath = CanonicalPath.of(parentDirectory)
        preferences.persist()
        await addProject(path: created.path)
        if let warning = created.gitWarning {
            showToast(warning)
        }
        return created
    }

    /// Removes `project` from the sidebar, shuts down any active sessions,
    /// terminals, sidecars, and browser tabs owned by it, and optionally deletes
    /// its session `.jsonl` files and/or moves the local folder to the Finder Trash.
    /// Returns `false` if the user cancelled an unsaved-files confirmation prompt.
    @discardableResult
    func delete(
        project: ProjectGroup,
        options: ProjectDeletionOptions = ProjectDeletionOptions(),
        homeDirectory: String = NSHomeDirectory()
    ) async -> Bool {
        let projectKey = project.settingsKey
        let canonical = CanonicalPath.of(project.path)

        var sessionKeys = Set<String>()
        for (key, controller) in controllers where controller.groupingProjectID == projectKey {
            sessionKeys.insert(key)
        }
        for session in project.sessions {
            sessionKeys.insert(session.controllerKey)
            sessionKeys.insert(resolvedControllerKey(for: session))
        }

        // Guard exclusive unsaved editor buffers across every session belonging to this project.
        guard confirmExclusiveDirtyBuffers(
            forSessionKeys: sessionKeys,
            singleFileDetail: { name in
                L10n.string("“\(name)” has unsaved changes. Save before deleting “\(project.name)”?")
            },
            multipleFilesDetail: { summary in
                L10n.string("Save changes to \(summary) before deleting “\(project.name)”?")
            }
        ) else { return false }

        // Stop all live sessions, sidecars, subagents, terminals, and browser tabs owned by this project.
        for key in sessionKeys {
            sidecar.teardown(for: key, deleteBinding: options.deleteSessions)
            closeSession(key: key)
        }

        var errors: [String] = []
        if options.deleteSessions {
            for session in project.sessions {
                preferences.pinnedSessions.remove(session.id)
                if let path = session.filePath {
                    preferences.hiddenSessions.remove(session.id)
                    if FileManager.default.fileExists(atPath: path) {
                        do {
                            try FileManager.default.removeItem(atPath: path)
                        } catch {
                            errors.append(L10n.string("Could not delete \(session.displayName): \(error.localizedDescription)"))
                        }
                    }
                } else {
                    preferences.hiddenSessions.insert(session.id)
                }
            }
        }

        // For named multi-root workspaces, remove the preset from `workspaces.json`
        // (and never move repository directories to Trash).
        if let presetName = project.workspacePresetName {
            do {
                _ = try PiWorkspacesService.delete(named: presetName)
            } catch PiWorkspacesError.presetNotFound {
                // Already removed externally.
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        // Remove project from sidebar & remember it as hidden so auto-discovery won't resurrect it.
        preferences.forgetAddedProject(projectKey)
        preferences.pinnedProjects.remove(projectKey)
        preferences.expandedProjects.remove(projectKey)
        if options.deleteSessions || options.moveFolderToTrash || project.isWorkspace {
            preferences.setProjectSettings(ProjectSettings(), for: projectKey)
        }
        if !project.isWorkspace || !options.deleteSessions {
            preferences.hiddenProjects.insert(projectKey)
        }
        if preferences.lastProjectPath.map(ProjectIdentity.normalizeProjectKey) == projectKey {
            preferences.lastProjectPath = nil
        }
        preferences.persist()

        projects.removeAll { $0.id == projectKey }
        if selectedProjectID == projectKey || (!project.isWorkspace && selectedProjectPath.map(CanonicalPath.of) == canonical) {
            let next = projects.first
            selectedProjectID = next?.id
            selectedProjectPath = next?.path
            preferences.lastProjectPath = next?.id
            preferences.persist()
        }

        if options.moveFolderToTrash && !project.isWorkspace {
            do {
                _ = try ProjectDeletionPolicy.trashFolder(at: canonical, homeDirectory: homeDirectory)
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        await refreshIndex()

        if !errors.isEmpty {
            present(error: errors.joined(separator: "\n"))
        } else if options.moveFolderToTrash && !project.isWorkspace {
            showToast(L10n.string("Moved “\(project.name)” to Trash."))
        } else if project.isWorkspace {
            showToast(L10n.string("Removed workspace “\(project.name)” from workspaces.json."))
        } else if options.deleteSessions {
            showToast(L10n.string("Removed “\(project.name)” and deleted its sessions."))
        } else {
            showToast(L10n.string("Removed “\(project.name)” from sidebar."))
        }
        return true
    }

    func restoreHiddenProjects() async {
        guard !preferences.hiddenProjects.isEmpty else { return }
        preferences.hiddenProjects.removeAll()
        preferences.persist()
        await refreshIndex()
    }

    func addProject() async {
        guard let path = WorkspaceLauncher.chooseDirectory() else { return }
        await addProject(path: path)
    }

    /// Register a folder supplied without the picker (for example, a Finder
    /// drop). With a single usable runtime, open a new session right away; when
    /// multiple runtimes are installed, ask which harness/provider/model to use.
    func addProject(path: String) async {
        let canonical = CanonicalPath.of(path)
        preferences.rememberAddedProject(canonical)
        await refreshIndex()
        if project(for: canonical) == nil {
            // A folder with no sessions yet still belongs in the sidebar, so
            // PiCode shows it immediately with an empty session list.
            let settings = preferences.projectSettings(for: canonical)
            let placeholder = ProjectGroup(
                id: canonical,
                path: canonical,
                name: settings.name.isEmpty ? URL(fileURLWithPath: canonical).lastPathComponent : settings.name,
                sessions: [],
                isPinned: preferences.pinnedProjects.contains(canonical),
                trustState: ProjectTrustService().state(for: canonical),
                workingDirectory: settings.directory.isEmpty ? nil : CanonicalPath.of(settings.directory),
                addedAt: preferences.addedProjectDates[canonical] ?? Date()
            )
            projects.insert(placeholder, at: 0)
        }
        selectProject(canonical)
        await startNewSession(projectPath: canonical)
    }

    /// The folder a new chat opens in when nothing else says which: the one the
    /// previous chat ran in (kept across launches), as long as it still exists,
    /// otherwise the most recently used project.
    var landingProjectPath: String? {
        if let last = preferences.lastProjectPath {
            let normalized = ProjectIdentity.normalizeProjectKey(last)
            if !preferences.hiddenProjects.contains(normalized) {
                if let presetName = ProjectIdentity.workspacePresetName(fromProjectID: normalized) {
                    if let preset = workspacePresets.first(where: { $0.name == presetName }) {
                        let primary = preset.resolvedPrimaryRoot()
                        var isDirectory: ObjCBool = false
                        if FileManager.default.fileExists(atPath: primary, isDirectory: &isDirectory),
                           isDirectory.boolValue {
                            return normalized
                        }
                    }
                } else {
                    var isDirectory: ObjCBool = false
                    if FileManager.default.fileExists(atPath: normalized, isDirectory: &isDirectory),
                       isDirectory.boolValue {
                        return normalized
                    }
                }
            }
        }
        return projects.first(where: { !$0.sessions.isEmpty })?.id ?? projects.first?.id
    }

    /// Launch lands on an empty chat in the last folder — the centred question
    /// and composer — rather than on the previous conversation.
    private func restoreLastSession() {
        guard selectedSessionKey == nil, let path = landingProjectPath else { return }
        Task { await startNewSession(projectPath: path) }
    }

    // MARK: - Command palette

    func openPalette() {
        isPalettePresented = true
        paletteQuery = ""
        paletteResults = []
        paletteProjectResults = []
    }

    func closePalette() {
        isPalettePresented = false
        paletteTask?.cancel()
    }

    func updatePaletteQuery() {
        let query = paletteQuery.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else {
            paletteTask?.cancel()
            paletteResults = []
            paletteProjectResults = []
            return
        }
        // Project matches are a cheap local filter, so they do not wait on the
        // debounced transcript search below.
        let needle = query.lowercased()
        paletteProjectResults = Array(
            projects
                .filter { $0.name.lowercased().contains(needle) || $0.path.lowercased().contains(needle) }
                .prefix(8)
        )
        let snapshot = projects
        let service = index
        paletteTask?.cancel()
        paletteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            let rows = await Task.detached(priority: .userInitiated) { () -> [(ProjectGroup, SessionRef)] in
                let matches = service.search(query, in: snapshot)
                var collected: [(ProjectGroup, SessionRef)] = []
                collected.reserveCapacity(40)
                for project in matches {
                    for session in project.sessions.prefix(5) {
                        collected.append((project, session))
                        if collected.count >= 40 { return collected }
                    }
                }
                return collected
            }.value
            guard !Task.isCancelled else { return }
            self?.paletteResults = rows
        }
    }

    // MARK: - Attention & dock badge

    func controllerKey(for controller: PiSessionController) -> String? {
        controllers.first(where: { $0.value === controller })?.key
    }

    private func deliverSystemNotification(
        event: NotificationEventKind,
        for controller: PiSessionController,
        body: String,
        turnDuration: TimeInterval?,
        permissionRequestID: String? = nil
    ) {
        guard let fallbackKey = controllerKey(for: controller) else { return }
        let key: String
        if controller.harness.id == .pi, let sessionFile = controller.sessionFile {
            key = AppState.key(forSessionPath: sessionFile)
        } else {
            key = fallbackKey
        }
        let title = controller.displayTitle
        let enabled = preferences.notificationsEnabled
        let isAppActive = NSApp.isActive
        let isSelected = activeController === controller
        Task {
            await systemNotifications.deliver(
                event: event,
                title: title,
                body: body,
                sessionKey: key,
                enabled: enabled,
                isAppActive: isAppActive,
                isSelectedSession: isSelected,
                turnDuration: turnDuration,
                permissionRequestID: permissionRequestID
            )
        }
    }

    private func wireAttentionCallbacks(for controller: PiSessionController) {
        controller.onAgentCompleted = { [weak self, weak controller] in
            guard let self, let controller else { return }
            let isForeground = NSApp.isActive && self.activeController === controller
            if !isForeground {
                controller.recordAttention(.unreadDone)
            }
            self.deliverSystemNotification(
                event: .completion,
                for: controller,
                body: L10n.string("Turn finished"),
                turnDuration: controller.lastTurnDuration
            )
            self.noteAssistantResponseCompleted()
        }
        controller.onAgentFailed = { [weak self, weak controller] message in
            guard let self, let controller else { return }
            let isForeground = NSApp.isActive && self.activeController === controller
            if !isForeground {
                controller.recordAttention(.failed)
            }
            self.deliverSystemNotification(
                event: .failure,
                for: controller,
                body: message.oneLinePreview(limit: 160),
                turnDuration: nil
            )
            if self.controllerKey(for: controller)?.hasPrefix("new:") == true {
                Task { await self.refreshIndex() }
            }
        }
        controller.onSessionMetadataChanged = { [weak self] in
            guard let self else { return }
            Task { await self.refreshIndex() }
        }
        controller.onSessionFileDiscovered = { [weak self, weak controller] _ in
            guard let self, let controller, controller.hasTranscriptItems else { return }
            Task { await self.refreshIndex() }
        }
        controller.onExtensionDialog = { [weak self, weak controller] dialog in
            guard let self, let controller else { return }
            let body = dialog.title.isEmpty ? L10n.string("Input required") : dialog.title
            self.deliverSystemNotification(
                event: .extensionDialog,
                for: controller,
                body: body,
                turnDuration: nil
            )
        }
        controller.onPermissionRequest = { [weak self, weak controller] request in
            guard let self, let controller else { return }
            let body = request.summary.isEmpty
                ? L10n.string("Approval needed for `\(request.toolName)`")
                : request.summary.oneLinePreview(limit: 160)
            self.deliverSystemNotification(
                event: .permissionRequest,
                for: controller,
                body: body,
                turnDuration: nil,
                permissionRequestID: request.id
            )
        }
        controller.onDetectedLocalURLs = { [weak self, weak controller] urls in
            guard let self, let controller, self.preferences.detectTerminalDevServerURLs else { return }
            let key = self.controllers.first(where: { $0.value === controller })?.key
                ?? controller.sessionFile.map(AppState.key(forSessionPath:))
                ?? controller.draftKey
            self.browserSessions.recordDetectedDevURLs(urls, forSessionKey: key)
        }
        controller.browserMCPToolExecutor = BrowserSessionMCPExecutor(
            browserManager: browserSessions
        ) { [weak self, weak controller] in
            guard let self, let controller else { return nil }
            let key = self.controllers.first(where: { $0.value === controller })?.key
                ?? controller.sessionFile.map(AppState.key(forSessionPath:))
                ?? controller.draftKey
            return BrowserSessionMCPExecutor.TargetContext(
                sessionKey: key,
                projectPath: controller.projectPath,
                profileMode: self.preferences.browserDefaultProfileMode
            )
        }
    }

    /// A chat message completed. The badge is only useful when the user is looking
    /// at another app, so a completion on screen is not counted; the transcript
    /// already shows it.
    func noteAssistantResponseCompleted() {
        Task { await refreshIndex() }
        guard !NSApp.isActive else { return }
        completionBadgeCount += 1
        updateDockBadge()
    }

    /// The user is back. The badge has done its job, so it goes away even if some
    /// of the completions were never read.
    func clearCompletionBadge() {
        activeController?.markAttentionRead()
        guard completionBadgeCount != 0 || NSApp.dockTile.badgeLabel != nil else { return }
        completionBadgeCount = 0
        updateDockBadge()
    }

    private func updateDockBadge() {
        NSApp.dockTile.badgeLabel = completionBadgeCount > 0 ? "\(completionBadgeCount)" : nil
    }

    // MARK: - Presentation helpers

    func showToast(
        _ message: String,
        actionTitle: String? = nil,
        duration: TimeInterval = 2.6,
        onAction: (@MainActor () -> Void)? = nil
    ) {
        toast = message
        if let actionTitle, let onAction {
            toastAction = ToastAction(title: actionTitle, perform: onAction)
        } else {
            toastAction = nil
        }
        toastTask?.cancel()
        let nanos = UInt64(max(0.5, duration) * 1_000_000_000)
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanos)
            guard !Task.isCancelled else { return }
            self?.dismissToast()
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toastTask = nil
        toast = nil
        toastAction = nil
    }

    func present(error: String) {
        errorBanner = error
    }

    func run(_ command: PaletteCommand) {
        lastCommand = command
        commandTick += 1
    }

    func copyToPasteboard(_ text: String) {
        WorkspaceLauncher.copyToPasteboard(text)
        showToast(L10n.string("Copied"))
    }

    func openTerminal(at path: String) {
        if WorkspaceLauncher.openTerminal(at: path) == nil {
            present(error: L10n.string("Could not open Terminal. Check that Terminal.app is available."))
        }
    }

    // MARK: - Embedded Browser Facade

    @discardableResult
    func openBrowserTab(
        url: URL? = nil,
        profileMode: BrowserProfileMode? = nil,
        activateInInspector: Bool = true
    ) -> ManagedBrowserTab? {
        browser.openTab(url: url, profileMode: profileMode, activateInInspector: activateInInspector)
    }

    func toggleBrowser() { browser.toggle() }
    func requestBrowserInspectorRoom() { inspector.requestBrowserRoom() }
    func popOutBrowserTab(_ tabID: UUID) { browser.popOutTab(tabID) }
    func dockBackBrowserTab() { browser.dockBackTab() }
    func handleBrowserWindowDidClose() { browser.handleWindowDidClose() }
    func setBrowserAlwaysOnTop(_ enabled: Bool) { browser.setAlwaysOnTop(enabled) }
    func openWebURL(_ url: URL, forceBuiltIn: Bool = false) { browser.openWebURL(url, forceBuiltIn: forceBuiltIn) }

    func sendBrowserDiagnostics(tabID: UUID, markdown: String, to target: AnnotationRouteTarget) async {
        await browser.sendDiagnostics(tabID: tabID, markdown: markdown, to: target)
    }
    func copyBrowserScreenshotToPasteboard(tabID: UUID) async {
        await browser.copyScreenshotToPasteboard(tabID: tabID)
    }
    func sendBrowserScreenshot(
        tabID: UUID,
        clipRect: CGRect?,
        promptBlock: String?,
        to target: AnnotationRouteTarget
    ) async {
        await browser.sendScreenshot(tabID: tabID, clipRect: clipRect, promptBlock: promptBlock, to: target)
    }
    func sendBrowserPickedElement(
        _ element: BrowserPickedElement,
        tabID: UUID,
        includeScreenshot: Bool,
        to target: AnnotationRouteTarget
    ) async {
        await browser.sendPickedElement(element, tabID: tabID, includeScreenshot: includeScreenshot, to: target)
    }
    func addBrowserElementToAnnotations(_ element: BrowserPickedElement, tabID: UUID) {
        browser.addElementToAnnotations(element, tabID: tabID)
    }
}
