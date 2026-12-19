//
//  Stage4Tests.swift
//  PiCodeTests
//
//  Host-app unit tests for Stage 4 universal text annotations, dual routing
//  (Main vs. Sidecar), Sidecar floating/pop-out handoff, controller isolation,
//  AppSceneRouter 3-scene routing, and Liquid Glass selection pill geometry.
//

import AppKit
import SwiftUI
import XCTest
@testable import Pie

@MainActor
final class Stage4Tests: XCTestCase {
    private func makeIsolatedStateWithMainAndSidecar(
        sceneRouter: AppSceneRouter = AppSceneRouter(windowsProvider: { [] })
    ) -> (
        state: AppState,
        main: PiSessionController,
        sidecar: PiSessionController,
        mainKey: String,
        cleanup: () -> Void
    ) {
        let suiteName = "app.picode.stage4tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage4-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog, sceneRouter: sceneRouter)

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "0.42.0",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let projectPath = CanonicalPath.of(tempDir.appendingPathComponent("repo").path)
        try? FileManager.default.createDirectory(atPath: projectPath, withIntermediateDirectories: true)

        let sessionRef = SessionRef(
            id: "stage4-main-1",
            sessionId: "stage4-main-1",
            filePath: nil,
            name: "Stage 4 Test Session",
            cwd: projectPath,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 2,
            firstUserMessage: "Refactor routing layer",
            isPinned: false,
            harnessID: .pi
        )
        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "repo",
            sessions: [sessionRef],
            isPinned: false,
            trustState: .trusted,
            workingDirectory: projectPath,
            addedAt: Date()
        )

        let main = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        main.configureForPreview(sessionName: "Stage 4 Test Session", sessionId: "stage4-main-1", connection: .connected)

        let sidecar = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            sessionDirectory: tempDir.appendingPathComponent("sidecar-sessions").path,
            isSidecar: true,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        sidecar.configureForPreview(sessionName: "Sidecar", sessionId: "stage4-sidecar-1", connection: .connected)

        let mainKey = sessionRef.controllerKey
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: mainKey,
            controllers: [mainKey: main]
        )
        state.registerSidecarControllerForTesting(sidecar, forMainKey: mainKey)

        return (state, main, sidecar, mainKey, {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    // MARK: - AppSceneRouter (3 single-instance scenes)

    func testAppSceneRouterSupportsAllThreeScenesAndExcludesSidecarFromMainLookup() {
        let sidecarWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 420, height: 600),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        sidecarWindow.identifier = NSUserInterfaceItemIdentifier(SidecarWindowScene.id)

        let settingsWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 500, height: 420),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: true
        )
        settingsWindow.identifier = NSUserInterfaceItemIdentifier(SettingsWindowScene.id)

        let router = AppSceneRouter(windowsProvider: { [sidecarWindow, settingsWindow] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }

        XCTAssertNil(router.findMainWindow(), "Sidecar and Settings windows must never be matched as MainWindow")
        XCTAssertFalse(router.isMainWindowVisible)
        XCTAssertFalse(router.isSidecarWindowVisible)

        router.openSidecarWindow()
        router.openSettings()
        router.showMainWindow()

        XCTAssertEqual(openedIDs, [SidecarWindowScene.id, SettingsWindowScene.id, MainWindowScene.id])
    }

    // MARK: - Sidecar Presentation & Zero-Restart Handoff

    func testSidecarPopOutAndDockHandoffPreservesLiveControllerInstance() {
        let router = AppSceneRouter(windowsProvider: { [] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }
        let (state, _, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        let initialID = ObjectIdentifier(sidecar)
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        state.popOutSidecar()
        XCTAssertEqual(state.sidecarPresentation, .poppedOutWindow)
        XCTAssertEqual(openedIDs.last, SidecarWindowScene.id)
        XCTAssertEqual(
            state.activeSidecarController.map(ObjectIdentifier.init),
            initialID,
            "Pop-out must hand off the exact live Sidecar controller without restarting it"
        )

        state.dockSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertEqual(openedIDs.last, MainWindowScene.id)
        XCTAssertEqual(
            state.activeSidecarController.map(ObjectIdentifier.init),
            initialID,
            "Docking back must preserve the same live Sidecar controller"
        )

        state.popOutSidecar()
        state.handleSidecarWindowDidClose()
        XCTAssertEqual(state.sidecarPresentation, .hidden)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)
    }

    func testSidecarToggleAlternatesBetweenExpandedAndMinimizedCapsuleWhileCloseDismisses() {
        let router = AppSceneRouter(windowsProvider: { [] })
        let (state, _, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        let initialID = ObjectIdentifier(sidecar)
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // First ⌥⌘L opens expanded floating panel
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertTrue(state.sidecarPresentation.isExpanded)

        // Second ⌥⌘L collapses into minimized Liquid Glass capsule (preserving live controller)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertTrue(state.sidecarPresentation.isVisible)
        XCTAssertFalse(state.sidecarPresentation.isExpanded)
        XCTAssertTrue(state.sidecarPresentation.isInMainWindowOverlay)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Third ⌥⌘L expands smoothly back from capsule
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Pop-out followed by toggleSidecar collapses to capsule in main window
        state.popOutSidecar()
        XCTAssertEqual(state.sidecarPresentation, .poppedOutWindow)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Explicit close dismisses completely to .hidden
        state.closeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .hidden)
    }

    func testSidecarDockInInspectorTabPreservesControllerAndSyncsTabLifecycle() {
        let router = AppSceneRouter(windowsProvider: { [] })
        let (state, _, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        let initialID = ObjectIdentifier(sidecar)

        // Float -> Dock into right Inspector tab
        state.openSidecar()
        state.dockSidecarInInspector()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar)
        XCTAssertTrue(state.activeInspectorWorkspace.dynamicTabs.contains(.sidecar))
        XCTAssertTrue(state.isActiveSidecarDisplayedOnScreen)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Switching to another inspector tab marks Sidecar not displayed on screen; openSidecar reveals it again
        state.openInspectorTab(.changes, line: nil)
        XCTAssertFalse(state.isActiveSidecarDisplayedOnScreen)
        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar)
        XCTAssertTrue(state.isActiveSidecarDisplayedOnScreen)

        // Detaching back to floating panel removes the Inspector .sidecar tab without restarting Sidecar
        state.dockSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertFalse(state.activeInspectorWorkspace.openTabs.contains(.sidecar))
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Docking into right tab then minimizing removes the .sidecar tab and enters capsule
        state.dockSidecarInInspector()
        state.minimizeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertFalse(state.activeInspectorWorkspace.openTabs.contains(.sidecar))

        // Docking into right tab then closing the dynamic tab directly sets presentation to .hidden
        state.dockSidecarInInspector()
        state.closeInspectorTab(.sidecar)
        XCTAssertEqual(state.sidecarPresentation, .hidden)
        XCTAssertFalse(state.activeInspectorWorkspace.openTabs.contains(.sidecar))
    }

    func testInspectorDynamicTabsReorderAndBulkCloseSyncSidecarPresentation() {
        let (state, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let tabA = InspectorTab.diff(path: "Sources/A.swift", source: .workingTree)
        let tabB = InspectorTab.diff(path: "Sources/B.swift", source: .workingTree)
        let tabC = InspectorTab.diff(path: "Sources/C.swift", source: .workingTree)

        state.openInspectorTab(tabA, line: nil)
        state.dockSidecarInInspector()
        state.openInspectorTab(tabB, line: nil)
        state.openInspectorTab(tabC, line: nil)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, .sidecar, tabB, tabC])

        // Reorder: move .sidecar to end (after tabC)
        state.moveInspectorTab(.sidecar, to: tabC)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, tabB, tabC, .sidecar])
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)

        // Close tabs to the right of tabB -> closes tabC and .sidecar, resetting Sidecar presentation to .hidden
        state.closeInspectorTabsToRight(of: tabB)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, tabB])
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // Re-dock Sidecar, then Close Others keeping .sidecar -> removes tabA and tabB while keeping Sidecar live
        state.dockSidecarInInspector()
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, tabB, .sidecar])
        state.closeOtherInspectorTabs(except: .sidecar)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [.sidecar])
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)

        // Close All Tabs -> clears all dynamic tabs and hides Sidecar cleanly
        state.openInspectorTab(tabA, line: nil)
        state.closeAllDynamicInspectorTabs()
        XCTAssertTrue(state.activeInspectorWorkspace.dynamicTabs.isEmpty)
        XCTAssertEqual(state.sidecarPresentation, .hidden)
    }

    func testSidecarMinimizedCapsuleTracksAttentionAndExpandsOnSendSelection() async {
        let (state, main, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        state.minimizeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertEqual(state.activeSidecarPillStatus, .idle)

        // Unread reply arriving while minimized lights up capsule status
        sidecar.recordAttention(.unreadDone)
        XCTAssertEqual(state.activeSidecarPillStatus, .replyReady)

        // Pending annotation count reflects main controller pool
        main.addAnnotation(
            source: .file(filePath: "PiCode/App/AppState.swift", startLine: 10, endLine: 12),
            quote: "let x = 1",
            body: "Check"
        )
        XCTAssertEqual(state.activePendingAnnotationCount, 1)

        // Sending a selection to Sidecar expands from capsule and marks attention read
        let snapshot = TextSelectionSnapshot(
            source: .terminal(workingDirectory: "/tmp/repo"),
            selectedText: "exit status 1",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(snapshot, note: nil, to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertEqual(state.activeSidecarPillStatus, .idle)
    }

    func testSidecarPillSnapshotReflectsLiveRunningToolStreamingReplyAndQuickActions() {
        let (state, main, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        state.minimizeSidecar()

        // 1. Live running tool call -> capsule shows tool name, file basename, and Stop action
        var runningTool = TranscriptItem(id: "tool-run-1", kind: .toolCall, text: "", isStreaming: true, timestamp: Date())
        runningTool.toolName = "read"
        runningTool.toolStatus = .running
        runningTool.toolArguments = .object(["path": .string("/tmp/repo/PiCode/App/AppState.swift")])
        sidecar.configureForPreview(
            sessionName: "Sidecar",
            sessionId: "stage4-sidecar-1",
            connection: .connected,
            runtime: .working,
            items: [runningTool],
            isStreaming: true
        )

        let toolSnap = state.activeSidecarPillSnapshot
        XCTAssertEqual(toolSnap.status, .thinking)
        XCTAssertEqual(toolSnap.activity, .tool(name: "read", detail: "AppState.swift"))
        XCTAssertTrue(toolSnap.canStop, "Running Sidecar enables Stop quick action on capsule")
        XCTAssertFalse(toolSnap.canSendConclusionToMain, "Cannot send conclusion while still running")

        // 2. Live streaming assistant text (tool finished) -> capsule previews live reply text
        var doneTool = runningTool
        doneTool.toolStatus = .success
        doneTool.isStreaming = false
        let streamingReply = TranscriptItem(
            id: "assistant-stream-1",
            kind: .assistant,
            text: "## Root Cause\nThe offset wasn't clamped during resize.",
            isStreaming: true,
            timestamp: Date()
        )
        sidecar.configureForPreview(
            sessionName: "Sidecar",
            sessionId: "stage4-sidecar-1",
            connection: .connected,
            runtime: .working,
            items: [doneTool, streamingReply],
            isStreaming: true
        )

        let streamSnap = state.activeSidecarPillSnapshot
        XCTAssertEqual(streamSnap.status, .thinking)
        XCTAssertEqual(streamSnap.activity, .streamingReply(preview: "Root Cause"))
        XCTAssertTrue(streamSnap.canStop)

        // 3. Completed reply while minimized -> shows reply preview, enables Send-to-Main, and sending clears unread
        var finishedReply = streamingReply
        finishedReply.isStreaming = false
        sidecar.configureForPreview(
            sessionName: "Sidecar",
            sessionId: "stage4-sidecar-1",
            connection: .connected,
            runtime: .idle,
            items: [doneTool, finishedReply],
            isStreaming: false
        )
        sidecar.recordAttention(.unreadDone)

        let readySnap = state.activeSidecarPillSnapshot
        XCTAssertEqual(readySnap.status, .replyReady)
        XCTAssertEqual(readySnap.replyPreview, "Root Cause")
        XCTAssertFalse(readySnap.canStop)
        XCTAssertTrue(readySnap.canSendConclusionToMain)

        // Sending conclusion directly from capsule inserts into Main composer and clears Sidecar unread state
        state.sendSidecarConclusionToMain()
        XCTAssertTrue(main.composerPrefill?.contains("Root Cause") == true)
        XCTAssertEqual(state.activeSidecarPillSnapshot.status, .idle, "Sending conclusion from capsule clears unread badge")
    }

    func testSidecarClampedOffsetKeepsDraggableCapsuleInsideWindowBounds() {
        let container = CGSize(width: 900, height: 600)
        let pillSize = CGSize(width: 160, height: 36)

        // Dragging past bottom-right clamps cleanly to (0, 0)
        let pastBottomRight = SidecarFloatingPanelView.clampedOffset(
            baseOffset: .zero,
            extraTranslation: CGSize(width: 120, height: 80),
            itemSize: pillSize,
            in: container,
            edgeInset: 14
        )
        XCTAssertEqual(pastBottomRight, .zero)

        // Dragging past top-left clamps to exact negative inset ceiling
        let pastTopLeft = SidecarFloatingPanelView.clampedOffset(
            baseOffset: .zero,
            extraTranslation: CGSize(width: -2000, height: -2000),
            itemSize: pillSize,
            in: container,
            edgeInset: 14
        )
        XCTAssertEqual(pastTopLeft.width, -(900 - 160 - 28), accuracy: 0.5)
        XCTAssertEqual(pastTopLeft.height, -(600 - 36 - 28), accuracy: 0.5)

        // Valid intermediate drag preserves exact translation
        let middle = SidecarFloatingPanelView.clampedOffset(
            baseOffset: CGSize(width: -100, height: -50),
            extraTranslation: CGSize(width: -40, height: -20),
            itemSize: pillSize,
            in: container,
            edgeInset: 14
        )
        XCTAssertEqual(middle, CGSize(width: -140, height: -70))
    }

    func testSidecarCapsuleContainmentRejectsOutsideAndRoundedCornerGaps() {
        let rect = CGRect(x: 0, y: 0, width: 160, height: 36)

        // Center and inner straight span are inside
        XCTAssertTrue(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: 80, y: 18), in: rect))
        XCTAssertTrue(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: 18, y: 18), in: rect))
        XCTAssertTrue(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: 142, y: 18), in: rect))

        // Points outside the rounded end-cap corners (inside bounding box, outside capsule arc) are rejected
        XCTAssertFalse(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: 1, y: 1), in: rect))
        XCTAssertFalse(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: 159, y: 35), in: rect))

        // Points completely outside the rect are rejected
        XCTAssertFalse(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: -10, y: 18), in: rect))
        XCTAssertFalse(SidecarFloatingPanelView.isPointInsideCapsule(CGPoint(x: 80, y: 50), in: rect))
    }

    func testMaxWidthHuggingLayoutHugsShortContentWithoutExpandingToMaxWidth() {
        let shortHost = NSHostingView(
            rootView: MaxWidthHuggingLayout(maxWidth: 340) {
                Text("Sidecar")
                    .padding(.horizontal, 12)
                    .frame(height: 36)
            }
        )
        shortHost.layoutSubtreeIfNeeded()
        XCTAssertLessThan(
            shortHost.fittingSize.width,
            150,
            "Idle capsule must hug its text content tightly rather than expanding to maxWidth (340)"
        )
        XCTAssertEqual(shortHost.fittingSize.height, 36, accuracy: 1.0)

        let longHost = NSHostingView(
            rootView: MaxWidthHuggingLayout(maxWidth: 340) {
                Text(String(repeating: "Long preview text ", count: 20))
                    .lineLimit(1)
                    .padding(.horizontal, 12)
                    .frame(height: 36)
            }
        )
        longHost.layoutSubtreeIfNeeded()
        XCTAssertLessThanOrEqual(
            longHost.fittingSize.width,
            340.5,
            "Long capsule preview must stay capped at maxWidth"
        )
    }

    func testElasticLayoutTiersAndResponsiveGuttersAdaptAcrossNarrowAndWidePanes() {
        // Sidecar and narrow split panes tighten gutters smoothly
        XCTAssertEqual(ConversationLayout.responsiveHorizontalPadding(forPaneWidth: 360, isSidecar: true), 10)
        XCTAssertEqual(ConversationLayout.responsiveHorizontalPadding(forPaneWidth: 430, isSidecar: true), 12)
        XCTAssertEqual(ConversationLayout.responsiveHorizontalPadding(forPaneWidth: 480, isSidecar: false), 12)
        XCTAssertEqual(ConversationLayout.responsiveHorizontalPadding(forPaneWidth: 760, isSidecar: false), ConversationLayout.horizontalPadding)

        // Composer density tiers adapt to container width
        XCTAssertEqual(ComposerLayoutTier.resolve(availableWidth: 340, isSidecar: true), .tight)
        XCTAssertEqual(ComposerLayoutTier.resolve(availableWidth: 406, isSidecar: true), .compact)
        XCTAssertEqual(ComposerLayoutTier.resolve(availableWidth: 580, isSidecar: true), .regular)
        XCTAssertEqual(ComposerLayoutTier.resolve(availableWidth: 680, isSidecar: false), .regular)
    }

    func testSidecarComposerWithVeryLongModelNameFitsStrictlyWithinNarrowPanel() {
        let (state, _, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let longModel = PiModel(json: .object([
            "provider": .string("ark"),
            "id": .string("gpt-6.2-sol-7.5x-ark-agent-plan"),
            "name": .string("gpt-6.2-sol 7.5x · Ark Agent Plan Ultra Long"),
            "reasoning": .bool(true),
            "contextWindow": .number(200_000)
        ]))
        sidecar.configureForPreview(
            sessionName: "Sidecar",
            sessionId: "stage4-sidecar-1",
            connection: .connected,
            model: longModel,
            thinkingLevel: "high"
        )

        for targetWidth in [CGFloat(360), CGFloat(430)] {
            let padding = ConversationLayout.responsiveHorizontalPadding(forPaneWidth: targetWidth, isSidecar: true)
            let tier = ComposerLayoutTier.resolve(availableWidth: targetWidth - padding * 2, isSidecar: true)
            let host = NSHostingView(
                rootView: ComposerView(
                    state: state,
                    controller: sidecar,
                    focusTick: 0,
                    role: .sidecar
                )
                .padding(.horizontal, padding)
                .environment(\.composerLayoutTier, tier)
                .frame(width: targetWidth)
            )
            host.frame = NSRect(x: 0, y: 0, width: targetWidth, height: 180)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(
                host.fittingSize.width,
                targetWidth + 1.0,
                "Composer must never overflow a \(Int(targetWidth))pt Sidecar panel even with a long model name"
            )
        }
    }

    func testSidecarSessionViewLiveWindowResizeDoesNotCrashOrRecurse() {
        let (state, _, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 430, height: 560),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(
            rootView: SessionView(
                state: state,
                controller: sidecar,
                composerFocusTick: 0,
                role: .sidecar
            )
        )
        window.contentView = host
        window.layoutIfNeeded()

        // Resize across tight, compact, and regular breakpoints inside a live NSWindow
        for width in [CGFloat(360), CGFloat(430), CGFloat(580)] {
            window.setContentSize(NSSize(width: width, height: 520))
            window.layoutIfNeeded()
            XCTAssertLessThanOrEqual(host.frame.width, width + 1.0)
        }
        window.contentView = nil
    }

    // MARK: - Dual-Controller Isolation

    func testDualControllerDraftKeysAndComposerInsertionAreIsolated() {
        let (_, main, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        XCTAssertFalse(main.isSidecar)
        XCTAssertTrue(sidecar.isSidecar)
        XCTAssertNotEqual(main.draftKey, sidecar.draftKey, "Sidecar draft key must be namespaced away from Main")

        _ = main.appendBlockToComposerDraft("Main draft block")
        XCTAssertEqual(main.composerPrefill, "Main draft block")
        XCTAssertNil(sidecar.composerPrefill, "Writing to Main composer must not leak into Sidecar")

        _ = sidecar.appendBlockToComposerDraft("Sidecar draft block")
        XCTAssertEqual(sidecar.composerPrefill, "Sidecar draft block")
        XCTAssertEqual(main.composerPrefill, "Main draft block", "Writing to Sidecar composer must not leak into Main")
    }

    // MARK: - Global Pending Annotation Pool & Dual Routing + Undo

    func testGlobalAnnotationPoolRoutesToSidecarAndUndoesCleanly() async {
        let (state, main, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        main.addAnnotation(
            source: .file(filePath: "PiCode/App/AppState.swift", startLine: 40, endLine: 48),
            quote: "func openSidecar()",
            body: "Verify focus restore behavior"
        )
        main.addAnnotation(
            source: .terminal(workingDirectory: "/tmp/repo"),
            quote: "fatal error: unexpectedly found nil",
            body: "Explain root cause"
        )
        XCTAssertEqual(main.reviewAnnotations.count, 2)

        let routedCount = await state.routePendingAnnotations(to: .sidecar, from: main)
        XCTAssertEqual(routedCount, 2)
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertTrue(main.reviewAnnotations.isEmpty, "Consuming pool clears pending annotations")
        XCTAssertNotNil(sidecar.composerPrefill)
        XCTAssertTrue(sidecar.composerPrefill?.contains("PiCode/App/AppState.swift") == true)
        XCTAssertTrue(sidecar.composerPrefill?.contains("Explain root cause") == true)
        XCTAssertNil(main.composerPrefill, "Routing to Sidecar must not touch Main composer")

        main.undoLastConsumedAnnotations()
        XCTAssertEqual(main.reviewAnnotations.count, 2, "Undo must restore consumed annotations to pool")
        XCTAssertNil(sidecar.composerPrefill, "Undo must revert Sidecar composer prefill")
    }

    func testSendSelectionQuotesDirectlyToSidecarOrMain() async {
        let (state, main, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let snapshot = TextSelectionSnapshot(
            source: .toolOutput(itemID: "tool-1", toolName: "bash"),
            selectedText: "xcodebuild: error: scheme not found",
            screenRect: .zero,
            windowNumber: 0
        )

        await state.sendSelection(snapshot, note: "Why did this happen?", to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertTrue(sidecar.composerPrefill?.contains("bash") == true)
        XCTAssertTrue(sidecar.composerPrefill?.contains("Why did this happen?") == true)
        XCTAssertNil(main.composerPrefill)

        await state.sendSelection(snapshot, note: "Fix in build script", to: .main)
        XCTAssertTrue(main.composerPrefill?.contains("Fix in build script") == true)
    }

    func testSendSidecarConclusionToMainInsertsFormattedReply() {
        let (state, main, sidecar, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let replyItem = TranscriptItem(
            id: "sidecar-reply-1",
            kind: .assistant,
            text: "Use `SidecarWindowScene.id` in `AppSceneRouter` so `findMainWindow()` ignores it.",
            isStreaming: false,
            timestamp: Date()
        )
        sidecar.configureForPreview(
            sessionName: "Sidecar",
            sessionId: "stage4-sidecar-1",
            connection: .connected,
            items: [replyItem]
        )

        state.sendSidecarConclusionToMain()
        XCTAssertNotNil(main.composerPrefill)
        XCTAssertTrue(main.composerPrefill?.contains("SidecarWindowScene.id") == true)
    }

    // MARK: - Selection Action Panel Geometry & Accessibility

    func testSelectionActionPanelFrameFlipsBelowNearTopAndClampsHorizontally() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let panelSize = CGSize(width: 240, height: 34)

        // Plenty of room above -> place above anchor
        let midAnchor = NSRect(x: 600, y: 400, width: 120, height: 20)
        let aboveFrame = SelectionActionPanelController.panelFrame(
            relativeTo: midAnchor,
            visibleScreenFrame: screen,
            panelSize: panelSize
        )
        XCTAssertEqual(aboveFrame.minY, midAnchor.maxY + SelectionActionPanelController.anchorGap)
        XCTAssertEqual(aboveFrame.midX, midAnchor.midX, accuracy: 0.5)

        // Near top edge -> flip below anchor
        let topAnchor = NSRect(x: 600, y: 875, width: 120, height: 20)
        let belowFrame = SelectionActionPanelController.panelFrame(
            relativeTo: topAnchor,
            visibleScreenFrame: screen,
            panelSize: panelSize
        )
        XCTAssertEqual(
            belowFrame.maxY,
            topAnchor.minY - SelectionActionPanelController.anchorGap,
            accuracy: 0.5
        )

        // Near left edge -> clamp inside screen with margin
        let leftAnchor = NSRect(x: 4, y: 400, width: 20, height: 20)
        let clampedFrame = SelectionActionPanelController.panelFrame(
            relativeTo: leftAnchor,
            visibleScreenFrame: screen,
            panelSize: panelSize
        )
        XCTAssertGreaterThanOrEqual(clampedFrame.minX, screen.minX + 6)
    }

    func testSelectionActionPanelRespectsReduceTransparency() {
        XCTAssertTrue(SelectionActionPanelController.usesGlassEffect(reduceTransparency: false))
        XCTAssertFalse(SelectionActionPanelController.usesGlassEffect(reduceTransparency: true))
        XCTAssertEqual(SelectionActionPanelController.backdropKind(reduceTransparency: false), .glass)
        XCTAssertEqual(SelectionActionPanelController.backdropKind(reduceTransparency: true), .solidFallback)
    }

    // MARK: - Editable Responder Exclusion & Shortcuts Discovery

    func testAnnotationSurfaceRegistryExcludesEditableRespondersOnly() {
        let editableTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        editableTextView.isEditable = true
        XCTAssertTrue(AnnotationSurfaceRegistry.isExcludedEditableResponder(editableTextView))

        let readOnlyTextView = NSTextView(frame: NSRect(x: 0, y: 0, width: 100, height: 40))
        readOnlyTextView.isEditable = false
        XCTAssertFalse(AnnotationSurfaceRegistry.isExcludedEditableResponder(readOnlyTextView))

        let editableField = NSTextField(frame: NSRect(x: 0, y: 0, width: 120, height: 24))
        editableField.isEditable = true
        XCTAssertTrue(AnnotationSurfaceRegistry.isExcludedEditableResponder(editableField))

        let plainView = NSView(frame: NSRect(x: 0, y: 0, width: 100, height: 100))
        XCTAssertFalse(AnnotationSurfaceRegistry.isExcludedEditableResponder(plainView))
    }

    func testShortcutsSettingsIncludesStage4SidecarShortcuts() {
        let commands = ShortcutsSettingsView.inAppShortcutCommands
        XCTAssertTrue(commands.contains(.toggleSidecar))
        XCTAssertTrue(commands.contains(.askSidecar))
        XCTAssertEqual(PaletteCommand.toggleSidecar.shortcutHint, "⌥⌘L")
        XCTAssertEqual(PaletteCommand.askSidecar.shortcutHint, "⇧⌘L")
    }
}
