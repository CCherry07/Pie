//
//  Stage3Tests.swift
//  PiCodeTests
//
//  Host-app unit tests for Stage 3 window shell, scene routing, split-diff
//  negotiation, MenuBarExtra projection, global shortcuts, and native Settings.
//

import AppKit
import XCTest
@testable import Pie

@MainActor
final class Stage3Tests: XCTestCase {
    private func makeIsolatedAppState(
        sceneRouter: AppSceneRouter = AppSceneRouter(windowsProvider: { [] })
    ) -> (state: AppState, cleanup: () -> Void) {
        let suiteName = "app.picode.stage3tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage3-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog, sceneRouter: sceneRouter)

        return (state, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    func testMaxInspectorWidthFormulaExcludesRemovedRailAndCardInset() {
        XCTAssertEqual(
            AppState.maxInspectorWidth(windowWidth: 1000, sidebarVisible: true, sidebarWidth: 268),
            412,
            "1000 - 268 (sidebar) - 320 (minCenter) = 412 with no AppRail or card inset"
        )
        XCTAssertEqual(
            AppState.maxInspectorWidth(windowWidth: 1000, sidebarVisible: false, sidebarWidth: 268),
            680,
            "1000 - 320 (minCenter) = 680 when sidebar is collapsed"
        )
    }

    func testRequestSplitDiffRoomCollapsesSidebarOnNarrowWindowAndBumpsPreferredWidth() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        state.windowWidth = 1000
        state.sidebarWidth = 268
        state.isSidebarVisible = true
        state.inspectorWidth = 420
        let beforeRevision = state.splitDiffExpandRevision

        XCTAssertTrue(state.requestSplitDiffRoom())
        XCTAssertFalse(state.isSidebarVisible, "narrow window collapses sidebar to fit 560pt Split Diff")
        XCTAssertGreaterThanOrEqual(state.inspectorPreferredWidth, AppState.minSplitDiffInspectorWidth)
        XCTAssertGreaterThan(state.splitDiffExpandRevision, beforeRevision)

        // Window too narrow even without sidebar (< 880pt) should fail cleanly without collapsing sidebar.
        state.windowWidth = 820
        state.isSidebarVisible = true
        state.inspectorWidth = 420
        state.inspectorPreferredWidth = 420
        XCTAssertFalse(state.requestSplitDiffRoom())
        XCTAssertTrue(state.isSidebarVisible)
    }

    func testPackagesHidesInspectorWithoutLosingInspectorState() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        state.configureForPreview(
            phase: .ready,
            projects: [],
            expandedProjects: [],
            selectedProjectPath: nil,
            selectedSessionKey: nil,
            controllers: [:]
        )
        state.isInspectorVisible = true
        XCTAssertTrue(state.isInspectorPresentedInDetail)

        state.showPackages()
        XCTAssertTrue(state.isInspectorVisible, "showPackages preserves user's inspector toggle")
        XCTAssertTrue(state.isPackagesVisible)
        XCTAssertFalse(state.isInspectorPresentedInDetail, "detail inspector hides while Packages is shown")

        state.hidePackages()
        XCTAssertFalse(state.isPackagesVisible)
        XCTAssertTrue(state.isInspectorPresentedInDetail, "leaving Packages restores inspector presentation")
    }

    func testPendingComposerFocusConsumesOnce() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        XCTAssertFalse(state.consumePendingComposerFocus())
        state.requestComposerFocus()
        XCTAssertTrue(state.pendingComposerFocus)
        XCTAssertTrue(state.consumePendingComposerFocus())
        XCTAssertFalse(state.pendingComposerFocus)
        XCTAssertFalse(state.consumePendingComposerFocus())
    }

    func testAppSceneRouterRoutesToMainAndSettingsWindowIDs() {
        // Simulate a closed (not visible, not miniaturized) NSWindow retained by AppKit:
        // router must ignore closed windows and invoke SwiftUI openWindow(id:) for both scenes.
        let closedMainWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        closedMainWindow.identifier = NSUserInterfaceItemIdentifier(MainWindowScene.id)

        let router = AppSceneRouter(windowsProvider: { [closedMainWindow] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }

        XCTAssertFalse(router.isMainWindowVisible)
        router.openSettings()
        router.showMainWindow()

        XCTAssertEqual(openedIDs, [SettingsWindowScene.id, MainWindowScene.id])
    }

    func testAppStateMenuBarSummaryDeduplicatesAndPrioritizesActiveSessions() {
        let state = PreviewFixtures.makeAppState(language: .english)
        if let active = state.activeController {
            active.recordAttention(.unreadDone)
        }

        let summary = state.menuBarSummary
        let allKeys = summary.attentionItems.map(\.controllerKey)
            + summary.runningItems.map(\.controllerKey)
            + summary.recentItems.map(\.controllerKey)

        XCTAssertEqual(allKeys.count, Set(allKeys).count, "menuBarSummary must never emit duplicate controller keys")
        XCTAssertEqual(summary.attentionCount, 1, "active controller with unreadDone appears in attentionItems")
        XCTAssertEqual(summary.badgeText, "1")
        XCTAssertFalse(summary.recentItems.isEmpty, "idle indexed sessions fill recentItems")
    }

    func testStartNewChatFromExternalTriggerWhenNotReadyOnlyShowsMainWindow() {
        let router = AppSceneRouter(windowsProvider: { [] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }
        let (state, cleanup) = makeIsolatedAppState(sceneRouter: router)
        defer { cleanup() }

        XCTAssertEqual(state.phase, .starting)
        state.startNewChatFromExternalTrigger()

        XCTAssertEqual(openedIDs, [MainWindowScene.id], "external trigger still reveals main window during .starting")
        XCTAssertFalse(state.pendingComposerFocus, "must not queue composer focus before phase.isReady")
        XCTAssertNil(state.selectedSessionKey, "must not start a broken session before phase.isReady")
    }

    func testGlobalShortcutNamesHaveNoInitialConflictDefault() {
        XCTAssertFalse(
            GlobalShortcutsManager.hasInitialShortcutBindings,
            "global hotkeys must ship unbound (initial: nil) so they never hijack existing user shortcuts"
        )
    }

    func testGlobalShortcutsDispatchRoutesThroughAppState() {
        let router = AppSceneRouter(windowsProvider: { [] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }
        let (state, cleanup) = makeIsolatedAppState(sceneRouter: router)
        defer { cleanup() }

        GlobalShortcutsManager.dispatchToggleMainWindow(state: state)
        GlobalShortcutsManager.dispatchQuickNewChat(state: state)

        XCTAssertEqual(openedIDs, [MainWindowScene.id, MainWindowScene.id])
        XCTAssertFalse(state.pendingComposerFocus, "quickNewChat respects phase.isReady guard")
    }

    func testSettingsTabsIncludeShortcutsInPersonalGroup() {
        XCTAssertTrue(SettingsTab.allCases.contains(.shortcuts))
        XCTAssertEqual(SettingsTab.shortcuts.group, .personal)
        XCTAssertEqual(SettingsTab.shortcuts.systemImage, "command")

        let commands = ShortcutsSettingsView.inAppShortcutCommands
        XCTAssertTrue(commands.contains(.newSession))
        XCTAssertTrue(commands.contains(.focusComposer))
        XCTAssertTrue(commands.contains(.toggleInspector))
        XCTAssertTrue(commands.contains(.toggleSidebar))
        XCTAssertTrue(commands.contains(.toggleTerminal))
        XCTAssertTrue(commands.contains(.openSettings))
        XCTAssertTrue(commands.allSatisfy { $0.shortcutHint != nil })
    }

    // MARK: - Final review regression tests (Important findings #1, #2, #3, #5)

    func testMenuBarSummaryUsesSessionPromptTitleForUnnamedActiveController() {
        let state = PreviewFixtures.makeAppState(language: .english)
        guard let active = state.activeController,
              let firstProject = state.projects.first,
              var firstSession = firstProject.sessions.first else {
            XCTFail("Expected preview fixture project and active controller")
            return
        }

        // Simulate an unnamed live session whose disk SessionRef carries a user prompt preview.
        active.configureForPreview(sessionName: nil)
        active.recordAttention(.needsInput)
        firstSession.name = nil
        firstSession.firstUserMessage = "Fix OAuth redirect race condition"
        let updatedProject = ProjectGroup(
            id: firstProject.id,
            path: firstProject.path,
            name: firstProject.name,
            sessions: [firstSession] + Array(firstProject.sessions.dropFirst()),
            isPinned: firstProject.isPinned,
            trustState: firstProject.trustState,
            workingDirectory: firstProject.workingDirectory,
            addedAt: firstProject.addedAt
        )
        state.configureForPreview(
            phase: .ready,
            projects: [updatedProject] + Array(state.projects.dropFirst()),
            expandedProjects: [firstProject.path],
            selectedProjectPath: firstProject.path,
            selectedSessionKey: firstSession.controllerKey,
            controllers: [firstSession.controllerKey: active]
        )

        let item = state.menuBarSummary.attentionItems.first
        XCTAssertNotNil(item)
        XCTAssertEqual(
            item?.title,
            firstSession.displayName,
            "Unnamed active controller should show session prompt title rather than projectName"
        )
        XCTAssertNotEqual(item?.title, active.projectName)
    }

    func testRequestSplitDiffRoomDoesNotOptimisticallyOverwriteMeasuredInspectorWidth() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        state.windowWidth = 1000
        state.sidebarWidth = 268
        state.isSidebarVisible = true
        state.inspectorWidth = 420

        let rev0 = state.splitDiffExpandRevision
        XCTAssertTrue(state.requestSplitDiffRoom())
        XCTAssertFalse(state.isSidebarVisible)
        XCTAssertEqual(
            state.inspectorWidth,
            420,
            "inspectorWidth must stay measured by geometry rather than optimistically overwritten to 560"
        )
        let rev1 = state.splitDiffExpandRevision
        XCTAssertGreaterThan(rev1, rev0)

        // Calling again while measured inspectorWidth is still < 560 must re-trigger expansion.
        XCTAssertTrue(state.requestSplitDiffRoom())
        XCTAssertGreaterThan(state.splitDiffExpandRevision, rev1)
    }

    func testRecordMeasuredInspectorWidthSyncsPreferredWidthWithoutClobberingSplitDiffExpand() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        // User manually drags inspector to 480pt -> preferred width follows so sidebar toggles don't snap back
        state.recordMeasuredInspectorWidth(480)
        XCTAssertEqual(state.inspectorWidth, 480)
        XCTAssertEqual(state.inspectorPreferredWidth, 480)

        // Requesting Split Diff bumps preferred width to 560pt and guards against intermediate resize frames
        state.windowWidth = 1280
        XCTAssertTrue(state.requestSplitDiffRoom())
        XCTAssertEqual(state.inspectorPreferredWidth, AppState.minSplitDiffInspectorWidth)

        state.recordMeasuredInspectorWidth(495)
        XCTAssertEqual(state.inspectorWidth, 495)
        XCTAssertEqual(
            state.inspectorPreferredWidth,
            AppState.minSplitDiffInspectorWidth,
            "Intermediate resize frames during Split Diff expansion must not clobber requested 560pt target"
        )
    }

    func testAppSceneRouterUnhidesHiddenAppBeforeWindowLookup() {
        var isHidden = true
        var events: [String] = []
        let router = AppSceneRouter(
            windowsProvider: {
                events.append(isHidden ? "lookup-while-hidden" : "lookup-after-unhide")
                return []
            },
            isHiddenProvider: { isHidden },
            unhideHandler: {
                events.append("unhide")
                isHidden = false
            }
        )
        router.registerOpenWindowHandler { id in
            events.append("open:\(id)")
        }

        router.showMainWindow()
        XCTAssertEqual(events, ["unhide", "lookup-after-unhide", "open:\(MainWindowScene.id)"])

        isHidden = true
        events.removeAll()
        router.openSettings()
        XCTAssertEqual(events, ["unhide", "lookup-after-unhide", "open:\(SettingsWindowScene.id)"])
    }

    func testDiffFindShortcutIsScopedToDiffViewFocus() {
        XCTAssertTrue(
            DiffFindShortcutMatcher.shouldHandle(
                charactersIgnoringModifiers: "f",
                modifierFlags: [.command],
                isInsideDiffView: true
            )
        )
        XCTAssertFalse(
            DiffFindShortcutMatcher.shouldHandle(
                charactersIgnoringModifiers: "f",
                modifierFlags: [.command],
                isInsideDiffView: false
            ),
            "⌘F outside DiffReviewView must not hijack find from editor, transcript, or composer"
        )
        XCTAssertFalse(
            DiffFindShortcutMatcher.shouldHandle(
                charactersIgnoringModifiers: "f",
                modifierFlags: [.command, .shift],
                isInsideDiffView: true
            )
        )
    }
}
