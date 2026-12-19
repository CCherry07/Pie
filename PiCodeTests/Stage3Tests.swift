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
}
