//
//  SidecarCoordinator.swift
//  PiCode
//
//  Owns companion Sidecar multi-thread lifecycle, per-Inspector-tab overlay
//  anchoring, floating/minimized/popped-out presentations, linked main-context
//  summarization, quick annotations, and dual annotation/selection routing.
//

import AppKit
import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class SidecarCoordinator {
    @ObservationIgnored weak var app: AppState?
    let store: SidecarSessionStore

    /// Per-main-session parallel Sidecar threads (ordered oldest -> newest).
    private(set) var threadsByMainKey: [String: [SidecarThread]] = [:]
    /// Most recently focused Sidecar thread ID per main session (across all surfaces).
    private(set) var activeIDByMainKey: [String: UUID] = [:]
    /// Active Sidecar thread ID displayed by main-pane / fixed-tab / popped-out surfaces
    /// (isolated from per-Inspector-tab overlays so two surfaces never mount the same controller).
    private(set) var mainIDByMainKey: [String: UUID] = [:]
    /// Per-main-session map of right-Inspector `InspectorTab.id` -> anchored Sidecar overlay state.
    private(set) var tabOverlaysByMainKey: [String: [String: TabSidecarOverlayState]] = [:] {
        didSet {
            guard !suppressOverlayTransitionRecording else { return }
            let allMainKeys = Set(oldValue.keys).union(tabOverlaysByMainKey.keys)
            for mainKey in allMainKeys {
                let oldOverlays = oldValue[mainKey] ?? [:]
                let newOverlays = tabOverlaysByMainKey[mainKey] ?? [:]
                let allTabIDs = Set(oldOverlays.keys).union(newOverlays.keys)
                for tabID in allTabIDs {
                    let oldPres = oldOverlays[tabID]?.presentation ?? .hidden
                    let newPres = newOverlays[tabID]?.presentation ?? .hidden
                    guard oldPres != newPres else { continue }
                    var perTab = tabOverlayTransitionsByMainKey[mainKey] ?? [:]
                    let prevRevision = perTab[tabID]?.revision ?? 0
                    perTab[tabID] = SidecarPresentationTransition(
                        from: oldPres,
                        to: newPres,
                        revision: prevRevision + 1
                    )
                    tabOverlayTransitionsByMainKey[mainKey] = perTab
                }
            }
        }
    }
    /// Per-main-session map of right-Inspector `InspectorTab.id` -> most recent overlay transition.
    private(set) var tabOverlayTransitionsByMainKey: [String: [String: SidecarPresentationTransition]] = [:]
    @ObservationIgnored private var suppressOverlayTransitionRecording = false
    @ObservationIgnored private var isApplyingPresentationTransition = false
    /// Live Sidecar controllers keyed by unique `SidecarThread.id`.
    private var controllersByID: [UUID: PiSessionController] = [:]
    /// Last access timestamp per Sidecar thread ID for LRU idle process pruning.
    @ObservationIgnored private var lastAccessByID: [UUID: Date] = [:]
    /// Monotonic per-main-session counter for clean default Sidecar numbering.
    private var sequenceByMainKey: [String: Int] = [:]

    /// Presentation mode of the companion Sidecar chat (defaults to right-inspector dynamic tabs when opened).
    var presentation: SidecarPresentation = .hidden {
        didSet {
            guard oldValue != presentation else { return }
            lastTransition = SidecarPresentationTransition(
                from: oldValue,
                to: presentation,
                revision: lastTransition.revision + 1
            )
        }
    }
    /// Most recent main-pane / inspector-tab / popped-out Sidecar presentation transition.
    private(set) var lastTransition: SidecarPresentationTransition = .initial
    /// Expanded presentation restored when clicking the minimized capsule.
    private(set) var lastExpandedPresentation: SidecarPresentation = .inspectorTab
    /// In-window floating Sidecar panel dimensions inside the main session pane.
    var panelSize: CGSize = CGSize(width: 430, height: 560)
    /// User drag offset of the main-pane floating Sidecar panel from bottom-trailing anchor.
    var panelOffset: CGSize = .zero
    /// User drag offset of the main-pane minimized Sidecar Liquid Glass capsule.
    var pillOffset: CGSize = .zero
    /// In-tab floating Sidecar panel dimensions inside right-Inspector / popped-out Browser tabs.
    var inspectorPanelSize: CGSize = CGSize(width: 392, height: 480)
    /// User drag offset of right-tab floating Sidecar panels from bottom-trailing anchor.
    var inspectorPanelOffset: CGSize = .zero
    /// User drag offset of right-tab minimized Sidecar capsules from bottom-trailing anchor.
    var inspectorPillOffset: CGSize = .zero
    /// Incremented to focus the Sidecar composer independently from the Main composer.
    private(set) var composerFocusTick = 0
    /// Target message ID when jumping to a transcript annotation from the global queue.
    private(set) var transcriptScrollTargetMessageID: String?
    private(set) var transcriptScrollRevision = 0
    /// Active selection awaiting a quick annotation note in the floating Liquid Glass popover.
    var activeQuickAnnotation: TextSelectionSnapshot?

    #if DEBUG
    /// Optional test hook allowing deterministic multi-Sidecar thread creation without
    /// launching live `pi` subprocesses.
    var controllerFactoryForTesting: ((_ mainKey: String, _ threadID: UUID) -> PiSessionController)?
    /// Optional test hook overriding the `(SessionRuntimeFactory, WorkspaceBackend)` pair
    /// created inside the external-remote Sidecar branch while still exercising the full
    /// `createIsolatedSidecarSession` and `SidecarSessionStore` flow.
    var remoteSidecarBackendsForTesting: ((RemoteSessionTarget) -> (any SessionRuntimeFactory, any WorkspaceBackend))?
    #endif

    init(store: SidecarSessionStore, defaultMainPresentation: SidecarPresentation) {
        self.store = store
        self.lastExpandedPresentation = defaultMainPresentation
    }

    static func presentationAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.16)
            : .spring(duration: 0.36, bounce: 0.04)
    }

    static func presentationAnimation(
        for transition: SidecarPresentationTransition,
        reduceMotion: Bool
    ) -> Animation {
        if reduceMotion {
            return .easeOut(duration: 0.16)
        }
        if transition.isInspectorTabOnly {
            return InspectorCoordinator.tabTransitionAnimation(reduceMotion: false)
        }
        switch transition.motionKind {
        case .overlayMorph:
            if transition.isExpandingOverlayMorph {
                return .spring(duration: 0.42, bounce: 0.06)
            }
            return .spring(duration: 0.34, bounce: 0.0)
        case .inspectorEdge:
            return .spring(duration: 0.38, bounce: 0.04)
        case .standaloneWindow:
            return .spring(duration: 0.34, bounce: 0.04)
        case .appearDismiss:
            return transition.to == .hidden
                ? .spring(duration: 0.28, bounce: 0.0)
                : .spring(duration: 0.34, bounce: 0.04)
        }
    }

    static func pillContentAnimation(reduceMotion: Bool) -> Animation {
        reduceMotion
            ? .easeOut(duration: 0.14)
            : .spring(duration: 0.28, bounce: 0.0)
    }

    private func animatePresentationChange(
        for target: SidecarPresentation? = nil,
        from origin: SidecarPresentation? = nil,
        _ updates: () -> Void
    ) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let animation: Animation
        if let target {
            let preview = SidecarPresentationTransition(
                from: origin ?? presentation,
                to: target,
                revision: lastTransition.revision + 1
            )
            animation = Self.presentationAnimation(for: preview, reduceMotion: reduceMotion)
        } else {
            animation = Self.presentationAnimation(reduceMotion: reduceMotion)
        }
        let wasApplying = isApplyingPresentationTransition
        isApplyingPresentationTransition = true
        defer { isApplyingPresentationTransition = wasApplying }
        withAnimation(animation, updates)
    }

    private func prewarmTranscriptWebViewIfNeeded() {
        TranscriptWebViewPool.shared.prewarmIfNeeded()
    }

    private func recordEffectiveTransitionOrigin(
        _ origin: SidecarPresentation,
        to target: SidecarPresentation,
        fromInspectorTabOverlay: Bool = false
    ) {
        guard origin != target else { return }
        if lastTransition.to == target && lastTransition.from == .hidden && origin != .hidden {
            lastTransition = SidecarPresentationTransition(
                from: origin,
                to: target,
                revision: lastTransition.revision,
                fromInspectorTabOverlay: fromInspectorTabOverlay
            )
        } else if lastTransition.to == target && fromInspectorTabOverlay && !lastTransition.fromInspectorTabOverlay {
            lastTransition = SidecarPresentationTransition(
                from: lastTransition.from,
                to: target,
                revision: lastTransition.revision,
                fromInspectorTabOverlay: true
            )
        }
    }

    func bumpComposerFocus() {
        composerFocusTick += 1
    }

    // MARK: - Quick Annotation

    func presentQuickAnnotation(for snapshot: TextSelectionSnapshot) {
        guard !snapshot.isEmpty else { return }
        activeQuickAnnotation = snapshot
    }

    func dismissQuickAnnotation() {
        activeQuickAnnotation = nil
    }

    // MARK: - Queries & Derived Snapshots

    var activeThreads: [SidecarThread] {
        guard let key = app?.selectedSessionKey else { return [] }
        return threadsByMainKey[key] ?? []
    }

    var activeID: UUID? {
        guard let key = app?.selectedSessionKey else { return nil }
        if let active = activeIDByMainKey[key],
           (threadsByMainKey[key] ?? []).contains(where: { $0.id == active }) {
            return active
        }
        return threadsByMainKey[key]?.last?.id
    }

    func thread(for id: UUID) -> SidecarThread? {
        if let key = app?.selectedSessionKey,
           let match = threadsByMainKey[key]?.first(where: { $0.id == id }) {
            return match
        }
        for threads in threadsByMainKey.values {
            if let match = threads.first(where: { $0.id == id }) {
                return match
            }
        }
        return nil
    }

    func controller(for id: UUID) -> PiSessionController? {
        if let hit = controllersByID[id] {
            lastAccessByID[id] = Date()
            return hit
        }
        return nil
    }

    func resolveToolItem(id itemId: String) -> TranscriptItem? {
        for thread in activeThreads {
            if let hit = controllersByID[thread.id]?.items.first(where: { $0.id == itemId }) {
                return hit
            }
        }
        return nil
    }

    func title(for id: UUID) -> String {
        if let name = controllersByID[id]?.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !name.isEmpty {
            return name
        }
        if let title = thread(for: id)?.title, !title.isEmpty {
            return title
        }
        return L10n.string("Sidecar")
    }

    var activeController: PiSessionController? {
        guard let id = activeID else { return nil }
        return controllersByID[id]
    }

    var anyBusyForActiveSession: Bool {
        activeThreads.contains { controllersByID[$0.id]?.hasPendingWork == true }
    }

    var anyAttentionForActiveSession: Bool {
        activeThreads.contains { (controllersByID[$0.id]?.sessionAttention ?? .none) != .none }
    }

    var showsMainPaneOverlay: Bool {
        presentation.isInMainWindowOverlay
    }

    func tabOverlay(for tabID: String) -> TabSidecarOverlayState? {
        guard let key = app?.selectedSessionKey else { return nil }
        return tabOverlaysByMainKey[key]?[tabID]
    }

    func overlayPresentation(for host: SidecarOverlayHost) -> SidecarPresentation {
        switch host {
        case .mainPane:
            return presentation
        case .inspectorTab(let tabID):
            return tabOverlay(for: tabID)?.presentation ?? .hidden
        }
    }

    func overlayTransition(for host: SidecarOverlayHost) -> SidecarPresentationTransition {
        switch host {
        case .mainPane:
            return lastTransition
        case .inspectorTab(let tabID):
            guard let key = app?.selectedSessionKey else { return .initial }
            return tabOverlayTransitionsByMainKey[key]?[tabID] ?? .initial
        }
    }

    func inspectorTabOverlayPresentation(for tabID: String?) -> SidecarPresentation {
        guard let tabID else { return .hidden }
        return overlayPresentation(for: .inspectorTab(tabID: tabID))
    }

    func showsInspectorTabOverlay(for tabID: String) -> Bool {
        overlayPresentation(for: .inspectorTab(tabID: tabID)).isInMainWindowOverlay
    }

    func threads(anchoredToInspectorTabID tabID: String) -> [SidecarThread] {
        activeThreads.filter { $0.anchoredInspectorTabID == tabID }
    }

    func overlayThreadID(for host: SidecarOverlayHost) -> UUID? {
        switch host {
        case .inspectorTab(let tabID):
            return tabOverlay(for: tabID)?.activeThreadID
        case .mainPane:
            guard let key = app?.selectedSessionKey else { return nil }
            let threads = threadsByMainKey[key] ?? []
            if let mainID = mainIDByMainKey[key],
               threads.contains(where: { $0.id == mainID }) {
                return mainID
            }
            if let unanchored = threads.last(where: { $0.anchoredInspectorTabID == nil }) {
                return unanchored.id
            }
            return activeID
        }
    }

    func isDisplayedOnScreen(_ id: UUID) -> Bool {
        guard let app else { return false }
        if let key = app.selectedSessionKey, let overlays = tabOverlaysByMainKey[key] {
            for (tabID, overlay) in overlays where overlay.presentation == .dockedFloating && overlay.activeThreadID == id {
                let isPoppedOutBrowser = app.browser.poppedOutTabID.map { InspectorTab.browser(id: $0).id == tabID } ?? false
                if isPoppedOutBrowser {
                    if app.sceneRouter.isBrowserWindowVisible {
                        return true
                    }
                } else if app.inspector.isPresentedInDetail
                    && !app.inspector.isNotificationsVisible
                    && app.inspector.activeWorkspace.activeTab?.id == tabID {
                    return true
                }
            }
        }
        switch presentation {
        case .hidden, .minimizedPill:
            return false
        case .dockedFloating, .poppedOutWindow:
            return overlayThreadID(for: .mainPane) == id
        case .inspectorTab:
            return app.inspector.isPresentedInDetail
                && !app.inspector.isNotificationsVisible
                && app.inspector.activeWorkspace.activeTab == .sidecar(id: id)
        }
    }

    var isActiveDisplayedOnScreen: Bool {
        if let id = activeID, isDisplayedOnScreen(id) {
            return true
        }
        if let mainID = overlayThreadID(for: .mainPane), isDisplayedOnScreen(mainID) {
            return true
        }
        return false
    }

    func pillStatus(for id: UUID?) -> SidecarPillStatus {
        guard let id, let sidecar = controllersByID[id] else { return .idle }
        let attention = sidecar.sessionAttention
        return SidecarPillStatus.resolve(
            isBusy: sidecar.hasPendingWork,
            isFailed: attention == .failed,
            needsInput: attention == .needsInput,
            hasUnreadReply: attention == .unreadDone
        )
    }

    var activePillStatus: SidecarPillStatus {
        pillStatus(for: activeID)
    }

    func pillSnapshot(for id: UUID?) -> SidecarPillSnapshot {
        let sidecar = id.flatMap { controllersByID[$0] }
        let busy = sidecar?.hasPendingWork == true
        let status = pillStatus(for: id)
        let activity = sidecar?.liveSidecarActivity ?? .none
        let replyPreview = SidecarPillSnapshot.sanitizePreview(sidecar?.latestAssistantResponseText, maxLength: 44)
        let dialogTitle = SidecarPillSnapshot.sanitizePreview(
            sidecar?.activeDialog?.title ?? sidecar?.activePermissionRequest?.summary,
            maxLength: 34
        )
        let errorPreview = sidecar?.latestErrorPreviewText
        return SidecarPillSnapshot(
            status: status,
            activity: activity,
            replyPreview: replyPreview,
            dialogTitle: dialogTitle,
            errorPreview: errorPreview,
            canStop: busy && sidecar != nil,
            canSendConclusionToMain: !busy && replyPreview != nil,
            pendingAnnotationCount: app?.activePendingAnnotationCount ?? 0,
            isLinked: isLinkedToMain(for: id)
        )
    }

    func pillSnapshot(for host: SidecarOverlayHost) -> SidecarPillSnapshot {
        pillSnapshot(for: overlayThreadID(for: host))
    }

    var activePillSnapshot: SidecarPillSnapshot {
        pillSnapshot(for: activeID)
    }

    func isLinkedToMain(for id: UUID?) -> Bool {
        if let id, let thread = thread(for: id) {
            return thread.includeMainContextSummary
        }
        guard let app else { return false }
        guard let key = app.selectedSessionKey else { return app.preferences.sidecarLinkMainContext }
        return store.binding(for: key)?.includeMainContextSummary ?? app.preferences.sidecarLinkMainContext
    }

    var isActiveLinkedToMain: Bool {
        isLinkedToMain(for: activeID)
    }

    func canOpenSidecar(for mainController: PiSessionController?) -> Bool {
        guard let mainController else { return false }
        if mainController.isExternalRemoteWorkspace {
            return mainController.canWriteSession
        }
        return true
    }

    var isAvailableForActiveSession: Bool {
        canOpenSidecar(for: app?.activeController)
    }

    func canPromote(for id: UUID?) -> Bool {
        guard let id, let sidecar = controllersByID[id] else { return false }
        if sidecar.isExternalRemoteWorkspace {
            return sidecar.remoteTarget != nil && sidecar.canWriteSession
        }
        guard let path = sidecar.sessionFile, !path.isEmpty else { return false }
        return FileManager.default.fileExists(atPath: path)
    }

    func latestConclusion(for id: UUID?) -> String? {
        guard let id else { return nil }
        return controllersByID[id]?.latestAssistantResponseText
    }

    // MARK: - Inspector Coordination Hooks

    func handleActivatedInspectorSidecarTab(_ threadID: UUID) {
        guard let app else { return }
        var detachedPresentation: SidecarPresentation?
        if let mainKey = app.selectedSessionKey {
            detachedPresentation = detachThreadFromTabOverlay(threadID, in: mainKey)
            activeIDByMainKey[mainKey] = threadID
            mainIDByMainKey[mainKey] = threadID
        }
        if presentation != .inspectorTab {
            let wasPoppedOut = presentation == .poppedOutWindow
            animatePresentationChange(for: .inspectorTab, from: detachedPresentation ?? presentation) {
                presentation = .inspectorTab
                if let detachedPresentation {
                    recordEffectiveTransitionOrigin(
                        detachedPresentation,
                        to: .inspectorTab,
                        fromInspectorTabOverlay: true
                    )
                }
            }
            if wasPoppedOut {
                app.sceneRouter.closeSidecarWindow()
            }
        } else if !isApplyingPresentationTransition,
                  lastTransition.from != .inspectorTab || lastTransition.to != .inspectorTab {
            lastTransition = SidecarPresentationTransition(
                from: .inspectorTab,
                to: .inspectorTab,
                revision: lastTransition.revision
            )
        }
        prewarmTranscriptWebViewIfNeeded()
        lastExpandedPresentation = .inspectorTab
        controllersByID[threadID]?.markAttentionRead()
    }

    func markOverlayAttentionReadIfVisible(forTabID tabID: String) {
        if let overlay = tabOverlay(for: tabID),
           overlay.presentation == .dockedFloating {
            controllersByID[overlay.activeThreadID]?.markAttentionRead()
        }
    }

    func handleClosedInspectorSidecarTab(
        _ threadID: UUID,
        in key: String,
        updatedWorkspace workspace: InspectorWorkspace
    ) {
        guard let app else { return }
        teardownThread(id: threadID, in: key, deleteFile: false)
        if key == app.currentWorkspaceKey, presentation == .inspectorTab {
            if let activeSidecarTabID = workspace.activeTab?.sidecarThreadID {
                activeIDByMainKey[key] = activeSidecarTabID
                mainIDByMainKey[key] = activeSidecarTabID
            } else if let remainingID = workspace.openTabs.compactMap(\.sidecarThreadID).last {
                activeIDByMainKey[key] = remainingID
                mainIDByMainKey[key] = remainingID
            } else {
                presentation = .hidden
                lastExpandedPresentation = defaultPresentation(for: .mainSession)
            }
        }
    }

    // MARK: - Testing Support

    #if DEBUG
    @discardableResult
    func registerControllerForTesting(
        _ controller: PiSessionController,
        forMainKey key: String,
        threadID: UUID? = nil,
        title: String? = nil
    ) -> UUID {
        let id = threadID ?? controller.sidecarThreadID ?? UUID()
        let nextIndex = (sequenceByMainKey[key] ?? 0) + 1
        sequenceByMainKey[key] = nextIndex
        let thread = SidecarThread(
            id: id,
            title: title ?? SidecarThread.fallbackTitle(index: nextIndex),
            includeMainContextSummary: app?.preferences.sidecarLinkMainContext ?? true,
            sessionFile: controller.sessionFile
        )
        var list = threadsByMainKey[key] ?? []
        list.removeAll { $0.id == id }
        list.append(thread)
        threadsByMainKey[key] = list
        activeIDByMainKey[key] = id
        mainIDByMainKey[key] = id
        controllersByID[id] = controller
        return id
    }
    #endif

    // MARK: - Thread & Overlay Lifecycle

    private func nextSequence(for mainKey: String) -> Int {
        let next = (sequenceByMainKey[mainKey] ?? 0) + 1
        sequenceByMainKey[mainKey] = next
        return next
    }

    private func owningMainKey(for threadID: UUID) -> String? {
        for (mainKey, threads) in threadsByMainKey where threads.contains(where: { $0.id == threadID }) {
            return mainKey
        }
        return nil
    }

    func defaultPresentation(for origin: SidecarTriggerOrigin) -> SidecarPresentation {
        guard let app else { return .inspectorTab }
        switch origin {
        case .mainSession:
            return app.preferences.sidecarMainDefaultPresentation.presentation
        case .inspectorTab:
            return app.preferences.sidecarTabDefaultPresentation.presentation
        }
    }

    func inferredTriggerOrigin(in window: NSWindow? = NSApp.keyWindow) -> SidecarTriggerOrigin {
        guard let app, let window else { return .mainSession }
        if app.annotationSurfaces.isResponderInInspector(window.firstResponder, in: window) {
            return .inspectorTab
        }
        return .mainSession
    }

    private func reopenTabsInInspector() {
        guard let app else { return }
        let threads = activeThreads.filter { $0.anchoredInspectorTabID == nil }
        guard !threads.isEmpty else { return }
        for thread in threads {
            app.inspector.openTab(.sidecar(id: thread.id), line: nil, animated: false)
        }
        if let mainID = overlayThreadID(for: .mainPane),
           threads.contains(where: { $0.id == mainID }) {
            app.inspector.openTab(.sidecar(id: mainID), line: nil, animated: false)
        }
    }

    private func resolveInspectorAnchorTabID(
        origin: SidecarTriggerOrigin,
        explicitAnchorTabID: String?,
        source: AnnotationSource? = nil
    ) -> String? {
        guard let app, origin == .inspectorTab else { return nil }
        let workspace = app.inspector.activeWorkspace
        let openTabIDs = Set(workspace.openTabs.map(\.id))

        if let explicitAnchorTabID {
            if openTabIDs.contains(explicitAnchorTabID) {
                return explicitAnchorTabID
            }
            if let poppedBrowserID = app.browser.poppedOutTabID,
               InspectorTab.browser(id: poppedBrowserID).id == explicitAnchorTabID {
                return explicitAnchorTabID
            }
        }

        if let source {
            switch source {
            case .browser(let tabID, _, _, _):
                let browserTabID = InspectorTab.browser(id: tabID).id
                if openTabIDs.contains(browserTabID) || app.browser.poppedOutTabID == tabID {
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
                let normalized = app.inspector.normalizedChangePath(for: filePath)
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
                if let projectPath = app.activeController?.projectPath {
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
        if let poppedBrowserID = app.browser.poppedOutTabID {
            return InspectorTab.browser(id: poppedBrowserID).id
        }
        return nil
    }

    @discardableResult
    private func detachThreadFromTabOverlay(_ threadID: UUID, in mainKey: String) -> SidecarPresentation? {
        var oldAnchorTabID: String?
        if var list = threadsByMainKey[mainKey],
           let idx = list.firstIndex(where: { $0.id == threadID }) {
            oldAnchorTabID = list[idx].anchoredInspectorTabID
            list[idx].anchoredInspectorTabID = nil
            threadsByMainKey[mainKey] = list
        }
        guard var overlays = tabOverlaysByMainKey[mainKey] else { return nil }
        var affectedTabIDs: Set<String> = []
        if let oldAnchorTabID {
            affectedTabIDs.insert(oldAnchorTabID)
        }
        for (tabID, state) in overlays where state.activeThreadID == threadID {
            affectedTabIDs.insert(tabID)
        }
        guard !affectedTabIDs.isEmpty else { return nil }
        var detachedPresentation: SidecarPresentation?
        for tabID in affectedTabIDs {
            guard overlays[tabID]?.activeThreadID == threadID else { continue }
            if detachedPresentation == nil {
                detachedPresentation = overlays[tabID]?.presentation
            }
            if let fallback = (threadsByMainKey[mainKey] ?? []).last(where: { $0.anchoredInspectorTabID == tabID }) {
                overlays[tabID]?.activeThreadID = fallback.id
            } else {
                overlays.removeValue(forKey: tabID)
            }
        }
        if overlays.isEmpty {
            tabOverlaysByMainKey.removeValue(forKey: mainKey)
        } else {
            tabOverlaysByMainKey[mainKey] = overlays
        }
        return detachedPresentation
    }

    func migrateTabOverlay(from oldTabID: String, to newTabID: String, in mainKey: String) {
        if var list = threadsByMainKey[mainKey] {
            var changed = false
            for idx in list.indices where list[idx].anchoredInspectorTabID == oldTabID {
                list[idx].anchoredInspectorTabID = newTabID
                changed = true
            }
            if changed {
                threadsByMainKey[mainKey] = list
            }
        }
        if var overlays = tabOverlaysByMainKey[mainKey],
           let existing = overlays.removeValue(forKey: oldTabID) {
            overlays[newTabID] = existing
            tabOverlaysByMainKey[mainKey] = overlays
        }
    }

    func teardownOverlay(forInspectorTabID tabID: String, in mainKey: String) {
        if var overlays = tabOverlaysByMainKey[mainKey] {
            overlays.removeValue(forKey: tabID)
            if overlays.isEmpty {
                tabOverlaysByMainKey.removeValue(forKey: mainKey)
            } else {
                tabOverlaysByMainKey[mainKey] = overlays
            }
        }
        let anchoredIDs = (threadsByMainKey[mainKey] ?? [])
            .filter { $0.anchoredInspectorTabID == tabID }
            .map(\.id)
        for threadID in anchoredIDs {
            teardownThread(id: threadID, in: mainKey, deleteFile: false)
        }
    }

    private func makeAndStartController(
        for thread: SidecarThread,
        mainKey: String,
        mainController: PiSessionController,
        resumeSessionFile: String?
    ) async -> PiSessionController? {
        guard let app else { return nil }
        #if DEBUG
        if let factory = controllerFactoryForTesting {
            let sidecar = factory(mainKey, thread.id)
            attachCallbacks(sidecar, threadID: thread.id)
            if resumeSessionFile == nil, thread.includeMainContextSummary {
                sidecar.pendingSidecarContext = buildMainContext(for: mainController)
            }
            controllersByID[thread.id] = sidecar
            return sidecar
        }
        #endif

        let harness = mainController.harness

        // External remote workspace: spawn an isolated remote daemon Sidecar
        // (`sessionKind: "sidecar"`) with zero local `pi` check or local disk touch.
        if !mainController.workspaceCapabilities.contains(.localFilesystem) {
            guard mainController.canWriteSession,
                  let mainRemote = mainController.remoteTarget else {
                return nil
            }
            let sidecarSessionID: String
            if let existingRemoteID = thread.remoteSidecarSessionID, !existingRemoteID.isEmpty {
                sidecarSessionID = existingRemoteID
            } else {
                do {
                    let created = try await mainController.workspaceBackend.createIsolatedSidecarSession(
                        parentSessionID: mainRemote.sessionID,
                        model: nil,
                        permissionMode: nil
                    )
                    sidecarSessionID = created.sessionId
                } catch {
                    app.present(error: L10n.string("Could not start remote Sidecar session: \(error.localizedDescription)"))
                    return nil
                }
            }

            if var list = threadsByMainKey[mainKey],
               let idx = list.firstIndex(where: { $0.id == thread.id }) {
                list[idx].remoteHostID = mainRemote.hostID
                list[idx].remoteSidecarSessionID = sidecarSessionID
                threadsByMainKey[mainKey] = list
            }
            store.updateRemoteSidecar(
                hostID: mainRemote.hostID,
                sessionID: sidecarSessionID,
                for: mainKey,
                defaultLinkedContext: app.preferences.sidecarLinkMainContext
            )

            let sidecarTarget = RemoteSessionTarget(
                hostID: mainRemote.hostID,
                hostDisplayName: mainRemote.hostDisplayName,
                sessionID: sidecarSessionID,
                workspaceID: mainRemote.workspaceID,
                cwd: mainRemote.cwd,
                initialProfile: .interactive,
                isLocalManagedDaemon: false,
                grantedScopes: mainRemote.grantedScopes,
                hostCapabilities: mainRemote.hostCapabilities,
                supervisor: mainRemote.supervisor
            )

            let sidecarRuntimeFactory: any SessionRuntimeFactory
            let sidecarWorkspaceBackend: any WorkspaceBackend
            #if DEBUG
            if let testBackends = remoteSidecarBackendsForTesting {
                let pair = testBackends(sidecarTarget)
                sidecarRuntimeFactory = pair.0
                sidecarWorkspaceBackend = pair.1
            } else {
                sidecarRuntimeFactory = RemoteRuntimeFactory(target: sidecarTarget)
                sidecarWorkspaceBackend = RemoteWorkspaceBackend(target: sidecarTarget)
            }
            #else
            sidecarRuntimeFactory = RemoteRuntimeFactory(target: sidecarTarget)
            sidecarWorkspaceBackend = RemoteWorkspaceBackend(target: sidecarTarget)
            #endif

            let placeholderInstall = PiInstallation(
                executableURL: URL(fileURLWithPath: "/usr/bin/env"),
                version: mainRemote.hostDisplayName,
                shellPath: nil,
                origin: "remote:\(mainRemote.hostID)"
            )
            let sidecar = PiSessionController(
                projectPath: mainRemote.cwd,
                sessionFile: nil,
                sessionDirectory: nil,
                isSidecar: true,
                sidecarThreadID: thread.id,
                runtimeFactory: sidecarRuntimeFactory,
                workspaceBackend: sidecarWorkspaceBackend,
                installation: placeholderInstall,
                preferences: app.preferences,
                drafts: app.drafts,
                systemPrompt: nil,
                modelOverride: nil,
                harness: .descriptor(for: .pi)
            )
            attachCallbacks(sidecar, threadID: thread.id)
            if thread.remoteSidecarSessionID == nil, thread.includeMainContextSummary {
                sidecar.pendingSidecarContext = buildMainContext(for: mainController)
            }
            controllersByID[thread.id] = sidecar
            await sidecar.start()
            return sidecar
        }

        guard let installation = app.harnesses.installation(for: harness.id) else {
            app.present(error: L10n.string("\(harness.displayName) is not installed."))
            return nil
        }

        let projectPath = mainController.projectPath
        let sidecarDirURL = PiPaths.sidecarSessionDirectory(for: projectPath)
        try? FileManager.default.createDirectory(at: sidecarDirURL, withIntermediateDirectories: true)

        let backends = app.resolveSessionBackends(for: nil, cwd: projectPath, sessionID: nil)
        let sidecar = PiSessionController(
            projectPath: projectPath,
            sessionFile: resumeSessionFile,
            sessionDirectory: resumeSessionFile == nil ? sidecarDirURL.path : nil,
            isSidecar: true,
            sidecarThreadID: thread.id,
            runtimeFactory: backends.runtimeFactory,
            workspaceBackend: backends.workspaceBackend,
            installation: installation,
            preferences: app.preferences,
            drafts: app.drafts,
            systemPrompt: app.preferences.projectSettings(for: projectPath).systemPrompt,
            modelOverride: app.qualifiedModel(for: projectPath, harness: harness),
            harness: harness
        )

        attachCallbacks(sidecar, threadID: thread.id)
        sidecar.browserMCPToolExecutor = BrowserSessionMCPExecutor(
            browserManager: app.browserSessions
        ) { [weak self, weak app] in
            guard let self, let app,
                  let owningKey = self.owningMainKey(for: thread.id) ?? app.currentWorkspaceKey else {
                return nil
            }
            return BrowserSessionMCPExecutor.TargetContext(
                sessionKey: owningKey,
                projectPath: projectPath,
                profileMode: app.preferences.browserDefaultProfileMode
            )
        }

        if resumeSessionFile == nil, thread.includeMainContextSummary {
            sidecar.pendingSidecarContext = buildMainContext(for: mainController)
        }

        controllersByID[thread.id] = sidecar
        await sidecar.start()
        return sidecar
    }

    private func attachCallbacks(_ sidecar: PiSessionController, threadID: UUID) {
        sidecar.onSessionFileDiscovered = { [weak self] path in
            guard let self, let app = self.app else { return }
            if let owningKey = self.owningMainKey(for: threadID) {
                if var list = self.threadsByMainKey[owningKey],
                   let idx = list.firstIndex(where: { $0.id == threadID }) {
                    list[idx].sessionFile = path
                    self.threadsByMainKey[owningKey] = list
                }
                self.store.updateSessionFile(
                    path,
                    for: owningKey,
                    defaultLinkedContext: app.preferences.sidecarLinkMainContext
                )
            }
        }
        sidecar.onAgentCompleted = { [weak self, weak sidecar] in
            guard let self, let sidecar else { return }
            if !self.isDisplayedOnScreen(threadID) {
                sidecar.recordAttention(.unreadDone)
            }
        }
        sidecar.onAgentFailed = { [weak self, weak sidecar] _ in
            guard let self, let sidecar else { return }
            if !self.isDisplayedOnScreen(threadID) {
                sidecar.recordAttention(.failed)
            }
        }
    }

    @discardableResult
    func startNewThread(
        title: String? = nil,
        origin: SidecarTriggerOrigin = .mainSession,
        anchorTabID: String? = nil,
        source: AnnotationSource? = nil,
        preferredPresentation: SidecarPresentation? = nil,
        focusComposer: Bool = true
    ) async -> PiSessionController? {
        guard let app,
              let mainKey = app.selectedSessionKey,
              let mainController = app.activeController,
              canOpenSidecar(for: mainController) else { return nil }
        let targetPresentation = preferredPresentation ?? defaultPresentation(for: origin)
        let openInInspector = targetPresentation == .inspectorTab
        let resolvedAnchorTabID: String? = {
            guard targetPresentation == .dockedFloating else { return nil }
            return resolveInspectorAnchorTabID(
                origin: origin,
                explicitAnchorTabID: anchorTabID,
                source: source
            )
        }()

        let seq = nextSequence(for: mainKey)
        let resolvedTitle = title?.trimmingCharacters(in: .whitespacesAndNewlines)
        let threadTitle = (resolvedTitle?.isEmpty == false)
            ? resolvedTitle!
            : SidecarThread.fallbackTitle(index: seq)
        let thread = SidecarThread(
            id: UUID(),
            title: threadTitle,
            includeMainContextSummary: app.preferences.sidecarLinkMainContext,
            anchoredInspectorTabID: resolvedAnchorTabID
        )

        var list = threadsByMainKey[mainKey] ?? []
        list.append(thread)
        threadsByMainKey[mainKey] = list
        activeIDByMainKey[mainKey] = thread.id

        if openInInspector {
            mainIDByMainKey[mainKey] = thread.id
            let wasPoppedOut = presentation == .poppedOutWindow
            animatePresentationChange(for: .inspectorTab) {
                presentation = .inspectorTab
                lastExpandedPresentation = .inspectorTab
                app.inspector.openTab(.sidecar(id: thread.id), line: nil, animated: false)
            }
            if wasPoppedOut {
                app.sceneRouter.closeSidecarWindow()
                app.sceneRouter.showMainWindow()
            }
        } else if targetPresentation == .poppedOutWindow {
            mainIDByMainKey[mainKey] = thread.id
            animatePresentationChange(for: .poppedOutWindow) {
                presentation = .poppedOutWindow
                lastExpandedPresentation = .poppedOutWindow
            }
            app.sceneRouter.openSidecarWindow()
        } else if let resolvedAnchorTabID {
            let currentTabPres = tabOverlaysByMainKey[mainKey]?[resolvedAnchorTabID]?.presentation ?? .hidden
            animatePresentationChange(for: .dockedFloating, from: currentTabPres) {
                var overlays = tabOverlaysByMainKey[mainKey] ?? [:]
                overlays[resolvedAnchorTabID] = TabSidecarOverlayState(
                    presentation: .dockedFloating,
                    activeThreadID: thread.id
                )
                tabOverlaysByMainKey[mainKey] = overlays
            }
        } else {
            mainIDByMainKey[mainKey] = thread.id
            let wasPoppedOut = presentation == .poppedOutWindow
            animatePresentationChange(for: .dockedFloating) {
                presentation = .dockedFloating
                lastExpandedPresentation = .dockedFloating
            }
            if wasPoppedOut {
                app.sceneRouter.closeSidecarWindow()
                app.sceneRouter.showMainWindow()
            }
        }
        prewarmTranscriptWebViewIfNeeded()

        let controller = await makeAndStartController(
            for: thread,
            mainKey: mainKey,
            mainController: mainController,
            resumeSessionFile: nil
        )
        guard let controller else {
            detachThreadFromTabOverlay(thread.id, in: mainKey)
            threadsByMainKey[mainKey]?.removeAll { $0.id == thread.id }
            if openInInspector {
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: thread.id)
            }
            return nil
        }

        if focusComposer {
            composerFocusTick += 1
        }
        return controller
    }

    @discardableResult
    func ensureController(for explicitThreadID: UUID? = nil) async -> PiSessionController? {
        guard let app,
              let mainKey = app.selectedSessionKey,
              let mainController = app.activeController,
              canOpenSidecar(for: mainController) else { return nil }

        if let targetID = explicitThreadID ?? activeID {
            if let existing = controllersByID[targetID] {
                if !existing.connection.isConnected && existing.connection != .starting {
                    await existing.start()
                }
                return existing
            }
            if let thread = thread(for: targetID) {
                return await makeAndStartController(
                    for: thread,
                    mainKey: mainKey,
                    mainController: mainController,
                    resumeSessionFile: thread.sessionFile
                )
            }
        }

        // First Sidecar thread for this main session: restore saved binding if present.
        let binding = store.binding(for: mainKey)
        let savedPath: String?
        let savedRemoteHostID: String?
        let savedRemoteSessionID: String?
        if mainController.workspaceCapabilities.contains(.localFilesystem) {
            savedPath = binding?.sidecarSessionFile.flatMap { path in
                FileManager.default.fileExists(atPath: path) ? path : nil
            }
            savedRemoteHostID = nil
            savedRemoteSessionID = nil
        } else {
            savedPath = nil
            if let mainHostID = mainController.remoteTarget?.hostID,
               binding?.remoteHostID == mainHostID {
                savedRemoteHostID = binding?.remoteHostID
                savedRemoteSessionID = binding?.remoteSidecarSessionID
            } else {
                savedRemoteHostID = nil
                savedRemoteSessionID = nil
            }
        }
        let seq = nextSequence(for: mainKey)
        let thread = SidecarThread(
            id: UUID(),
            title: SidecarThread.fallbackTitle(index: seq),
            includeMainContextSummary: binding?.includeMainContextSummary ?? app.preferences.sidecarLinkMainContext,
            sessionFile: savedPath,
            remoteHostID: savedRemoteHostID,
            remoteSidecarSessionID: savedRemoteSessionID
        )
        threadsByMainKey[mainKey] = [thread]
        activeIDByMainKey[mainKey] = thread.id
        mainIDByMainKey[mainKey] = thread.id

        if presentation == .inspectorTab {
            animatePresentationChange {
                app.inspector.openTab(.sidecar(id: thread.id), line: nil, animated: false)
            }
        }

        return await makeAndStartController(
            for: thread,
            mainKey: mainKey,
            mainController: mainController,
            resumeSessionFile: savedPath
        )
    }

    func selectThread(
        _ threadID: UUID,
        in host: SidecarOverlayHost? = nil,
        focusComposer: Bool = true
    ) {
        guard let app, let mainKey = app.selectedSessionKey,
              threadsByMainKey[mainKey]?.contains(where: { $0.id == threadID }) == true else { return }
        activeIDByMainKey[mainKey] = threadID
        controllersByID[threadID]?.markAttentionRead()

        if case .inspectorTab(let tabID) = host {
            var overlays = tabOverlaysByMainKey[mainKey] ?? [:]
            let currentPresentation = overlays[tabID]?.presentation ?? .dockedFloating
            overlays[tabID] = TabSidecarOverlayState(
                presentation: currentPresentation,
                activeThreadID: threadID
            )
            tabOverlaysByMainKey[mainKey] = overlays
        } else {
            detachThreadFromTabOverlay(threadID, in: mainKey)
            mainIDByMainKey[mainKey] = threadID
            if presentation == .inspectorTab {
                app.inspector.openTab(.sidecar(id: threadID), line: nil)
            } else if presentation == .dockedFloating || presentation == .poppedOutWindow {
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: threadID)
            }
        }
        if focusComposer {
            composerFocusTick += 1
        }
    }

    // MARK: - Presentation Transitions

    func open(
        origin: SidecarTriggerOrigin = .mainSession,
        focusComposer: Bool = true
    ) {
        guard let app, canOpenSidecar(for: app.activeController) else { return }
        let mainThreadID = overlayThreadID(for: .mainPane)
        var shouldOpenSidecarWindow = false
        let expectedTarget: SidecarPresentation = {
            switch presentation {
            case .hidden:
                return defaultPresentation(for: origin)
            case .minimizedPill:
                return lastExpandedPresentation.isExpanded
                    ? lastExpandedPresentation
                    : defaultPresentation(for: origin)
            case .dockedFloating, .inspectorTab, .poppedOutWindow:
                return presentation
            }
        }()
        animatePresentationChange(for: expectedTarget) {
            switch presentation {
            case .hidden:
                shouldOpenSidecarWindow = applyExpandedTarget(defaultPresentation(for: origin), mainThreadID: mainThreadID)
            case .minimizedPill:
                let target = lastExpandedPresentation.isExpanded
                    ? lastExpandedPresentation
                    : defaultPresentation(for: origin)
                shouldOpenSidecarWindow = applyExpandedTarget(target, mainThreadID: mainThreadID)
            case .dockedFloating:
                lastExpandedPresentation = .dockedFloating
            case .inspectorTab:
                lastExpandedPresentation = .inspectorTab
                if lastTransition.from != .inspectorTab || lastTransition.to != .inspectorTab {
                    lastTransition = SidecarPresentationTransition(
                        from: .inspectorTab,
                        to: .inspectorTab,
                        revision: lastTransition.revision
                    )
                }
                if let mainThreadID {
                    app.inspector.openTab(.sidecar(id: mainThreadID), line: nil, animated: false)
                }
            case .poppedOutWindow:
                lastExpandedPresentation = .poppedOutWindow
                shouldOpenSidecarWindow = true
            }
        }
        prewarmTranscriptWebViewIfNeeded()
        if shouldOpenSidecarWindow {
            app.sceneRouter.openSidecarWindow()
        }
        if let id = overlayThreadID(for: .mainPane) {
            controllersByID[id]?.markAttentionRead()
        }
        if focusComposer {
            composerFocusTick += 1
        }
        Task { [weak self] in
            guard let self, let app = self.app else { return }
            let targetID = self.overlayThreadID(for: .mainPane)
            _ = await self.ensureController(for: targetID)
            if self.presentation == .inspectorTab,
               let id = self.overlayThreadID(for: .mainPane) {
                self.animatePresentationChange {
                    app.inspector.openTab(.sidecar(id: id), line: nil, animated: false)
                }
            }
            if focusComposer {
                self.composerFocusTick += 1
            }
        }
    }

    @discardableResult
    private func applyExpandedTarget(_ target: SidecarPresentation, mainThreadID: UUID?) -> Bool {
        guard let app else { return false }
        switch target {
        case .inspectorTab:
            presentation = .inspectorTab
            lastExpandedPresentation = .inspectorTab
            reopenTabsInInspector()
            return false
        case .poppedOutWindow:
            if let mainThreadID {
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: mainThreadID, animated: false)
            }
            presentation = .poppedOutWindow
            lastExpandedPresentation = .poppedOutWindow
            return true
        default:
            if let mainThreadID {
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: mainThreadID, animated: false)
            }
            presentation = .dockedFloating
            lastExpandedPresentation = .dockedFloating
            return false
        }
    }

    func expandOverlay(in host: SidecarOverlayHost, focusComposer: Bool = true) {
        switch host {
        case .mainPane:
            open(origin: .mainSession, focusComposer: focusComposer)
        case .inspectorTab(let tabID):
            guard let mainKey = app?.selectedSessionKey,
                  var overlays = tabOverlaysByMainKey[mainKey],
                  var state = overlays[tabID] else { return }
            animatePresentationChange(for: .dockedFloating, from: state.presentation) {
                state.presentation = .dockedFloating
                overlays[tabID] = state
                tabOverlaysByMainKey[mainKey] = overlays
            }
            prewarmTranscriptWebViewIfNeeded()
            activeIDByMainKey[mainKey] = state.activeThreadID
            controllersByID[state.activeThreadID]?.markAttentionRead()
            if focusComposer {
                composerFocusTick += 1
            }
            let targetID = state.activeThreadID
            Task { [weak self] in
                guard let self else { return }
                _ = await self.ensureController(for: targetID)
                if focusComposer {
                    self.composerFocusTick += 1
                }
            }
        }
    }

    func dockInInspector(threadID: UUID? = nil, focusComposer: Bool = true) {
        guard let app, let mainKey = app.selectedSessionKey, canOpenSidecar(for: app.activeController) else { return }
        let wasPoppedOut = presentation == .poppedOutWindow
        let resolvedID = threadID ?? overlayThreadID(for: .mainPane) ?? activeID
        animatePresentationChange(for: .inspectorTab) {
            var detachedPresentation: SidecarPresentation?
            if let resolvedID {
                detachedPresentation = detachThreadFromTabOverlay(resolvedID, in: mainKey)
                activeIDByMainKey[mainKey] = resolvedID
                mainIDByMainKey[mainKey] = resolvedID
            }
            presentation = .inspectorTab
            if let detachedPresentation {
                recordEffectiveTransitionOrigin(
                    detachedPresentation,
                    to: .inspectorTab,
                    fromInspectorTabOverlay: true
                )
            }
            lastExpandedPresentation = .inspectorTab
            if let resolvedID {
                app.inspector.openTab(.sidecar(id: resolvedID), line: nil, animated: false)
                controllersByID[resolvedID]?.markAttentionRead()
            }
        }
        prewarmTranscriptWebViewIfNeeded()
        if wasPoppedOut {
            app.sceneRouter.closeSidecarWindow()
            app.sceneRouter.showMainWindow()
        }

        if focusComposer {
            composerFocusTick += 1
        }
        Task { [weak self] in
            guard let self, let app = self.app else { return }
            _ = await self.ensureController(for: resolvedID)
            if let id = resolvedID ?? self.overlayThreadID(for: .mainPane) {
                self.animatePresentationChange {
                    app.inspector.openTab(.sidecar(id: id), line: nil, animated: false)
                }
            }
            if focusComposer {
                self.composerFocusTick += 1
            }
        }
    }

    func minimize(in host: SidecarOverlayHost = .mainPane) {
        guard let app, app.activeController != nil else { return }
        switch host {
        case .inspectorTab(let tabID):
            guard let mainKey = app.selectedSessionKey,
                  var overlays = tabOverlaysByMainKey[mainKey],
                  var state = overlays[tabID] else { return }
            animatePresentationChange(for: .minimizedPill, from: state.presentation) {
                state.presentation = .minimizedPill
                overlays[tabID] = state
                tabOverlaysByMainKey[mainKey] = overlays
            }
        case .mainPane:
            let wasPoppedOut = presentation == .poppedOutWindow
            animatePresentationChange(for: .minimizedPill) {
                if presentation.isExpanded {
                    lastExpandedPresentation = presentation
                }
                if presentation == .inspectorTab {
                    app.inspector.removeSidecarTabsFromActiveWorkspace(animated: false)
                }
                presentation = .minimizedPill
            }
            if wasPoppedOut {
                app.sceneRouter.closeSidecarWindow()
            }
        }
    }

    func toggle() {
        guard let app, canOpenSidecar(for: app.activeController) else { return }
        if app.inspector.isPresentedInDetail,
           !app.inspector.isNotificationsVisible,
           let activeTabID = app.inspector.activeWorkspace.activeTab?.id,
           let tabOverlay = tabOverlay(for: activeTabID),
           inferredTriggerOrigin() == .inspectorTab || presentation == .hidden {
            let host = SidecarOverlayHost.inspectorTab(tabID: activeTabID)
            if tabOverlay.presentation == .dockedFloating {
                minimize(in: host)
            } else {
                expandOverlay(in: host, focusComposer: true)
            }
            return
        }
        switch presentation {
        case .hidden, .minimizedPill:
            open(origin: .mainSession, focusComposer: true)
        case .dockedFloating, .poppedOutWindow:
            minimize(in: .mainPane)
        case .inspectorTab:
            if isActiveDisplayedOnScreen {
                minimize(in: .mainPane)
            } else {
                open(origin: .mainSession, focusComposer: true)
            }
        }
    }

    func close(in host: SidecarOverlayHost = .mainPane) {
        guard let app else { return }
        switch host {
        case .inspectorTab(let tabID):
            guard let mainKey = app.selectedSessionKey,
                  var overlays = tabOverlaysByMainKey[mainKey] else { return }
            let previousTabPres = overlays[tabID]?.presentation ?? .hidden
            animatePresentationChange(for: .hidden, from: previousTabPres) {
                overlays.removeValue(forKey: tabID)
                if overlays.isEmpty {
                    tabOverlaysByMainKey.removeValue(forKey: mainKey)
                } else {
                    tabOverlaysByMainKey[mainKey] = overlays
                }
            }
        case .mainPane:
            let wasPoppedOut = presentation == .poppedOutWindow
            let wasInspectorTab = presentation == .inspectorTab
            animatePresentationChange(for: .hidden) {
                if wasInspectorTab {
                    app.inspector.removeSidecarTabsFromActiveWorkspace(animated: false)
                }
                if !wasInspectorTab,
                   let remainingTabID = app.inspector.activeWorkspace.openTabs.compactMap(\.sidecarThreadID).last {
                    if let mainKey = app.selectedSessionKey {
                        activeIDByMainKey[mainKey] = remainingTabID
                        mainIDByMainKey[mainKey] = remainingTabID
                    }
                    presentation = .inspectorTab
                    lastExpandedPresentation = .inspectorTab
                } else {
                    presentation = .hidden
                    lastExpandedPresentation = defaultPresentation(for: .mainSession)
                }
            }
            if wasPoppedOut {
                app.sceneRouter.closeSidecarWindow()
            }
        }
    }

    func popOut(threadID: UUID? = nil) {
        guard let app, let mainKey = app.selectedSessionKey, app.activeController != nil else { return }
        let resolvedID = threadID ?? overlayThreadID(for: .mainPane) ?? activeID
        animatePresentationChange(for: .poppedOutWindow) {
            var detachedPresentation: SidecarPresentation?
            if let resolvedID {
                detachedPresentation = detachThreadFromTabOverlay(resolvedID, in: mainKey)
                activeIDByMainKey[mainKey] = resolvedID
                mainIDByMainKey[mainKey] = resolvedID
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: resolvedID, animated: false)
            }
            presentation = .poppedOutWindow
            if let detachedPresentation {
                recordEffectiveTransitionOrigin(
                    detachedPresentation,
                    to: .poppedOutWindow,
                    fromInspectorTabOverlay: true
                )
            }
            lastExpandedPresentation = .poppedOutWindow
        }
        prewarmTranscriptWebViewIfNeeded()
        if let resolvedID {
            controllersByID[resolvedID]?.markAttentionRead()
        }
        app.sceneRouter.openSidecarWindow()
        Task { [weak self] in
            _ = await self?.ensureController(for: resolvedID)
            self?.composerFocusTick += 1
        }
    }

    func dock(threadID: UUID? = nil) {
        guard let app else { return }
        let wasPoppedOut = presentation == .poppedOutWindow
        let resolvedID = threadID ?? overlayThreadID(for: .mainPane) ?? activeID
        animatePresentationChange(for: .dockedFloating) {
            var detachedPresentation: SidecarPresentation?
            if let mainKey = app.selectedSessionKey, let resolvedID {
                detachedPresentation = detachThreadFromTabOverlay(resolvedID, in: mainKey)
                activeIDByMainKey[mainKey] = resolvedID
                mainIDByMainKey[mainKey] = resolvedID
            }
            if let resolvedID {
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: resolvedID, animated: false)
            }
            presentation = .dockedFloating
            if let detachedPresentation {
                recordEffectiveTransitionOrigin(
                    detachedPresentation,
                    to: .dockedFloating,
                    fromInspectorTabOverlay: true
                )
            }
            lastExpandedPresentation = .dockedFloating
        }
        prewarmTranscriptWebViewIfNeeded()
        if wasPoppedOut {
            app.sceneRouter.closeSidecarWindow()
        }
        app.sceneRouter.showMainWindow()
        composerFocusTick += 1
    }

    func handleWindowDidClose() {
        guard let app else { return }
        if presentation == .poppedOutWindow {
            animatePresentationChange(for: .hidden) {
                if let remainingTabID = app.inspector.activeWorkspace.openTabs.compactMap(\.sidecarThreadID).last {
                    if let mainKey = app.selectedSessionKey {
                        activeIDByMainKey[mainKey] = remainingTabID
                        mainIDByMainKey[mainKey] = remainingTabID
                    }
                    presentation = .inspectorTab
                    lastExpandedPresentation = .inspectorTab
                } else {
                    presentation = .hidden
                    lastExpandedPresentation = defaultPresentation(for: .mainSession)
                }
            }
        }
    }

    func toggleAlwaysOnTop() {
        guard let app else { return }
        app.preferences.sidecarAlwaysOnTop.toggle()
        app.preferences.persist()
    }

    // MARK: - Context Sync, Promotion & Conclusions

    func toggleLinkedContext(for threadID: UUID? = nil) {
        guard let app, let mainKey = app.selectedSessionKey else { return }
        let targetID = threadID ?? activeID
        let next = !isLinkedToMain(for: targetID)
        store.setIncludeMainContext(next, for: mainKey)
        if let targetID {
            if var list = threadsByMainKey[mainKey],
               let idx = list.firstIndex(where: { $0.id == targetID }) {
                list[idx].includeMainContextSummary = next
                threadsByMainKey[mainKey] = list
            }
            if let sidecar = controllersByID[targetID] {
                if next, !sidecar.didInjectSidecarContext, let mainController = app.activeController {
                    sidecar.pendingSidecarContext = buildMainContext(for: mainController)
                } else if !next {
                    sidecar.pendingSidecarContext = nil
                }
            }
        }
    }

    func syncMainContext(for threadID: UUID? = nil) {
        guard let app,
              let mainController = app.activeController,
              let targetID = threadID ?? activeID,
              let sidecar = controllersByID[targetID] else { return }
        if let context = buildMainContext(for: mainController) {
            sidecar.pendingSidecarContext = context
            app.showToast(L10n.string("Main chat context queued for next Sidecar message"), duration: 2.5)
        }
    }

    func closeThread(_ threadID: UUID) {
        guard let app, let mainKey = owningMainKey(for: threadID) else { return }
        app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: threadID)
        teardownThread(id: threadID, in: mainKey, deleteFile: false)
        if mainKey == app.selectedSessionKey, (threadsByMainKey[mainKey] ?? []).isEmpty {
            close()
        }
    }

    func promoteActiveToMainSession(threadID: UUID? = nil) async {
        guard let app,
              let mainKey = app.selectedSessionKey,
              let targetID = threadID ?? activeID,
              let sidecar = controllersByID[targetID] else {
            return
        }

        if sidecar.isExternalRemoteWorkspace {
            guard let remote = sidecar.remoteTarget, sidecar.canWriteSession else { return }
            do {
                let promoted = try await sidecar.workspaceBackend.promoteSidecarSession(remote.sessionID)
                app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: targetID)
                teardownThread(id: targetID, in: mainKey, deleteFile: false)
                if store.binding(for: mainKey)?.remoteSidecarSessionID == remote.sessionID {
                    store.removeBinding(for: mainKey)
                }
                if (threadsByMainKey[mainKey] ?? []).isEmpty {
                    close()
                }
                if let host = app.remoteHosts.hosts.first(where: { $0.id == remote.hostID }) {
                    await app.remoteCatalog.refresh(host: host, remoteHosts: app.remoteHosts)
                    await app.openRemoteSession(
                        host: host,
                        sessionID: promoted.sessionId,
                        cwd: remote.cwd,
                        initialProfile: .interactive
                    )
                }
                app.showToast(L10n.string("Promoted Sidecar to a regular session"), duration: 2.8)
            } catch {
                app.present(error: L10n.string("Could not promote Sidecar session: \(error.localizedDescription)"))
            }
            return
        }

        guard let sidecarFile = sidecar.sessionFile else {
            return
        }
        let projectPath = sidecar.projectPath
        let harnessID = sidecar.harness.id
        app.inspector.removeSidecarTabsFromActiveWorkspace(threadID: targetID)
        teardownThread(id: targetID, in: mainKey, deleteFile: false)
        if store.binding(for: mainKey)?.sidecarSessionFile == sidecarFile {
            store.removeBinding(for: mainKey)
        }

        do {
            let promotedURL = try store.promoteSidecarFile(
                at: sidecarFile,
                projectPath: projectPath
            )
            if (threadsByMainKey[mainKey] ?? []).isEmpty {
                close()
            }
            await app.refreshIndex()
            if let matched = app.projects.lazy.flatMap(\.sessions).first(where: { $0.filePath == promotedURL.path }) {
                await app.open(session: matched)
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
                await app.open(session: fallback)
            }
            app.showToast(L10n.string("Promoted Sidecar to a regular session"), duration: 2.8)
        } catch {
            app.present(error: L10n.string("Could not promote Sidecar session: \(error.localizedDescription)"))
        }
    }

    func interruptActive(threadID: UUID? = nil) async {
        let targetID = threadID ?? activeID
        guard let targetID, let sidecar = controllersByID[targetID], sidecar.hasPendingWork else { return }
        if sidecar.retryDescription != nil {
            await sidecar.abortRetry()
        }
        await sidecar.interrupt()
    }

    func sendConclusionToMain(_ explicitText: String? = nil, from threadID: UUID? = nil) {
        guard let app, let mainController = app.activeController else { return }
        let targetID = threadID ?? activeID
        let raw = explicitText ?? latestConclusion(for: targetID) ?? ""
        guard let context = PromptContext.sidecarConclusion(raw) else { return }
        if let targetID {
            controllersByID[targetID]?.markAttentionRead()
        }
        app.insertContextIntoMainComposer(
            context,
            in: mainController,
            toastMessage: L10n.string("Inserted Sidecar conclusion into main composer")
        )
    }

    // MARK: - Dual Annotation & Selection Routing

    @discardableResult
    func routePendingAnnotations(
        to target: AnnotationRouteTarget,
        from sourceController: PiSessionController,
        origin: SidecarTriggerOrigin = .mainSession
    ) async -> Int {
        guard let app else { return 0 }
        switch target {
        case .main:
            let count = sourceController.consumeAnnotations(to: sourceController)
            guard count > 0 else { return 0 }
            app.run(.focusComposer)
            let message = count == 1
                ? L10n.string("Inserted 1 comment into composer")
                : L10n.string("Inserted \(count) comments into composer")
            app.showToast(message, actionTitle: L10n.string("Undo"), duration: 5.0) { [weak sourceController] in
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
            guard let sidecar = await startNewThread(
                title: previewTitle,
                origin: origin,
                source: sourceController.reviewAnnotations.first?.source,
                focusComposer: true
            ) else {
                return 0
            }
            let count = sourceController.consumeAnnotations(to: sidecar)
            guard count > 0 else { return 0 }
            composerFocusTick += 1
            let message = count == 1
                ? L10n.string("Inserted 1 annotation into Sidecar")
                : L10n.string("Inserted \(count) annotations into Sidecar")
            app.showToast(message, actionTitle: L10n.string("Undo"), duration: 5.0) { [weak sourceController] in
                sourceController?.undoLastConsumedAnnotations()
            }
            return count
        }
    }

    func sendSelection(
        _ snapshot: TextSelectionSnapshot,
        note: String? = nil,
        to target: AnnotationRouteTarget
    ) async {
        guard let app else { return }
        let context = PromptContext.quote(from: snapshot)
        let trimmedNote = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard context != nil || (trimmedNote?.isEmpty == false) else { return }

        switch target {
        case .main:
            guard let mainController = app.activeController else { return }
            if let context {
                app.insertContextIntoMainComposer(
                    context,
                    note: trimmedNote,
                    in: mainController,
                    toastMessage: L10n.string("Quoted selection in main composer"),
                    duration: 4.0,
                    revealMainWindow: false
                )
            } else if let trimmedNote, !trimmedNote.isEmpty {
                app.insertBlockIntoMainComposer(
                    trimmedNote,
                    in: mainController,
                    toastMessage: L10n.string("Quoted selection in main composer"),
                    duration: 4.0,
                    revealMainWindow: false
                )
            }

        case .sidecar:
            let nextIndex = (app.selectedSessionKey.flatMap { sequenceByMainKey[$0] } ?? 0) + 1
            let title = SidecarThread.makeTitle(for: snapshot, fallbackIndex: nextIndex)
            guard let sidecar = await startNewThread(
                title: title,
                origin: snapshot.origin,
                source: snapshot.source,
                focusComposer: true
            ) else {
                return
            }
            let undo: (() -> Void)?
            if let context {
                undo = sidecar.appendComposerContext(context, note: trimmedNote)
            } else if let trimmedNote, !trimmedNote.isEmpty {
                undo = sidecar.appendBlockToComposerDraft(trimmedNote)
            } else {
                undo = nil
            }
            composerFocusTick += 1
            app.showToast(
                L10n.string("Quoted selection in Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.0
            ) {
                undo?()
            }
        }
    }

    func sendFileImage(
        filePath: String,
        relativePath: String,
        to target: AnnotationRouteTarget
    ) async {
        guard let app else { return }
        let url = URL(fileURLWithPath: filePath)
        let loaded = await Task.detached(priority: .userInitiated) {
            AttachmentLoader.load(url: url)
        }.value
        switch loaded {
        case .success(let attachment):
            await attachFilePreviewImage(attachment, relativePath: relativePath, to: target)
        case .failure(let error):
            app.present(error: error.message)
        }
    }

    func sendFilePreviewSnapshotPNG(
        _ pngData: Data,
        filePath: String,
        relativePath: String,
        to target: AnnotationRouteTarget
    ) async {
        guard !pngData.isEmpty else { return }
        let base64 = await Task.detached(priority: .userInitiated) {
            pngData.base64EncodedString()
        }.value
        let fileName = (filePath as NSString).lastPathComponent
        let snapshotName = fileName.isEmpty ? "preview.png" : "\(fileName)-preview.png"
        let attachment = Attachment(
            kind: .image,
            fileName: snapshotName,
            mimeType: "image/png",
            byteSize: pngData.count,
            path: filePath,
            imageData: base64,
            textContent: nil,
            error: nil
        )
        await attachFilePreviewImage(attachment, relativePath: relativePath, to: target)
    }

    private func attachFilePreviewImage(
        _ attachment: Attachment,
        relativePath: String,
        to target: AnnotationRouteTarget
    ) async {
        guard let app else { return }
        let source = AnnotationSource.file(filePath: relativePath, startLine: 1, endLine: 1)
        switch target {
        case .main:
            guard let mainController = app.activeController else { return }
            let undo = mainController.injectComposerAttachment(attachment)
            app.requestComposerFocus()
            app.showToast(
                L10n.string("Attached image to main composer"),
                actionTitle: L10n.string("Undo"),
                duration: 4.0
            ) {
                undo()
            }

        case .sidecar:
            let fileName = (relativePath as NSString).lastPathComponent
            let title = fileName.isEmpty ? L10n.string("Sidecar") : fileName
            guard let sidecar = await startNewThread(
                title: title,
                origin: .inspectorTab,
                source: source,
                focusComposer: true
            ) else {
                return
            }
            let undo = sidecar.injectComposerAttachment(attachment)
            composerFocusTick += 1
            app.showToast(
                L10n.string("Attached image to Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.0
            ) {
                undo()
            }
        }
    }

    func jumpToAnnotation(_ annotation: ReviewAnnotation) {
        guard let app, let controller = app.activeController else { return }
        switch annotation.source {
        case .diff(let filePath, let diffSource, _, _, _):
            app.inspector.openTab(.diff(path: filePath, source: diffSource), line: nil)
        case .file(let filePath, let startLine, _):
            let absPath = InspectorPathHelper.absolutePath(for: filePath, projectPath: controller.projectPath)
            app.inspector.openTab(.file(path: absPath), line: startLine)
        case .toolOutput(let itemID, _):
            transcriptScrollTargetMessageID = itemID
            transcriptScrollRevision += 1
        case .transcript(let messageID, _, _):
            transcriptScrollTargetMessageID = messageID
            transcriptScrollRevision += 1
        case .terminal:
            if !app.isTerminalVisible {
                app.toggleTerminal()
            }
        case .browser(let tabID, let urlString, _, _):
            if let existing = app.browser.sessions.tab(id: tabID) {
                if app.browser.poppedOutTabID == existing.id {
                    app.sceneRouter.openBrowserWindow()
                } else {
                    app.inspector.openTab(.browser(id: existing.id), line: nil)
                }
            } else if let url = URL(string: urlString) {
                _ = app.browser.openTab(url: url)
            }
        case .selection:
            break
        }
    }

    private func buildMainContext(for controller: PiSessionController) -> PromptContext? {
        guard let app else { return nil }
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
            switch app.inspector.activeWorkspace.activeTab {
            case .file(let path)?:
                return InspectorPathHelper.relativePath(of: path, from: controller.projectPath)
            case .diff(let path, _)?:
                return path
            case .toolDiff(let itemId, let nestedCallId)?:
                guard let rawPath = app.inspector.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)?.filePath else {
                    return nil
                }
                return InspectorPathHelper.relativePath(of: rawPath, from: controller.projectPath)
            default:
                return nil
            }
        }()
        return PromptContext.sidecarLinked(
            from: SidecarContextSummaryInput(
                projectName: controller.projectName,
                gitBranch: controller.git.branch,
                activeFilePath: activeFile,
                recentTurns: turns
            )
        )
    }

    // MARK: - Migration & Teardown

    func migrate(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        if let threads = threadsByMainKey.removeValue(forKey: oldKey) {
            var existing = threadsByMainKey[newKey] ?? []
            for thread in threads where !existing.contains(where: { $0.id == thread.id }) {
                existing.append(thread)
            }
            threadsByMainKey[newKey] = existing
        }
        if let activeID = activeIDByMainKey.removeValue(forKey: oldKey) {
            activeIDByMainKey[newKey] = activeID
        }
        if let mainID = mainIDByMainKey.removeValue(forKey: oldKey) {
            mainIDByMainKey[newKey] = mainID
        }
        suppressOverlayTransitionRecording = true
        if let overlays = tabOverlaysByMainKey.removeValue(forKey: oldKey) {
            var merged = tabOverlaysByMainKey[newKey] ?? [:]
            for (tabID, state) in overlays {
                merged[tabID] = state
            }
            tabOverlaysByMainKey[newKey] = merged
        }
        suppressOverlayTransitionRecording = false
        if let transitions = tabOverlayTransitionsByMainKey.removeValue(forKey: oldKey) {
            var merged = tabOverlayTransitionsByMainKey[newKey] ?? [:]
            for (tabID, transition) in transitions {
                merged[tabID] = transition
            }
            tabOverlayTransitionsByMainKey[newKey] = merged
        }
        if let seq = sequenceByMainKey.removeValue(forKey: oldKey) {
            sequenceByMainKey[newKey] = max(sequenceByMainKey[newKey] ?? 0, seq)
        }
        store.migrate(from: oldKey, to: newKey)
    }

    /// Evicts idle Sidecar `pi` subprocesses beyond `limit` across background
    /// sessions while preserving every busy (`hasPendingWork`) Sidecar and any
    /// Sidecar currently active in `keepingMainKey`. Persisted session files on
    /// disk remain untouched so reopening a pruned thread seamlessly resumes it.
    func pruneIdleControllers(limit: Int = 3, keepingMainKey activeMainKey: String?) {
        guard controllersByID.count > limit else { return }
        var protectedIDs = Set<UUID>()
        if let activeMainKey {
            if let active = activeIDByMainKey[activeMainKey] { protectedIDs.insert(active) }
            if let main = mainIDByMainKey[activeMainKey] { protectedIDs.insert(main) }
            if let overlays = tabOverlaysByMainKey[activeMainKey] {
                for overlay in overlays.values {
                    protectedIDs.insert(overlay.activeThreadID)
                }
            }
        }
        let ordered = controllersByID.keys.sorted {
            (lastAccessByID[$0] ?? .distantPast) < (lastAccessByID[$1] ?? .distantPast)
        }
        for id in ordered {
            if controllersByID.count <= limit { break }
            if protectedIDs.contains(id) { continue }
            guard let controller = controllersByID[id], !controller.hasPendingWork else { continue }
            controller.stop()
            controllersByID.removeValue(forKey: id)
            lastAccessByID.removeValue(forKey: id)
        }
    }

    func teardownThread(id: UUID, in mainKey: String, deleteFile: Bool) {
        detachThreadFromTabOverlay(id, in: mainKey)
        lastAccessByID.removeValue(forKey: id)
        let matchingThread = threadsByMainKey[mainKey]?.first(where: { $0.id == id })
        if let sidecar = controllersByID.removeValue(forKey: id) {
            let file = sidecar.sessionFile
            let remote = sidecar.remoteTarget
            let isExternalRemote = sidecar.isExternalRemoteWorkspace
            let backend = sidecar.workspaceBackend
            sidecar.stop()
            if deleteFile {
                if isExternalRemote, let remote {
                    Task { _ = try? await backend.deleteRemoteSession(remote.sessionID) }
                } else if let file {
                    store.deleteSidecarFile(at: file)
                }
            }
        } else if deleteFile,
                  let remoteHostID = matchingThread?.remoteHostID,
                  let remoteSessionID = matchingThread?.remoteSidecarSessionID {
            deletePersistedRemoteSidecar(hostID: remoteHostID, sessionID: remoteSessionID)
        }
        if var list = threadsByMainKey[mainKey] {
            list.removeAll { $0.id == id }
            if list.isEmpty {
                threadsByMainKey.removeValue(forKey: mainKey)
            } else {
                threadsByMainKey[mainKey] = list
            }
        }
        if activeIDByMainKey[mainKey] == id {
            activeIDByMainKey[mainKey] = threadsByMainKey[mainKey]?.last?.id
        }
        if mainIDByMainKey[mainKey] == id {
            mainIDByMainKey[mainKey] = threadsByMainKey[mainKey]?.last(where: { $0.anchoredInspectorTabID == nil })?.id
        }
    }

    func teardown(for mainKey: String, deleteBinding: Bool) {
        let threads = threadsByMainKey.removeValue(forKey: mainKey) ?? []
        activeIDByMainKey.removeValue(forKey: mainKey)
        mainIDByMainKey.removeValue(forKey: mainKey)
        suppressOverlayTransitionRecording = true
        tabOverlaysByMainKey.removeValue(forKey: mainKey)
        suppressOverlayTransitionRecording = false
        tabOverlayTransitionsByMainKey.removeValue(forKey: mainKey)
        sequenceByMainKey.removeValue(forKey: mainKey)
        var deletedRemoteIDs = Set<String>()
        for thread in threads {
            if let sidecar = controllersByID.removeValue(forKey: thread.id) {
                let file = sidecar.sessionFile
                let remote = sidecar.remoteTarget
                let isExternalRemote = sidecar.isExternalRemoteWorkspace
                let backend = sidecar.workspaceBackend
                sidecar.stop()
                if deleteBinding {
                    if isExternalRemote, let remote {
                        deletedRemoteIDs.insert(remote.sessionID)
                        Task { _ = try? await backend.deleteRemoteSession(remote.sessionID) }
                    } else if let file {
                        store.deleteSidecarFile(at: file)
                    }
                }
            } else if deleteBinding {
                if let remoteHostID = thread.remoteHostID,
                   let remoteSessionID = thread.remoteSidecarSessionID {
                    deletedRemoteIDs.insert(remoteSessionID)
                    deletePersistedRemoteSidecar(hostID: remoteHostID, sessionID: remoteSessionID)
                } else if let file = thread.sessionFile {
                    store.deleteSidecarFile(at: file)
                }
            }
        }
        if deleteBinding, let removed = store.removeBinding(for: mainKey) {
            if let file = removed.sidecarSessionFile {
                store.deleteSidecarFile(at: file)
            }
            if let remoteHostID = removed.remoteHostID,
               let remoteSessionID = removed.remoteSidecarSessionID,
               !deletedRemoteIDs.contains(remoteSessionID) {
                deletePersistedRemoteSidecar(hostID: remoteHostID, sessionID: remoteSessionID)
            }
        }
    }

    private func deletePersistedRemoteSidecar(hostID: String, sessionID: String) {
        guard let supervisor = app?.remoteHosts.supervisor(for: hostID) else { return }
        Task {
            await supervisor.start()
            if let client = try? await supervisor.makeRestClient() {
                _ = try? await client.deleteSession(sessionID)
            }
        }
    }

    func stopAll() {
        for sidecar in controllersByID.values { sidecar.stop() }
        controllersByID.removeAll()
        lastAccessByID.removeAll()
        threadsByMainKey.removeAll()
        activeIDByMainKey.removeAll()
        mainIDByMainKey.removeAll()
        suppressOverlayTransitionRecording = true
        tabOverlaysByMainKey.removeAll()
        suppressOverlayTransitionRecording = false
        tabOverlayTransitionsByMainKey.removeAll()
        sequenceByMainKey.removeAll()
    }
}
