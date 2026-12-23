//
//  Stage3Tests.swift
//  PiCodeTests
//
//  Host-app unit tests for Stage 3 window shell, scene routing, split-diff
//  negotiation, MenuBarExtra projection, global shortcuts, and native Settings.
//

import AppKit
import SwiftUI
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
        XCTAssertEqual(AppState.minInspectorWidth, 320)
        XCTAssertEqual(AppState.minCenterColumnWidth, 320)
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

    func testChatPaneComposerAndRootSplitRespect320ptMinimumWidth() async throws {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        let longModel = PiModel(json: .object([
            "provider": .string("ark"),
            "id": .string("gpt-6.2-sol-7.5x-ark-agent-plan"),
            "name": .string("gpt-6.2-sol 7.5x · Ark Agent Plan Ultra Long"),
            "reasoning": .bool(true),
            "contextWindow": .number(200_000)
        ]))
        let controller = PiSessionController(
            projectPath: "/tmp/picode-320pt-test",
            sessionFile: nil,
            isSidecar: false,
            installation: HarnessInstallation(
                harnessID: .pi,
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                version: "1.0.4",
                origin: "test"
            ),
            preferences: state.preferences,
            drafts: state.drafts
        )
        controller.configureForPreview(
            sessionName: "Narrow Chat Pane",
            sessionId: "narrow-320",
            connection: .connected,
            model: longModel,
            thinkingLevel: "high"
        )
        XCTAssertNotNil(controller.contextBudgetSnapshot)

        let targetWidth = AppState.minCenterColumnWidth
        let padding = ConversationLayout.responsiveHorizontalPadding(forPaneWidth: targetWidth, isSidecar: false)
        let tier = ComposerLayoutTier.resolve(availableWidth: targetWidth - padding * 2, isSidecar: false)
        let composerHost = NSHostingView(
            rootView: ComposerView(
                state: state,
                controller: controller,
                focusTick: 0,
                role: .main
            )
            .padding(.horizontal, padding)
            .environment(\.composerLayoutTier, tier)
            .frame(width: targetWidth)
        )
        composerHost.frame = NSRect(x: 0, y: 0, width: targetWidth, height: 180)
        composerHost.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(
            composerHost.fittingSize.width,
            targetWidth + 1.0,
            "Main chat Composer must fit cleanly inside the 320pt minimum flex width (got \(composerHost.fittingSize.width))"
        )

        // Verify live RootView split allows dragging the right inspector (including a Sidecar chat tab)
        // past the old 720pt cap until the center chat pane reaches 320pt, without crushing below 320pt.
        let previewState = PreviewFixtures.makeAppState(language: .simplifiedChinese, isInspectorVisible: true)
        previewState.dockSidecarInInspector(focusComposer: false)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1440, height: 760),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let rootHost = NSHostingView(rootView: RootView(state: previewState).frame(minWidth: 900, minHeight: 560))
        window.contentView = rootHost
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        for _ in 0..<6 {
            try? await Task.sleep(for: .milliseconds(60))
        }

        func collectSplitViews(in view: NSView) -> [NSSplitView] {
            var result: [NSSplitView] = []
            if let sv = view as? NSSplitView, sv.isVertical {
                result.append(sv)
            }
            for sub in view.subviews {
                result.append(contentsOf: collectSplitViews(in: sub))
            }
            return result
        }

        let splits = collectSplitViews(in: rootHost)
        XCTAssertFalse(splits.isEmpty, "Expected vertical NSSplitView inside RootView")
        let inspectorSplit = try XCTUnwrap(splits.first(where: { $0.arrangedSubviews.count >= 2 }))
        let dividerIndex = inspectorSplit.arrangedSubviews.count - 2
        // Push the trailing inspector divider all the way left on a 1440pt window with a Sidecar chat tab:
        // inspector must expand beyond 720pt to 1440 - sidebar - 320 (~852pt), leaving 320pt for center chat.
        inspectorSplit.setPosition(0, ofDividerAt: dividerIndex)
        inspectorSplit.layoutSubtreeIfNeeded()
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let inspectorWidth = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        XCTAssertGreaterThan(
            inspectorWidth,
            800,
            "Sidecar chat tab in Inspector must not be capped at 720pt (got \(inspectorWidth))"
        )
        let visibleCenterWidth = previewState.windowWidth - previewState.sidebarWidth - inspectorWidth
        XCTAssertEqual(
            visibleCenterWidth,
            AppState.minCenterColumnWidth,
            accuracy: 2.0,
            "Center chat flex column must narrow to and stop at 320pt (window=\(previewState.windowWidth), sidebar=\(previewState.sidebarWidth), inspector=\(inspectorWidth))"
        )

        // Try shrinking the right inspector down to 320pt (and below): must stop at 320pt minimum.
        let beforeShrink = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        let pos320 = inspectorSplit.bounds.width - AppState.minInspectorWidth
        inspectorSplit.setPosition(pos320, ofDividerAt: dividerIndex)
        inspectorSplit.layoutSubtreeIfNeeded()
        let immediateAt320 = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let settledAt320 = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        inspectorSplit.setPosition(inspectorSplit.bounds.width - 100, ofDividerAt: dividerIndex)
        inspectorSplit.layoutSubtreeIfNeeded()
        let immediateAt100 = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let minInspectorWidth = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        XCTAssertEqual(
            minInspectorWidth,
            AppState.minInspectorWidth,
            accuracy: 2.0,
            "Right Inspector must stop at 320pt minimum width (before=\(beforeShrink), imm320=\(immediateAt320), settled320=\(settledAt320), imm100=\(immediateAt100), final=\(minInspectorWidth), preferred=\(previewState.inspectorPreferredWidth))"
        )

        // Resize to a narrower window (1000pt) and push inspector divider left again:
        // inspector must clamp to 1000 - sidebar - 320 so center chat never crushes below 320pt.
        window.setContentSize(NSSize(width: 1000, height: 760))
        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(60))
        }
        inspectorSplit.setPosition(0, ofDividerAt: dividerIndex)
        inspectorSplit.layoutSubtreeIfNeeded()
        for _ in 0..<4 {
            try? await Task.sleep(for: .milliseconds(50))
        }
        let narrowInspectorWidth = inspectorSplit.arrangedSubviews.last?.frame.width ?? 0
        let narrowVisibleCenterWidth = previewState.windowWidth - previewState.sidebarWidth - narrowInspectorWidth
        XCTAssertGreaterThanOrEqual(
            narrowVisibleCenterWidth,
            AppState.minCenterColumnWidth - 2.0,
            "Narrow window must keep center chat column >= 320pt (window=\(previewState.windowWidth), sidebar=\(previewState.sidebarWidth), inspector=\(narrowInspectorWidth))"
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

        state.openSettings(tab: .plugins)
        XCTAssertEqual(state.settingsTab, .plugins)
        XCTAssertTrue(state.isInspectorVisible, "opening Plugins settings preserves user's inspector toggle")
        XCTAssertTrue(state.isInspectorPresentedInDetail)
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

    func testSplitGeometryUpdatesSkipObservableInvalidationAndSyncMaxWidthCap() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        final class Flag: @unchecked Sendable {
            var triggered = false
        }
        let observationFlag = Flag()
        var syncedCaps: [CGFloat] = []
        state.inspector.onSyncMaxWidthCap = { syncedCaps.append($0) }

        withObservationTracking {
            _ = state.sidebarWidth
            _ = state.windowWidth
            _ = state.inspectorWidth
            _ = state.inspectorPreferredWidth
            _ = state.currentInspectorMaxWidthCap
        } onChange: {
            observationFlag.triggered = true
        }

        state.updateSidebarWidth(310)
        state.updateWindowWidth(1400)
        state.recordMeasuredInspectorWidth(520)

        XCTAssertFalse(
            observationFlag.triggered,
            "Live split/window width updates must stay @ObservationIgnored so dragging dividers never invalidates RootView/InspectorView per pixel"
        )
        XCTAssertEqual(state.sidebarWidth, 310)
        XCTAssertEqual(state.windowWidth, 1400)
        XCTAssertEqual(state.inspectorWidth, 520)
        XCTAssertEqual(state.inspectorPreferredWidth, 520)
        XCTAssertEqual(state.currentInspectorMaxWidthCap, 1400 - 310 - AppState.minCenterColumnWidth)
        XCTAssertEqual(syncedCaps.last, 1400 - 310 - AppState.minCenterColumnWidth)
    }
}
