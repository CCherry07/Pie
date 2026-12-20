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

/// Intercepted open request for a legacy v3 session that `pi-rs` cannot resume.
struct LegacyV3Notice: Identifiable, Equatable {
    var session: SessionRef
    var id: String { session.controllerKey }
}

/// Pending confirmation before closing the last tab holding unsaved editor changes.
struct PendingDirtyFileClose: Identifiable, Equatable {
    let id: UUID
    let workspaceKey: String
    let tab: InspectorTab
    let path: String
    let fileName: String

    init(
        id: UUID = UUID(),
        workspaceKey: String,
        tab: InspectorTab,
        path: String,
        fileName: String
    ) {
        self.id = id
        self.workspaceKey = workspaceKey
        self.tab = tab
        self.path = path
        self.fileName = fileName
    }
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
    /// Tab ID currently popped out into the standalone `BrowserWindowScene`, or `nil` when docked.
    var poppedOutBrowserTabID: UUID?
    /// Whether the popped-out standalone Browser window floats above other windows.
    var isBrowserAlwaysOnTop: Bool {
        get { preferences.browserAlwaysOnTop }
        set { preferences.browserAlwaysOnTop = newValue }
    }
    /// Bundle-guarded macOS system notification delivery service.
    let systemNotifications = SystemNotificationService()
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
    private let index = SessionIndex()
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
    private(set) var isIndexing = false
    private(set) var lastIndexedAt: Date?
    private var controllers: [String: PiSessionController] = [:]
    /// Per-main-session parallel Sidecar threads (ordered oldest -> newest).
    private(set) var sidecarThreadsByMainKey: [String: [SidecarThread]] = [:]
    /// Most recently focused Sidecar thread ID per main session (across all surfaces).
    private(set) var activeSidecarIDByMainKey: [String: UUID] = [:]
    /// Active Sidecar thread ID displayed by main-pane / fixed-tab / popped-out surfaces
    /// (isolated from per-Inspector-tab overlays so two surfaces never mount the same controller).
    private(set) var mainSidecarIDByMainKey: [String: UUID] = [:]
    /// Per-main-session map of right-Inspector `InspectorTab.id` -> anchored Sidecar overlay state.
    private(set) var sidecarTabOverlaysByMainKey: [String: [String: TabSidecarOverlayState]] = [:]
    /// Live Sidecar controllers keyed by unique `SidecarThread.id`.
    private var sidecarControllersByID: [UUID: PiSessionController] = [:]
    /// Monotonic per-main-session counter for clean default Sidecar numbering.
    private var sidecarSequenceByMainKey: [String: Int] = [:]
    /// Zero-process read-only controllers backing open `.subagent(id:)` right-Inspector tabs.
    private var subagentControllersByKey: [String: PiSessionController] = [:]
    /// Live file-system watchers tailing running subagent `.jsonl` files on disk.
    private var subagentFileWatchers: [String: DispatchSourceFileSystemObject] = [:]
    /// Coalesced reload tasks per open subagent tab.
    private var subagentReloadTasks: [String: Task<Void, Never>] = [:]
    private var lastAccess: [String: Date] = [:]
    /// Redirects retired controller keys (ephemeral or pre-fork) to their latest key
    /// so clicks on previously delivered notifications still resolve after migration.
    private var migratedControllerKeys: [String: String] = [:]

    var selectedProjectPath: String?
    private(set) var selectedSessionKey: String?
    private(set) var sessionOpenRevision = 0
    private(set) var sessionOpenCompletedRevision = 0
    private(set) var sessionOpeningKey: String?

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

    /// Whether the right panel is open for the current window. This is
    /// intentionally session-only: switching chats keeps an open inspector, but
    /// closing and reopening the window always starts with the panel closed.
    var isInspectorVisible = false

    /// Window pane dimensions shared between `RootView` and split-diff width
    /// negotiation so narrow windows can auto-collapse the sidebar cleanly.
    var isSidebarVisible = true
    var sidebarWidth: CGFloat = 268
    var inspectorWidth: CGFloat = 420
    /// Preferred ideal inspector width fed to `.inspectorColumnWidth(min:ideal:max:)`.
    var inspectorPreferredWidth: CGFloat = 420
    /// Monotonic tick incremented when Split Diff requests widening an open inspector.
    private(set) var splitDiffExpandRevision = 0
    /// Short window during which Split Diff expansion owns `inspectorPreferredWidth`
    /// so intermediate resize animation frames do not overwrite the requested target.
    private var splitDiffExpandLockUntil: Date = .distantPast
    /// Set when an external trigger (menu bar or global hotkey) wants composer focus
    /// once the main window mounts or finishes opening a new chat.
    var pendingComposerFocus = false
    var windowWidth: CGFloat = 1280

    static let minInspectorWidth: CGFloat = 300
    static let maxInspectorWidthCap: CGFloat = 720
    static let maxBrowserInspectorWidthCap: CGFloat = 1400
    static let minCenterColumnWidth: CGFloat = 320
    static let minSplitDiffRenderWidth: CGFloat = 400
    static let minSplitDiffInspectorWidth: CGFloat = 560
    static let idealBrowserInspectorWidth: CGFloat = 560

    var isBrowserTabActiveInInspector: Bool {
        if case .browser = activeInspectorWorkspace.activeTab {
            return isInspectorVisible && !isNotificationsVisible
        }
        return false
    }

    var currentInspectorMaxWidthCap: CGFloat {
        Self.maxInspectorWidth(
            windowWidth: windowWidth,
            sidebarVisible: isSidebarVisible,
            sidebarWidth: sidebarWidth,
            isBrowserActive: isBrowserTabActiveInInspector
        )
    }

    static func maxInspectorWidth(
        windowWidth: CGFloat,
        sidebarVisible: Bool,
        sidebarWidth: CGFloat,
        isBrowserActive: Bool = false
    ) -> CGFloat {
        let sidebarAllowance: CGFloat = sidebarVisible ? sidebarWidth : 0
        let cap = isBrowserActive ? maxBrowserInspectorWidthCap : maxInspectorWidthCap
        return max(
            minInspectorWidth,
            min(cap, windowWidth - sidebarAllowance - minCenterColumnWidth)
        )
    }

    /// Whether the native `.inspector` column should currently appear in the
    /// detail pane.
    var isInspectorPresentedInDetail: Bool {
        phase == .ready && isInspectorVisible
    }

    func updateWindowWidth(_ width: CGFloat) {
        guard width.isFinite, width > 0, abs(width - windowWidth) > 0.5 else { return }
        windowWidth = width
        clampInspectorWidth()
    }

    /// Records the live measured width of the right `.inspector` column and keeps
    /// `inspectorPreferredWidth` synced to user drags so toggling the left sidebar
    /// or re-presenting the inspector never snaps the right column back to an old width.
    func recordMeasuredInspectorWidth(_ newWidth: CGFloat) {
        guard newWidth.isFinite, newWidth > 0, abs(newWidth - inspectorWidth) > 0.5 else { return }
        inspectorWidth = newWidth
        if Date() >= splitDiffExpandLockUntil || newWidth >= Self.minSplitDiffInspectorWidth - 1 {
            let upperBound = isBrowserTabActiveInInspector ? Self.maxBrowserInspectorWidthCap : Self.maxInspectorWidthCap
            inspectorPreferredWidth = min(max(newWidth, Self.minInspectorWidth), upperBound)
        }
    }

    func clampInspectorWidth() {
        let maxAllowed = Self.maxInspectorWidth(
            windowWidth: windowWidth,
            sidebarVisible: isSidebarVisible,
            sidebarWidth: sidebarWidth,
            isBrowserActive: isBrowserTabActiveInInspector
        )
        let clamped = min(max(inspectorWidth, Self.minInspectorWidth), maxAllowed)
        if clamped != inspectorWidth {
            inspectorWidth = clamped
        }
    }

    /// Ensures at least 560pt of inspector width for Split Diff. On narrow
    /// windows, collapses the sidebar when doing so frees enough room; returns
    /// `false` if Split Diff still cannot fit so the caller falls back to Unified.
    ///
    /// Leaves measured `inspectorWidth` to `.onGeometryChange` rather than
    /// optimistically overwriting it, so repeated attempts can retry expansion
    /// if `NSSplitView` hasn't finished resizing yet.
    @discardableResult
    func requestSplitDiffRoom() -> Bool {
        if inspectorWidth >= Self.minSplitDiffInspectorWidth {
            inspectorPreferredWidth = max(inspectorPreferredWidth, Self.minSplitDiffInspectorWidth)
            return true
        }
        let currentMax = Self.maxInspectorWidth(
            windowWidth: windowWidth,
            sidebarVisible: isSidebarVisible,
            sidebarWidth: sidebarWidth
        )
        if currentMax >= Self.minSplitDiffInspectorWidth {
            inspectorPreferredWidth = max(inspectorPreferredWidth, Self.minSplitDiffInspectorWidth)
            splitDiffExpandLockUntil = Date().addingTimeInterval(0.6)
            splitDiffExpandRevision += 1
            return true
        }
        if isSidebarVisible {
            let expandedMax = Self.maxInspectorWidth(
                windowWidth: windowWidth,
                sidebarVisible: false,
                sidebarWidth: sidebarWidth
            )
            if expandedMax >= Self.minSplitDiffInspectorWidth {
                isSidebarVisible = false
                inspectorPreferredWidth = max(inspectorPreferredWidth, Self.minSplitDiffInspectorWidth)
                splitDiffExpandLockUntil = Date().addingTimeInterval(0.6)
                splitDiffExpandRevision += 1
                return true
            }
        }
        return false
    }

    /// Session-scoped multi-tab state for the right inspector panel, keyed by
    /// `controllerKey`.
    private var inspectorWorkspaces: [String: InspectorWorkspace] = [:]
    /// Incremented whenever a `.file(path)` tab is opened with an explicit line
    /// target so repeated clicks on the same `path:line` link re-scroll the editor.
    private(set) var fileJumpRevision = 0
    var pendingDirtyClose: PendingDirtyFileClose?
    private var pendingDirtyCloseQueue: [PendingDirtyFileClose] = []
    private var isAdvancingDirtyClose = false
    private var dirtyCloseAdvanceTask: Task<Void, Never>?
    private var pendingDirtyCloseDismissTask: Task<Void, Never>?

    /// Whether the right panel is showing the notification list instead of the
    /// multi-tab workspace. The bell in the content header toggles it; opening a
    /// tab switches it back to the workspace.
    var isNotificationsVisible = false
    /// Notification ids the user has already looked at. In-memory only: a badge
    /// means "new since you last opened the bell", not a fact stored about Pi.
    private var readNotificationIDs: Set<UUID> = []

    /// The last path a change chip named.
    var selectedChangePath: String?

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
            items.append(
                MenuBarSessionItem(
                    controllerKey: effectiveKey,
                    title: title,
                    projectName: controller.projectName,
                    attention: controller.sessionAttention,
                    isRunning: controller.hasPendingWork,
                    updatedAt: updatedAt,
                    isEphemeral: controller.sessionFile == nil && key.hasPrefix("new:")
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
        if let firstPrompt = controller.items.first(where: { $0.kind == .user })?.text
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !firstPrompt.isEmpty {
            return firstPrompt.oneLinePreview(limit: 48)
        }
        return controller.projectName
    }

    /// Presentation mode of the companion Sidecar chat (defaults to right-inspector dynamic tabs when opened).
    var sidecarPresentation: SidecarPresentation = .hidden
    /// Expanded presentation restored when clicking the minimized capsule (defaults to `.inspectorTab`).
    private(set) var lastExpandedSidecarPresentation: SidecarPresentation = .inspectorTab
    /// Whether the popped-out standalone Sidecar window floats above normal windows.
    var isSidecarAlwaysOnTop: Bool {
        get { preferences.sidecarAlwaysOnTop }
        set { preferences.sidecarAlwaysOnTop = newValue }
    }
    /// In-window floating Sidecar panel dimensions inside the main session pane.
    var sidecarPanelSize: CGSize = CGSize(width: 430, height: 560)
    /// User drag offset of the main-pane floating Sidecar panel from bottom-trailing anchor.
    var sidecarPanelOffset: CGSize = .zero
    /// User drag offset of the main-pane minimized Sidecar Liquid Glass capsule.
    var sidecarPillOffset: CGSize = .zero
    /// In-tab floating Sidecar panel dimensions inside right-Inspector / popped-out Browser tabs.
    var inspectorSidecarPanelSize: CGSize = CGSize(width: 392, height: 480)
    /// User drag offset of right-tab floating Sidecar panels from bottom-trailing anchor.
    var inspectorSidecarPanelOffset: CGSize = .zero
    /// User drag offset of right-tab minimized Sidecar capsules from bottom-trailing anchor.
    var inspectorSidecarPillOffset: CGSize = .zero
    /// Incremented to focus the Sidecar composer independently from the Main composer.
    private(set) var sidecarComposerFocusTick = 0
    /// Target message ID when jumping to a transcript annotation from the global queue.
    private(set) var transcriptScrollTargetMessageID: String?
    private(set) var transcriptScrollRevision = 0

    /// Active selection awaiting a quick annotation note in the floating Liquid Glass popover.
    var activeQuickAnnotation: TextSelectionSnapshot?

    func presentQuickAnnotation(for snapshot: TextSelectionSnapshot) {
        guard !snapshot.isEmpty else { return }
        activeQuickAnnotation = snapshot
    }

    func dismissQuickAnnotation() {
        activeQuickAnnotation = nil
    }

    func captureActiveSelection(in window: NSWindow? = NSApp.keyWindow) -> TextSelectionSnapshot? {
        guard let window else { return nil }
        return annotationSurfaces.captureCurrentSelection(
            in: window,
            pointerScreenPoint: nil,
            allowClipboardProbe: true
        )
    }

    /// All live Sidecar threads belonging to the currently selected main session.
    var activeSidecarThreads: [SidecarThread] {
        guard let key = selectedSessionKey else { return [] }
        return sidecarThreadsByMainKey[key] ?? []
    }

    /// Currently active Sidecar thread ID for the selected main session.
    var activeSidecarID: UUID? {
        guard let key = selectedSessionKey else { return nil }
        if let active = activeSidecarIDByMainKey[key],
           (sidecarThreadsByMainKey[key] ?? []).contains(where: { $0.id == active }) {
            return active
        }
        return sidecarThreadsByMainKey[key]?.last?.id
    }

    func sidecarThread(for id: UUID) -> SidecarThread? {
        if let key = selectedSessionKey,
           let match = sidecarThreadsByMainKey[key]?.first(where: { $0.id == id }) {
            return match
        }
        for threads in sidecarThreadsByMainKey.values {
            if let match = threads.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    func sidecarController(for id: UUID) -> PiSessionController? {
        sidecarControllersByID[id]
    }

    func sidecarTitle(for id: UUID) -> String {
        if let name = sidecarControllersByID[id]?.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        if let title = sidecarThread(for: id)?.title, !title.isEmpty {
            return title
        }
        return L10n.string("Sidecar")
    }

    /// Active Sidecar controller bound to the current main session, if already spawned.
    var activeSidecarController: PiSessionController? {
        guard let id = activeSidecarID else { return nil }
        return sidecarControllersByID[id]
    }

    var anySidecarBusyForActiveSession: Bool {
        activeSidecarThreads.contains { sidecarControllersByID[$0.id]?.hasPendingWork == true }
    }

    var anySidecarAttentionForActiveSession: Bool {
        activeSidecarThreads.contains { (sidecarControllersByID[$0.id]?.sessionAttention ?? .none) != .none }
    }

    /// Whether the main conversation pane (`RootView`'s detail workspace) should currently
    /// render a floating or minimized Sidecar overlay.
    var showsMainPaneSidecarOverlay: Bool {
        sidecarPresentation.isInMainWindowOverlay
    }

    /// Returns the anchored Sidecar overlay state for a specific right-Inspector tab, if any.
    func sidecarTabOverlay(for tabID: String) -> TabSidecarOverlayState? {
        guard let key = selectedSessionKey else { return nil }
        return sidecarTabOverlaysByMainKey[key]?[tabID]
    }

    func sidecarOverlayPresentation(for host: SidecarOverlayHost) -> SidecarPresentation {
        switch host {
        case .mainPane:
            return sidecarPresentation
        case .inspectorTab(let tabID):
            return sidecarTabOverlay(for: tabID)?.presentation ?? .hidden
        }
    }

    func inspectorTabSidecarOverlayPresentation(for tabID: String?) -> SidecarPresentation {
        guard let tabID else { return .hidden }
        return sidecarOverlayPresentation(for: .inspectorTab(tabID: tabID))
    }

    func showsInspectorTabSidecarOverlay(for tabID: String) -> Bool {
        sidecarOverlayPresentation(for: .inspectorTab(tabID: tabID)).isInMainWindowOverlay
    }

    func sidecarThreads(anchoredToInspectorTabID tabID: String) -> [SidecarThread] {
        activeSidecarThreads.filter { $0.anchoredInspectorTabID == tabID }
    }

    func sidecarOverlayThreadID(for host: SidecarOverlayHost) -> UUID? {
        switch host {
        case .inspectorTab(let tabID):
            return sidecarTabOverlay(for: tabID)?.activeThreadID
        case .mainPane:
            guard let key = selectedSessionKey else { return nil }
            let threads = sidecarThreadsByMainKey[key] ?? []
            if let mainID = mainSidecarIDByMainKey[key],
               threads.contains(where: { $0.id == mainID }) {
                return mainID
            }
            if let unanchored = threads.last(where: { $0.anchoredInspectorTabID == nil }) {
                return unanchored.id
            }
            return activeSidecarID
        }
    }

    /// True when the specific Sidecar thread is currently visible to the user on screen.
    func isSidecarDisplayedOnScreen(_ id: UUID) -> Bool {
        if let key = selectedSessionKey, let overlays = sidecarTabOverlaysByMainKey[key] {
            for (tabID, overlay) in overlays where overlay.presentation == .dockedFloating && overlay.activeThreadID == id {
                let isPoppedOutBrowser = poppedOutBrowserTabID.map { InspectorTab.browser(id: $0).id == tabID } ?? false
                if isPoppedOutBrowser {
                    if sceneRouter.isBrowserWindowVisible {
                        return true
                    }
                } else if isInspectorPresentedInDetail
                    && !isNotificationsVisible
                    && activeInspectorWorkspace.activeTab?.id == tabID {
                    return true
                }
            }
        }
        switch sidecarPresentation {
        case .hidden, .minimizedPill:
            return false
        case .dockedFloating, .poppedOutWindow:
            return sidecarOverlayThreadID(for: .mainPane) == id
        case .inspectorTab:
            return isInspectorPresentedInDetail
                && !isNotificationsVisible
                && activeInspectorWorkspace.activeTab == .sidecar(id: id)
        }
    }

    /// True when the active Sidecar chat is actually visible to the user on screen
    /// right now (accounting for inspector visibility, active tab, and per-tab overlays).
    var isActiveSidecarDisplayedOnScreen: Bool {
        if let id = activeSidecarID, isSidecarDisplayedOnScreen(id) {
            return true
        }
        if let mainID = sidecarOverlayThreadID(for: .mainPane), isSidecarDisplayedOnScreen(mainID) {
            return true
        }
        return false
    }

    func sidecarPillStatus(for id: UUID?) -> SidecarPillStatus {
        guard let id, let sidecar = sidecarControllersByID[id] else { return .idle }
        let attention = sidecar.sessionAttention
        return SidecarPillStatus.resolve(
            isBusy: sidecar.hasPendingWork,
            isFailed: attention == .failed,
            needsInput: attention == .needsInput,
            hasUnreadReply: attention == .unreadDone
        )
    }

    var activeSidecarPillStatus: SidecarPillStatus {
        sidecarPillStatus(for: activeSidecarID)
    }

    /// Live snapshot tying a minimized Sidecar capsule to its thread's active tool
    /// calls, streaming output, latest reply, errors, and quick controls.
    func sidecarPillSnapshot(for id: UUID?) -> SidecarPillSnapshot {
        let sidecar = id.flatMap { sidecarControllersByID[$0] }
        let busy = sidecar?.hasPendingWork == true
        let status = sidecarPillStatus(for: id)
        let activity = sidecar?.liveSidecarActivity ?? .none
        let replyPreview = SidecarPillSnapshot.sanitizePreview(sidecar?.latestAssistantResponseText, maxLength: 44)
        let dialogTitle = SidecarPillSnapshot.sanitizePreview(sidecar?.activeDialog?.title, maxLength: 34)
        let errorPreview = sidecar?.latestErrorPreviewText
        return SidecarPillSnapshot(
            status: status,
            activity: activity,
            replyPreview: replyPreview,
            dialogTitle: dialogTitle,
            errorPreview: errorPreview,
            canStop: busy && sidecar != nil,
            canSendConclusionToMain: !busy && replyPreview != nil,
            pendingAnnotationCount: activePendingAnnotationCount,
            isLinked: isSidecarLinkedToMain(for: id)
        )
    }

    func sidecarPillSnapshot(for host: SidecarOverlayHost) -> SidecarPillSnapshot {
        sidecarPillSnapshot(for: sidecarOverlayThreadID(for: host))
    }

    var activeSidecarPillSnapshot: SidecarPillSnapshot {
        sidecarPillSnapshot(for: activeSidecarID)
    }

    var activePendingAnnotationCount: Int {
        activeController?.reviewAnnotations.count ?? 0
    }

    func isSidecarLinkedToMain(for id: UUID?) -> Bool {
        if let id, let thread = sidecarThread(for: id) {
            return thread.includeMainContextSummary
        }
        guard let key = selectedSessionKey else { return preferences.sidecarLinkMainContext }
        return sidecarStore.binding(for: key)?.includeMainContextSummary ?? preferences.sidecarLinkMainContext
    }

    var isActiveSidecarLinkedToMain: Bool {
        isSidecarLinkedToMain(for: activeSidecarID)
    }

    func canPromoteSidecar(for id: UUID?) -> Bool {
        guard let id, let path = sidecarControllersByID[id]?.sessionFile, !path.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    func sidecarLatestConclusion(for id: UUID?) -> String? {
        guard let id else { return nil }
        return sidecarControllersByID[id]?.latestAssistantResponseText
    }

    private var currentWorkspaceKey: String? {
        selectedSessionKey ?? (activeController != nil ? "active" : nil)
    }

    var activeInspectorWorkspaceKey: String? {
        currentWorkspaceKey
    }

    func inspectorWorkspace(for key: String) -> InspectorWorkspace {
        inspectorWorkspaces[key] ?? InspectorWorkspace()
    }

    var activeInspectorWorkspace: InspectorWorkspace {
        guard let key = currentWorkspaceKey else { return InspectorWorkspace() }
        return inspectorWorkspace(for: key)
    }

    func openInspectorTab(_ tab: InspectorTab, line: Int? = nil) {
        guard let key = currentWorkspaceKey else { return }
        var workspace = inspectorWorkspace(for: key)
        let normalizedTab: InspectorTab
        switch tab {
        case .file(let path):
            let canonical = CanonicalPath.of(path)
            normalizedTab = .file(path: canonical)
            if line != nil {
                fileJumpRevision += 1
            }
            if sharedDocuments.buffer(for: canonical) != nil {
                _ = try? sharedDocuments.open(path: canonical, referrerKey: key)
                sharedDocuments.checkExternalChange(path: canonical)
            }
        case .diff(let path, let source):
            let normalizedPath = normalizedChangePath(for: path)
            normalizedTab = .diff(path: normalizedPath, source: source)
            selectedChangePath = normalizedPath
        case .changes, .files, .turnReview, .terminal, .tool, .toolDiff, .subagent, .browser:
            normalizedTab = tab
        case .sidecar(let threadID):
            normalizedTab = .sidecar(id: threadID)
            if let mainKey = selectedSessionKey {
                detachThreadFromTabOverlay(threadID, in: mainKey)
                activeSidecarIDByMainKey[mainKey] = threadID
                mainSidecarIDByMainKey[mainKey] = threadID
            }
            if sidecarPresentation != .inspectorTab {
                if sidecarPresentation == .poppedOutWindow {
                    sceneRouter.closeSidecarWindow()
                }
                sidecarPresentation = .inspectorTab
            }
            lastExpandedSidecarPresentation = .inspectorTab
            sidecarControllersByID[threadID]?.markAttentionRead()
        }
        workspace.open(normalizedTab, highlightLine: line)
        inspectorWorkspaces[key] = workspace
        isNotificationsVisible = false
        isInspectorVisible = true
        if let overlay = sidecarTabOverlay(for: normalizedTab.id),
           overlay.presentation == .dockedFloating {
            sidecarControllersByID[overlay.activeThreadID]?.markAttentionRead()
        }
    }

    func switchDiffTabSource(path: String, from oldSource: DiffSource, to newSource: DiffSource) {
        guard let key = currentWorkspaceKey else { return }
        var workspace = inspectorWorkspace(for: key)
        let normalizedPath = normalizedChangePath(for: path)
        let tabPath = workspace.openTabs.contains(.diff(path: path, source: oldSource)) ? path : normalizedPath
        let oldTabID = InspectorTab.diff(path: tabPath, source: oldSource).id
        let newTabID = InspectorTab.diff(path: tabPath, source: newSource).id
        workspace.switchDiffTabSource(path: tabPath, from: oldSource, to: newSource)
        inspectorWorkspaces[key] = workspace
        if oldTabID != newTabID {
            migrateTabSidecarOverlay(from: oldTabID, to: newTabID, in: key)
        }
        selectedChangePath = tabPath
        isNotificationsVisible = false
        isInspectorVisible = true
    }

    @discardableResult
    func openSharedDocument(path: String) throws -> DocumentBuffer {
        let canonical = CanonicalPath.of(path)
        let referrer = currentWorkspaceKey ?? "active"
        let wasOpen = sharedDocuments.buffer(for: canonical) != nil
        let buffer = try sharedDocuments.open(path: canonical, referrerKey: referrer)
        if wasOpen {
            sharedDocuments.checkExternalChange(path: canonical)
            return sharedDocuments.buffer(for: canonical) ?? buffer
        }
        return buffer
    }

    func saveSharedDocument(path: String) throws {
        let canonical = CanonicalPath.of(path)
        try sharedDocuments.save(path: canonical)
        refreshGitForControllersMatching(filePath: canonical)
    }

    func refreshGitForControllersMatching(filePath canonicalPath: String) {
        var matching: [PiSessionController] = []
        for controller in controllers.values where Self.isPath(canonicalPath, insideProject: controller.projectPath) {
            matching.append(controller)
        }
        if matching.isEmpty, let active = activeController {
            matching.append(active)
        }
        for controller in matching {
            Task { await controller.refreshGit(immediately: true) }
        }
    }

    func checkExternalChangesForOpenDocuments() {
        for path in Array(sharedDocuments.buffers.keys) {
            sharedDocuments.checkExternalChange(path: path)
        }
    }

    func checkActiveInspectorFileForExternalChange() {
        guard isInspectorVisible, !isNotificationsVisible else { return }
        if case .file(let path) = activeInspectorWorkspace.activeTab {
            sharedDocuments.checkExternalChange(path: path)
        }
    }

    func clearPendingHighlightLine(for path: String) {
        guard let key = currentWorkspaceKey,
              var workspace = inspectorWorkspaces[key],
              case .file(let activePath) = workspace.activeTab,
              CanonicalPath.of(activePath) == CanonicalPath.of(path),
              workspace.pendingHighlightLine != nil else { return }
        workspace.pendingHighlightLine = nil
        inspectorWorkspaces[key] = workspace
    }

    private static func isPath(_ canonicalPath: String, insideProject projectPath: String) -> Bool {
        let canonicalRoot = CanonicalPath.of(projectPath)
        if canonicalPath == canonicalRoot { return true }
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        return canonicalPath.hasPrefix(prefix)
    }

    /// Session key used in `TerminalSessionManager` for an inspector-hosted terminal tab.
    static func inspectorTerminalSessionKey(for tabID: UUID) -> String {
        "inspector-terminal:\(tabID.uuidString)"
    }

    private var inspectorTerminalSequenceByKey: [String: Int] = [:]
    private var inspectorTerminalLabelByID: [UUID: String] = [:]

    func inspectorTerminalTitle(for tabID: UUID) -> String {
        let key = Self.inspectorTerminalSessionKey(for: tabID)
        if let title = terminalSessions.existingSession(for: key)?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return inspectorTerminalLabelByID[tabID] ?? L10n.string("Terminal")
    }

    @discardableResult
    func openTerminalTab() -> UUID {
        let tabID = UUID()
        let workspaceKey = currentWorkspaceKey ?? "global"
        let next = (inspectorTerminalSequenceByKey[workspaceKey] ?? 0) + 1
        inspectorTerminalSequenceByKey[workspaceKey] = next
        inspectorTerminalLabelByID[tabID] = next == 1
            ? L10n.string("Terminal")
            : "\(L10n.string("Terminal")) \(next)"
        openInspectorTab(.terminal(id: tabID), line: nil)
        return tabID
    }

    func openReviewTab() {
        openInspectorTab(.changes, line: nil)
    }

    func openFilesTab() {
        openInspectorTab(.files, line: nil)
    }

    func closeInspectorTab(_ tab: InspectorTab) {
        guard !tab.isPinned, let key = currentWorkspaceKey else { return }
        if case .file(let path) = tab,
           sharedDocuments.buffer(for: path)?.isDirty == true,
           fileTabReferenceCount(for: path) <= 1 {
            dirtyCloseAdvanceTask?.cancel()
            dirtyCloseAdvanceTask = nil
            pendingDirtyCloseDismissTask?.cancel()
            pendingDirtyCloseDismissTask = nil
            isAdvancingDirtyClose = false
            pendingDirtyCloseQueue.removeAll()
            pendingDirtyClose = PendingDirtyFileClose(
                workspaceKey: key,
                tab: tab,
                path: path,
                fileName: (path as NSString).lastPathComponent
            )
            return
        }
        performCloseInspectorTab(tab, in: key)
    }

    func moveInspectorTab(_ source: InspectorTab, to target: InspectorTab) {
        guard let key = currentWorkspaceKey else { return }
        var workspace = inspectorWorkspace(for: key)
        let before = workspace.openTabs
        workspace.moveDynamicTab(source, to: target)
        guard workspace.openTabs != before else { return }
        inspectorWorkspaces[key] = workspace
    }

    func closeOtherInspectorTabs(except keptTab: InspectorTab) {
        guard let key = currentWorkspaceKey else { return }
        let targets = inspectorWorkspace(for: key).dynamicTabs.filter { $0 != keptTab }
        closeDynamicInspectorTabs(targets, in: key)
    }

    func closeInspectorTabsToRight(of anchorTab: InspectorTab) {
        guard let key = currentWorkspaceKey else { return }
        let targets = inspectorWorkspace(for: key).dynamicTabsToRight(of: anchorTab)
        closeDynamicInspectorTabs(targets, in: key)
    }

    func closeAllDynamicInspectorTabs() {
        guard let key = currentWorkspaceKey else { return }
        let targets = inspectorWorkspace(for: key).dynamicTabs
        closeDynamicInspectorTabs(targets, in: key)
    }

    private func closeDynamicInspectorTabs(_ targets: [InspectorTab], in key: String) {
        guard !targets.isEmpty else { return }
        dirtyCloseAdvanceTask?.cancel()
        dirtyCloseAdvanceTask = nil
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        isAdvancingDirtyClose = false
        pendingDirtyCloseQueue.removeAll()
        pendingDirtyClose = nil

        var dirtyQueue: [PendingDirtyFileClose] = []

        for tab in targets {
            if case .file(let path) = tab,
               sharedDocuments.buffer(for: path)?.isDirty == true,
               fileTabReferenceCount(for: path) <= 1 {
                dirtyQueue.append(PendingDirtyFileClose(
                    workspaceKey: key,
                    tab: tab,
                    path: path,
                    fileName: (path as NSString).lastPathComponent
                ))
            } else {
                performCloseInspectorTab(tab, in: key)
            }
        }

        if let first = dirtyQueue.first {
            pendingDirtyCloseQueue = Array(dirtyQueue.dropFirst())
            pendingDirtyClose = first
        }
    }

    @discardableResult
    func closeActiveDynamicInspectorTab() -> Bool {
        guard let active = activeInspectorWorkspace.activeTab, !active.isPinned else { return false }
        closeInspectorTab(active)
        return true
    }

    func confirmDirtyCloseSave(_ explicitPending: PendingDirtyFileClose? = nil) {
        guard let pending = explicitPending ?? pendingDirtyClose else { return }
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        pendingDirtyClose = nil
        do {
            try saveSharedDocument(path: pending.path)
            performCloseInspectorTab(pending.tab, in: pending.workspaceKey)
            scheduleNextDirtyCloseIfNeeded()
        } catch {
            cancelDirtyClose()
            present(error: error.localizedDescription)
        }
    }

    func confirmDirtyCloseDiscard(_ explicitPending: PendingDirtyFileClose? = nil) {
        guard let pending = explicitPending ?? pendingDirtyClose else { return }
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        pendingDirtyClose = nil
        sharedDocuments.discardEdits(path: pending.path)
        performCloseInspectorTab(pending.tab, in: pending.workspaceKey)
        scheduleNextDirtyCloseIfNeeded()
    }

    func handleDirtyCloseAlertDismissed() {
        guard !isAdvancingDirtyClose else { return }
        pendingDirtyClose = nil
        guard !pendingDirtyCloseQueue.isEmpty else { return }
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            self.pendingDirtyCloseDismissTask = nil
            guard !self.isAdvancingDirtyClose, self.pendingDirtyClose == nil else { return }
            self.pendingDirtyCloseQueue.removeAll()
        }
    }

    func cancelDirtyClose() {
        dirtyCloseAdvanceTask?.cancel()
        dirtyCloseAdvanceTask = nil
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        isAdvancingDirtyClose = false
        pendingDirtyCloseQueue.removeAll()
        pendingDirtyClose = nil
    }

    private func scheduleNextDirtyCloseIfNeeded() {
        guard !pendingDirtyCloseQueue.isEmpty else {
            dirtyCloseAdvanceTask?.cancel()
            dirtyCloseAdvanceTask = nil
            isAdvancingDirtyClose = false
            return
        }
        isAdvancingDirtyClose = true
        dirtyCloseAdvanceTask?.cancel()
        dirtyCloseAdvanceTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self, !Task.isCancelled, self.isAdvancingDirtyClose else { return }
            self.isAdvancingDirtyClose = false
            self.dirtyCloseAdvanceTask = nil
            self.popNextValidDirtyClose()
        }
    }

    private func popNextValidDirtyClose() {
        while !pendingDirtyCloseQueue.isEmpty {
            let next = pendingDirtyCloseQueue.removeFirst()
            guard inspectorWorkspace(for: next.workspaceKey).openTabs.contains(next.tab) else {
                continue
            }
            if sharedDocuments.buffer(for: next.path)?.isDirty == true,
               fileTabReferenceCount(for: next.path) <= 1 {
                pendingDirtyClose = next
                return
            }
            performCloseInspectorTab(next.tab, in: next.workspaceKey)
        }
    }

    private func performCloseInspectorTab(_ tab: InspectorTab, in key: String) {
        var workspace = inspectorWorkspace(for: key)
        workspace.close(tab)
        inspectorWorkspaces[key] = workspace

        if case .sidecar(let threadID) = tab {
            teardownSidecarThread(id: threadID, in: key, deleteFile: false)
            if key == currentWorkspaceKey, sidecarPresentation == .inspectorTab {
                if let activeSidecarTabID = workspace.activeTab?.sidecarThreadID {
                    activeSidecarIDByMainKey[key] = activeSidecarTabID
                    mainSidecarIDByMainKey[key] = activeSidecarTabID
                } else if let remainingID = workspace.openTabs.compactMap(\.sidecarThreadID).last {
                    activeSidecarIDByMainKey[key] = remainingID
                    mainSidecarIDByMainKey[key] = remainingID
                } else {
                    sidecarPresentation = .hidden
                    lastExpandedSidecarPresentation = defaultSidecarPresentation(for: .mainSession)
                }
            }
        } else {
            teardownSidecarOverlay(forInspectorTabID: tab.id, in: key)
        }

        if case .terminal(let tabID) = tab {
            terminalSessions.terminate(key: Self.inspectorTerminalSessionKey(for: tabID))
            inspectorTerminalLabelByID.removeValue(forKey: tabID)
        }

        if case .subagent(let agentID) = tab {
            teardownSubagentTab(agentID: agentID, in: key)
        }

        if case .file(let path) = tab {
            let canonical = CanonicalPath.of(path)
            let stillOpenInWorkspace = workspace.openTabs.contains { candidate in
                if case .file(let candidatePath) = candidate {
                    return CanonicalPath.of(candidatePath) == canonical
                }
                return false
            }
            if !stillOpenInWorkspace {
                sharedDocuments.release(path: canonical, referrerKey: key)
            }
        }
        if case .file(let activePath) = workspace.activeTab {
            sharedDocuments.checkExternalChange(path: activePath)
        }
        if case .browser(let tabID) = tab {
            if poppedOutBrowserTabID == tabID {
                let remaining = browserSessions.tabs(forSessionKey: key).filter { $0.id != tabID }
                if let nextTab = remaining.last {
                    poppedOutBrowserTabID = nextTab.id
                } else {
                    poppedOutBrowserTabID = nil
                    sceneRouter.closeBrowserWindow()
                }
            }
            browserSessions.closeTab(id: tabID)
        }
    }

    private func fileTabReferenceCount(for path: String) -> Int {
        let canonical = CanonicalPath.of(path)
        var count = 0
        for workspace in inspectorWorkspaces.values {
            for tab in workspace.openTabs {
                if case .file(let tabPath) = tab, CanonicalPath.of(tabPath) == canonical {
                    count += 1
                }
            }
        }
        return count
    }

    private func normalizedChangePath(for path: String) -> String {
        guard let controller = activeController else { return path }
        let targetCanonical = CanonicalPath.of(
            path.isAbsolutePath ? path : (controller.projectPath as NSString).appendingPathComponent(path)
        )
        let candidates = controller.git.changes + controller.sessionChanges
        if let match = candidates.first(where: { candidate in
            let candidateAbs = candidate.path.isAbsolutePath
                ? candidate.path
                : (controller.projectPath as NSString).appendingPathComponent(candidate.path)
            return candidate.path == path || CanonicalPath.of(candidateAbs) == targetCanonical
        }) {
            return match.path
        }
        let rootPrefix = controller.projectPath.hasSuffix("/")
            ? controller.projectPath
            : controller.projectPath + "/"
        if path.hasPrefix(rootPrefix) {
            return String(path.dropFirst(rootPrefix.count))
        }
        return path
    }

    private func defaultDiffSource(for path: String) -> DiffSource {
        guard let controller = activeController else { return .workingTree }
        let normalized = normalizedChangePath(for: path)
        if let gitMatch = controller.git.changes.first(where: { $0.path == normalized }) {
            if gitMatch.hasStagedChanges && !gitMatch.hasUnstagedChanges {
                return .staged
            }
            return .workingTree
        }
        if controller.sessionChanges.contains(where: { $0.path == normalized }) {
            return .sessionWrite
        }
        return .workingTree
    }

    private func migrateInspectorWorkspace(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        if let workspace = inspectorWorkspaces.removeValue(forKey: oldKey) {
            inspectorWorkspaces[newKey] = workspace
            for tab in workspace.openTabs {
                if case .file(let path) = tab, sharedDocuments.buffer(for: path) != nil {
                    _ = try? sharedDocuments.open(path: path, referrerKey: newKey)
                    sharedDocuments.release(path: path, referrerKey: oldKey)
                }
            }
        }
        if let pending = pendingDirtyClose, pending.workspaceKey == oldKey {
            pendingDirtyClose = PendingDirtyFileClose(
                id: pending.id,
                workspaceKey: newKey,
                tab: pending.tab,
                path: pending.path,
                fileName: pending.fileName
            )
        }
        pendingDirtyCloseQueue = pendingDirtyCloseQueue.map { item in
            guard item.workspaceKey == oldKey else { return item }
            return PendingDirtyFileClose(
                id: item.id,
                workspaceKey: newKey,
                tab: item.tab,
                path: item.path,
                fileName: item.fileName
            )
        }
    }

    private func releaseInspectorWorkspace(for key: String) {
        guard let workspace = inspectorWorkspaces.removeValue(forKey: key) else { return }
        for tab in workspace.openTabs {
            if case .subagent(let agentID) = tab {
                teardownSubagentTab(agentID: agentID, in: key)
            }
            if case .terminal(let tabID) = tab {
                terminalSessions.terminate(key: Self.inspectorTerminalSessionKey(for: tabID))
                inspectorTerminalLabelByID.removeValue(forKey: tabID)
            }
            if case .file(let path) = tab {
                sharedDocuments.release(path: path, referrerKey: key)
            }
        }
    }

    func openInInspector(path: String, line: Int? = nil) {
        openInspectorTab(.file(path: path), line: line)
    }

    /// Opens the diff for a file the agent changed.
    func openInChanges(path: String) {
        let normalized = normalizedChangePath(for: path)
        openInspectorTab(.diff(path: normalized, source: defaultDiffSource(for: normalized)), line: nil)
    }

    /// Opens a turn-scoped Review tab listing all modified files from the turn
    /// in an accordion inline diff surface.
    func openTurnReview(paths: [String], prompt: String? = nil) {
        var unique: [String] = []
        var seen = Set<String>()
        for raw in paths {
            let normalized = normalizedChangePath(for: raw)
            if !normalized.isEmpty, seen.insert(normalized).inserted {
                unique.append(normalized)
            }
        }
        guard !unique.isEmpty else {
            openReviewTab()
            return
        }
        openInspectorTab(.turnReview(paths: unique, prompt: prompt), line: nil)
    }

    /// Opens a tool call's own content — a command's transcript, a read's file, an
    /// edit's diff, or a generic tool's output — in the right panel. Subagent
    /// orchestration calls (`spawn_agent`, etc.) route straight into that subagent's
    /// read-only session tab, and file edit/create calls open an isolated per-tool
    /// diff review panel containing only that tool call's diff.
    func openInInspector(toolId: String) {
        if let main = activeController,
           let item = resolveToolItem(id: toolId, in: main) {
            if let agentID = SubagentSessionParser.agentID(forToolItem: item) {
                openSubagentSession(agentID)
                return
            }
            if SessionWriteDiffBuilder.isFileWriteTool(item.toolName) {
                openInspectorTab(.toolDiff(itemId: toolId, nestedCallId: nil), line: nil)
                return
            }
        }
        openInspectorTab(.tool(itemId: toolId), line: nil)
    }

    /// Opens an isolated diff review tab scoped exclusively to one file edit/create
    /// tool call (either a standalone tool call or a specific nested `codemode` call).
    func openToolDiff(itemId: String, nestedCallId: String? = nil) {
        openInspectorTab(.toolDiff(itemId: itemId, nestedCallId: nestedCallId), line: nil)
    }

    /// Resolves the isolated diff payload for a `.toolDiff` inspector tab.
    func resolveToolScopedDiff(
        itemId: String,
        nestedCallId: String?,
        in mainController: PiSessionController
    ) -> ToolScopedDiff? {
        guard let item = resolveToolItem(id: itemId, in: mainController) else { return nil }
        return SessionWriteDiffBuilder.toolDiff(for: item, nestedCallId: nestedCallId)
    }

    /// Looks up a tool transcript item across the main session, active Sidecar
    /// threads, and open read-only subagent tabs so clicking a tool step inside
    /// any companion tab resolves cleanly in the Inspector.
    func resolveToolItem(id itemId: String, in mainController: PiSessionController) -> TranscriptItem? {
        if let direct = mainController.items.first(where: { $0.id == itemId }) {
            return direct
        }
        for thread in activeSidecarThreads {
            if let hit = sidecarControllersByID[thread.id]?.items.first(where: { $0.id == itemId }) {
                return hit
            }
        }
        if let key = currentWorkspaceKey {
            let prefix = "\(key)::"
            for (cacheKey, subController) in subagentControllersByKey where cacheKey.hasPrefix(prefix) {
                if let hit = subController.items.first(where: { $0.id == itemId }) {
                    return hit
                }
            }
        }
        return nil
    }

    /// Toggle the artifact viewer. If notifications currently own the one right
    /// panel, switch that panel to the artifact instead of closing and reopening
    /// two independent surfaces.
    func toggleInspector() {
        if isShowingNotifications {
            markNotificationsRead()
            isNotificationsVisible = false
            isInspectorVisible = true
            checkActiveInspectorFileForExternalChange()
            return
        }
        isInspectorVisible.toggle()
        if !isInspectorVisible {
            isNotificationsVisible = false
        } else {
            checkActiveInspectorFileForExternalChange()
        }
    }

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
            isNotificationsVisible = false
            isInspectorVisible = false
        } else {
            isNotificationsVisible = true
            isInspectorVisible = true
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

    func toggleTerminal() { isTerminalVisible.toggle() }

    /// Opens the standalone macOS Settings window on a specific tab.
    func openSettings(tab: SettingsTab) {
        settingsTab = tab
        sceneRouter.openSettings()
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
    var isOnboardingPresented = false
    var sessionPendingDeletion: SessionRef?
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
    @ObservationIgnored private var activationObserver: NSObjectProtocol?

    /// Incremented whenever a menu command should reach the focused view.
    private(set) var commandTick = 0
    private(set) var lastCommand: PaletteCommand?

    init(
        preferences: PreferencesStore = PreferencesStore(),
        drafts: DraftStore = DraftStore(),
        catalog: SessionCatalogDatabase = SessionCatalogDatabase(),
        sceneRouter: AppSceneRouter = AppSceneRouter(),
        sidecarStore: SidecarSessionStore = SidecarSessionStore()
    ) {
        self.preferences = preferences
        self.drafts = drafts
        self.catalog = catalog
        self.sceneRouter = sceneRouter
        self.sidecarStore = sidecarStore
        self.lastExpandedSidecarPresentation = preferences.sidecarMainDefaultPresentation.presentation
        installBrowserCallbacks()
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.clearCompletionBadge()
                self?.checkExternalChangesForOpenDocuments()
            }
        }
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
        self.selectedProjectPath = selectedProjectPath
        self.selectedSessionKey = selectedSessionKey
        self.controllers = controllers
        self.lastIndexedAt = Date()
    }
    #endif

    // MARK: - Launch sequence

    func launch() async {
        phase = .starting
        updater.startChecking()
        await harnesses.refresh()
        synchronizeProviders()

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
            await refreshIndex()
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
    private func qualifiedModel(for path: String, harness: HarnessDescriptor) -> String? {
        let settings = preferences.projectSettings(for: CanonicalPath.of(path))
        guard let model = settings.modelID, !model.isEmpty else { return nil }
        if model.contains("/") { return model }
        guard let provider = settings.providerID, !provider.isEmpty else { return model }
        guard HarnessProviderCatalog.supports(providerID: provider, on: harness.id) else { return nil }
        return "\(provider)/\(model)"
    }

    // MARK: - Index maintenance

    func refreshIndex() async {
        guard phase.isReady else { return }
        isIndexing = true
        let loaded = await index.loadAllProjects()
        // Reconcile newly persisted sessions with their existing controllers.
        // Native IDs and file paths are different for Claude Code and Codex.
        for session in loaded.flatMap(\.sessions) {
            guard let oldKey = controllers.first(where: {
                $0.value.harness.id == session.harnessID
                    && ($0.value.sessionFile == session.resumeIdentifier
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
    }

    private func migrateSessionResources(from oldKey: String, to newKey: String) {
        migrateInspectorWorkspace(from: oldKey, to: newKey)
        terminalSessions.migrate(from: oldKey, to: newKey)
        browserSessions.migrate(from: oldKey, to: newKey)
        migrateSidecar(from: oldKey, to: newKey)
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

    /// Applies PiCode-owned decorations (pins, hidden flags, renames, launch
    /// folder, trust) to a freshly loaded or cached session list, and merges any
    /// explicitly added empty folders that still exist on disk.
    private func decorate(_ loaded: [ProjectGroup]) -> [ProjectGroup] {
        var result = loaded
            .filter { !preferences.hiddenProjects.contains(CanonicalPath.of($0.path)) }
            .map { project in
            var project = project
            project.isPinned = preferences.pinnedProjects.contains(project.path)
            project.trustState = ProjectTrustService().state(for: project.path)
            project.addedAt = preferences.addedProjectDates[project.path]
            let settings = preferences.projectSettings(for: project.path)
            if !settings.name.isEmpty { project.name = settings.name }
            if !settings.directory.isEmpty { project.workingDirectory = CanonicalPath.of(settings.directory) }
            var sessions = project.sessions.filter { !preferences.hiddenSessions.contains($0.id) }
            for sessionIndex in sessions.indices {
                sessions[sessionIndex].isPinned = preferences.pinnedSessions.contains(sessions[sessionIndex].id)
            }
            project.sessions = sessions
            return project
        }

        let existingPaths = Set(result.map(\.path))
        let fm = FileManager.default
        let trustService = ProjectTrustService()
        for (path, addedAt) in preferences.addedProjectDates
            where !existingPaths.contains(path) && !preferences.hiddenProjects.contains(CanonicalPath.of(path)) {
            var isDir: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue else { continue }
            let settings = preferences.projectSettings(for: path)
            result.append(ProjectGroup(
                id: path,
                path: path,
                name: settings.name.isEmpty ? URL(fileURLWithPath: path).lastPathComponent : settings.name,
                sessions: [],
                isPinned: preferences.pinnedProjects.contains(path),
                trustState: trustService.state(for: path),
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

    func project(for path: String) -> ProjectGroup? {
        let canonical = CanonicalPath.of(path)
        return projects.first { $0.path == canonical }
    }

    var selectedProject: ProjectGroup? {
        selectedProjectPath.flatMap(project(for:))
    }

    var activeController: PiSessionController? {
        selectedSessionKey.flatMap { controllers[$0] }
    }

    var isActiveSessionBusy: Bool { activeController?.hasPendingWork ?? false }

    // MARK: - Session lifecycle

    /// Draft key used before a session file exists.
    static func ephemeralKey(projectPath: String, id: String) -> String {
        "new:\(CanonicalPath.of(projectPath)):\(id)"
    }

    static func key(forSessionPath path: String) -> String { "session:\(path)" }

    func open(session: SessionRef) async {
        if session.isEphemeral, activeController?.harness.id == session.harnessID { return }
        if isLegacyV3Session(session) {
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
        migratedControllerKeys.removeValue(forKey: key)
        sessionOpenRevision += 1
        let openingRevision = sessionOpenRevision
        sessionOpeningKey = key
        let canonical = CanonicalPath.of(session.cwd)
        recordNavigation(to: key)
        // An existing session keeps the folder it was created in. Only the
        // system prompt is a property of the project rather than of the session,
        // so it follows the session when it is resumed.
        let settings = preferences.projectSettings(for: canonical)
        selectedProjectPath = canonical
        selectedSessionKey = key
        controllers[key]?.markAttentionRead()
        preferences.lastProjectPath = selectedProjectPath
        preferences.persist()
        await activate(key: key,
                       projectPath: session.cwd,
                       sessionFile: path,
                       systemPrompt: settings.systemPrompt,
                       harness: harness)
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
            selectedProjectPath = CanonicalPath.of(controller.projectPath)
            controller.markAttentionRead()
            lastAccess[activeKey] = Date()
        }
    }

    /// Starts a new chat. `harnessOverride` opens the chat on a specific runtime
    /// instead of the project/app default — used when the user picks another
    /// harness from the composer's model menu.
    func startNewSession(projectPath: String, harnessOverride: HarnessDescriptor? = nil) async {
        let canonical = CanonicalPath.of(projectPath)
        guard let harness = harnessOverride ?? harness(forProject: canonical) else { return }
        let settings = preferences.projectSettings(for: canonical)
        // New chats honour the project's chosen folder; the sidebar still groups
        // them under the project the user clicked.
        let launchDirectory = settings.directory.isEmpty ? canonical : CanonicalPath.of(settings.directory)
        let key = AppState.ephemeralKey(projectPath: canonical, id: UUID().uuidString.prefix(8).description)
        recordNavigation(to: key)
        selectedProjectPath = canonical
        selectedSessionKey = key
        controllers[key]?.markAttentionRead()
        preferences.lastProjectPath = canonical
        preferences.persist()
        if project(for: canonical) == nil {
            await refreshIndex()
        }
        await activate(key: key,
                       projectPath: launchDirectory,
                       sessionFile: nil,
                       systemPrompt: settings.systemPrompt,
                       harness: harness)
    }

    /// Start a chat in the project the user is already working in. The project
    /// *identity* comes first (the path the sidebar groups by), not the running
    /// controller's folder: a project can be pointed at a different launch folder,
    /// and the next chat must still be the same project. Only when there is no
    /// project at all does this fall back to the folder picker, because a picker is
    /// a different action than the button promises.
    func newChatInCurrentProject() async {
        if let path = selectedProjectPath ?? selectedProject?.path ?? activeController?.projectPath
            ?? landingProjectPath {
            await startNewSession(projectPath: path)
        } else {
            await addProject()
        }
    }

    /// Opening a project from the palette: go to its most recent chat, or start a
    /// new one when the project has none yet. Selecting the project first means the
    /// sidebar and header follow even if the chat open fails.
    func open(project: ProjectGroup) async {
        selectProject(project.path)
        if let mostRecent = project.sessions.first {
            await open(session: mostRecent)
        } else {
            await startNewSession(projectPath: project.path)
        }
    }

    private func activate(key: String,
                          projectPath: String,
                          sessionFile: String?,
                          systemPrompt: String?,
                          harness: HarnessDescriptor) async {
        if let existing = controllers[key] {
            wireAttentionCallbacks(for: existing)
            if selectedSessionKey == key && NSApp.isActive {
                existing.markAttentionRead()
            }
            existing.onLegacyV3Blocked = { [weak self] path in
                self?.presentLegacyV3Notice(forFilePath: path, fallbackProjectPath: projectPath, harnessID: harness.id)
            }
            lastAccess[key] = Date()
            await existing.refreshAll()
            pruneControllers()
            return
        }
        guard let installation = harnesses.installation(for: harness.id) else {
            present(error: L10n.string("\(harness.displayName) is not installed."))
            return
        }
        let controller = PiSessionController(
            projectPath: projectPath,
            sessionFile: sessionFile,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            sharedDocuments: sharedDocuments,
            systemPrompt: systemPrompt,
            modelOverride: qualifiedModel(for: projectPath, harness: harness),
            harness: harness
        )
        wireAttentionCallbacks(for: controller)
        controller.onSubagentRegistryUpdated = { [weak self, weak controller] in
            guard let self, let controller else { return }
            self.refreshOpenSubagentTabs(for: controller)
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
        await controller.start()
        pruneControllers()
    }

    func selectProject(_ path: String) {
        selectedProjectPath = CanonicalPath.of(path)
        preferences.lastProjectPath = selectedProjectPath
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

    func projectSettings(for project: ProjectGroup) -> ProjectSettings {
        preferences.projectSettings(for: project.path)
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
        preferences.setProjectSettings(settings, for: project.path)
        await refreshIndex()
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
            // A session that exists only in memory is the one on screen; its row
            // is only drawn while its controller is the active one.
            controller = activeController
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
    private func pruneControllers(limit: Int = 4) {
        guard controllers.count > limit else { return }
        let ordered = lastAccess.sorted { $0.value < $1.value }
        for (key, _) in ordered where key != selectedSessionKey {
            if controllers.count <= limit { break }
            guard controllers[key]?.hasPendingWork != true else { continue }
            controllers[key]?.stop()
            controllers[key] = nil
            lastAccess[key] = nil
        }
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
        session.isEphemeral ? activeController : controllers[session.controllerKey]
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
        teardownSidecar(for: key, deleteBinding: false)
        teardownAllSubagents(for: key)
        releaseInspectorWorkspace(for: key)
        terminalSessions.terminate(key: key)
        if let poppedID = poppedOutBrowserTabID, browserSessions.tab(id: poppedID)?.sessionKey == key {
            poppedOutBrowserTabID = nil
            sceneRouter.closeBrowserWindow()
        }
        browserSessions.closeTabs(forSessionKey: key)
        if selectedSessionKey == key {
            selectedSessionKey = nil
        }
    }

    func stopAllSessions() {
        for controller in controllers.values { controller.stop() }
        controllers.removeAll()
        for sidecar in sidecarControllersByID.values { sidecar.stop() }
        sidecarControllersByID.removeAll()
        sidecarThreadsByMainKey.removeAll()
        activeSidecarIDByMainKey.removeAll()
        mainSidecarIDByMainKey.removeAll()
        sidecarTabOverlaysByMainKey.removeAll()
        sidecarSequenceByMainKey.removeAll()
        for source in subagentFileWatchers.values { source.cancel() }
        subagentFileWatchers.removeAll()
        for task in subagentReloadTasks.values { task.cancel() }
        subagentReloadTasks.removeAll()
        for sub in subagentControllersByKey.values { sub.stop() }
        subagentControllersByKey.removeAll()
        lastAccess.removeAll()
        for key in Array(inspectorWorkspaces.keys) {
            releaseInspectorWorkspace(for: key)
        }
    }

    // MARK: - Read-Only Subagent Inspector Sessions

    private func subagentCacheKey(mainKey: String, agentID: String) -> String {
        "\(mainKey)::\(agentID)"
    }

    func subagentSummary(for agentID: String, in explicitController: PiSessionController? = nil) -> SubagentSessionSummary? {
        let controller = explicitController ?? activeController
        return controller?.subagentsByID[agentID]
    }

    func subagentTitle(for agentID: String) -> String {
        subagentSummary(for: agentID)?.displayTitle ?? L10n.string("Subagent")
    }

    func subagentController(for agentID: String) -> PiSessionController? {
        guard let key = currentWorkspaceKey else { return nil }
        return subagentControllersByKey[subagentCacheKey(mainKey: key, agentID: agentID)]
    }

    /// Opens a background subagent's session as a read-only dynamic tab in the right
    /// Inspector panel (mirroring Sidecar tabs, without a composer).
    func openSubagentSession(_ agentID: String) {
        guard let mainKey = currentWorkspaceKey, let mainController = activeController else { return }
        let cacheKey = subagentCacheKey(mainKey: mainKey, agentID: agentID)
        let summary = mainController.subagentsByID[agentID] ?? SubagentSessionSummary(
            id: agentID,
            profileName: "",
            task: nil,
            childSessionId: nil,
            childPath: nil,
            state: .completed,
            outcome: nil,
            lastReportSummary: nil,
            totalTokens: nil,
            cost: nil,
            createdAt: nil,
            updatedAt: nil
        )

        if subagentControllersByKey[cacheKey] == nil {
            let installation = harnesses.installation(for: mainController.harness.id)
                ?? HarnessInstallation(
                    harnessID: mainController.harness.id,
                    executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                    version: mainController.piVersion,
                    origin: "subagent-readonly"
                )
            let readOnly = PiSessionController(
                projectPath: mainController.projectPath,
                sessionFile: summary.childPath,
                isSidecar: false,
                isReadOnlySubagent: true,
                readOnlySubagentID: agentID,
                installation: installation,
                preferences: preferences,
                drafts: drafts,
                sharedDocuments: sharedDocuments,
                harness: mainController.harness
            )
            subagentControllersByKey[cacheKey] = readOnly
        }

        openInspectorTab(.subagent(id: agentID), line: nil)
        scheduleSubagentReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
    }

    func refreshSubagentSession(_ agentID: String) {
        guard let mainKey = currentWorkspaceKey, let mainController = activeController else { return }
        scheduleSubagentReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
    }

    /// Quotes a subagent's report/conclusion straight into the Main composer with Undo.
    func sendSubagentReportToMain(_ explicitText: String? = nil, from agentID: String) {
        guard let mainController = activeController else { return }
        let subController = subagentController(for: agentID)
        let summary = subagentSummary(for: agentID)
        let raw = explicitText
            ?? subController?.latestAssistantResponseText
            ?? summary?.lastReportSummary
        guard let raw else { return }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }

        let title = summary?.displayTitle ?? L10n.string("Subagent")
        let formatted = "Subagent (`\(title)`) findings:\n\n\(trimmed)"
        insertBlockIntoMainComposer(
            formatted,
            in: mainController,
            toastMessage: L10n.string("Inserted subagent report into main composer")
        )
    }

    private func insertBlockIntoMainComposer(
        _ block: String,
        in mainController: PiSessionController,
        toastMessage: String
    ) {
        let undo = mainController.appendBlockToComposerDraft(block)
        run(.focusComposer)
        sceneRouter.showMainWindow()
        showToast(toastMessage, actionTitle: L10n.string("Undo"), duration: 5.0) {
            undo?()
        }
    }

    private func refreshOpenSubagentTabs(for mainController: PiSessionController) {
        guard let mainKey = controllers.first(where: { $0.value === mainController })?.key ?? currentWorkspaceKey else {
            return
        }
        let openSubagents = inspectorWorkspace(for: mainKey).openTabs.compactMap(\.subagentID)
        for agentID in openSubagents {
            scheduleSubagentReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
        }
    }

    private func scheduleSubagentReload(
        agentID: String,
        mainKey: String,
        mainController: PiSessionController
    ) {
        let cacheKey = subagentCacheKey(mainKey: mainKey, agentID: agentID)
        guard let readOnly = subagentControllersByKey[cacheKey] else { return }
        let summary = mainController.subagentsByID[agentID] ?? SubagentSessionSummary(
            id: agentID,
            profileName: "",
            task: nil,
            childSessionId: nil,
            childPath: readOnly.sessionFile,
            state: .completed,
            outcome: nil,
            lastReportSummary: nil,
            totalTokens: nil,
            cost: nil,
            createdAt: nil,
            updatedAt: nil
        )
        let fallbackEvents = mainController.items.filter {
            $0.kind == .subagentEvent && $0.subagentId == agentID
        }

        subagentReloadTasks[cacheKey]?.cancel()
        subagentReloadTasks[cacheKey] = Task { [weak self, weak readOnly] in
            guard let self, let readOnly else { return }
            await readOnly.loadReadOnlySubagentSession(summary: summary, fallbackEvents: fallbackEvents)
            guard !Task.isCancelled else { return }
            self.syncSubagentFileWatcher(
                cacheKey: cacheKey,
                agentID: agentID,
                mainKey: mainKey,
                mainController: mainController,
                summary: summary
            )
        }
    }

    private func syncSubagentFileWatcher(
        cacheKey: String,
        agentID: String,
        mainKey: String,
        mainController: PiSessionController,
        summary: SubagentSessionSummary
    ) {
        guard summary.isLive,
              let path = summary.childPath,
              FileManager.default.fileExists(atPath: path) else {
            if let existing = subagentFileWatchers.removeValue(forKey: cacheKey) {
                existing.cancel()
            }
            return
        }
        if subagentFileWatchers[cacheKey] != nil { return }

        let fd = Darwin.open(path, O_EVTONLY)
        guard fd >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: [.write, .extend, .rename, .attrib],
            queue: .main
        )
        source.setEventHandler { [weak self, weak mainController] in
            guard let self, let mainController else { return }
            self.scheduleSubagentReload(agentID: agentID, mainKey: mainKey, mainController: mainController)
        }
        source.setCancelHandler {
            Darwin.close(fd)
        }
        subagentFileWatchers[cacheKey] = source
        source.resume()
    }

    private func teardownSubagentTab(agentID: String, in mainKey: String) {
        let cacheKey = subagentCacheKey(mainKey: mainKey, agentID: agentID)
        subagentReloadTasks.removeValue(forKey: cacheKey)?.cancel()
        subagentFileWatchers.removeValue(forKey: cacheKey)?.cancel()
        subagentControllersByKey.removeValue(forKey: cacheKey)?.stop()
    }

    private func teardownAllSubagents(for mainKey: String) {
        let prefix = "\(mainKey)::"
        for key in Array(subagentReloadTasks.keys) where key.hasPrefix(prefix) {
            subagentReloadTasks.removeValue(forKey: key)?.cancel()
        }
        for key in Array(subagentFileWatchers.keys) where key.hasPrefix(prefix) {
            subagentFileWatchers.removeValue(forKey: key)?.cancel()
        }
        for key in Array(subagentControllersByKey.keys) where key.hasPrefix(prefix) {
            subagentControllersByKey.removeValue(forKey: key)?.stop()
        }
    }

    // MARK: - Sidecar Companion Chat Lifecycle & Dual Annotation Routing

    #if DEBUG
    /// Optional test hook allowing deterministic multi-Sidecar thread creation without
    /// launching live `pi` subprocesses.
    var sidecarControllerFactoryForTesting: ((_ mainKey: String, _ threadID: UUID) -> PiSessionController)?

    @discardableResult
    func registerSidecarControllerForTesting(
        _ controller: PiSessionController,
        forMainKey key: String,
        threadID: UUID? = nil,
        title: String? = nil
    ) -> UUID {
        let id = threadID ?? controller.sidecarThreadID ?? UUID()
        let nextIndex = (sidecarSequenceByMainKey[key] ?? 0) + 1
        sidecarSequenceByMainKey[key] = nextIndex
        let thread = SidecarThread(
            id: id,
            title: title ?? SidecarThread.fallbackTitle(index: nextIndex),
            includeMainContextSummary: preferences.sidecarLinkMainContext,
            sessionFile: controller.sessionFile
        )
        var list = sidecarThreadsByMainKey[key] ?? []
        list.removeAll { $0.id == id }
        list.append(thread)
        sidecarThreadsByMainKey[key] = list
        activeSidecarIDByMainKey[key] = id
        mainSidecarIDByMainKey[key] = id
        sidecarControllersByID[id] = controller
        return id
    }
    #endif

    private func nextSidecarSequence(for mainKey: String) -> Int {
        let next = (sidecarSequenceByMainKey[mainKey] ?? 0) + 1
        sidecarSequenceByMainKey[mainKey] = next
        return next
    }

    private func owningMainKey(for threadID: UUID) -> String? {
        for (mainKey, threads) in sidecarThreadsByMainKey where threads.contains(where: { $0.id == threadID }) {
            return mainKey
        }
        return nil
    }

    func defaultSidecarPresentation(for origin: SidecarTriggerOrigin) -> SidecarPresentation {
        switch origin {
        case .mainSession:
            return preferences.sidecarMainDefaultPresentation.presentation
        case .inspectorTab:
            return preferences.sidecarTabDefaultPresentation.presentation
        }
    }

    /// Infers whether the current keyboard responder or active window belongs to a right
    /// Inspector tab (or popped-out Browser window) versus the main session workspace.
    func inferredSidecarTriggerOrigin(in window: NSWindow? = NSApp.keyWindow) -> SidecarTriggerOrigin {
        guard let window else { return .mainSession }
        if annotationSurfaces.isResponderInInspector(window.firstResponder, in: window) {
            return .inspectorTab
        }
        return .mainSession
    }

    private func reopenSidecarTabsInInspector() {
        let threads = activeSidecarThreads.filter { $0.anchoredInspectorTabID == nil }
        guard !threads.isEmpty else { return }
        for thread in threads {
            openInspectorTab(.sidecar(id: thread.id), line: nil)
        }
        if let mainID = sidecarOverlayThreadID(for: .mainPane),
           threads.contains(where: { $0.id == mainID }) {
            openInspectorTab(.sidecar(id: mainID), line: nil)
        }
    }

    /// Resolves the specific right-Inspector (or popped-out Browser) `InspectorTab.id`
    /// that should host a tab-originated in-window Sidecar overlay, or `nil` when the
    /// trigger belongs to the main session or no matching right tab is open.
    private func resolveInspectorAnchorTabID(
        origin: SidecarTriggerOrigin,
        explicitAnchorTabID: String?,
        source: AnnotationSource? = nil
    ) -> String? {
        guard origin == .inspectorTab else { return nil }
        let workspace = activeInspectorWorkspace
        let openTabIDs = Set(workspace.openTabs.map(\.id))

        if let explicitAnchorTabID {
            if openTabIDs.contains(explicitAnchorTabID) {
                return explicitAnchorTabID
            }
            if let poppedBrowserID = poppedOutBrowserTabID,
               InspectorTab.browser(id: poppedBrowserID).id == explicitAnchorTabID {
                return explicitAnchorTabID
            }
        }

        if let source {
            switch source {
            case .browser(let tabID, _, _, _):
                let browserTabID = InspectorTab.browser(id: tabID).id
                if openTabIDs.contains(browserTabID) || poppedOutBrowserTabID == tabID {
                    return browserTabID
                }
            case .toolOutput(let itemID, _):
                let toolTabID = InspectorTab.tool(itemId: itemID).id
                if openTabIDs.contains(toolTabID) {
                    return toolTabID
                }
            case .diff(let filePath, let diffSource, _, _, _):
                if let activeTab = workspace.activeTab {
                    switch activeTab {
                    case .diff, .turnReview, .changes:
                        return activeTab.id
                    default:
                        break
                    }
                }
                let normalized = normalizedChangePath(for: filePath)
                let diffTabID = InspectorTab.diff(path: normalized, source: diffSource).id
                if openTabIDs.contains(diffTabID) {
                    return diffTabID
                }
            case .file(let filePath, _, _):
                if let activeTab = workspace.activeTab {
                    switch activeTab {
                    case .file, .changes:
                        return activeTab.id
                    default:
                        break
                    }
                }
                if let projectPath = activeController?.projectPath {
                    let absPath = InspectorPathHelper.absolutePath(for: filePath, projectPath: projectPath)
                    let fileTabID = InspectorTab.file(path: CanonicalPath.of(absPath)).id
                    if openTabIDs.contains(fileTabID) {
                        return fileTabID
                    }
                }
                let canonicalTabID = InspectorTab.file(path: CanonicalPath.of(filePath)).id
                if openTabIDs.contains(canonicalTabID) {
                    return canonicalTabID
                }
            case .terminal, .transcript, .selection:
                break
            }
        }

        if let activeTab = workspace.activeTab {
            return activeTab.id
        }
        if let poppedBrowserID = poppedOutBrowserTabID {
            return InspectorTab.browser(id: poppedBrowserID).id
        }
        return nil
    }

    private func detachThreadFromTabOverlay(_ threadID: UUID, in mainKey: String) {
        var oldAnchorTabID: String?
        if var list = sidecarThreadsByMainKey[mainKey],
           let idx = list.firstIndex(where: { $0.id == threadID }) {
            oldAnchorTabID = list[idx].anchoredInspectorTabID
            list[idx].anchoredInspectorTabID = nil
            sidecarThreadsByMainKey[mainKey] = list
        }
        guard var overlays = sidecarTabOverlaysByMainKey[mainKey] else { return }
        var affectedTabIDs: Set<String> = []
        if let oldAnchorTabID {
            affectedTabIDs.insert(oldAnchorTabID)
        }
        for (tabID, state) in overlays where state.activeThreadID == threadID {
            affectedTabIDs.insert(tabID)
        }
        guard !affectedTabIDs.isEmpty else { return }
        for tabID in affectedTabIDs {
            guard overlays[tabID]?.activeThreadID == threadID else { continue }
            if let fallback = (sidecarThreadsByMainKey[mainKey] ?? []).last(where: { $0.anchoredInspectorTabID == tabID }) {
                overlays[tabID]?.activeThreadID = fallback.id
            } else {
                overlays.removeValue(forKey: tabID)
            }
        }
        if overlays.isEmpty {
            sidecarTabOverlaysByMainKey.removeValue(forKey: mainKey)
        } else {
            sidecarTabOverlaysByMainKey[mainKey] = overlays
        }
    }

    private func migrateTabSidecarOverlay(from oldTabID: String, to newTabID: String, in mainKey: String) {
        if var list = sidecarThreadsByMainKey[mainKey] {
            var changed = false
            for idx in list.indices where list[idx].anchoredInspectorTabID == oldTabID {
                list[idx].anchoredInspectorTabID = newTabID
                changed = true
            }
            if changed {
                sidecarThreadsByMainKey[mainKey] = list
            }
        }
        if var overlays = sidecarTabOverlaysByMainKey[mainKey],
           let existing = overlays.removeValue(forKey: oldTabID) {
            overlays[newTabID] = existing
            sidecarTabOverlaysByMainKey[mainKey] = overlays
        }
    }

    private func teardownSidecarOverlay(forInspectorTabID tabID: String, in mainKey: String) {
        if var overlays = sidecarTabOverlaysByMainKey[mainKey] {
            overlays.removeValue(forKey: tabID)
            if overlays.isEmpty {
                sidecarTabOverlaysByMainKey.removeValue(forKey: mainKey)
            } else {
                sidecarTabOverlaysByMainKey[mainKey] = overlays
            }
        }
        let anchoredIDs = (sidecarThreadsByMainKey[mainKey] ?? [])
            .filter { $0.anchoredInspectorTabID == tabID }
            .map(\.id)
        for threadID in anchoredIDs {
            teardownSidecarThread(id: threadID, in: mainKey, deleteFile: false)
        }
    }

    private func makeAndStartSidecarController(
        for thread: SidecarThread,
        mainKey: String,
        mainController: PiSessionController,
        resumeSessionFile: String?
    ) async -> PiSessionController? {
        #if DEBUG
        if let factory = sidecarControllerFactoryForTesting {
            let sidecar = factory(mainKey, thread.id)
            attachSidecarCallbacks(sidecar, threadID: thread.id)
            if resumeSessionFile == nil, thread.includeMainContextSummary {
                sidecar.pendingSidecarContextPrefix = buildMainContextSummary(for: mainController)
            }
            sidecarControllersByID[thread.id] = sidecar
            return sidecar
        }
        #endif

        let harness = mainController.harness
        guard let installation = harnesses.installation(for: harness.id) else {
            present(error: L10n.string("\(harness.displayName) is not installed."))
            return nil
        }

        let projectPath = mainController.projectPath
        let sidecarDirURL = PiPaths.sidecarSessionDirectory(for: projectPath)
        try? FileManager.default.createDirectory(at: sidecarDirURL, withIntermediateDirectories: true)

        let sidecar = PiSessionController(
            projectPath: projectPath,
            sessionFile: resumeSessionFile,
            sessionDirectory: resumeSessionFile == nil ? sidecarDirURL.path : nil,
            isSidecar: true,
            sidecarThreadID: thread.id,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            sharedDocuments: sharedDocuments,
            systemPrompt: preferences.projectSettings(for: projectPath).systemPrompt,
            modelOverride: qualifiedModel(for: projectPath, harness: harness),
            harness: harness
        )

        attachSidecarCallbacks(sidecar, threadID: thread.id)

        if resumeSessionFile == nil, thread.includeMainContextSummary {
            sidecar.pendingSidecarContextPrefix = buildMainContextSummary(for: mainController)
        }

        sidecarControllersByID[thread.id] = sidecar
        await sidecar.start()
        return sidecar
    }

    private func attachSidecarCallbacks(_ sidecar: PiSessionController, threadID: UUID) {
        sidecar.onSessionFileDiscovered = { [weak self] path in
            guard let self else { return }
            if let owningKey = self.owningMainKey(for: threadID) {
                if var list = self.sidecarThreadsByMainKey[owningKey],
                   let idx = list.firstIndex(where: { $0.id == threadID }) {
                    list[idx].sessionFile = path
                    self.sidecarThreadsByMainKey[owningKey] = list
                }
                self.sidecarStore.updateSessionFile(
                    path,
                    for: owningKey,
                    defaultLinkedContext: self.preferences.sidecarLinkMainContext
                )
            }
        }
        sidecar.onAgentCompleted = { [weak self, weak sidecar] in
            guard let self, let sidecar else { return }
            if !self.isSidecarDisplayedOnScreen(threadID) {
                sidecar.recordAttention(.unreadDone)
            }
        }
        sidecar.onAgentFailed = { [weak self, weak sidecar] _ in
            guard let self, let sidecar else { return }
            if !self.isSidecarDisplayedOnScreen(threadID) {
                sidecar.recordAttention(.failed)
            }
        }
    }

    /// Creates and activates a brand-new parallel Sidecar thread (never reusing an
    /// existing thread). Uses `preferredPresentation` when explicitly requested (e.g.
    /// Inspector `+` tab menu or New Thread inside an active Sidecar surface); otherwise
    /// resolves the user's configured default presentation for `origin` (`.mainSession`
    /// vs `.inspectorTab`). When opening in `.dockedFloating` (Capsule) from a right
    /// Inspector tab, anchors the floating panel/capsule directly on that tab instead of
    /// the main conversation panel.
    @discardableResult
    func startNewSidecarThread(
        title: String? = nil,
        origin: SidecarTriggerOrigin = .mainSession,
        anchorTabID: String? = nil,
        source: AnnotationSource? = nil,
        preferredPresentation: SidecarPresentation? = nil,
        focusComposer: Bool = true
    ) async -> PiSessionController? {
        guard let mainKey = selectedSessionKey, let mainController = activeController else { return nil }
        let targetPresentation = preferredPresentation ?? defaultSidecarPresentation(for: origin)
        let openInInspector = targetPresentation == .inspectorTab
        let resolvedAnchorTabID: String? = {
            guard targetPresentation == .dockedFloating else { return nil }
            return resolveInspectorAnchorTabID(
                origin: origin,
                explicitAnchorTabID: anchorTabID,
                source: source
            )
        }()

        let seq = nextSidecarSequence(for: mainKey)
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let threadTitle = (resolvedTitle?.isEmpty == false)
            ? resolvedTitle!
            : SidecarThread.fallbackTitle(index: seq)
        let thread = SidecarThread(
            id: UUID(),
            title: threadTitle,
            includeMainContextSummary: preferences.sidecarLinkMainContext,
            anchoredInspectorTabID: resolvedAnchorTabID
        )

        var list = sidecarThreadsByMainKey[mainKey] ?? []
        list.append(thread)
        sidecarThreadsByMainKey[mainKey] = list
        activeSidecarIDByMainKey[mainKey] = thread.id

        if openInInspector {
            mainSidecarIDByMainKey[mainKey] = thread.id
            let wasPoppedOut = sidecarPresentation == .poppedOutWindow
            sidecarPresentation = .inspectorTab
            lastExpandedSidecarPresentation = .inspectorTab
            if wasPoppedOut {
                sceneRouter.closeSidecarWindow()
                sceneRouter.showMainWindow()
            }
            openInspectorTab(.sidecar(id: thread.id), line: nil)
        } else if targetPresentation == .poppedOutWindow {
            mainSidecarIDByMainKey[mainKey] = thread.id
            sidecarPresentation = .poppedOutWindow
            lastExpandedSidecarPresentation = .poppedOutWindow
            sceneRouter.openSidecarWindow()
        } else if let resolvedAnchorTabID {
            var overlays = sidecarTabOverlaysByMainKey[mainKey] ?? [:]
            overlays[resolvedAnchorTabID] = TabSidecarOverlayState(
                presentation: .dockedFloating,
                activeThreadID: thread.id
            )
            sidecarTabOverlaysByMainKey[mainKey] = overlays
        } else {
            mainSidecarIDByMainKey[mainKey] = thread.id
            let wasPoppedOut = sidecarPresentation == .poppedOutWindow
            sidecarPresentation = .dockedFloating
            lastExpandedSidecarPresentation = .dockedFloating
            if wasPoppedOut {
                sceneRouter.closeSidecarWindow()
                sceneRouter.showMainWindow()
            }
        }

        let controller = await makeAndStartSidecarController(
            for: thread,
            mainKey: mainKey,
            mainController: mainController,
            resumeSessionFile: nil
        )
        guard let controller else {
            // Roll back thread metadata if harness isn't installed
            detachThreadFromTabOverlay(thread.id, in: mainKey)
            sidecarThreadsByMainKey[mainKey]?.removeAll { $0.id == thread.id }
            if openInInspector {
                removeSidecarTabFromActiveInspector(threadID: thread.id)
            }
            return nil
        }

        if focusComposer {
            sidecarComposerFocusTick += 1
        }
        return controller
    }

    /// Lazily ensures the specified (or currently active) Sidecar thread has a live
    /// `PiSessionController`, restoring the main session's latest saved Sidecar file
    /// only when creating the very first thread for a session.
    @discardableResult
    func ensureSidecarController(for explicitThreadID: UUID? = nil) async -> PiSessionController? {
        guard let mainKey = selectedSessionKey, let mainController = activeController else { return nil }

        if let targetID = explicitThreadID ?? activeSidecarID {
            if let existing = sidecarControllersByID[targetID] {
                if !existing.connection.isConnected && existing.connection != .starting {
                    await existing.start()
                }
                return existing
            }
            if let thread = sidecarThread(for: targetID) {
                return await makeAndStartSidecarController(
                    for: thread,
                    mainKey: mainKey,
                    mainController: mainController,
                    resumeSessionFile: thread.sessionFile
                )
            }
        }

        // First Sidecar thread for this main session: restore saved binding if present.
        let binding = sidecarStore.binding(for: mainKey)
        let savedPath: String? = binding?.sidecarSessionFile.flatMap { path in
            FileManager.default.fileExists(atPath: path) ? path : nil
        }
        let seq = nextSidecarSequence(for: mainKey)
        let thread = SidecarThread(
            id: UUID(),
            title: SidecarThread.fallbackTitle(index: seq),
            includeMainContextSummary: binding?.includeMainContextSummary ?? preferences.sidecarLinkMainContext,
            sessionFile: savedPath
        )
        sidecarThreadsByMainKey[mainKey] = [thread]
        activeSidecarIDByMainKey[mainKey] = thread.id
        mainSidecarIDByMainKey[mainKey] = thread.id

        if sidecarPresentation == .inspectorTab {
            openInspectorTab(.sidecar(id: thread.id), line: nil)
        }

        return await makeAndStartSidecarController(
            for: thread,
            mainKey: mainKey,
            mainController: mainController,
            resumeSessionFile: savedPath
        )
    }

    func selectSidecarThread(
        _ threadID: UUID,
        in host: SidecarOverlayHost? = nil,
        focusComposer: Bool = true
    ) {
        guard let mainKey = selectedSessionKey,
              sidecarThreadsByMainKey[mainKey]?.contains(where: { $0.id == threadID }) == true else { return }
        activeSidecarIDByMainKey[mainKey] = threadID
        sidecarControllersByID[threadID]?.markAttentionRead()

        if case .inspectorTab(let tabID) = host {
            var overlays = sidecarTabOverlaysByMainKey[mainKey] ?? [:]
            let currentPresentation = overlays[tabID]?.presentation ?? .dockedFloating
            overlays[tabID] = TabSidecarOverlayState(
                presentation: currentPresentation,
                activeThreadID: threadID
            )
            sidecarTabOverlaysByMainKey[mainKey] = overlays
        } else {
            detachThreadFromTabOverlay(threadID, in: mainKey)
            mainSidecarIDByMainKey[mainKey] = threadID
            if sidecarPresentation == .inspectorTab {
                openInspectorTab(.sidecar(id: threadID), line: nil)
            } else if sidecarPresentation == .dockedFloating || sidecarPresentation == .poppedOutWindow {
                removeSidecarTabFromActiveInspector(threadID: threadID)
            }
        }
        if focusComposer {
            sidecarComposerFocusTick += 1
        }
    }

    private func removeSidecarTabFromActiveInspector(threadID: UUID? = nil) {
        guard let key = currentWorkspaceKey else { return }
        var workspace = inspectorWorkspace(for: key)
        if let threadID {
            let target = InspectorTab.sidecar(id: threadID)
            guard workspace.openTabs.contains(target) else { return }
            workspace.close(target)
        } else {
            let sidecarTabs = workspace.openTabs.filter { $0.sidecarThreadID != nil }
            guard !sidecarTabs.isEmpty else { return }
            for tab in sidecarTabs {
                workspace.close(tab)
            }
        }
        inspectorWorkspaces[key] = workspace
    }

    func openSidecar(
        origin: SidecarTriggerOrigin = .mainSession,
        focusComposer: Bool = true
    ) {
        guard activeController != nil else { return }
        let mainThreadID = sidecarOverlayThreadID(for: .mainPane)
        switch sidecarPresentation {
        case .hidden:
            let target = defaultSidecarPresentation(for: origin)
            switch target {
            case .inspectorTab:
                sidecarPresentation = .inspectorTab
                lastExpandedSidecarPresentation = .inspectorTab
                reopenSidecarTabsInInspector()
            case .poppedOutWindow:
                if let mainThreadID {
                    removeSidecarTabFromActiveInspector(threadID: mainThreadID)
                }
                sidecarPresentation = .poppedOutWindow
                lastExpandedSidecarPresentation = .poppedOutWindow
                sceneRouter.openSidecarWindow()
            default:
                if let mainThreadID {
                    removeSidecarTabFromActiveInspector(threadID: mainThreadID)
                }
                sidecarPresentation = .dockedFloating
                lastExpandedSidecarPresentation = .dockedFloating
            }
        case .minimizedPill:
            let target = lastExpandedSidecarPresentation.isExpanded
                ? lastExpandedSidecarPresentation
                : defaultSidecarPresentation(for: origin)
            switch target {
            case .inspectorTab:
                sidecarPresentation = .inspectorTab
                lastExpandedSidecarPresentation = .inspectorTab
                reopenSidecarTabsInInspector()
            case .poppedOutWindow:
                if let mainThreadID {
                    removeSidecarTabFromActiveInspector(threadID: mainThreadID)
                }
                sidecarPresentation = .poppedOutWindow
                lastExpandedSidecarPresentation = .poppedOutWindow
                sceneRouter.openSidecarWindow()
            default:
                if let mainThreadID {
                    removeSidecarTabFromActiveInspector(threadID: mainThreadID)
                }
                sidecarPresentation = .dockedFloating
                lastExpandedSidecarPresentation = .dockedFloating
            }
        case .dockedFloating:
            lastExpandedSidecarPresentation = .dockedFloating
        case .inspectorTab:
            lastExpandedSidecarPresentation = .inspectorTab
            if let mainThreadID {
                openInspectorTab(.sidecar(id: mainThreadID), line: nil)
            }
        case .poppedOutWindow:
            lastExpandedSidecarPresentation = .poppedOutWindow
            sceneRouter.openSidecarWindow()
        }
        if let id = sidecarOverlayThreadID(for: .mainPane) {
            sidecarControllersByID[id]?.markAttentionRead()
        }
        if focusComposer {
            sidecarComposerFocusTick += 1
        }
        Task { [weak self] in
            guard let self else { return }
            let targetID = self.sidecarOverlayThreadID(for: .mainPane)
            _ = await self.ensureSidecarController(for: targetID)
            if self.sidecarPresentation == .inspectorTab,
               let id = self.sidecarOverlayThreadID(for: .mainPane) {
                self.openInspectorTab(.sidecar(id: id), line: nil)
            }
            if focusComposer {
                self.sidecarComposerFocusTick += 1
            }
        }
    }

    /// Expands a minimized Sidecar capsule in the specified overlay host (main pane or
    /// right-Inspector tab) back to its expanded interactive chat panel.
    func expandSidecarOverlay(in host: SidecarOverlayHost, focusComposer: Bool = true) {
        switch host {
        case .mainPane:
            openSidecar(origin: .mainSession, focusComposer: focusComposer)
        case .inspectorTab(let tabID):
            guard let mainKey = selectedSessionKey,
                  var overlays = sidecarTabOverlaysByMainKey[mainKey],
                  var state = overlays[tabID] else { return }
            state.presentation = .dockedFloating
            overlays[tabID] = state
            sidecarTabOverlaysByMainKey[mainKey] = overlays
            activeSidecarIDByMainKey[mainKey] = state.activeThreadID
            sidecarControllersByID[state.activeThreadID]?.markAttentionRead()
            if focusComposer {
                sidecarComposerFocusTick += 1
            }
            let targetID = state.activeThreadID
            Task { [weak self] in
                guard let self else { return }
                _ = await self.ensureSidecarController(for: targetID)
                if focusComposer {
                    self.sidecarComposerFocusTick += 1
                }
            }
        }
    }

    /// Docks the specified (or active) live Sidecar thread as an on-demand dynamic
    /// tab inside the right Inspector panel without restarting its controller.
    func dockSidecarInInspector(threadID: UUID? = nil, focusComposer: Bool = true) {
        guard let mainKey = selectedSessionKey, activeController != nil else { return }
        let wasPoppedOut = sidecarPresentation == .poppedOutWindow
        let resolvedID = threadID ?? sidecarOverlayThreadID(for: .mainPane) ?? activeSidecarID
        if let resolvedID {
            detachThreadFromTabOverlay(resolvedID, in: mainKey)
            activeSidecarIDByMainKey[mainKey] = resolvedID
            mainSidecarIDByMainKey[mainKey] = resolvedID
        }
        sidecarPresentation = .inspectorTab
        lastExpandedSidecarPresentation = .inspectorTab
        if wasPoppedOut {
            sceneRouter.closeSidecarWindow()
            sceneRouter.showMainWindow()
        }

        if let resolvedID {
            openInspectorTab(.sidecar(id: resolvedID), line: nil)
            sidecarControllersByID[resolvedID]?.markAttentionRead()
        }

        if focusComposer {
            sidecarComposerFocusTick += 1
        }
        Task { [weak self] in
            guard let self else { return }
            _ = await self.ensureSidecarController(for: resolvedID)
            if let id = resolvedID ?? self.sidecarOverlayThreadID(for: .mainPane) {
                self.openInspectorTab(.sidecar(id: id), line: nil)
            }
            if focusComposer {
                self.sidecarComposerFocusTick += 1
            }
        }
    }

    /// Collapses Sidecar into a compact draggable macOS 27 Liquid Glass capsule in
    /// the specified host (main pane or right-Inspector tab) without interrupting any
    /// active turn or restarting controllers.
    func minimizeSidecar(in host: SidecarOverlayHost = .mainPane) {
        guard activeController != nil else { return }
        switch host {
        case .inspectorTab(let tabID):
            guard let mainKey = selectedSessionKey,
                  var overlays = sidecarTabOverlaysByMainKey[mainKey],
                  var state = overlays[tabID] else { return }
            state.presentation = .minimizedPill
            overlays[tabID] = state
            sidecarTabOverlaysByMainKey[mainKey] = overlays
        case .mainPane:
            let wasPoppedOut = sidecarPresentation == .poppedOutWindow
            if sidecarPresentation.isExpanded {
                lastExpandedSidecarPresentation = sidecarPresentation
            }
            if sidecarPresentation == .inspectorTab {
                removeSidecarTabFromActiveInspector()
            }
            sidecarPresentation = .minimizedPill
            if wasPoppedOut {
                sceneRouter.closeSidecarWindow()
            }
        }
    }

    /// Primary `⌥⌘L` / toolbar toggle: alternates between expanded Sidecar and its
    /// minimized Liquid Glass capsule. When an active right-Inspector tab owns a live
    /// tab-anchored overlay and focus is in the Inspector (or main Sidecar is hidden),
    /// toggles that tab's overlay directly.
    func toggleSidecar() {
        guard activeController != nil else { return }
        if isInspectorPresentedInDetail,
           !isNotificationsVisible,
           let activeTabID = activeInspectorWorkspace.activeTab?.id,
           let tabOverlay = sidecarTabOverlay(for: activeTabID),
           inferredSidecarTriggerOrigin() == .inspectorTab || sidecarPresentation == .hidden {
            let host = SidecarOverlayHost.inspectorTab(tabID: activeTabID)
            if tabOverlay.presentation == .dockedFloating {
                minimizeSidecar(in: host)
            } else {
                expandSidecarOverlay(in: host, focusComposer: true)
            }
            return
        }
        switch sidecarPresentation {
        case .hidden, .minimizedPill:
            openSidecar(origin: .mainSession, focusComposer: true)
        case .dockedFloating, .poppedOutWindow:
            minimizeSidecar(in: .mainPane)
        case .inspectorTab:
            if isActiveSidecarDisplayedOnScreen {
                minimizeSidecar(in: .mainPane)
            } else {
                openSidecar(origin: .mainSession, focusComposer: true)
            }
        }
    }

    func closeSidecar(in host: SidecarOverlayHost = .mainPane) {
        switch host {
        case .inspectorTab(let tabID):
            guard let mainKey = selectedSessionKey,
                  var overlays = sidecarTabOverlaysByMainKey[mainKey] else { return }
            overlays.removeValue(forKey: tabID)
            if overlays.isEmpty {
                sidecarTabOverlaysByMainKey.removeValue(forKey: mainKey)
            } else {
                sidecarTabOverlaysByMainKey[mainKey] = overlays
            }
        case .mainPane:
            let wasPoppedOut = sidecarPresentation == .poppedOutWindow
            let wasInspectorTab = sidecarPresentation == .inspectorTab
            if wasInspectorTab {
                removeSidecarTabFromActiveInspector()
            }
            if !wasInspectorTab,
               let remainingTabID = activeInspectorWorkspace.openTabs.compactMap(\.sidecarThreadID).last {
                if let mainKey = selectedSessionKey {
                    activeSidecarIDByMainKey[mainKey] = remainingTabID
                    mainSidecarIDByMainKey[mainKey] = remainingTabID
                }
                sidecarPresentation = .inspectorTab
                lastExpandedSidecarPresentation = .inspectorTab
            } else {
                sidecarPresentation = .hidden
                lastExpandedSidecarPresentation = defaultSidecarPresentation(for: .mainSession)
            }
            if wasPoppedOut {
                sceneRouter.closeSidecarWindow()
            }
        }
    }

    /// Transitions the specified (or active) Sidecar thread into a standalone
    /// companion window without restarting its underlying `PiSessionController`.
    func popOutSidecar(threadID: UUID? = nil) {
        guard let mainKey = selectedSessionKey, activeController != nil else { return }
        let resolvedID = threadID ?? sidecarOverlayThreadID(for: .mainPane) ?? activeSidecarID
        if let resolvedID {
            detachThreadFromTabOverlay(resolvedID, in: mainKey)
            activeSidecarIDByMainKey[mainKey] = resolvedID
            mainSidecarIDByMainKey[mainKey] = resolvedID
            removeSidecarTabFromActiveInspector(threadID: resolvedID)
        }
        sidecarPresentation = .poppedOutWindow
        lastExpandedSidecarPresentation = .poppedOutWindow
        if let resolvedID {
            sidecarControllersByID[resolvedID]?.markAttentionRead()
        }
        sceneRouter.openSidecarWindow()
        Task { [weak self] in
            _ = await self?.ensureSidecarController(for: resolvedID)
            self?.sidecarComposerFocusTick += 1
        }
    }

    /// Docks the popped-out window or right-inspector Sidecar tab into the
    /// main window's floating Liquid Glass panel without interrupting any running turn.
    func dockSidecar(threadID: UUID? = nil) {
        let wasPoppedOut = sidecarPresentation == .poppedOutWindow
        let resolvedID = threadID ?? sidecarOverlayThreadID(for: .mainPane) ?? activeSidecarID
        if let mainKey = selectedSessionKey, let resolvedID {
            detachThreadFromTabOverlay(resolvedID, in: mainKey)
            activeSidecarIDByMainKey[mainKey] = resolvedID
            mainSidecarIDByMainKey[mainKey] = resolvedID
        }
        if let resolvedID {
            removeSidecarTabFromActiveInspector(threadID: resolvedID)
        }
        sidecarPresentation = .dockedFloating
        lastExpandedSidecarPresentation = .dockedFloating
        if wasPoppedOut {
            sceneRouter.closeSidecarWindow()
        }
        sceneRouter.showMainWindow()
        sidecarComposerFocusTick += 1
    }

    func handleSidecarWindowDidClose() {
        if sidecarPresentation == .poppedOutWindow {
            if let remainingTabID = activeInspectorWorkspace.openTabs.compactMap(\.sidecarThreadID).last {
                if let mainKey = selectedSessionKey {
                    activeSidecarIDByMainKey[mainKey] = remainingTabID
                    mainSidecarIDByMainKey[mainKey] = remainingTabID
                }
                sidecarPresentation = .inspectorTab
                lastExpandedSidecarPresentation = .inspectorTab
            } else {
                sidecarPresentation = .hidden
                lastExpandedSidecarPresentation = defaultSidecarPresentation(for: .mainSession)
            }
        }
    }

    func toggleSidecarAlwaysOnTop() {
        preferences.sidecarAlwaysOnTop.toggle()
        preferences.persist()
    }

    func toggleSidecarLinkedContext(for threadID: UUID? = nil) {
        guard let mainKey = selectedSessionKey else { return }
        let targetID = threadID ?? activeSidecarID
        let next = !isSidecarLinkedToMain(for: targetID)
        sidecarStore.setIncludeMainContext(next, for: mainKey)
        if let targetID {
            if var list = sidecarThreadsByMainKey[mainKey],
               let idx = list.firstIndex(where: { $0.id == targetID }) {
                list[idx].includeMainContextSummary = next
                sidecarThreadsByMainKey[mainKey] = list
            }
            if let sidecar = sidecarControllersByID[targetID] {
                if next, !sidecar.didInjectSidecarContext, let mainController = activeController {
                    sidecar.pendingSidecarContextPrefix = buildMainContextSummary(for: mainController)
                } else if !next {
                    sidecar.pendingSidecarContextPrefix = nil
                }
            }
        }
    }

    func syncMainContextToSidecar(for threadID: UUID? = nil) {
        guard let mainController = activeController,
              let targetID = threadID ?? activeSidecarID,
              let sidecar = sidecarControllersByID[targetID] else { return }
        if let summary = buildMainContextSummary(for: mainController) {
            sidecar.pendingSidecarContextPrefix = summary
            showToast(L10n.string("Main chat context queued for next Sidecar message"), duration: 2.5)
        }
    }

    /// Closes and stops a specific Sidecar thread.
    func closeSidecarThread(_ threadID: UUID) {
        guard let mainKey = owningMainKey(for: threadID) else { return }
        removeSidecarTabFromActiveInspector(threadID: threadID)
        teardownSidecarThread(id: threadID, in: mainKey, deleteFile: false)
        if mainKey == selectedSessionKey, (sidecarThreadsByMainKey[mainKey] ?? []).isEmpty {
            closeSidecar()
        }
    }

    /// Promotes the specified (or active) Sidecar `.jsonl` into Pi's main sessions
    /// directory and opens it as a regular sidebar session.
    func promoteActiveSidecarToMainSession(threadID: UUID? = nil) async {
        guard let mainKey = selectedSessionKey,
              let targetID = threadID ?? activeSidecarID,
              let sidecar = sidecarControllersByID[targetID],
              let sidecarFile = sidecar.sessionFile else {
            return
        }
        let projectPath = sidecar.projectPath
        let harnessID = sidecar.harness.id
        removeSidecarTabFromActiveInspector(threadID: targetID)
        teardownSidecarThread(id: targetID, in: mainKey, deleteFile: false)
        if sidecarStore.binding(for: mainKey)?.sidecarSessionFile == sidecarFile {
            sidecarStore.removeBinding(for: mainKey)
        }

        do {
            let promotedURL = try sidecarStore.promoteSidecarFile(
                at: sidecarFile,
                projectPath: projectPath
            )
            if (sidecarThreadsByMainKey[mainKey] ?? []).isEmpty {
                closeSidecar()
            }
            await refreshIndex()
            if let matched = projects.lazy.flatMap(\.sessions).first(where: { $0.filePath == promotedURL.path }) {
                await open(session: matched)
            } else {
                let fallback = SessionRef(
                    id: promotedURL.deletingPathExtension().lastPathComponent,
                    sessionId: nil,
                    filePath: promotedURL.path,
                    name: nil,
                    cwd: projectPath,
                    createdAt: Date(),
                    updatedAt: Date(),
                    messageCount: 0,
                    firstUserMessage: nil,
                    parentSession: nil,
                    harnessID: harnessID,
                    formatVersion: .v4
                )
                await open(session: fallback)
            }
            showToast(L10n.string("Promoted Sidecar to a regular session"), duration: 2.8)
        } catch {
            present(error: L10n.string("Could not promote Sidecar session: \(error.localizedDescription)"))
        }
    }

    /// Interrupts the specified (or active) Sidecar run (restoring any queued prompt
    /// into its draft) directly from a minimized capsule or Sidecar controls.
    func interruptActiveSidecar(threadID: UUID? = nil) async {
        let targetID = threadID ?? activeSidecarID
        guard let targetID, let sidecar = sidecarControllersByID[targetID], sidecar.hasPendingWork else { return }
        if sidecar.retryDescription != nil {
            await sidecar.abortRetry()
        }
        await sidecar.interrupt()
    }

    /// Inserts the latest (or explicit) Sidecar assistant response into Main Composer
    /// without auto-sending, with an Undo toast.
    func sendSidecarConclusionToMain(_ explicitText: String? = nil, from threadID: UUID? = nil) {
        guard let mainController = activeController else { return }
        let targetID = threadID ?? activeSidecarID
        let raw = explicitText ?? sidecarLatestConclusion(for: targetID) ?? ""
        let formatted = ReviewAnnotationFormatter.formatSidecarConclusion(raw)
        guard !formatted.isEmpty else { return }
        if let targetID {
            sidecarControllersByID[targetID]?.markAttentionRead()
        }
        insertBlockIntoMainComposer(
            formatted,
            in: mainController,
            toastMessage: L10n.string("Inserted Sidecar conclusion into main composer")
        )
    }

    /// Routes all pending review annotations from `sourceController` to either Main
    /// or a brand-new Sidecar thread (never overwriting existing Sidecar threads).
    @discardableResult
    func routePendingAnnotations(
        to target: AnnotationRouteTarget,
        from sourceController: PiSessionController,
        origin: SidecarTriggerOrigin = .mainSession
    ) async -> Int {
        switch target {
        case .main:
            let count = sourceController.consumeAnnotations(to: sourceController)
            guard count > 0 else { return 0 }
            run(.focusComposer)
            let message = count == 1
                ? L10n.string("Inserted 1 comment into composer")
                : L10n.string("Inserted \(count) comments into composer")
            showToast(message, actionTitle: L10n.string("Undo"), duration: 5.0) { [weak sourceController] in
                sourceController?.undoLastConsumedAnnotations()
            }
            return count

        case .sidecar:
            guard !sourceController.reviewAnnotations.isEmpty else { return 0 }
            let previewTitle: String? = {
                guard let first = sourceController.reviewAnnotations.first else { return nil }
                switch first.source {
                case .diff(let path, _, _, let line, _), .file(let path, let line, _):
                    let name = (path as NSString).lastPathComponent
                    return name.isEmpty ? nil : "\(name):\(line)"
                case .toolOutput(_, let toolName):
                    return toolName
                case .terminal:
                    return L10n.string("Terminal")
                case .browser(_, let urlString, let title, _):
                    if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        return title.oneLinePreview(limit: 24)
                    }
                    if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
                        return LocalDevURLDetector.compactLabel(for: url)
                    }
                    return L10n.string("Browser")
                case .transcript, .selection:
                    return nil
                }
            }()
            guard let sidecar = await startNewSidecarThread(
                title: previewTitle,
                origin: origin,
                source: sourceController.reviewAnnotations.first?.source,
                focusComposer: true
            ) else {
                return 0
            }
            let count = sourceController.consumeAnnotations(to: sidecar)
            guard count > 0 else { return 0 }
            sidecarComposerFocusTick += 1
            let message = count == 1
                ? L10n.string("Inserted 1 annotation into Sidecar")
                : L10n.string("Inserted \(count) annotations into Sidecar")
            showToast(message, actionTitle: L10n.string("Undo"), duration: 5.0) { [weak sourceController] in
                sourceController?.undoLastConsumedAnnotations()
            }
            return count
        }
    }

    /// Formats a captured selection (with optional note) and routes it cleanly to Main
    /// or a brand-new Sidecar thread (never overwriting an existing Sidecar thread).
    func sendSelection(
        _ snapshot: TextSelectionSnapshot,
        note: String? = nil,
        to target: AnnotationRouteTarget
    ) async {
        let formatted = ReviewAnnotationFormatter.formatDirectQuote(snapshot, note: note)
        guard !formatted.isEmpty else { return }

        switch target {
        case .main:
            guard let mainController = activeController else { return }
            let undo = mainController.appendBlockToComposerDraft(formatted)
            run(.focusComposer)
            showToast(
                L10n.string("Quoted selection in main composer"),
                actionTitle: L10n.string("Undo"),
                duration: 4.0
            ) {
                undo?()
            }

        case .sidecar:
            let nextIndex = (selectedSessionKey.flatMap { sidecarSequenceByMainKey[$0] } ?? 0) + 1
            let title = SidecarThread.makeTitle(for: snapshot, fallbackIndex: nextIndex)
            guard let sidecar = await startNewSidecarThread(
                title: title,
                origin: snapshot.origin,
                source: snapshot.source,
                focusComposer: true
            ) else {
                return
            }
            let undo = sidecar.appendBlockToComposerDraft(formatted)
            sidecarComposerFocusTick += 1
            showToast(
                L10n.string("Quoted selection in Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.0
            ) {
                undo?()
            }
        }
    }

    /// Navigates the workspace straight to an annotation's originating surface.
    func jumpToAnnotation(_ annotation: ReviewAnnotation) {
        guard let controller = activeController else { return }
        switch annotation.source {
        case .diff(let filePath, let diffSource, _, _, _):
            openInspectorTab(.diff(path: filePath, source: diffSource), line: nil)
        case .file(let filePath, let startLine, _):
            let absPath = InspectorPathHelper.absolutePath(for: filePath, projectPath: controller.projectPath)
            openInspectorTab(.file(path: absPath), line: startLine)
        case .toolOutput(let itemID, _):
            openInspectorTab(.tool(itemId: itemID), line: nil)
        case .transcript(let messageID, _, _):
            transcriptScrollTargetMessageID = messageID
            transcriptScrollRevision += 1
        case .terminal:
            if !isTerminalVisible {
                toggleTerminal()
            }
        case .browser(let tabID, let urlString, _, _):
            if let existing = browserSessions.tab(id: tabID) {
                if poppedOutBrowserTabID == existing.id {
                    sceneRouter.openBrowserWindow()
                } else {
                    openInspectorTab(.browser(id: existing.id), line: nil)
                }
            } else if let url = URL(string: urlString) {
                _ = openBrowserTab(url: url)
            }
        case .selection:
            break
        }
    }

    private func buildMainContextSummary(for controller: PiSessionController) -> String? {
        let turns: [SidecarTurnDigest] = controller.items.compactMap { item in
            switch item.kind {
            case .user:
                return SidecarTurnDigest(role: .user, text: item.text)
            case .assistant:
                return SidecarTurnDigest(role: .assistant, text: item.text)
            default:
                return nil
            }
        }
        let activeFile: String? = {
            switch activeInspectorWorkspace.activeTab {
            case .file(let path)?:
                return InspectorPathHelper.relativePath(of: path, from: controller.projectPath)
            case .diff(let path, _)?:
                return path
            case .toolDiff(let itemId, let nestedCallId)?:
                guard let rawPath = resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)?.filePath else {
                    return nil
                }
                return InspectorPathHelper.relativePath(of: rawPath, from: controller.projectPath)
            default:
                return nil
            }
        }()
        return SidecarContextBuilder.buildContextPrefix(
            from: SidecarContextSummaryInput(
                projectName: controller.projectName,
                gitBranch: controller.git.branch,
                activeFilePath: activeFile,
                recentTurns: turns
            )
        )
    }

    private func migrateSidecar(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        if let threads = sidecarThreadsByMainKey.removeValue(forKey: oldKey) {
            var existing = sidecarThreadsByMainKey[newKey] ?? []
            for thread in threads where !existing.contains(where: { $0.id == thread.id }) {
                existing.append(thread)
            }
            sidecarThreadsByMainKey[newKey] = existing
        }
        if let activeID = activeSidecarIDByMainKey.removeValue(forKey: oldKey) {
            activeSidecarIDByMainKey[newKey] = activeID
        }
        if let mainID = mainSidecarIDByMainKey.removeValue(forKey: oldKey) {
            mainSidecarIDByMainKey[newKey] = mainID
        }
        if let overlays = sidecarTabOverlaysByMainKey.removeValue(forKey: oldKey) {
            var merged = sidecarTabOverlaysByMainKey[newKey] ?? [:]
            for (tabID, state) in overlays {
                merged[tabID] = state
            }
            sidecarTabOverlaysByMainKey[newKey] = merged
        }
        if let seq = sidecarSequenceByMainKey.removeValue(forKey: oldKey) {
            sidecarSequenceByMainKey[newKey] = max(sidecarSequenceByMainKey[newKey] ?? 0, seq)
        }
        sidecarStore.migrate(from: oldKey, to: newKey)
    }

    private func teardownSidecarThread(id: UUID, in mainKey: String, deleteFile: Bool) {
        detachThreadFromTabOverlay(id, in: mainKey)
        if let sidecar = sidecarControllersByID.removeValue(forKey: id) {
            let file = sidecar.sessionFile
            sidecar.stop()
            if deleteFile, let file {
                sidecarStore.deleteSidecarFile(at: file)
            }
        }
        if var list = sidecarThreadsByMainKey[mainKey] {
            list.removeAll { $0.id == id }
            if list.isEmpty {
                sidecarThreadsByMainKey.removeValue(forKey: mainKey)
            } else {
                sidecarThreadsByMainKey[mainKey] = list
            }
        }
        if activeSidecarIDByMainKey[mainKey] == id {
            activeSidecarIDByMainKey[mainKey] = sidecarThreadsByMainKey[mainKey]?.last?.id
        }
        if mainSidecarIDByMainKey[mainKey] == id {
            mainSidecarIDByMainKey[mainKey] = sidecarThreadsByMainKey[mainKey]?.last(where: { $0.anchoredInspectorTabID == nil })?.id
        }
    }

    private func teardownSidecar(for mainKey: String, deleteBinding: Bool) {
        let threads = sidecarThreadsByMainKey.removeValue(forKey: mainKey) ?? []
        activeSidecarIDByMainKey.removeValue(forKey: mainKey)
        mainSidecarIDByMainKey.removeValue(forKey: mainKey)
        sidecarTabOverlaysByMainKey.removeValue(forKey: mainKey)
        sidecarSequenceByMainKey.removeValue(forKey: mainKey)
        for thread in threads {
            if let sidecar = sidecarControllersByID.removeValue(forKey: thread.id) {
                let file = sidecar.sessionFile
                sidecar.stop()
                if deleteBinding, let file {
                    sidecarStore.deleteSidecarFile(at: file)
                }
            } else if deleteBinding, let file = thread.sessionFile {
                sidecarStore.deleteSidecarFile(at: file)
            }
        }
        if deleteBinding, let removed = sidecarStore.removeBinding(for: mainKey), let file = removed.sidecarSessionFile {
            sidecarStore.deleteSidecarFile(at: file)
        }
    }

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
        session.isEphemeral ? (selectedSessionKey ?? session.controllerKey) : session.controllerKey
    }

    private func confirmExclusiveDirtyBuffers(
        forSessionKey key: String,
        singleFileDetail: (String) -> String,
        multipleFilesDetail: (String) -> String
    ) -> Bool {
        let exclusiveDirty = exclusiveDirtyBuffers(forSessionKey: key)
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
            closeSession(key: key)
            teardownSidecar(for: key, deleteBinding: true)
            dropFromIndex(session.id)
            do {
                try FileManager.default.removeItem(atPath: path)
            } catch {
                present(error: L10n.string("Could not delete \(session.displayName): \(error.localizedDescription)"))
            }
            Task { await refreshIndex() }
        } else {
            closeSession(key: key)
            if session.isEphemeral, session.controllerKey != key {
                releaseInspectorWorkspace(for: session.controllerKey)
                terminalSessions.terminate(key: session.controllerKey)
                browserSessions.closeTabs(forSessionKey: session.controllerKey)
            }
            preferences.hiddenSessions.insert(session.id)
            preferences.persist()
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
        !preferences.expandedProjects.contains(project.path)
    }

    /// Fold a project's chats away, or bring them back. The sidebar is a
    /// projection of Pi's session directory, so this hides rows and nothing else:
    /// no session file is read, written or deleted, and the project row stays put.
    func toggleCollapsed(project: ProjectGroup) {
        if preferences.expandedProjects.contains(project.path) {
            preferences.expandedProjects.remove(project.path)
        } else {
            preferences.expandedProjects.insert(project.path)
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
        if preferences.pinnedProjects.contains(project.path) {
            preferences.pinnedProjects.remove(project.path)
        } else {
            preferences.pinnedProjects.insert(project.path)
        }
        preferences.persist()
        projects = sort(projects.map { current in
            var copy = current
            if copy.path == project.path { copy.isPinned = preferences.pinnedProjects.contains(project.path) }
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
        let canonical = CanonicalPath.of(project.path)

        var sessionKeys = Set<String>()
        for (key, controller) in controllers where CanonicalPath.of(controller.projectPath) == canonical {
            sessionKeys.insert(key)
        }
        for session in project.sessions {
            sessionKeys.insert(session.controllerKey)
            sessionKeys.insert(resolvedControllerKey(for: session))
        }

        // Guard exclusive unsaved editor buffers across every session belonging to this project.
        var exclusiveDirty: [DocumentBuffer] = []
        var seenDirtyPaths: Set<String> = []
        for key in sessionKeys {
            for buffer in sharedDocuments.dirtyBuffers(forReferrer: key) {
                if buffer.referrerKeys.subtracting(sessionKeys).isEmpty,
                   seenDirtyPaths.insert(buffer.canonicalPath).inserted {
                    exclusiveDirty.append(buffer)
                }
            }
        }
        if !exclusiveDirty.isEmpty {
            let message: String
            let detail: String
            if exclusiveDirty.count == 1 {
                let name = (exclusiveDirty[0].canonicalPath as NSString).lastPathComponent
                message = L10n.string("Unsaved changes")
                detail = L10n.string("“\(name)” has unsaved changes. Save before deleting “\(project.name)”?")
            } else {
                message = L10n.string("You have \(exclusiveDirty.count) unsaved files")
                let summary = DirtyBufferGuard.fileListSummary(for: exclusiveDirty)
                detail = L10n.string("Save changes to \(summary) before deleting “\(project.name)”?")
            }
            let proceed = DirtyBufferGuard.confirmAndResolve(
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
            guard proceed else { return false }
        }

        // Stop all live sessions, sidecars, subagents, terminals, and browser tabs owned by this project.
        for key in sessionKeys {
            teardownSidecar(for: key, deleteBinding: options.deleteSessions)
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

        // Remove project from sidebar & remember it as hidden so auto-discovery won't resurrect it.
        preferences.forgetAddedProject(canonical)
        preferences.pinnedProjects.remove(canonical)
        preferences.expandedProjects.remove(canonical)
        if options.deleteSessions || options.moveFolderToTrash {
            preferences.setProjectSettings(ProjectSettings(), for: canonical)
        }
        preferences.hiddenProjects.insert(canonical)
        if preferences.lastProjectPath.map(CanonicalPath.of) == canonical {
            preferences.lastProjectPath = nil
        }
        preferences.persist()

        projects.removeAll { CanonicalPath.of($0.path) == canonical }
        if selectedProjectPath.map(CanonicalPath.of) == canonical {
            selectedProjectPath = projects.first?.path
            preferences.lastProjectPath = selectedProjectPath
            preferences.persist()
        }

        if options.moveFolderToTrash {
            do {
                _ = try ProjectDeletionPolicy.trashFolder(at: canonical, homeDirectory: homeDirectory)
            } catch {
                errors.append(error.localizedDescription)
            }
        }

        await refreshIndex()

        if !errors.isEmpty {
            present(error: errors.joined(separator: "\n"))
        } else if options.moveFolderToTrash {
            showToast(L10n.string("Moved “\(project.name)” to Trash."))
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
        if let last = preferences.lastProjectPath,
           !preferences.hiddenProjects.contains(CanonicalPath.of(last)) {
            var isDirectory: ObjCBool = false
            if FileManager.default.fileExists(atPath: last, isDirectory: &isDirectory),
               isDirectory.boolValue {
                return last
            }
        }
        return projects.first(where: { !$0.sessions.isEmpty })?.path ?? projects.first?.path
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
        paletteTask?.cancel()
        paletteTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled, let service = self?.index else { return }
            let matches = service.search(query, in: snapshot)
            var rows: [(ProjectGroup, SessionRef)] = []
            for project in matches {
                for session in project.sessions.prefix(5) {
                    rows.append((project, session))
                }
            }
            self?.paletteResults = Array(rows.prefix(40))
        }
    }

    // MARK: - Attention & dock badge

    private func controllerKey(for controller: PiSessionController) -> String? {
        controllers.first(where: { $0.value === controller })?.key
    }

    private func deliverSystemNotification(
        event: NotificationEventKind,
        for controller: PiSessionController,
        body: String,
        turnDuration: TimeInterval?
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
                turnDuration: turnDuration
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
        controller.onDetectedLocalURLs = { [weak self, weak controller] urls in
            guard let self, let controller, self.preferences.detectTerminalDevServerURLs else { return }
            let key = self.controllers.first(where: { $0.value === controller })?.key
                ?? controller.sessionFile.map(AppState.key(forSessionPath:))
                ?? controller.draftKey
            self.browserSessions.recordDetectedDevURLs(urls, forSessionKey: key)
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

    // MARK: - Embedded Browser Panel Lifecycle & Standalone Window

    private func installBrowserCallbacks() {
        browserSessions.onTabRequestedOpenInInspector = { [weak self] tab in
            guard let self else { return }
            var workspace = self.inspectorWorkspace(for: tab.sessionKey)
            workspace.open(.browser(id: tab.id), highlightLine: nil)
            self.inspectorWorkspaces[tab.sessionKey] = workspace
            if self.poppedOutBrowserTabID != nil {
                self.poppedOutBrowserTabID = tab.id
                self.sceneRouter.openBrowserWindow()
            } else if tab.sessionKey == self.currentWorkspaceKey {
                self.isNotificationsVisible = false
                self.isInspectorVisible = true
                self.requestBrowserInspectorRoom()
            }
        }
        browserSessions.onTabClosedByPage = { [weak self] tabID, sessionKey in
            guard let self else { return }
            var workspace = self.inspectorWorkspace(for: sessionKey)
            workspace.close(.browser(id: tabID))
            self.inspectorWorkspaces[sessionKey] = workspace
            if self.poppedOutBrowserTabID == tabID {
                if let fallback = self.browserSessions.tabs(forSessionKey: sessionKey).last {
                    self.poppedOutBrowserTabID = fallback.id
                } else {
                    self.poppedOutBrowserTabID = nil
                    self.sceneRouter.closeBrowserWindow()
                }
            }
        }
        browserSessions.onContextMenuAction = { [weak self] tabID, action in
            self?.handleBrowserContextMenuAction(tabID: tabID, action: action)
        }
        terminalSessions.onOpenWebURL = { [weak self] url in
            self?.openWebURL(url)
        }
        terminalSessions.onDetectedLocalURLs = { [weak self] sessionKey, urls in
            guard let self, self.preferences.detectTerminalDevServerURLs else { return }
            self.browserSessions.recordDetectedDevURLs(urls, forSessionKey: sessionKey)
        }
    }

    @discardableResult
    func openBrowserTab(
        url: URL? = nil,
        profileMode: BrowserProfileMode? = nil,
        activateInInspector: Bool = true
    ) -> ManagedBrowserTab? {
        guard let key = currentWorkspaceKey else { return nil }
        let projectPath = activeController?.projectPath ?? selectedProjectPath ?? NSHomeDirectory()
        let resolvedProfile = profileMode ?? preferences.browserDefaultProfileMode

        let tab = browserSessions.createTab(
            forSessionKey: key,
            projectPath: projectPath,
            initialURL: url,
            profileMode: resolvedProfile
        )
        var workspace = inspectorWorkspace(for: key)
        workspace.open(.browser(id: tab.id), highlightLine: nil)
        inspectorWorkspaces[key] = workspace

        if activateInInspector {
            isNotificationsVisible = false
            isInspectorVisible = true
            requestBrowserInspectorRoom()
        }
        return tab
    }

    /// Toggles or reveals the embedded browser for the active session (`⌥⌘B`).
    func toggleBrowser() {
        guard let key = currentWorkspaceKey else { return }
        if let poppedID = poppedOutBrowserTabID, browserSessions.tab(id: poppedID) != nil {
            if sceneRouter.isBrowserWindowVisible {
                dockBackBrowserTab()
            } else {
                sceneRouter.openBrowserWindow()
            }
            return
        }
        if isBrowserTabActiveInInspector {
            isInspectorVisible = false
            return
        }
        if let existing = browserSessions.tabs(forSessionKey: key).last {
            openInspectorTab(.browser(id: existing.id), line: nil)
            requestBrowserInspectorRoom()
        } else {
            _ = openBrowserTab()
        }
    }

    /// Widens the Inspector column to a comfortable preview width when a browser
    /// tab opens in a narrow column, without locking the user from dragging back.
    func requestBrowserInspectorRoom() {
        guard inspectorWidth < Self.idealBrowserInspectorWidth else { return }
        let allowed = Self.maxInspectorWidth(
            windowWidth: windowWidth,
            sidebarVisible: isSidebarVisible,
            sidebarWidth: sidebarWidth,
            isBrowserActive: true
        )
        let target = min(allowed, Self.idealBrowserInspectorWidth)
        guard target > inspectorWidth + 8 else { return }
        inspectorPreferredWidth = max(inspectorPreferredWidth, target)
        splitDiffExpandRevision += 1
    }

    /// Pops out `tabID` into the single-instance standalone `BrowserWindowScene`
    /// without reloading or recreating its underlying `PiWebView`.
    func popOutBrowserTab(_ tabID: UUID) {
        guard browserSessions.tab(id: tabID) != nil else { return }
        poppedOutBrowserTabID = tabID
        sceneRouter.openBrowserWindow()
    }

    /// Returns the popped-out browser tab back into the main window Inspector with zero reload.
    func dockBackBrowserTab() {
        let returningID = poppedOutBrowserTabID
        poppedOutBrowserTabID = nil
        sceneRouter.closeBrowserWindow()
        if let returningID, browserSessions.tab(id: returningID) != nil {
            openInspectorTab(.browser(id: returningID), line: nil)
            requestBrowserInspectorRoom()
            sceneRouter.showMainWindow()
        }
    }

    /// Invoked when the user closes the standalone Browser window via its red traffic light.
    /// Docks the tab back cleanly without tearing down the live `WKWebView`.
    func handleBrowserWindowDidClose() {
        guard poppedOutBrowserTabID != nil else { return }
        poppedOutBrowserTabID = nil
    }

    func setBrowserAlwaysOnTop(_ enabled: Bool) {
        preferences.browserAlwaysOnTop = enabled
        preferences.persist()
    }

    /// Routes an http(s) link clicked in conversation Markdown or Terminal according
    /// to `preferences.browserLinkRoutingPolicy` (or forces built-in when explicitly requested).
    func openWebURL(_ url: URL, forceBuiltIn: Bool = false) {
        guard BrowserURLNormalizer.isAllowedScheme(url.scheme),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        guard forceBuiltIn || preferences.browserLinkRoutingPolicy.shouldOpenInBuiltInBrowser(url) else {
            WorkspaceLauncher.openWebURL(url.absoluteString)
            return
        }
        guard let key = currentWorkspaceKey else {
            WorkspaceLauncher.openWebURL(url.absoluteString)
            return
        }

        let sessionTabs = browserSessions.tabs(forSessionKey: key)
        if let matching = sessionTabs.first(where: { $0.currentURL?.absoluteString == url.absoluteString }) {
            focusBrowserTab(matching)
            return
        }
        if let blank = sessionTabs.first(where: { $0.currentURL == nil }) {
            blank.load(url)
            focusBrowserTab(blank)
            return
        }
        if let created = openBrowserTab(url: url, activateInInspector: poppedOutBrowserTabID == nil) {
            if poppedOutBrowserTabID != nil {
                poppedOutBrowserTabID = created.id
                sceneRouter.openBrowserWindow()
            }
        }
    }

    private func focusBrowserTab(_ tab: ManagedBrowserTab) {
        if poppedOutBrowserTabID != nil {
            poppedOutBrowserTabID = tab.id
            sceneRouter.openBrowserWindow()
        } else {
            openInspectorTab(.browser(id: tab.id), line: nil)
            requestBrowserInspectorRoom()
        }
    }

    func sendBrowserDiagnostics(
        tabID: UUID,
        markdown: String,
        to target: AnnotationRouteTarget
    ) async {
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        switch target {
        case .main:
            guard let mainController = activeController else { return }
            let undo = mainController.appendBlockToComposerDraft(trimmed)
            run(.focusComposer)
            showToast(
                L10n.string("Inserted browser context into main composer"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undo?()
            }
        case .sidecar:
            let title = browserSidecarTitle(for: tabID)
            guard let sidecar = await startNewSidecarThread(
                title: title,
                origin: .inspectorTab,
                anchorTabID: InspectorTab.browser(id: tabID).id,
                focusComposer: true
            ) else { return }
            let undo = sidecar.appendBlockToComposerDraft(trimmed)
            sidecarComposerFocusTick += 1
            showToast(
                L10n.string("Inserted browser context into Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undo?()
            }
        }
    }

    func copyBrowserScreenshotToPasteboard(tabID: UUID) async {
        do {
            let pngData = try await browserSessions.captureSnapshotPNG(tabID: tabID, clipRect: nil)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setData(pngData, forType: .png)
            showToast(L10n.string("Copied screenshot PNG"))
        } catch {
            present(error: error.localizedDescription)
        }
    }

    func sendBrowserScreenshot(
        tabID: UUID,
        clipRect: CGRect?,
        promptBlock: String?,
        to target: AnnotationRouteTarget
    ) async {
        do {
            let pngData = try await browserSessions.captureSnapshotPNG(tabID: tabID, clipRect: clipRect)
            let attachment = Attachment(
                kind: .image,
                fileName: "browser-screenshot-\(Int(Date().timeIntervalSince1970)).png",
                mimeType: "image/png",
                byteSize: pngData.count,
                path: nil,
                imageData: pngData.base64EncodedString(),
                textContent: nil,
                error: nil
            )
            await attachBrowserPayload(
                tabID: tabID,
                attachment: attachment,
                promptBlock: promptBlock,
                to: target
            )
        } catch {
            present(error: error.localizedDescription)
        }
    }

    func sendBrowserPickedElement(
        _ element: BrowserPickedElement,
        tabID: UUID,
        includeScreenshot: Bool,
        to target: AnnotationRouteTarget
    ) async {
        let markdown = BrowserContextFormatter.formatElement(element)
        if includeScreenshot {
            await sendBrowserScreenshot(
                tabID: tabID,
                clipRect: element.boundingRect.width > 4 && element.boundingRect.height > 4 ? element.boundingRect : nil,
                promptBlock: markdown,
                to: target
            )
        } else {
            await sendBrowserDiagnostics(tabID: tabID, markdown: markdown, to: target)
        }
    }

    func addBrowserElementToAnnotations(_ element: BrowserPickedElement, tabID: UUID) {
        guard let controller = activeController else { return }
        let source = AnnotationSource.browser(
            tabID: tabID,
            url: element.pageURL,
            title: element.pageTitle.isEmpty ? nil : element.pageTitle,
            selector: element.selector
        )
        let quote = BrowserContextFormatter.formatElement(element)
        let summary = element.frameworkHint ?? element.compactLabel
        controller.addAnnotation(
            source: source,
            linePreview: summary,
            quote: quote,
            body: summary
        )
        showToast(L10n.string("Added browser element to annotations"))
    }

    private func browserSidecarTitle(for tabID: UUID) -> String {
        if let tab = browserSessions.tab(id: tabID) {
            let trimmed = tab.displayTabTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.oneLinePreview(limit: 24)
            }
            if let url = tab.currentURL, let host = url.host, !host.isEmpty {
                return LocalDevURLDetector.compactLabel(for: url)
            }
        }
        return L10n.string("Browser")
    }

    private func attachBrowserPayload(
        tabID: UUID,
        attachment: Attachment?,
        promptBlock: String?,
        to target: AnnotationRouteTarget
    ) async {
        let targetController: PiSessionController?
        switch target {
        case .main:
            targetController = activeController
        case .sidecar:
            let title = browserSidecarTitle(for: tabID)
            targetController = await startNewSidecarThread(
                title: title,
                origin: .inspectorTab,
                anchorTabID: InspectorTab.browser(id: tabID).id,
                focusComposer: true
            )
        }
        guard let targetController else { return }

        var undoAttachment: (() -> Void)?
        if let attachment {
            undoAttachment = targetController.injectComposerAttachment(attachment)
        }
        var undoText: (() -> Void)?
        if let promptBlock, !promptBlock.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            undoText = targetController.appendBlockToComposerDraft(promptBlock)
        }

        switch target {
        case .main:
            run(.focusComposer)
            showToast(
                L10n.string("Attached browser capture to main composer"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undoAttachment?()
                undoText?()
            }
        case .sidecar:
            sidecarComposerFocusTick += 1
            showToast(
                L10n.string("Attached browser capture to Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undoAttachment?()
                undoText?()
            }
        }
    }

    private func handleBrowserContextMenuAction(tabID: UUID, action: PiWebViewContextMenuAction) {
        guard let tab = browserSessions.tab(id: tabID) else { return }
        switch action {
        case .annotateSelection, .askSidecar, .quoteInMain:
            Task { @MainActor [weak self] in
                guard let self,
                      let captured = await tab.captureCurrentSelection() else { return }
                let source = AnnotationSource.browser(
                    tabID: tab.id,
                    url: tab.currentURL?.absoluteString ?? tab.addressText,
                    title: tab.displayTabTitle,
                    selector: nil
                )
                let snapshot = TextSelectionSnapshot(
                    source: source,
                    selectedText: captured.text,
                    screenRect: captured.screenRect,
                    windowNumber: tab.webView.window?.windowNumber ?? 0
                )
                switch action {
                case .annotateSelection:
                    self.presentQuickAnnotation(for: snapshot)
                case .askSidecar:
                    await self.sendSelection(snapshot, note: nil, to: .sidecar)
                case .quoteInMain:
                    await self.sendSelection(snapshot, note: nil, to: .main)
                default:
                    break
                }
            }
        case .toggleElementPicker:
            tab.setElementPickerActive(!tab.isElementPickerActive)
        case .sendScreenshotToMain:
            Task { await sendBrowserScreenshot(tabID: tabID, clipRect: nil, promptBlock: nil, to: .main) }
        case .sendScreenshotToSidecar:
            Task { await sendBrowserScreenshot(tabID: tabID, clipRect: nil, promptBlock: nil, to: .sidecar) }
        case .copyPageURL:
            if let url = tab.currentURL?.absoluteString {
                copyToPasteboard(url)
            }
        case .openInExternalBrowser:
            if let url = tab.currentURL?.absoluteString {
                WorkspaceLauncher.openWebURL(url)
            }
        }
    }
}

@MainActor
enum DirtyBufferGuard {
    /// Prompts the user to save, discard, or cancel when unsaved shared editor
    /// buffers would be lost. Returns `true` when the caller may proceed.
    static func confirmAndResolve(
        buffers: [DocumentBuffer],
        in store: SharedDocumentStore,
        message: String,
        informativeText: String,
        onSavedPaths: (([String]) -> Void)? = nil,
        onError: ((String) -> Void)? = nil
    ) -> Bool {
        guard !buffers.isEmpty else { return true }
        NSApp.activate()

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = message
        alert.informativeText = informativeText

        alert.addButton(withTitle: L10n.string("Save All"))
        let cancelButton = alert.addButton(withTitle: L10n.string("Cancel"))
        cancelButton.keyEquivalent = "\u{1b}"
        let discardButton = alert.addButton(withTitle: L10n.string("Discard Changes"))
        discardButton.hasDestructiveAction = true

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            var savedPaths: [String] = []
            var failures: [String] = []
            for buffer in buffers {
                do {
                    try store.save(path: buffer.canonicalPath)
                    savedPaths.append(buffer.canonicalPath)
                } catch {
                    let name = (buffer.canonicalPath as NSString).lastPathComponent
                    failures.append("\(name): \(error.localizedDescription)")
                }
            }
            if !savedPaths.isEmpty {
                onSavedPaths?(savedPaths)
            }
            guard failures.isEmpty else {
                let detail = failures.joined(separator: "\n")
                onError?(detail)
                let errorAlert = NSAlert()
                errorAlert.alertStyle = .critical
                errorAlert.messageText = L10n.string("Could not save changes")
                errorAlert.informativeText = detail
                errorAlert.addButton(withTitle: L10n.string("OK"))
                errorAlert.runModal()
                return false
            }
            return true

        case .alertThirdButtonReturn:
            for buffer in buffers {
                store.discardEdits(path: buffer.canonicalPath)
            }
            return true

        default:
            return false
        }
    }

    static func fileListSummary(for buffers: [DocumentBuffer], limit: Int = 5) -> String {
        let names = buffers.prefix(limit).map { ($0.canonicalPath as NSString).lastPathComponent }
        if buffers.count > limit {
            return (names + [L10n.string("and \(buffers.count - limit) more")]).joined(separator: ", ")
        }
        return names.joined(separator: ", ")
    }
}
