//
//  InspectorCoordinator.swift
//  PiCode
//
//  Owns right-Inspector presentation, multi-tab workspace state per session,
//  split-diff / browser width negotiation, shared-document dirty-close guards,
//  and inspector-hosted terminal tab naming.
//

import AppKit
import Foundation
import Observation
import SwiftUI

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
final class InspectorCoordinator {
    @ObservationIgnored weak var app: AppState?

    /// Whether the right panel is open for the current window. Intentionally session-only:
    /// switching chats keeps an open inspector, while reopening the window starts closed.
    var isVisible = false
    /// Whether the right panel is showing the notification list instead of the multi-tab workspace.
    var isNotificationsVisible = false

    /// Measured inspector width and preferred ideal width. Marked `@ObservationIgnored`
    /// so dragging the inspector divider updates them in O(1) without invalidating
    /// `RootView` / `.inspectorColumnWidth` or fighting AppKit's `NSSplitView` mid-drag.
    @ObservationIgnored var width: CGFloat = 420
    /// Preferred ideal inspector width fed to `.inspectorColumnWidth(min:ideal:max:)`.
    @ObservationIgnored var preferredWidth: CGFloat = 420
    /// Direct AppKit bridge installed by `InspectorSplitWidthSync` to keep
    /// `NSSplitViewItem.maximumThickness` synced with `currentMaxWidthCap` during
    /// sidebar drags and window resizes without triggering SwiftUI view rebuilds.
    @ObservationIgnored var onSyncMaxWidthCap: ((CGFloat) -> Void)?
    /// Monotonic tick incremented when Split Diff or Browser requests widening an open inspector.
    private(set) var splitDiffExpandRevision = 0
    /// Short window during which Split Diff expansion owns `preferredWidth`.
    @ObservationIgnored private var splitDiffExpandLockUntil: Date = .distantPast

    /// Session-scoped multi-tab state for the right inspector panel, keyed by `controllerKey`.
    private var workspaces: [String: InspectorWorkspace] = [:]
    /// Incremented whenever a `.file(path)` tab is opened with an explicit line target.
    private(set) var fileJumpRevision = 0

    var pendingDirtyClose: PendingDirtyFileClose?
    private var pendingDirtyCloseQueue: [PendingDirtyFileClose] = []
    private var isAdvancingDirtyClose = false
    @ObservationIgnored private var dirtyCloseAdvanceTask: Task<Void, Never>?
    @ObservationIgnored private var pendingDirtyCloseDismissTask: Task<Void, Never>?

    /// The last path a change chip named.
    var selectedChangePath: String?

    private var terminalSequenceByKey: [String: Int] = [:]
    private var terminalLabelByID: [UUID: String] = [:]
    private var visualArtifactsByID: [String: VisualReplyArtifact] = [:]

    static let minWidth: CGFloat = 320
    static let minCenterColumnWidth: CGFloat = 320
    static let minSplitDiffRenderWidth: CGFloat = 400
    static let minSplitDiffWidth: CGFloat = 560
    static let idealBrowserWidth: CGFloat = 560
    static let idealReviewWidth: CGFloat = 680

    /// Unified motion curve for tab appear/hide/switch and Inspector/panel visibility transitions.
    static func tabTransitionAnimation(
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(duration: 0.26, bounce: 0.0)
    }

    /// Crisp chrome animation for tab hover states, active capsule, close controls, and scroll-to-tab.
    static func tabChromeAnimation(
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.10)
            : .easeOut(duration: 0.16)
    }

    /// Unified reveal animation shared by standalone companion windows (Sidecar and Browser).
    static func standaloneWindowRevealAnimation(
        reduceMotion: Bool = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    ) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(duration: 0.30, bounce: 0.03)
    }

    private func runTabAnimation(animated: Bool, _ updates: () -> Void) {
        if animated {
            withAnimation(Self.tabTransitionAnimation(), updates)
        } else {
            updates()
        }
    }

    func setVisible(_ visible: Bool, animated: Bool = true) {
        runTabAnimation(animated: animated) {
            isVisible = visible
            if !visible {
                isNotificationsVisible = false
            }
        }
        if visible {
            checkActiveFileForExternalChange()
        }
    }

    /// Target width synchronized by `InspectorSplitWidthSync` whenever `splitDiffExpandRevision` bumps.
    private(set) var expandTargetWidth: CGFloat = InspectorCoordinator.minSplitDiffWidth + 4

    var isBrowserTabActive: Bool {
        if case .browser = activeWorkspace.activeTab {
            return isVisible && !isNotificationsVisible
        }
        return false
    }

    var isReviewTabActive: Bool {
        guard isVisible && !isNotificationsVisible, let activeTab = activeWorkspace.activeTab else {
            return false
        }
        switch activeTab {
        case .changes, .turnReview, .diff, .toolDiff:
            return true
        default:
            return false
        }
    }

    var currentMaxWidthCap: CGFloat {
        guard let app else { return max(Self.minWidth, width) }
        return Self.maxWidth(
            windowWidth: app.windowWidth,
            sidebarVisible: app.isSidebarVisible,
            sidebarWidth: app.sidebarWidth,
            isBrowserActive: isBrowserTabActive,
            isReviewActive: isReviewTabActive
        )
    }

    /// Maximum right-inspector width: only reserves the visible sidebar and
    /// `minCenterColumnWidth` for the center chat column, without arbitrary
    /// per-tab ceilings so users can drag any inspector tab as wide as fits.
    static func maxWidth(
        windowWidth: CGFloat,
        sidebarVisible: Bool,
        sidebarWidth: CGFloat,
        isBrowserActive: Bool = false,
        isReviewActive: Bool = false
    ) -> CGFloat {
        let _ = (isBrowserActive, isReviewActive)
        let sidebarAllowance: CGFloat = sidebarVisible ? sidebarWidth : 0
        return max(
            minWidth,
            windowWidth - sidebarAllowance - minCenterColumnWidth
        )
    }

    var isPresentedInDetail: Bool {
        app?.phase == .ready && isVisible
    }

    func recordMeasuredWidth(_ newWidth: CGFloat) {
        guard newWidth.isFinite, newWidth > 0, abs(newWidth - width) > 0.5 else { return }
        width = newWidth
        if Date() >= splitDiffExpandLockUntil || newWidth >= Self.minSplitDiffWidth - 1 {
            let upperBound = app != nil ? currentMaxWidthCap : max(Self.minWidth, newWidth)
            preferredWidth = min(max(newWidth, Self.minWidth), upperBound)
        }
    }

    func syncMaxThicknessToSplitView() {
        onSyncMaxWidthCap?(max(Self.minWidth, currentMaxWidthCap))
    }

    func clampWidth() {
        guard let app else { return }
        let maxAllowed = Self.maxWidth(
            windowWidth: app.windowWidth,
            sidebarVisible: app.isSidebarVisible,
            sidebarWidth: app.sidebarWidth,
            isBrowserActive: isBrowserTabActive,
            isReviewActive: isReviewTabActive
        )
        let clamped = min(max(width, Self.minWidth), maxAllowed)
        if clamped != width {
            width = clamped
        }
        onSyncMaxWidthCap?(max(Self.minWidth, maxAllowed))
    }

    @discardableResult
    func requestSplitDiffRoom() -> Bool {
        guard let app else { return false }
        if width >= Self.minSplitDiffWidth {
            preferredWidth = max(preferredWidth, Self.minSplitDiffWidth)
            return true
        }
        let currentMax = Self.maxWidth(
            windowWidth: app.windowWidth,
            sidebarVisible: app.isSidebarVisible,
            sidebarWidth: app.sidebarWidth
        )
        if currentMax >= Self.minSplitDiffWidth {
            preferredWidth = max(preferredWidth, Self.minSplitDiffWidth)
            expandTargetWidth = Self.minSplitDiffWidth + 4
            splitDiffExpandLockUntil = Date().addingTimeInterval(0.6)
            splitDiffExpandRevision += 1
            return true
        }
        if app.isSidebarVisible {
            let expandedMax = Self.maxWidth(
                windowWidth: app.windowWidth,
                sidebarVisible: false,
                sidebarWidth: app.sidebarWidth
            )
            if expandedMax >= Self.minSplitDiffWidth {
                runTabAnimation(animated: true) {
                    app.isSidebarVisible = false
                }
                preferredWidth = max(preferredWidth, Self.minSplitDiffWidth)
                expandTargetWidth = Self.minSplitDiffWidth + 4
                splitDiffExpandLockUntil = Date().addingTimeInterval(0.6)
                splitDiffExpandRevision += 1
                return true
            }
        }
        return false
    }

    func requestBrowserRoom() {
        guard let app, width < Self.idealBrowserWidth else { return }
        let allowed = Self.maxWidth(
            windowWidth: app.windowWidth,
            sidebarVisible: app.isSidebarVisible,
            sidebarWidth: app.sidebarWidth,
            isBrowserActive: true
        )
        let target = min(allowed, Self.idealBrowserWidth)
        guard target > width + 8 else { return }
        preferredWidth = max(preferredWidth, target)
        expandTargetWidth = target
        splitDiffExpandRevision += 1
    }

    func requestReviewRoom() {
        guard let app, width < Self.idealReviewWidth else { return }
        let allowed = Self.maxWidth(
            windowWidth: app.windowWidth,
            sidebarVisible: app.isSidebarVisible,
            sidebarWidth: app.sidebarWidth,
            isReviewActive: true
        )
        let target = min(allowed, Self.idealReviewWidth)
        guard target > width + 8 else { return }
        preferredWidth = max(preferredWidth, target)
        expandTargetWidth = target
        splitDiffExpandRevision += 1
    }

    func workspace(for key: String) -> InspectorWorkspace {
        workspaces[key] ?? InspectorWorkspace()
    }

    var activeWorkspace: InspectorWorkspace {
        guard let key = app?.currentWorkspaceKey else { return InspectorWorkspace() }
        return workspace(for: key)
    }

    /// Low-level workspace tab mutation used by sibling coordinators (Browser / Sidecar).
    func openRawTab(_ tab: InspectorTab, in key: String, highlightLine: Int? = nil, animated: Bool = true) {
        var ws = workspace(for: key)
        ws.open(tab, highlightLine: highlightLine)
        runTabAnimation(animated: animated) {
            workspaces[key] = ws
        }
    }

    func closeRawTab(_ tab: InspectorTab, in key: String, animated: Bool = true) {
        var ws = workspace(for: key)
        ws.close(tab)
        runTabAnimation(animated: animated) {
            workspaces[key] = ws
        }
    }

    func removeSidecarTabsFromActiveWorkspace(threadID: UUID? = nil, animated: Bool = true) {
        guard let key = app?.currentWorkspaceKey else { return }
        var ws = workspace(for: key)
        if let threadID {
            let target = InspectorTab.sidecar(id: threadID)
            guard ws.openTabs.contains(target) else { return }
            ws.close(target)
        } else {
            let sidecarTabs = ws.openTabs.filter { $0.sidecarThreadID != nil }
            guard !sidecarTabs.isEmpty else { return }
            for tab in sidecarTabs {
                ws.close(tab)
            }
        }
        runTabAnimation(animated: animated) {
            workspaces[key] = ws
        }
    }

    func openTab(_ tab: InspectorTab, line: Int? = nil, animated: Bool = true) {
        guard let app, let key = app.currentWorkspaceKey else { return }
        var ws = workspace(for: key)
        let normalizedTab: InspectorTab
        switch tab {
        case .file(let path):
            let canonical = CanonicalPath.of(path)
            normalizedTab = .file(path: canonical)
            if line != nil {
                fileJumpRevision += 1
            }
            if app.sharedDocuments.buffer(for: canonical) != nil {
                _ = try? app.sharedDocuments.open(path: canonical, referrerKey: key)
                app.sharedDocuments.checkExternalChange(path: canonical)
            }
        case .diff(let path, let source):
            let normalizedPath = normalizedChangePath(for: path)
            normalizedTab = .diff(path: normalizedPath, source: source)
            selectedChangePath = normalizedPath
        case .tool:
            // Tool details are expanded inline in the conversation; never open a tool detail tab.
            return
        case .changes, .files, .sessionInfo, .turnReview, .terminal, .toolDiff, .subagent, .browser, .visualPreview:
            normalizedTab = tab
        case .sidecar(let threadID):
            normalizedTab = .sidecar(id: threadID)
            app.sidecar.handleActivatedInspectorSidecarTab(threadID)
        }
        ws.open(normalizedTab, highlightLine: line)
        if case .changes = normalizedTab {
            requestReviewRoom()
        } else if case .turnReview = normalizedTab {
            requestReviewRoom()
        } else if case .sessionInfo = normalizedTab {
            if let controller = app.activeController,
               controller.sessionInspect == nil,
               !controller.isSessionInspectUnsupported {
                Task { await controller.refreshSessionInspect() }
            }
        } else if case .visualPreview = normalizedTab {
            requestBrowserRoom()
        } else if case .browser = normalizedTab {
            requestBrowserRoom()
        }
        runTabAnimation(animated: animated) {
            workspaces[key] = ws
            isNotificationsVisible = false
            isVisible = true
        }
        app.sidecar.markOverlayAttentionReadIfVisible(forTabID: normalizedTab.id)
    }

    func switchDiffTabSource(path: String, from oldSource: DiffSource, to newSource: DiffSource) {
        guard let app, let key = app.currentWorkspaceKey else { return }
        var ws = workspace(for: key)
        let normalizedPath = normalizedChangePath(for: path)
        let tabPath = ws.openTabs.contains(.diff(path: path, source: oldSource)) ? path : normalizedPath
        let oldTabID = InspectorTab.diff(path: tabPath, source: oldSource).id
        let newTabID = InspectorTab.diff(path: tabPath, source: newSource).id
        ws.switchDiffTabSource(path: tabPath, from: oldSource, to: newSource)
        if oldTabID != newTabID {
            app.sidecar.migrateTabOverlay(from: oldTabID, to: newTabID, in: key)
        }
        selectedChangePath = tabPath
        runTabAnimation(animated: true) {
            workspaces[key] = ws
            isNotificationsVisible = false
            isVisible = true
        }
    }

    @discardableResult
    func openSharedDocument(path: String) throws -> DocumentBuffer {
        guard let app else {
            throw NSError(domain: "PiCode.Inspector", code: 1, userInfo: [NSLocalizedDescriptionKey: "App state unavailable"])
        }
        let canonical = CanonicalPath.of(path)
        let referrer = app.currentWorkspaceKey ?? "active"
        let wasOpen = app.sharedDocuments.buffer(for: canonical) != nil
        let buffer = try app.sharedDocuments.open(path: canonical, referrerKey: referrer)
        if wasOpen {
            app.sharedDocuments.checkExternalChange(path: canonical)
            return app.sharedDocuments.buffer(for: canonical) ?? buffer
        }
        return buffer
    }

    func saveSharedDocument(path: String) throws {
        guard let app else { return }
        let canonical = CanonicalPath.of(path)
        try app.sharedDocuments.save(path: canonical)
        refreshGitForControllersMatching(filePath: canonical)
    }

    func refreshGitForControllersMatching(filePath canonicalPath: String) {
        guard let app else { return }
        var matching: [PiSessionController] = []
        for controller in app.controllers.values {
            let matchesWorkspace = controller.effectiveWorkspaceRoots.contains { root in
                Self.isPath(canonicalPath, insideProject: root.path)
            }
            if matchesWorkspace {
                matching.append(controller)
            }
        }
        if matching.isEmpty, let active = app.activeController {
            matching.append(active)
        }
        // Multi-repo controllers refresh via their full discovery/status pipeline;
        // single-repo controllers deduplicate git subprocesses by canonical repo root.
        var multiRepoControllers: [PiSessionController] = []
        var groupedByRoot: [String: (queryDir: String, controllers: [PiSessionController])] = [:]
        for controller in matching {
            if controller.gitWorkspace.isMultiRepository || controller.isMultiRootWorkspace {
                multiRepoControllers.append(controller)
                continue
            }
            let repoDir = (controller.git.isRepository ? controller.git.root : nil) ?? controller.activeGitDirectory
            let canonicalRoot = CanonicalPath.of(repoDir)
            if var existing = groupedByRoot[canonicalRoot] {
                existing.controllers.append(controller)
                groupedByRoot[canonicalRoot] = existing
            } else {
                groupedByRoot[canonicalRoot] = (queryDir: repoDir, controllers: [controller])
            }
        }
        for controller in multiRepoControllers {
            let invalidateRoots = Set(controller.effectiveWorkspaceRoots.map(\.path))
            Task {
                for root in invalidateRoots {
                    await ProjectFileIndex.shared.invalidate(root: root)
                }
                await controller.refreshGit(immediately: true)
            }
        }
        for (canonicalRoot, group) in groupedByRoot {
            let queryDir = group.queryDir
            let controllers = group.controllers
            Task {
                await ProjectFileIndex.shared.invalidate(root: canonicalRoot)
                let state = await GitStatusService().repositoryState(for: queryDir)
                for controller in controllers {
                    controller.applyExternalGitState(state)
                }
            }
        }
    }

    func checkExternalChangesForOpenDocuments() {
        guard let app else { return }
        let openPaths = Array(app.sharedDocuments.buffers.keys)
        guard !openPaths.isEmpty else { return }
        let store = app.sharedDocuments
        Task {
            await store.checkExternalChangesAsync(paths: openPaths)
        }
    }

    func checkActiveFileForExternalChange() {
        guard let app, isVisible, !isNotificationsVisible else { return }
        if case .file(let path) = activeWorkspace.activeTab {
            app.sharedDocuments.checkExternalChange(path: path)
        }
    }

    func clearPendingHighlightLine(for path: String) {
        guard let key = app?.currentWorkspaceKey,
              var ws = workspaces[key],
              case .file(let activePath) = ws.activeTab,
              CanonicalPath.of(activePath) == CanonicalPath.of(path),
              ws.pendingHighlightLine != nil else { return }
        ws.pendingHighlightLine = nil
        workspaces[key] = ws
    }

    private static func isPath(_ canonicalPath: String, insideProject projectPath: String) -> Bool {
        let canonicalRoot = CanonicalPath.of(projectPath)
        if canonicalPath == canonicalRoot { return true }
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        return canonicalPath.hasPrefix(prefix)
    }

    /// Session key used in `TerminalSessionManager` for an inspector-hosted terminal tab.
    static func terminalSessionKey(for tabID: UUID) -> String {
        "inspector-terminal:\(tabID.uuidString)"
    }

    /// Resolves an inspector-hosted terminal session key (`inspector-terminal:<UUID>`)
    /// back to the owning chat workspace key so dev-server URL detection routes to
    /// that workspace's browser tabs instead of an orphaned key.
    func owningWorkspaceKey(forTerminalSessionKey terminalKey: String) -> String? {
        let prefix = "inspector-terminal:"
        guard terminalKey.hasPrefix(prefix),
              let tabID = UUID(uuidString: String(terminalKey.dropFirst(prefix.count))) else {
            return nil
        }
        for (workspaceKey, workspace) in workspaces {
            if workspace.openTabs.contains(.terminal(id: tabID)) {
                return workspaceKey
            }
        }
        return nil
    }

    func terminalTitle(for tabID: UUID) -> String {
        let key = Self.terminalSessionKey(for: tabID)
        if let title = app?.terminalSessions.existingSession(for: key)?.title.trimmingCharacters(in: .whitespacesAndNewlines),
           !title.isEmpty {
            return title
        }
        return terminalLabelByID[tabID] ?? L10n.string("Terminal")
    }

    @discardableResult
    func openTerminalTab() -> UUID {
        let tabID = UUID()
        let workspaceKey = app?.currentWorkspaceKey ?? "global"
        let next = (terminalSequenceByKey[workspaceKey] ?? 0) + 1
        terminalSequenceByKey[workspaceKey] = next
        terminalLabelByID[tabID] = next == 1
            ? L10n.string("Terminal")
            : "\(L10n.string("Terminal")) \(next)"
        openTab(.terminal(id: tabID), line: nil)
        return tabID
    }

    func openReviewTab() { openTab(.changes, line: nil) }
    func openFilesTab() { openTab(.files, line: nil) }
    func openSessionInfoTab() { openTab(.sessionInfo, line: nil) }

    func closeTab(_ tab: InspectorTab) {
        guard let app, !tab.isPinned, let key = app.currentWorkspaceKey else { return }
        if case .file(let path) = tab,
           app.sharedDocuments.buffer(for: path)?.isDirty == true,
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
        performCloseTab(tab, in: key)
    }

    func moveTab(_ source: InspectorTab, to target: InspectorTab) {
        guard let key = app?.currentWorkspaceKey else { return }
        var ws = workspace(for: key)
        let before = ws.openTabs
        ws.moveDynamicTab(source, to: target)
        guard ws.openTabs != before else { return }
        workspaces[key] = ws
    }

    func closeOtherTabs(except keptTab: InspectorTab) {
        guard let key = app?.currentWorkspaceKey else { return }
        let targets = workspace(for: key).dynamicTabs.filter { $0 != keptTab }
        closeDynamicTabs(targets, in: key)
    }

    func closeTabsToRight(of anchorTab: InspectorTab) {
        guard let key = app?.currentWorkspaceKey else { return }
        let targets = workspace(for: key).dynamicTabsToRight(of: anchorTab)
        closeDynamicTabs(targets, in: key)
    }

    func closeAllDynamicTabs() {
        guard let key = app?.currentWorkspaceKey else { return }
        let targets = workspace(for: key).dynamicTabs
        closeDynamicTabs(targets, in: key)
    }

    private func closeDynamicTabs(_ targets: [InspectorTab], in key: String) {
        guard let app, !targets.isEmpty else { return }
        dirtyCloseAdvanceTask?.cancel()
        dirtyCloseAdvanceTask = nil
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        isAdvancingDirtyClose = false
        pendingDirtyCloseQueue.removeAll()
        pendingDirtyClose = nil

        var dirtyQueue: [PendingDirtyFileClose] = []
        var closableTargets: [InspectorTab] = []

        for tab in targets {
            if case .file(let path) = tab,
               app.sharedDocuments.buffer(for: path)?.isDirty == true,
               fileTabReferenceCount(for: path) <= 1 {
                dirtyQueue.append(PendingDirtyFileClose(
                    workspaceKey: key,
                    tab: tab,
                    path: path,
                    fileName: (path as NSString).lastPathComponent
                ))
            } else {
                closableTargets.append(tab)
            }
        }

        if !closableTargets.isEmpty {
            runTabAnimation(animated: true) {
                for tab in closableTargets {
                    performCloseTab(tab, in: key, animated: false)
                }
            }
        }

        if let first = dirtyQueue.first {
            pendingDirtyCloseQueue = Array(dirtyQueue.dropFirst())
            pendingDirtyClose = first
        }
    }

    @discardableResult
    func closeActiveDynamicTab() -> Bool {
        guard let active = activeWorkspace.activeTab, !active.isPinned else { return false }
        closeTab(active)
        return true
    }

    /// Selects the dynamic inspector tab at a 0-based slot index (`⌘1`–`⌘9`).
    @discardableResult
    func selectDynamicTab(atZeroBasedIndex index: Int) -> Bool {
        let tabs = activeWorkspace.dynamicTabs
        guard index >= 0, index < tabs.count else { return false }
        let target = tabs[index]
        guard activeWorkspace.activeTab != target else { return true }
        openTab(target)
        return true
    }

    /// Steps left (`delta < 0`) or right (`delta > 0`) across open dynamic inspector
    /// tabs with wrap-around (`⇧⌘[` / `⇧⌘]`).
    @discardableResult
    func selectAdjacentDynamicTab(delta: Int) -> Bool {
        let tabs = activeWorkspace.dynamicTabs
        guard tabs.count > 1 else { return false }
        let currentIndex = activeWorkspace.activeTab.flatMap { tabs.firstIndex(of: $0) } ?? 0
        let step = delta < 0 ? -1 : 1
        let nextIndex = (currentIndex + step + tabs.count) % tabs.count
        openTab(tabs[nextIndex])
        return true
    }

    func confirmDirtyCloseSave(_ explicitPending: PendingDirtyFileClose? = nil) {
        guard let pending = explicitPending ?? pendingDirtyClose else { return }
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        pendingDirtyClose = nil
        do {
            try saveSharedDocument(path: pending.path)
            performCloseTab(pending.tab, in: pending.workspaceKey)
            scheduleNextDirtyCloseIfNeeded()
        } catch {
            cancelDirtyClose()
            app?.present(error: error.localizedDescription)
        }
    }

    func confirmDirtyCloseDiscard(_ explicitPending: PendingDirtyFileClose? = nil) {
        guard let app, let pending = explicitPending ?? pendingDirtyClose else { return }
        pendingDirtyCloseDismissTask?.cancel()
        pendingDirtyCloseDismissTask = nil
        pendingDirtyClose = nil
        app.sharedDocuments.discardEdits(path: pending.path)
        performCloseTab(pending.tab, in: pending.workspaceKey)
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
        guard let app else { return }
        while !pendingDirtyCloseQueue.isEmpty {
            let next = pendingDirtyCloseQueue.removeFirst()
            guard workspace(for: next.workspaceKey).openTabs.contains(next.tab) else {
                continue
            }
            if app.sharedDocuments.buffer(for: next.path)?.isDirty == true,
               fileTabReferenceCount(for: next.path) <= 1 {
                pendingDirtyClose = next
                return
            }
            performCloseTab(next.tab, in: next.workspaceKey)
        }
    }

    private func performCloseTab(_ tab: InspectorTab, in key: String, animated: Bool = true) {
        guard let app else { return }
        var ws = workspace(for: key)
        ws.close(tab)
        runTabAnimation(animated: animated) {
            workspaces[key] = ws
            if case .sidecar(let threadID) = tab {
                app.sidecar.handleClosedInspectorSidecarTab(threadID, in: key, updatedWorkspace: ws)
            } else {
                app.sidecar.teardownOverlay(forInspectorTabID: tab.id, in: key)
            }
        }

        if case .terminal(let tabID) = tab {
            app.terminalSessions.terminate(key: Self.terminalSessionKey(for: tabID))
            terminalLabelByID.removeValue(forKey: tabID)
        }

        if case .subagent(let agentID) = tab {
            app.subagents.teardownTab(agentID: agentID, in: key)
        }

        if case .file(let path) = tab {
            let canonical = CanonicalPath.of(path)
            let stillOpenInWorkspace = ws.openTabs.contains { candidate in
                if case .file(let candidatePath) = candidate {
                    return CanonicalPath.of(candidatePath) == canonical
                }
                return false
            }
            if !stillOpenInWorkspace {
                app.sharedDocuments.release(path: canonical, referrerKey: key)
            }
        }
        if case .file(let activePath) = ws.activeTab {
            app.sharedDocuments.checkExternalChange(path: activePath)
        }
        if case .browser(let tabID) = tab {
            app.browser.handleClosedInspectorTab(tabID, in: key)
        }
        if case .visualPreview(let artifactID) = tab {
            pruneVisualArtifactIfUnused(id: artifactID)
        }
    }

    private func fileTabReferenceCount(for path: String) -> Int {
        let canonical = CanonicalPath.of(path)
        var count = 0
        for ws in workspaces.values {
            for tab in ws.openTabs {
                if case .file(let tabPath) = tab, CanonicalPath.of(tabPath) == canonical {
                    count += 1
                }
            }
        }
        return count
    }

    func normalizedChangePath(for path: String) -> String {
        guard let controller = app?.activeController else { return path }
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
        guard let controller = app?.activeController else { return .workingTree }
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

    func migrateWorkspace(from oldKey: String, to newKey: String) {
        guard let app, oldKey != newKey else { return }
        if let ws = workspaces.removeValue(forKey: oldKey) {
            workspaces[newKey] = ws
            for tab in ws.openTabs {
                if case .file(let path) = tab, app.sharedDocuments.buffer(for: path) != nil {
                    _ = try? app.sharedDocuments.open(path: path, referrerKey: newKey)
                    app.sharedDocuments.release(path: path, referrerKey: oldKey)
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

    func releaseWorkspace(for key: String) {
        guard let app, let ws = workspaces.removeValue(forKey: key) else { return }
        for tab in ws.openTabs {
            if case .subagent(let agentID) = tab {
                app.subagents.teardownTab(agentID: agentID, in: key)
            }
            if case .terminal(let tabID) = tab {
                app.terminalSessions.terminate(key: Self.terminalSessionKey(for: tabID))
                terminalLabelByID.removeValue(forKey: tabID)
            }
            if case .file(let path) = tab {
                app.sharedDocuments.release(path: path, referrerKey: key)
            }
            if case .visualPreview(let artifactID) = tab {
                pruneVisualArtifactIfUnused(id: artifactID)
            }
        }
    }

    func visualArtifact(for id: String) -> VisualReplyArtifact? {
        visualArtifactsByID[id]
    }

    func openVisualPreview(_ artifact: VisualReplyArtifact) {
        visualArtifactsByID[artifact.id] = artifact
        openTab(.visualPreview(id: artifact.id), line: nil)
    }

    private func pruneVisualArtifactIfUnused(id: String) {
        let stillReferenced = workspaces.values.contains { ws in
            ws.openTabs.contains(.visualPreview(id: id))
        }
        if !stillReferenced {
            visualArtifactsByID.removeValue(forKey: id)
        }
    }

    func releaseAllWorkspaces() {
        for key in Array(workspaces.keys) {
            releaseWorkspace(for: key)
        }
    }

    func openFile(path: String, line: Int? = nil) {
        openTab(.file(path: path), line: line)
    }

    func openChanges(path: String) {
        let normalized = normalizedChangePath(for: path)
        openTab(.diff(path: normalized, source: defaultDiffSource(for: normalized)), line: nil)
    }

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
        openTab(.turnReview(paths: unique, prompt: prompt), line: nil)
    }

    func openTool(itemId toolId: String) {
        if let app, let main = app.activeController,
           let item = resolveToolItem(id: toolId, in: main) {
            if let agentID = SubagentSessionParser.agentID(forToolItem: item) {
                app.subagents.openSession(agentID)
                return
            }
            if SessionWriteDiffBuilder.isFileWriteTool(item.toolName) {
                openTab(.toolDiff(itemId: toolId, nestedCallId: nil), line: nil)
                return
            }
        }
        // Regular tool details are folded inline in the conversation rather than opened in tabs.
    }

    func openToolDiff(itemId: String, nestedCallId: String? = nil) {
        openTab(.toolDiff(itemId: itemId, nestedCallId: nestedCallId), line: nil)
    }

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
        if let hit = app?.sidecar.resolveToolItem(id: itemId) {
            return hit
        }
        if let key = app?.currentWorkspaceKey,
           let hit = app?.subagents.resolveToolItem(id: itemId, in: key) {
            return hit
        }
        return nil
    }

    func toggle() {
        guard let app else { return }
        if app.isShowingNotifications {
            app.markNotificationsRead()
            runTabAnimation(animated: true) {
                isNotificationsVisible = false
                isVisible = true
            }
            checkActiveFileForExternalChange()
            return
        }
        setVisible(!isVisible)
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
