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
        sidecarID: UUID,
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

        let sidecarDir = tempDir.appendingPathComponent("sidecar-sessions").path
        let initialSidecarID = UUID()
        let sidecar = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            sessionDirectory: sidecarDir,
            isSidecar: true,
            sidecarThreadID: initialSidecarID,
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
        state.sidecarControllerFactoryForTesting = { _, threadID in
            let next = PiSessionController(
                projectPath: projectPath,
                sessionFile: nil,
                sessionDirectory: sidecarDir,
                isSidecar: true,
                sidecarThreadID: threadID,
                installation: installation,
                preferences: preferences,
                drafts: drafts,
                harness: .descriptor(for: .pi)
            )
            next.configureForPreview(
                sessionName: nil,
                sessionId: "stage4-sidecar-\(threadID.uuidString.prefix(8))",
                connection: .connected
            )
            return next
        }
        state.registerSidecarControllerForTesting(sidecar, forMainKey: mainKey, threadID: initialSidecarID)

        return (state, main, sidecar, initialSidecarID, mainKey, {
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
        let (state, _, sidecar, sidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        let initialID = ObjectIdentifier(sidecar)
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // Default Sidecar presentation is right-inspector dynamic tab
        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar(id: sidecarID))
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
            "Floating back inside main window must preserve the same live Sidecar controller"
        )

        state.popOutSidecar()
        state.handleSidecarWindowDidClose()
        XCTAssertEqual(state.sidecarPresentation, .hidden)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)
    }

    func testSidecarToggleAlternatesBetweenExpandedAndMinimizedCapsuleWhileCloseDismisses() {
        let router = AppSceneRouter(windowsProvider: { [] })
        let (state, _, sidecar, sidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        let initialID = ObjectIdentifier(sidecar)
        let sidecarTab = InspectorTab.sidecar(id: sidecarID)
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // First ⌥⌘L opens default right-inspector Sidecar tab
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, sidecarTab)
        XCTAssertTrue(state.sidecarPresentation.isExpanded)

        // Second ⌥⌘L collapses into minimized Liquid Glass capsule (preserving live controller)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertTrue(state.sidecarPresentation.isVisible)
        XCTAssertFalse(state.sidecarPresentation.isExpanded)
        XCTAssertTrue(state.sidecarPresentation.isInMainWindowOverlay)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Third ⌥⌘L expands smoothly back into the right-inspector tab
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, sidecarTab)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Explicit floating mode -> minimize -> toggle restores floating panel
        state.dockSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Pop-out followed by toggleSidecar collapses to capsule in main window
        state.popOutSidecar()
        XCTAssertEqual(state.sidecarPresentation, .poppedOutWindow)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Explicit close dismisses completely to .hidden and resets default to .inspectorTab
        state.closeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .hidden)
        XCTAssertEqual(state.lastExpandedSidecarPresentation, .inspectorTab)
    }

    func testSidecarDockInInspectorTabPreservesControllerAndSyncsTabLifecycle() {
        let router = AppSceneRouter(windowsProvider: { [] })
        let (state, _, sidecar, sidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        let initialID = ObjectIdentifier(sidecar)
        let sidecarTab = InspectorTab.sidecar(id: sidecarID)

        // Float -> Dock into right Inspector tab
        state.openSidecar()
        state.dockSidecarInInspector()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, sidecarTab)
        XCTAssertTrue(state.activeInspectorWorkspace.dynamicTabs.contains(sidecarTab))
        XCTAssertTrue(state.isActiveSidecarDisplayedOnScreen)
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Switching to another inspector tab marks Sidecar not displayed on screen; openSidecar reveals it again
        state.openInspectorTab(.changes, line: nil)
        XCTAssertFalse(state.isActiveSidecarDisplayedOnScreen)
        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, sidecarTab)
        XCTAssertTrue(state.isActiveSidecarDisplayedOnScreen)

        // Detaching back to floating panel removes the Inspector .sidecar tab without restarting Sidecar
        state.dockSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        XCTAssertFalse(state.activeInspectorWorkspace.openTabs.contains(sidecarTab))
        XCTAssertEqual(state.activeSidecarController.map(ObjectIdentifier.init), initialID)

        // Docking into right tab then minimizing removes the .sidecar tab and enters capsule
        state.dockSidecarInInspector()
        state.minimizeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertFalse(state.activeInspectorWorkspace.openTabs.contains(sidecarTab))

        // Docking into right tab then closing the dynamic tab directly tears down that thread and sets presentation to .hidden
        state.dockSidecarInInspector()
        state.closeInspectorTab(sidecarTab)
        XCTAssertEqual(state.sidecarPresentation, .hidden)
        XCTAssertFalse(state.activeInspectorWorkspace.openTabs.contains(sidecarTab))
        XCTAssertTrue(state.activeSidecarThreads.isEmpty)
    }

    func testInspectorDynamicTabsReorderAndBulkCloseSyncSidecarPresentation() async {
        let (state, _, _, sidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let tabA = InspectorTab.diff(path: "Sources/A.swift", source: .workingTree)
        let tabB = InspectorTab.diff(path: "Sources/B.swift", source: .workingTree)
        let tabC = InspectorTab.diff(path: "Sources/C.swift", source: .workingTree)
        let sidecarTab = InspectorTab.sidecar(id: sidecarID)

        state.openInspectorTab(tabA, line: nil)
        state.dockSidecarInInspector()
        state.openInspectorTab(tabB, line: nil)
        state.openInspectorTab(tabC, line: nil)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, sidecarTab, tabB, tabC])

        // Reorder: move .sidecar to end (after tabC)
        state.moveInspectorTab(sidecarTab, to: tabC)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, tabB, tabC, sidecarTab])
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)

        // Close tabs to the right of tabB -> closes tabC and .sidecar, resetting Sidecar presentation to .hidden
        state.closeInspectorTabsToRight(of: tabB)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, tabB])
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // Start a fresh Sidecar thread in Inspector, then Close Others keeping it -> removes tabA and tabB while keeping Sidecar live
        let secondController = await state.startNewSidecarThread(preferredPresentation: .inspectorTab)
        XCTAssertNotNil(secondController)
        guard let secondID = state.activeSidecarID else {
            XCTFail("Expected second Sidecar thread ID")
            return
        }
        let secondTab = InspectorTab.sidecar(id: secondID)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tabA, tabB, secondTab])
        state.closeOtherInspectorTabs(except: secondTab)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [secondTab])
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)

        // Close All Tabs -> clears all dynamic tabs and hides Sidecar cleanly
        state.openInspectorTab(tabA, line: nil)
        state.closeAllDynamicInspectorTabs()
        XCTAssertTrue(state.activeInspectorWorkspace.dynamicTabs.isEmpty)
        XCTAssertEqual(state.sidecarPresentation, .hidden)
    }

    func testMultipleSidecarTriggersAddParallelInspectorTabsWithoutReusingExistingThread() async {
        let (state, _, initialSidecar, initialSidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        // Configure tab-originated triggers to also open as fixed right-inspector tabs for this parallel-tab test
        state.preferences.sidecarTabDefaultPresentation = .inspectorTab

        // Seed draft on thread 1 and dock it in the right Inspector
        _ = initialSidecar.appendBlockToComposerDraft("Thread 1 original draft")
        state.dockSidecarInInspector()
        let tab1 = InspectorTab.sidecar(id: initialSidecarID)
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tab1])

        // Trigger 1: file selection -> must create a NEW thread & open a 2nd Inspector tab instead of reusing thread 1
        let fileSnap = TextSelectionSnapshot(
            source: .file(filePath: "PiCode/App/AppState.swift", startLine: 88, endLine: 95),
            selectedText: "func startNewSidecarThread()",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(fileSnap, note: "Explain thread creation", to: .sidecar)

        XCTAssertEqual(state.sidecarPresentation, .inspectorTab, "New trigger should follow docked Inspector tab mode")
        XCTAssertEqual(state.activeSidecarThreads.count, 2, "Trigger must add a new Sidecar thread instead of reusing")
        guard let id2 = state.activeSidecarID, let sidecar2 = state.activeSidecarController else {
            XCTFail("Expected newly created 2nd Sidecar thread")
            return
        }
        let tab2 = InspectorTab.sidecar(id: id2)
        XCTAssertNotEqual(id2, initialSidecarID)
        XCTAssertNotEqual(ObjectIdentifier(sidecar2), ObjectIdentifier(initialSidecar))
        XCTAssertNotEqual(sidecar2.draftKey, initialSidecar.draftKey, "Parallel unsaved Sidecar threads must have isolated draft keys")
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tab1, tab2])
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, tab2)
        XCTAssertEqual(state.sidecarTitle(for: id2), "AppState.swift:88")
        XCTAssertEqual(initialSidecar.composerPrefill, "Thread 1 original draft", "Thread 1 draft must remain untouched")
        XCTAssertEqual(sidecar2.composerContexts.count, 1)
        XCTAssertEqual(sidecar2.composerContexts.first?.kind, .quote)
        XCTAssertTrue(sidecar2.composerContexts.first?.content.contains("func startNewSidecarThread()") == true)
        XCTAssertEqual(sidecar2.composerPrefill, "Explain thread creation")

        // Trigger 2: tool output selection -> adds a 3rd parallel Sidecar tab
        let toolSnap = TextSelectionSnapshot(
            source: .toolOutput(itemID: "tool-9", toolName: "bash"),
            selectedText: "swiftc error",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(toolSnap, note: nil, to: .sidecar)
        XCTAssertEqual(state.activeSidecarThreads.count, 3)
        guard let id3 = state.activeSidecarID, let sidecar3 = state.activeSidecarController else {
            XCTFail("Expected newly created 3rd Sidecar thread")
            return
        }
        let tab3 = InspectorTab.sidecar(id: id3)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tab1, tab2, tab3])
        XCTAssertEqual(state.sidecarTitle(for: id3), "bash")
        XCTAssertNotEqual(sidecar3.draftKey, sidecar2.draftKey)

        // Closing middle Sidecar tab removes only thread 2; threads 1 & 3 stay open and presentation remains .inspectorTab
        state.closeInspectorTab(tab2)
        XCTAssertEqual(state.activeSidecarThreads.count, 2)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tab1, tab3])
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)

        // Toggling Sidecar (⌥⌘L) collapses without spawning a 4th thread, then restores both tabs cleanly
        state.openInspectorTab(tab3, line: nil)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertEqual(state.activeSidecarThreads.count, 2)
        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [tab1, tab3])
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, tab3)
    }

    func testSidecarMinimizedCapsuleTracksAttentionAndExpandsOnSendSelection() async {
        let (state, main, sidecar, initialSidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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

        // Sending a selection to Sidecar spawns a new Sidecar thread as a right-inspector tab (default)
        let snapshot = TextSelectionSnapshot(
            source: .terminal(workingDirectory: "/tmp/repo"),
            selectedText: "exit status 1",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(snapshot, note: nil, to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeSidecarThreads.count, 2)
        XCTAssertNotEqual(state.activeSidecarID, initialSidecarID)
        XCTAssertEqual(state.activeSidecarPillStatus, .idle)
    }

    func testSidecarPillSnapshotReflectsLiveRunningToolStreamingReplyAndQuickActions() {
        let (state, main, sidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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

        // Sending conclusion directly from capsule attaches context chip to Main composer and clears Sidecar unread state
        state.sendSidecarConclusionToMain()
        XCTAssertEqual(main.composerContexts.count, 1)
        XCTAssertEqual(main.composerContexts.first?.kind, .sidecarConclusion)
        XCTAssertTrue(main.composerContexts.first?.content.contains("Root Cause") == true)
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
        let (state, _, sidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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
        let (state, _, sidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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
        let (_, main, sidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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
        let (state, main, initialSidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab, "Sidecar opens as a right-inspector tab by default")
        XCTAssertEqual(state.activeSidecarThreads.count, 2, "Routing annotations creates a new Sidecar thread")
        guard let routedID = state.activeSidecarID, let routedSidecar = state.activeSidecarController else {
            XCTFail("Expected newly spawned Sidecar controller")
            return
        }
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar(id: routedID))
        XCTAssertNotEqual(ObjectIdentifier(routedSidecar), ObjectIdentifier(initialSidecar))
        XCTAssertNil(initialSidecar.composerPrefill, "Existing Sidecar thread must not be overwritten")
        XCTAssertTrue(initialSidecar.composerContexts.isEmpty, "Existing Sidecar thread must not receive routed annotations")
        XCTAssertTrue(main.reviewAnnotations.isEmpty, "Consuming pool clears pending annotations")
        XCTAssertEqual(routedSidecar.composerContexts.count, 1)
        XCTAssertEqual(routedSidecar.composerContexts.first?.kind, .annotations)
        XCTAssertEqual(routedSidecar.composerContexts.first?.itemCount, 2)
        XCTAssertTrue(routedSidecar.composerContexts.first?.content.contains("PiCode/App/AppState.swift") == true)
        XCTAssertTrue(routedSidecar.composerContexts.first?.content.contains("Explain root cause") == true)
        XCTAssertNil(routedSidecar.composerPrefill, "Routing annotations keeps composer editor text clean")
        XCTAssertNil(main.composerPrefill, "Routing to Sidecar must not touch Main composer")
        XCTAssertTrue(main.composerContexts.isEmpty, "Routing to Sidecar must not add context chips to Main composer")

        main.undoLastConsumedAnnotations()
        XCTAssertEqual(main.reviewAnnotations.count, 2, "Undo must restore consumed annotations to pool")
        XCTAssertTrue(routedSidecar.composerContexts.isEmpty, "Undo must remove routed context chip from Sidecar composer")
    }

    func testSendSelectionQuotesDirectlyToSidecarOrMain() async {
        let (state, main, initialSidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let snapshot = TextSelectionSnapshot(
            source: .toolOutput(itemID: "tool-1", toolName: "bash"),
            selectedText: "xcodebuild: error: scheme not found",
            screenRect: .zero,
            windowNumber: 0
        )

        await state.sendSelection(snapshot, note: "Why did this happen?", to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating, "Triggering Sidecar from an Inspector tool tab opens in Capsule (in-window floating panel) by default")
        XCTAssertEqual(state.activeSidecarThreads.count, 2)
        guard let newID = state.activeSidecarID, let newSidecar = state.activeSidecarController else {
            XCTFail("Expected new Sidecar thread")
            return
        }
        XCTAssertNotEqual(state.activeInspectorWorkspace.activeTab, .sidecar(id: newID), "Capsule presentation must not hijack the active right Inspector tab")
        XCTAssertNotEqual(ObjectIdentifier(newSidecar), ObjectIdentifier(initialSidecar))
        XCTAssertNil(initialSidecar.composerPrefill, "Previous Sidecar thread must remain untouched")
        XCTAssertTrue(initialSidecar.composerContexts.isEmpty, "Previous Sidecar thread must remain untouched")
        XCTAssertEqual(newSidecar.composerContexts.count, 1)
        XCTAssertEqual(newSidecar.composerContexts.first?.kind, .quote)
        XCTAssertEqual(newSidecar.composerContexts.first?.sourceLabel, "bash")
        XCTAssertTrue(newSidecar.composerContexts.first?.content.contains("xcodebuild: error: scheme not found") == true)
        XCTAssertEqual(newSidecar.composerPrefill, "Why did this happen?")
        XCTAssertNil(main.composerPrefill)
        XCTAssertTrue(main.composerContexts.isEmpty)

        await state.sendSelection(snapshot, note: "Fix in build script", to: .main)
        XCTAssertEqual(main.composerContexts.count, 1)
        XCTAssertEqual(main.composerContexts.first?.sourceLabel, "bash")
        XCTAssertEqual(main.composerPrefill, "Fix in build script")
    }

    func testSidecarDefaultPresentationPresetsDifferentiateMainChatAndRightTabs() async {
        let (state, main, _, initialSidecarID, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        // Presets: main chat -> Fixed Tab (.inspectorTab), right tabs -> Capsule (.dockedFloating)
        XCTAssertEqual(state.preferences.sidecarMainDefaultPresentation, .inspectorTab)
        XCTAssertEqual(state.preferences.sidecarTabDefaultPresentation, .capsule)

        // 1. Triggering from Main Chat transcript -> Fixed right Inspector tab
        let transcriptSnap = TextSelectionSnapshot(
            source: .transcript(messageID: "m-1", role: .assistant, label: nil),
            selectedText: "Consider decoupling the coordinator",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(transcriptSnap, note: nil, to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        guard let mainTriggeredID = state.activeSidecarID else {
            XCTFail("Expected Sidecar thread created from main transcript")
            return
        }
        let mainSidecarTab = InspectorTab.sidecar(id: mainTriggeredID)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, mainSidecarTab)

        // 2. Switch Inspector to a Diff tab, then ask Sidecar from that Diff tab -> opens as Capsule (.dockedFloating)
        //    DIRECTLY ON THAT DIFF TAB (not in the main conversation pane), while keeping the Diff tab active and
        //    preserving the existing fixed Sidecar tab.
        let diffTab = InspectorTab.diff(path: "PiCode/App/AppState.swift", source: .workingTree)
        state.openInspectorTab(diffTab, line: nil)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, diffTab)

        let diffSnap = TextSelectionSnapshot(
            source: .diff(filePath: "PiCode/App/AppState.swift", diffSource: .workingTree, side: .new, startLine: 42, endLine: 48),
            selectedText: "func openSidecar()",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(diffSnap, note: "Check state transitions", to: .sidecar)
        XCTAssertFalse(state.showsMainPaneSidecarOverlay, "Tab-initiated Sidecar must NOT appear in the main conversation pane")
        XCTAssertTrue(state.showsInspectorTabSidecarOverlay(for: diffTab.id), "Tab-initiated Sidecar must anchor on the originating Diff tab")
        XCTAssertEqual(state.sidecarOverlayPresentation(for: .inspectorTab(tabID: diffTab.id)), .dockedFloating)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, diffTab, "Capsule presentation must keep the active Diff tab visible")
        XCTAssertTrue(state.activeInspectorWorkspace.openTabs.contains(mainSidecarTab), "Existing Inspector Sidecar tab stays intact")
        guard let diffSidecarID = state.sidecarOverlayThreadID(for: .inspectorTab(tabID: diffTab.id)) else {
            XCTFail("Expected Diff tab overlay Sidecar thread")
            return
        }
        XCTAssertEqual(state.sidecarThread(for: diffSidecarID)?.anchoredInspectorTabID, diffTab.id)
        XCTAssertTrue(state.isSidecarDisplayedOnScreen(diffSidecarID))

        // Switching to a different right tab hides the Diff tab's overlay so it only lives on its own tab
        let otherFileTab = InspectorTab.file(path: "/tmp/Other.swift")
        state.openInspectorTab(otherFileTab, line: nil)
        XCTAssertFalse(state.showsInspectorTabSidecarOverlay(for: otherFileTab.id), "Other tabs must not display Diff tab's Sidecar")
        XCTAssertFalse(state.isSidecarDisplayedOnScreen(diffSidecarID))

        // Returning to Diff tab shows its anchored Sidecar again; minimize/expand stay scoped to Diff tab
        state.openInspectorTab(diffTab, line: nil)
        XCTAssertTrue(state.isSidecarDisplayedOnScreen(diffSidecarID))
        state.minimizeSidecar(in: .inspectorTab(tabID: diffTab.id))
        XCTAssertEqual(state.sidecarOverlayPresentation(for: .inspectorTab(tabID: diffTab.id)), .minimizedPill)
        XCTAssertFalse(state.showsMainPaneSidecarOverlay, "Minimizing a tab Sidecar keeps the capsule on that tab, not main pane")
        state.expandSidecarOverlay(in: .inspectorTab(tabID: diffTab.id))
        XCTAssertEqual(state.sidecarOverlayPresentation(for: .inspectorTab(tabID: diffTab.id)), .dockedFloating)

        // Switching diff source (Working Tree -> Staged) migrates the anchored Sidecar overlay to the updated tab ID
        state.switchDiffTabSource(path: "PiCode/App/AppState.swift", from: .workingTree, to: .staged)
        let stagedDiffTab = InspectorTab.diff(path: "PiCode/App/AppState.swift", source: .staged)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, stagedDiffTab)
        XCTAssertFalse(state.showsInspectorTabSidecarOverlay(for: diffTab.id))
        XCTAssertTrue(state.showsInspectorTabSidecarOverlay(for: stagedDiffTab.id))
        XCTAssertEqual(state.sidecarThread(for: diffSidecarID)?.anchoredInspectorTabID, stagedDiffTab.id)

        // 3. Inspector-hosted Terminal tab selection (explicit .inspectorTab origin) -> anchors on that Terminal tab
        let termTabID = state.openTerminalTab()
        let termTab = InspectorTab.terminal(id: termTabID)
        let inspectorTermSnap = TextSelectionSnapshot(
            source: .terminal(workingDirectory: "/tmp/repo"),
            selectedText: "swiftc failed",
            screenRect: .zero,
            windowNumber: 0,
            origin: .inspectorTab
        )
        await state.sendSelection(inspectorTermSnap, note: nil, to: .sidecar)
        XCTAssertFalse(state.showsMainPaneSidecarOverlay)
        XCTAssertTrue(state.showsInspectorTabSidecarOverlay(for: termTab.id))
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, termTab)

        // 4. Routing pending annotations from Diff tab -> anchored on Diff tab; from Main Composer -> Fixed Tab
        state.openInspectorTab(stagedDiffTab, line: nil)
        main.addAnnotation(
            source: .diff(filePath: "PiCode/App/AppState.swift", diffSource: .staged, side: .new, startLine: 10, endLine: 10),
            quote: "let x = 1",
            body: "Diff comment"
        )
        _ = await state.routePendingAnnotations(to: .sidecar, from: main, origin: .inspectorTab)
        XCTAssertFalse(state.showsMainPaneSidecarOverlay)
        XCTAssertTrue(state.showsInspectorTabSidecarOverlay(for: stagedDiffTab.id))
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, stagedDiffTab)

        main.addAnnotation(
            source: .transcript(messageID: "m-2", role: .assistant, label: nil),
            quote: "Summary",
            body: "Main tray comment"
        )
        _ = await state.routePendingAnnotations(to: .sidecar, from: main, origin: .mainSession)
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        if let routedMainID = state.activeSidecarID {
            XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar(id: routedMainID))
        }

        // 5. Browser tab diagnostics -> anchored directly on that Browser tab without touching Main pane or replacing Browser tab
        guard let browserTab = state.openBrowserTab(url: nil, profileMode: .ephemeral) else {
            XCTFail("Expected browser tab")
            return
        }
        let browserInspectorTab = InspectorTab.browser(id: browserTab.id)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, browserInspectorTab)
        await state.sendBrowserDiagnostics(tabID: browserTab.id, markdown: "Console error: TypeError", to: .sidecar)
        XCTAssertFalse(state.showsMainPaneSidecarOverlay)
        XCTAssertTrue(state.showsInspectorTabSidecarOverlay(for: browserInspectorTab.id))
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, browserInspectorTab, "Browser tab must remain active when sending diagnostics to Sidecar")
        XCTAssertNotEqual(state.activeSidecarID, initialSidecarID)

        // 6. Promoting/docking Browser's anchored Sidecar into a fixed right tab detaches it cleanly from Browser tab
        guard let browserSidecarID = state.sidecarOverlayThreadID(for: .inspectorTab(tabID: browserInspectorTab.id)),
              let browserSidecarController = state.sidecarController(for: browserSidecarID) else {
            XCTFail("Expected Browser tab anchored Sidecar")
            return
        }
        let browserControllerObjID = ObjectIdentifier(browserSidecarController)
        state.dockSidecarInInspector(threadID: browserSidecarID)
        XCTAssertFalse(state.showsInspectorTabSidecarOverlay(for: browserInspectorTab.id))
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar(id: browserSidecarID))
        XCTAssertEqual(state.sidecarController(for: browserSidecarID).map(ObjectIdentifier.init), browserControllerObjID)

        // 7. Closing a right tab cleans up its anchored Sidecar overlay and threads without affecting other tabs
        state.closeInspectorTab(stagedDiffTab)
        XCTAssertFalse(state.showsInspectorTabSidecarOverlay(for: stagedDiffTab.id))
        XCTAssertNil(state.sidecarController(for: diffSidecarID), "Closing a tab cleans up its anchored overlay Sidecar threads")
        XCTAssertTrue(state.showsInspectorTabSidecarOverlay(for: termTab.id), "Other tabs' overlays remain intact")
    }

    func testSidecarDefaultPresentationSettingsCustomizeAllThreeModes() async {
        let router = AppSceneRouter(windowsProvider: { [] })
        var openedScenes: [String] = []
        router.registerOpenWindowHandler { id in
            openedScenes.append(id)
        }
        let (state, _, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        // 1. Main chat set to Capsule -> openSidecar() and main selection open .dockedFloating
        state.preferences.sidecarMainDefaultPresentation = .capsule
        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentation, .dockedFloating)
        state.closeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // 2. Main chat set to Floating Window -> openSidecar() opens .poppedOutWindow,
        //    toggleSidecar() minimizes to capsule and expands back into .poppedOutWindow
        state.preferences.sidecarMainDefaultPresentation = .floatingWindow
        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentation, .poppedOutWindow)
        XCTAssertEqual(openedScenes.last, SidecarWindowScene.id)

        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .minimizedPill)
        XCTAssertEqual(state.lastExpandedSidecarPresentation, .poppedOutWindow)

        state.toggleSidecar()
        XCTAssertEqual(state.sidecarPresentation, .poppedOutWindow)
        XCTAssertEqual(openedScenes.last, SidecarWindowScene.id)
        state.closeSidecar()
        XCTAssertEqual(state.sidecarPresentation, .hidden)

        // 3. Right tabs set to Floating Window -> Diff selection opens standalone window
        state.preferences.sidecarTabDefaultPresentation = .floatingWindow
        let diffSnap = TextSelectionSnapshot(
            source: .diff(filePath: "PiCode/App/AppState.swift", diffSource: .workingTree, side: .new, startLine: 12, endLine: 15),
            selectedText: "var x = 1",
            screenRect: .zero,
            windowNumber: 0
        )
        await state.sendSelection(diffSnap, note: nil, to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .poppedOutWindow)
        XCTAssertEqual(openedScenes.last, SidecarWindowScene.id)

        // 4. Right tabs set to Fixed Tab -> Diff selection opens a right Inspector tab
        state.preferences.sidecarTabDefaultPresentation = .inspectorTab
        await state.sendSelection(diffSnap, note: "Review this", to: .sidecar)
        XCTAssertEqual(state.sidecarPresentation, .inspectorTab)
        if let tabID = state.activeSidecarID {
            XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .sidecar(id: tabID))
        }
    }

    func testSendSidecarConclusionToMainInsertsFormattedReply() {
        let (state, main, sidecar, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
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
        XCTAssertEqual(main.composerContexts.count, 1)
        XCTAssertEqual(main.composerContexts.first?.kind, .sidecarConclusion)
        XCTAssertTrue(main.composerContexts.first?.content.contains("SidecarWindowScene.id") == true)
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
        XCTAssertFalse(
            SelectionActionPanelController.usesGlassEffect(
                reduceTransparency: false,
                reduceTransparencyOverride: true
            )
        )
        XCTAssertEqual(SelectionActionPanelController.backdropKind(reduceTransparency: false), .glass)
        XCTAssertEqual(SelectionActionPanelController.backdropKind(reduceTransparency: true), .solidFallback)
        XCTAssertEqual(
            SelectionActionPanelController.backdropKind(
                reduceTransparency: false,
                reduceTransparencyOverride: true
            ),
            .solidFallback
        )
    }

    func testSelectionActionPanelHostsInKeyWindowWithoutSeparatePanel() {
        final class KeyTestWindow: NSWindow {
            override var isKeyWindow: Bool { true }
        }

        let window = KeyTestWindow(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 600),
            styleMask: [.titled, .resizable],
            backing: .buffered,
            defer: false
        )
        let rootView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        window.contentView = rootView

        let controller = SelectionActionPanelController()
        let snapshot = TextSelectionSnapshot(
            source: .transcript(messageID: "m1", role: .assistant, label: nil),
            selectedText: "Liquid Glass selection",
            screenRect: NSRect(x: 340, y: 360, width: 120, height: 22),
            windowNumber: window.windowNumber,
            origin: .mainSession
        )

        controller.show(
            snapshot: snapshot,
            in: window,
            onAnnotate: { _ in },
            onAskSidecar: { _ in },
            onSendToMain: { _ in }
        )

        XCTAssertTrue(controller.isVisible)
        XCTAssertTrue(window.childWindows?.isEmpty ?? true, "Pill must render inside key window instead of non-key child NSPanel")
        guard let pillView = controller.pillView else {
            return XCTFail("Expected in-window pill hosting view")
        }
        XCTAssertTrue(pillView.window === window)
        XCTAssertFalse(pillView.acceptsFirstResponder)

        let pillMidInWindow = pillView.convert(NSPoint(x: pillView.bounds.midX, y: pillView.bounds.midY), to: nil)
        XCTAssertTrue(controller.containsWindowPoint(pillMidInWindow, in: window))
        XCTAssertFalse(controller.containsWindowPoint(NSPoint(x: 4, y: 4), in: window))

        controller.reduceTransparencyOverride = true
        XCTAssertEqual(controller.appliedBackdropKind, .solidFallback)

        controller.hide()
        XCTAssertFalse(controller.isVisible)
        XCTAssertNil(pillView.superview)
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

    // MARK: - Static Markdown Preview Layout

    func testStaticMarkdownViewMountsAndLayoutsCleanly() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 420),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )

        let sampleMarkdown = """
        ## Summary

        这段 diff 的意思是：勾选待办时，切换完成状态的行为没变。

        - First `inline` item
        - Second item

        ```swift
        let smooth = true
        ```
        """
        let mdHost = NSHostingView(
            rootView: FileRenderPreviewView(
                filePath: "/tmp/README.md",
                kind: .markdown,
                text: sampleMarkdown,
                isCompact: false,
                onSwitchToRaw: {}
            )
        )
        window.contentView = mdHost
        window.layoutIfNeeded()
        XCTAssertGreaterThan(mdHost.bounds.width, 0)
        XCTAssertGreaterThan(mdHost.bounds.height, 0)
        let html = FileHTMLPreviewDocument.markdownDocument(
            markdown: sampleMarkdown,
            options: .init(isDark: false)
        )
        XCTAssertTrue(html.contains("renderMarkdown"))
        XCTAssertTrue(html.contains("let smooth = true"))
        window.contentView = nil
    }

    // MARK: - Subagent Read-Only Sessions

    func testSubagentCustomMessagesAndReadOnlyInspectorTabLoadIsolatedJSONL() async throws {
        let (state, main, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        // Create an isolated child JSONL file on disk (mirroring real pi-rs v4 format)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-subagent-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let childPath = tempDir.appendingPathComponent("child-reviewer.jsonl").path
        let childJSONL = """
        {"kind":"header","version":4,"id":"child-sess-1","createdAt":1797702346071}
        {"kind":"entry","lane":"main","id":"e1","seq":1,"parentId":null,"timestamp":1797702346100,"type":"message","message":{"role":"system","content":"Internal reviewer instructions that should stay hidden."}}
        {"kind":"entry","lane":"main","id":"e2","seq":2,"parentId":"e1","timestamp":1797702346200,"type":"message","message":{"role":"user","content":"Review src/App.tsx for focus regressions."}}
        {"kind":"entry","lane":"main","id":"e3","seq":3,"parentId":"e2","timestamp":1797702347000,"type":"message","message":{"role":"assistant","content":[{"type":"text","text":"## Review\\n\\n- P1: Focus lost after saving edit."}]}}
        """
        try childJSONL.write(toFile: childPath, atomically: true, encoding: .utf8)

        let agentID = "01a28f68-e557-774b-adb8-d6608be270fa"

        // 1. TranscriptBuilder turns agent_message / agent_settled into clean .subagentEvent rows
        let customMsg = PiMessage(raw: .object([
            "role": .string("custom"),
            "customType": .string("agent_settled"),
            "display": .bool(true),
            "content": .string("Agent \(agentID) (reviewer) finished with outcome succeeded.\n\n## Review\n\n- P1: Focus lost."),
            "details": .object([
                "agentId": .string(agentID),
                "agent": .string("reviewer"),
                "report": .object([
                    "outcome": .string("succeeded"),
                    "summary": .string("## Review\n\n- P1: Focus lost.")
                ])
            ])
        ]))
        let built = TranscriptBuilder.items(messages: [customMsg])
        XCTAssertEqual(built.count, 1)
        XCTAssertEqual(built[0].kind, .subagentEvent)
        XCTAssertEqual(built[0].subagentId, agentID)
        XCTAssertEqual(built[0].subagentProfile, "reviewer")
        XCTAssertEqual(built[0].subagentEventKind, .settled)
        XCTAssertFalse(built[0].text.contains("finished with outcome succeeded"))

        // 2. SubagentSessionParser extracts init + update checkpoint with childPath & usage
        let initEntry = PiSessionEntry(json: .object([
            "id": .string("c1"),
            "type": .string("custom"),
            "customType": .string("pi.subagents.agent"),
            "data": .object([
                "version": .number(2),
                "agentId": .string(agentID),
                "kind": .string("init"),
                "agent": .object([
                    "id": .string(agentID),
                    "profile": .object(["name": .string("reviewer")]),
                    "state": .string("starting")
                ])
            ])
        ]))
        let updateEntry = PiSessionEntry(json: .object([
            "id": .string("c2"),
            "type": .string("custom"),
            "customType": .string("pi.subagents.agent"),
            "data": .object([
                "version": .number(2),
                "agentId": .string(agentID),
                "kind": .string("update"),
                "patch": .object([
                    "childSessionId": .string("child-sess-1"),
                    "childPath": .string(childPath),
                    "task": .string("Review src/App.tsx for focus regressions."),
                    "state": .string("idle"),
                    "lastReport": .object([
                        "outcome": .string("succeeded"),
                        "summary": .string("## Review\n\n- P1: Focus lost after saving edit."),
                        "usage": .object(["totalTokens": .number(74137)])
                    ])
                ])
            ])
        ]))
        let extracted = SubagentSessionParser.extractSessions(
            from: [initEntry, updateEntry],
            parentSessionFile: nil,
            fallbackItems: built
        )
        XCTAssertEqual(extracted[agentID]?.profileName, "reviewer")
        XCTAssertEqual(extracted[agentID]?.childPath, childPath)
        XCTAssertEqual(extracted[agentID]?.state, .completed)
        XCTAssertEqual(extracted[agentID]?.totalTokens, 74137)

        // 3. Opening subagent session creates a zero-process read-only controller & opens right-Inspector tab
        var spawnTool = TranscriptItem(id: "spawn-1", kind: .toolCall, text: "spawn_agent", isStreaming: false, timestamp: Date())
        spawnTool.toolName = "spawn_agent"
        spawnTool.toolStatus = .success
        spawnTool.toolArguments = .object(["agent": .string("reviewer"), "task": .string("Review src/App.tsx")])
        spawnTool.toolDetails = .object([
            "agentId": .string(agentID),
            "agent": .string("reviewer"),
            "childPath": .string(childPath),
            "state": .string("idle")
        ])
        main.configureForPreview(
            sessionName: "Main",
            sessionId: "stage4-main-1",
            connection: .connected,
            items: [spawnTool, built[0]]
        )

        // Clicking spawn_agent tool routes straight to .subagent(id:) tab
        state.openInInspector(toolId: "spawn-1")
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .subagent(id: agentID))

        guard let subController = state.subagentController(for: agentID) else {
            XCTFail("Expected read-only subagent controller")
            return
        }
        XCTAssertTrue(subController.isReadOnlySubagent)
        XCTAssertEqual(subController.readOnlySubagentID, agentID)

        // Load child JSONL and verify system prompt is filtered out while user/assistant turns load cleanly
        await subController.loadReadOnlySubagentSession(summary: extracted[agentID]!, fallbackEvents: built)
        XCTAssertEqual(subController.items.count, 2, "System prompt must be hidden; user task + assistant review remain")
        XCTAssertEqual(subController.items[0].kind, .user)
        XCTAssertEqual(subController.items[1].kind, .assistant)
        XCTAssertTrue(subController.items[1].text.contains("Focus lost after saving edit"))

        // Send findings to Main composer attaches carried context chip
        state.sendSubagentReportToMain(from: agentID)
        XCTAssertEqual(main.composerContexts.count, 1)
        XCTAssertEqual(main.composerContexts.first?.kind, .subagentReport)
        XCTAssertEqual(main.composerContexts.first?.sourceLabel, "reviewer")
        XCTAssertTrue(main.composerContexts.first?.content.contains("Focus lost after saving edit") == true)

        // Closing the dynamic subagent tab cleans up the read-only controller
        state.closeInspectorTab(.subagent(id: agentID))
        XCTAssertNil(state.subagentController(for: agentID))
    }

    func testTranscriptHistoryDeduplicatesCustomMessagesAcrossISO8601AndMillisTimestamps() {
        let agentID = "01a28f68-e557-774b-adb8-d6608be270fa"
        let msgBody = "Message from agent \(agentID):\nNeed git diff."
        let settledBody = "Agent \(agentID) (reviewer) finished with outcome succeeded.\n\n## Review"

        // Entries from disk JSONL carry ISO-8601 strings (including 2-digit fractional seconds)
        let entry1 = PiSessionEntry(json: .object([
            "id": .string("e1"),
            "parentId": .null,
            "timestamp": .string("2026-12-19T17:45:58.725Z"),
            "type": .string("custom_message"),
            "customType": .string("agent_message"),
            "display": .bool(true),
            "content": .string(msgBody)
        ]))
        let entry2 = PiSessionEntry(json: .object([
            "id": .string("e2"),
            "parentId": .string("e1"),
            "timestamp": .string("2026-12-19T17:47:02.57Z"),
            "type": .string("custom_message"),
            "customType": .string("agent_settled"),
            "display": .bool(true),
            "content": .string(settledBody)
        ]))
        let entry3 = PiSessionEntry(json: .object([
            "id": .string("e3"),
            "parentId": .string("e2"),
            "timestamp": .string("2026-12-19T22:37:11.673Z"),
            "type": .string("message"),
            "message": .object([
                "role": .string("user"),
                "content": .string("ok"),
                "timestamp": .number(1797719831657)
            ])
        ]))
        let entry4 = PiSessionEntry(json: .object([
            "id": .string("e4"),
            "parentId": .string("e3"),
            "timestamp": .string("2026-12-19T22:37:18.812Z"),
            "type": .string("message"),
            "message": .object([
                "role": .string("assistant"),
                "content": .array([.object(["type": .string("text"), "text": .string("好的。")])]),
                "timestamp": .number(1797719834768)
            ])
        ]))

        // RPC get_messages returns numeric millisecond timestamps for the exact same messages
        let ctx1 = PiMessage(raw: .object([
            "role": .string("custom"),
            "customType": .string("agent_message"),
            "display": .bool(true),
            "content": .string(msgBody),
            "timestamp": .number(1797702358725)
        ]))
        let ctx2 = PiMessage(raw: .object([
            "role": .string("custom"),
            "customType": .string("agent_settled"),
            "display": .bool(true),
            "content": .string(settledBody),
            "timestamp": .number(1797702422570)
        ]))
        let ctx3 = PiMessage(raw: .object([
            "role": .string("user"),
            "content": .string("ok"),
            "timestamp": .number(1797719831657)
        ]))
        let ctx4 = PiMessage(raw: .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("好的。")])]),
            "timestamp": .number(1797719834768)
        ]))

        let merged = TranscriptHistory.messages(
            entries: [entry1, entry2, entry3, entry4],
            leafId: "e4",
            context: [ctx1, ctx2, ctx3, ctx4]
        )

        XCTAssertEqual(merged.count, 4, "Custom messages must deduplicate in place instead of appending to the bottom")
        XCTAssertEqual(merged.map(\.role), ["custom", "custom", "user", "assistant"])
        XCTAssertEqual(merged.last?.textContent, "好的。")
    }

    func testSubagentCallsAndEventsFoldIntoToolGroupsAndRouteToSubagentTab() {
        let (state, main, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let agentID = "01a28f68-e557-774b-adb8-d6608be270fa"
        let t0 = Date(timeIntervalSince1970: 1_797_702_350)

        var spawn = TranscriptItem(id: "spawn-1", kind: .toolCall, text: "spawn_agent", isStreaming: false, timestamp: t0)
        spawn.toolName = "spawn_agent"
        spawn.toolStatus = .success
        spawn.toolArguments = .object(["agent": .string("reviewer"), "task": .string("Review src/App.tsx")])
        spawn.toolDetails = .object(["agentId": .string(agentID), "agent": .string("reviewer")])
        spawn.toolEndedAt = t0.addingTimeInterval(0.5)

        var msgEvent = TranscriptItem(
            id: "sub-msg-1",
            kind: .subagentEvent,
            text: "Reviewer tool policy forbids shell commands, so I can inspect files only.",
            isStreaming: false,
            timestamp: t0.addingTimeInterval(2.0)
        )
        msgEvent.subagentId = agentID
        msgEvent.subagentEventKind = .message

        var bash = TranscriptItem(id: "bash-1", kind: .toolCall, text: "bash", isStreaming: false, timestamp: t0.addingTimeInterval(3.0))
        bash.toolName = "bash"
        bash.toolStatus = .success
        bash.toolArguments = .object(["command": .string("git diff")])
        bash.toolEndedAt = t0.addingTimeInterval(4.0)

        var settledEvent = TranscriptItem(
            id: "sub-settled-1",
            kind: .subagentEvent,
            text: "## Review\n\n- P1: Focus lost.",
            isStreaming: false,
            timestamp: t0.addingTimeInterval(8.0)
        )
        settledEvent.subagentId = agentID
        settledEvent.subagentProfile = "reviewer"
        settledEvent.subagentEventKind = .settled
        settledEvent.subagentOutcome = "succeeded"

        let reply = TranscriptItem(id: "reply-1", kind: .assistant, text: "Done reviewing.", isStreaming: false, timestamp: t0.addingTimeInterval(9.0))

        // 1. QuietFamily recognizes subagent orchestration calls and non-parent callbacks
        XCTAssertEqual(QuietFamily.of(spawn), .subagent)
        XCTAssertEqual(QuietFamily.of(msgEvent), .subagent)
        XCTAssertEqual(QuietFamily.of(settledEvent), .subagent)
        XCTAssertEqual(QuietFamily.subagent.systemImage, "user-multiple")
        XCTAssertFalse(spawn.foldedSummary.isEmpty)
        XCTAssertFalse(msgEvent.foldedSummary.isEmpty)
        XCTAssertFalse(settledEvent.foldedSummary.isEmpty)

        // 2. Adjacent spawn_agent, agent_message, bash, and agent_settled fold into ONE tool group
        let rows = TranscriptRows.group([spawn, msgEvent, bash, settledEvent, reply], isWorking: false)
        XCTAssertEqual(rows.count, 2, "Subagent events must fold seamlessly into the surrounding tool run")
        guard case .group(let grouped, _, _) = rows[0] else {
            XCTFail("Expected first row to be a folded tool group")
            return
        }
        XCTAssertEqual(grouped.map(\.id), ["spawn-1", "sub-msg-1", "bash-1", "sub-settled-1"])
        XCTAssertEqual(rows[0].groupSystemImage, "user-multiple")
        XCTAssertEqual(rows[1], .item(reply))

        // 3. Parent steer messages inside a child subagent tab must stay unfolded
        var parentSteer = TranscriptItem(id: "parent-msg-1", kind: .subagentEvent, text: "Check tab sync too.", isStreaming: false, timestamp: t0)
        parentSteer.subagentId = "parent"
        parentSteer.subagentEventKind = .message
        XCTAssertNil(QuietFamily.of(parentSteer))
        XCTAssertFalse(TranscriptRows.isProcess(parentSteer))
        let childRows = TranscriptRows.group([parentSteer, bash], isWorking: false)
        XCTAssertEqual(childRows.count, 2)
        XCTAssertEqual(childRows[0], .item(parentSteer))

        // 4. Clicking a folded .subagentEvent routes straight to the subagent's read-only right tab
        main.configureForPreview(
            sessionName: "Main",
            sessionId: "stage4-main-fold",
            connection: .connected,
            items: [spawn, msgEvent, bash, settledEvent, reply]
        )
        let msgSummary = SubagentSessionParser.foldedStepSummary(for: msgEvent, subagentsByID: main.subagentsByID)
        XCTAssertTrue(msgSummary.contains("reviewer"), "Summary should resolve profile title from controller registry: \(msgSummary)")
        XCTAssertTrue(msgSummary.contains("Reviewer tool policy"))

        state.openInInspector(toolId: "sub-settled-1")
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .subagent(id: agentID))

        // 5. TranscriptWebPayloadBuilder projects both single-step and multi-step subagent groups cleanly
        main.transcript.setDirectItems([settledEvent], isStreaming: false)
        let singleRows = TranscriptWebPayloadBuilder.buildRows(
            controller: main,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertTrue(singleRows.contains(where: { $0.kind == "activityGroup" }))

        main.transcript.setDirectItems(rows[0].items, isStreaming: false)
        let multiRows = TranscriptWebPayloadBuilder.buildRows(
            controller: main,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertTrue(multiRows.contains(where: { $0.kind == "activityGroup" && ($0.activityGroup?.steps.count ?? 0) >= 2 }))
    }

    func testWaitAgentTargetsAndAllSubagentToolLabelsAndRouting() {
        let (_, main, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar()
        defer { cleanup() }

        let workerID = "01a298a9-853c-7615-9e3f-353e440083dd"
        let reviewerID = "02b398a9-853c-7615-9e3f-353e440083ee"
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)

        // 1. All 8 pi-rs subagent tools belong to QuietFamily.subagent with distinct action labels
        let expectedTools = [
            "spawn_agent", "wait_agent", "send_message", "followup_task",
            "pause_agent", "resume_agent", "interrupt_agent", "list_agents"
        ]
        var seenLabels = Set<String>()
        for name in expectedTools {
            XCTAssertEqual(QuietFamily.of(toolName: name), .subagent, "\(name) must classify as .subagent")
            let label = QuietFamily.stepLabel(forToolName: name)
            XCTAssertNotEqual(label, L10n.string("Subagent"), "\(name) must have a specific action label, not generic Subagent")
            XCTAssertTrue(seenLabels.insert(label).inserted, "\(name) label '\(label)' should be distinct")
        }

        // 2. Live wait_agent using `targets` (before toolDetails arrive) resolves ID, profile, and live phrase
        var spawnWorker = TranscriptItem(id: "spawn-w", kind: .toolCall, text: "spawn_agent", timestamp: t0)
        spawnWorker.toolName = "spawn_agent"
        spawnWorker.toolStatus = .success
        spawnWorker.toolArguments = .object(["agent": .string("worker"), "task": .string("Verify release workflow")])
        spawnWorker.toolDetails = .object([
            "agentId": .string(workerID),
            "agent": .string("worker"),
            "sessionId": .string("child-sess-worker"),
            "state": .string("running")
        ])

        let thinking = TranscriptItem(
            id: "th-wait",
            kind: .thinking,
            text: "**Evaluating release processes**\nWaiting for worker progress.",
            timestamp: t0.addingTimeInterval(2)
        )
        var liveWait = TranscriptItem(id: "wait-1", kind: .toolCall, text: "wait_agent", timestamp: t0.addingTimeInterval(3))
        liveWait.toolCallId = "wait-1"
        liveWait.toolName = "wait_agent"
        liveWait.toolStatus = .running
        liveWait.toolStartedAt = t0.addingTimeInterval(3)
        liveWait.toolArguments = .object([
            "mode": .string("any"),
            "targets": .array([.string(workerID)]),
            "timeoutMs": .number(360_000)
        ])

        // Extract sessions picks up `sessionId` from spawn_agent details
        let extracted = SubagentSessionParser.extractSessions(
            from: [],
            parentSessionFile: "/tmp/parent.jsonl",
            fallbackItems: [spawnWorker]
        )
        XCTAssertEqual(extracted[workerID]?.profileName, "worker")
        XCTAssertEqual(extracted[workerID]?.childSessionId, "child-sess-worker")
        XCTAssertEqual(extracted[workerID]?.childPath, "/tmp/parent/isolated/child-sess-worker.jsonl")

        XCTAssertEqual(SubagentSessionParser.agentID(forToolItem: liveWait), workerID)
        XCTAssertEqual(
            SubagentSessionParser.foldedStepSummary(for: liveWait, subagentsByID: extracted),
            "worker"
        )
        // Unknown target falls back to short UUID prefix, NEVER `mode: any`
        XCTAssertEqual(
            SubagentSessionParser.foldedStepSummary(for: liveWait, subagentsByID: [:]),
            "01a298a9"
        )

        let liveFocus = ProcessFocusNarrator.summarize(
            row: .group([thinking, liveWait], isLiveTurn: true),
            includingThinking: true,
            subagentsByID: extracted
        )
        XCTAssertTrue(liveFocus.isActive)
        XCTAssertTrue(liveFocus.title.contains("worker"), "Live header should name waited subagent: \(liveFocus.title)")
        XCTAssertFalse(liveFocus.title.contains("mode: any"), "Live header must never dump raw mode: any: \(liveFocus.title)")

        // Web payload binds wait_agent to the child subagent tab instead of raw JSON toolDetail
        main.configureForPreview(
            sessionName: "Main",
            sessionId: "stage4-wait-agent",
            connection: .connected,
            items: [spawnWorker, thinking, liveWait]
        )
        let builtRows = TranscriptWebPayloadBuilder.buildRows(
            controller: main,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let waitStep = builtRows
            .compactMap(\.activityGroup)
            .flatMap(\.steps)
            .first(where: { $0.id == "wait-1" })
        XCTAssertEqual(waitStep?.label, QuietFamily.stepLabel(forToolName: "wait_agent"))
        XCTAssertEqual(waitStep?.summary, "worker")
        XCTAssertEqual(waitStep?.subagentId, workerID)
        XCTAssertNil(waitStep?.toolDetail, "Single-target wait_agent routes to subagent tab rather than raw JSON well")

        // 3. Single-target wait_agent keeps its targeted ID even if timeout details list multiple sibling agents
        var timedOutWait = liveWait
        timedOutWait.toolStatus = .success
        timedOutWait.toolDetails = .object([
            "state": .string("running"),
            "timedOut": .bool(true),
            "agents": .array([
                .object(["id": .string(workerID), "agent": .string("worker"), "state": .string("running")]),
                .object(["id": .string(reviewerID), "agent": .string("reviewer"), "state": .string("running")])
            ])
        ])
        XCTAssertEqual(SubagentSessionParser.agentID(forToolItem: timedOutWait), workerID)
        XCTAssertEqual(SubagentSessionParser.foldedStepSummary(for: timedOutWait, subagentsByID: [:]), "worker")

        // 4. Multi-target wait_agent lists all targets + mode and stays inline (subagentId == nil)
        var multiWait = TranscriptItem(id: "wait-2", kind: .toolCall, text: "wait_agent", timestamp: t0)
        multiWait.toolName = "wait_agent"
        multiWait.toolStatus = .running
        multiWait.toolArguments = .object([
            "mode": .string("all"),
            "targets": .array([.string(workerID), .string(reviewerID)])
        ])
        let registry: [String: SubagentSessionSummary] = [
            workerID: SubagentSessionSummary(id: workerID, profileName: "worker", task: nil, childSessionId: nil, childPath: nil, state: .running),
            reviewerID: SubagentSessionSummary(id: reviewerID, profileName: "reviewer", task: nil, childSessionId: nil, childPath: nil, state: .running)
        ]
        XCTAssertNil(SubagentSessionParser.agentID(forToolItem: multiWait))
        XCTAssertEqual(SubagentSessionParser.foldedStepSummary(for: multiWait, subagentsByID: registry), "worker, reviewer (all)")

        // 5. Child wait_agent targeting "parent" does not open a bogus subagent tab
        var parentWait = TranscriptItem(id: "wait-parent", kind: .toolCall, text: "wait_agent", timestamp: t0)
        parentWait.toolName = "wait_agent"
        parentWait.toolArguments = .object(["targets": .array([.string("parent")])])
        XCTAssertNil(SubagentSessionParser.agentID(forToolItem: parentWait))
        XCTAssertEqual(SubagentSessionParser.foldedStepSummary(for: parentWait), L10n.string("Main session"))

        // 6. pause_agent, resume_agent, and list_agents parse IDs, summaries, and snapshot details cleanly
        var pauseTool = TranscriptItem(id: "pause-1", kind: .toolCall, text: "pause_agent", timestamp: t0)
        pauseTool.toolName = "pause_agent"
        pauseTool.toolArguments = .object(["target": .string(workerID), "reason": .string("Wait for CI")])
        pauseTool.toolDetails = .object([
            "agent": .object(["id": .string(workerID), "agent": .string("worker"), "state": .string("suspended")])
        ])
        XCTAssertEqual(SubagentSessionParser.agentID(forToolItem: pauseTool), workerID)
        XCTAssertEqual(SubagentSessionParser.foldedStepSummary(for: pauseTool, subagentsByID: registry), "worker · Wait for CI")

        var listTool = TranscriptItem(id: "list-1", kind: .toolCall, text: "list_agents", timestamp: t0)
        listTool.toolName = "list_agents"
        listTool.toolArguments = .object([:])
        XCTAssertEqual(SubagentSessionParser.foldedStepSummary(for: listTool), "")
        listTool.toolDetails = .object([
            "agents": .array([
                .object(["id": .string(workerID), "agent": .string("worker"), "state": .string("running")]),
                .object(["id": .string(reviewerID), "agent": .string("reviewer"), "state": .string("idle")])
            ])
        ])
        XCTAssertEqual(SubagentSessionParser.foldedStepSummary(for: listTool), "worker, reviewer")

        // 7. Failed wait_agent for an unknown ID keeps inline error detail instead of routing to an empty subagent tab
        var failedWait = TranscriptItem(id: "wait-err", kind: .toolCall, text: "wait_agent", timestamp: t0)
        failedWait.toolCallId = "wait-err"
        failedWait.toolName = "wait_agent"
        failedWait.toolStatus = .failure
        failedWait.toolArguments = .object(["targets": .array([.string("missing-agent-id")])])
        failedWait.toolOutput = "Unknown agent target: missing-agent-id"
        main.configureForPreview(
            sessionName: "Main",
            sessionId: "stage4-wait-err",
            connection: .connected,
            items: [failedWait]
        )
        let errRows = TranscriptWebPayloadBuilder.buildRows(
            controller: main,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let errStep = errRows.compactMap(\.activityGroup).flatMap(\.steps).first(where: { $0.id == "wait-err" })
        XCTAssertNil(errStep?.subagentId)
        XCTAssertNotNil(errStep?.toolDetail)
    }

    func testSidecarPresentationTransitionsTrackDirectionAcrossAllModesAndTabOverlays() async {
        let router = AppSceneRouter(windowsProvider: { [] })
        router.registerOpenWindowHandler { _ in }
        let (state, _, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        // Initial state
        XCTAssertEqual(state.sidecarPresentationTransition, .initial)
        XCTAssertEqual(state.sidecarOverlayTransition(for: .mainPane), .initial)

        // 1. hidden -> inspectorTab
        state.openSidecar()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .hidden)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .inspectorTab)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .inspectorEdge)
        let rev1 = state.sidecarPresentationTransition.revision
        XCTAssertGreaterThan(rev1, 0)

        // 2. inspectorTab -> dockedFloating
        state.dockSidecar()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .inspectorTab)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .dockedFloating)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .inspectorEdge)
        XCTAssertGreaterThan(state.sidecarPresentationTransition.revision, rev1)

        // 3. dockedFloating <-> minimizedPill (Liquid Glass overlay morph)
        state.minimizeSidecar()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .dockedFloating)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .minimizedPill)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .overlayMorph)

        state.expandSidecarOverlay(in: .mainPane)
        XCTAssertEqual(state.sidecarPresentationTransition.from, .minimizedPill)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .dockedFloating)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .overlayMorph)

        // 4. dockedFloating -> poppedOutWindow -> inspectorTab
        state.popOutSidecar()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .dockedFloating)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .poppedOutWindow)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .standaloneWindow)

        state.dockSidecarInInspector()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .poppedOutWindow)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .inspectorTab)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .standaloneWindow)

        // 5. inspectorTab -> minimizedPill -> hidden
        state.minimizeSidecar()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .inspectorTab)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .minimizedPill)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .inspectorEdge)

        state.closeSidecar()
        XCTAssertEqual(state.sidecarPresentationTransition.from, .minimizedPill)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .hidden)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .appearDismiss)

        // 6. Per-Inspector-tab overlay transitions and handoff into fixed right tab
        let diffTab = InspectorTab.diff(path: "Sources/Demo.swift", source: .workingTree)
        state.openInspectorTab(diffTab)
        let host = SidecarOverlayHost.inspectorTab(tabID: diffTab.id)
        let anchoredController = await state.startNewSidecarThread(
            title: "Diff Sidecar",
            origin: .inspectorTab,
            anchorTabID: diffTab.id,
            preferredPresentation: .dockedFloating
        )
        let anchoredID = try? XCTUnwrap(anchoredController?.sidecarThreadID)
        XCTAssertNotNil(anchoredID)

        let tabEnter = state.sidecarOverlayTransition(for: host)
        XCTAssertEqual(tabEnter.from, .hidden)
        XCTAssertEqual(tabEnter.to, .dockedFloating)
        XCTAssertEqual(tabEnter.motionKind, .appearDismiss)

        state.minimizeSidecar(in: host)
        let tabCollapse = state.sidecarOverlayTransition(for: host)
        XCTAssertEqual(tabCollapse.from, .dockedFloating)
        XCTAssertEqual(tabCollapse.to, .minimizedPill)
        XCTAssertEqual(tabCollapse.motionKind, .overlayMorph)
        XCTAssertTrue(tabCollapse.isCollapsingOverlayMorph)
        XCTAssertFalse(tabCollapse.isExpandingOverlayMorph)

        state.expandSidecarOverlay(in: host)
        let tabExpand = state.sidecarOverlayTransition(for: host)
        XCTAssertEqual(tabExpand.from, .minimizedPill)
        XCTAssertEqual(tabExpand.to, .dockedFloating)
        XCTAssertEqual(tabExpand.motionKind, .overlayMorph)
        XCTAssertTrue(tabExpand.isExpandingOverlayMorph)
        XCTAssertFalse(tabExpand.isCollapsingOverlayMorph)

        // Docking the in-tab floating Sidecar into a fixed right tab records both the
        // tab overlay exit and the effective floating -> inspectorTab arrival marked as
        // originating from an in-tab overlay.
        state.dockSidecarInInspector(threadID: anchoredID)
        let tabExit = state.sidecarOverlayTransition(for: host)
        XCTAssertEqual(tabExit.from, .dockedFloating)
        XCTAssertEqual(tabExit.to, .hidden)
        XCTAssertEqual(state.sidecarPresentationTransition.from, .dockedFloating)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .inspectorTab)
        XCTAssertEqual(state.sidecarPresentationTransition.motionKind, .inspectorEdge)
        XCTAssertTrue(state.sidecarPresentationTransition.fromInspectorTabOverlay)

        // Switching away to another Inspector tab and clicking back to the Sidecar tab
        // clears stale cross-mode `from` so normal tab switches stay instant (.identity).
        state.openInspectorTab(diffTab)
        if let anchoredID {
            state.openInspectorTab(.sidecar(id: anchoredID))
        }
        XCTAssertEqual(state.sidecarPresentationTransition.from, .inspectorTab)
        XCTAssertEqual(state.sidecarPresentationTransition.to, .inspectorTab)
        XCTAssertFalse(state.sidecarPresentationTransition.fromInspectorTabOverlay)
    }

    func testSidecarOverlayMotionSpecsPreserveSpatialDirectionAndReduceMotion() {
        // Inspector edge glides horizontally toward/from the trailing Inspector column.
        let inspectorPanelExit = SidecarFloatingPanelView.motionSpec(
            for: .inspectorEdge,
            isPill: false,
            isExit: true,
            reduceMotion: false
        )
        XCTAssertGreaterThan(inspectorPanelExit.offset.width, 0)
        XCTAssertEqual(inspectorPanelExit.offset.height, 0)
        XCTAssertEqual(inspectorPanelExit.anchor, .trailing)

        // Standalone window lifts up and toward top-trailing.
        let windowPanelExit = SidecarFloatingPanelView.motionSpec(
            for: .standaloneWindow,
            isPill: false,
            isExit: true,
            reduceMotion: false
        )
        XCTAssertGreaterThan(windowPanelExit.offset.width, 0)
        XCTAssertLessThan(windowPanelExit.offset.height, 0)
        XCTAssertEqual(windowPanelExit.anchor, .topTrailing)

        // Appear/dismiss settles softly along the bottom-trailing vertical axis.
        let appearPill = SidecarFloatingPanelView.motionSpec(
            for: .appearDismiss,
            isPill: true,
            isExit: false,
            reduceMotion: false
        )
        XCTAssertEqual(appearPill.offset.width, 0)
        XCTAssertGreaterThan(appearPill.offset.height, 0)
        XCTAssertEqual(appearPill.anchor, .bottomTrailing)

        // Reduce Motion strips spatial displacement and scale for pure opacity fades.
        for kind in [
            SidecarPresentationTransition.MotionKind.overlayMorph,
            .inspectorEdge,
            .standaloneWindow,
            .appearDismiss
        ] {
            let reduced = SidecarFloatingPanelView.motionSpec(
                for: kind,
                isPill: false,
                isExit: true,
                reduceMotion: true
            )
            XCTAssertEqual(reduced.offset, .zero)
            XCTAssertEqual(reduced.scale, 1.0)
        }
    }

    func testSidecarInspectorTabOnlyClassificationAlignsPlainTabTransitions() {
        XCTAssertTrue(
            SidecarPresentationTransition(from: .hidden, to: .inspectorTab, revision: 1).isInspectorTabOnly
        )
        XCTAssertTrue(
            SidecarPresentationTransition(from: .inspectorTab, to: .hidden, revision: 2).isInspectorTabOnly
        )
        XCTAssertTrue(
            SidecarPresentationTransition(from: .inspectorTab, to: .inspectorTab, revision: 3).isInspectorTabOnly
        )
        XCTAssertFalse(
            SidecarPresentationTransition(from: .dockedFloating, to: .inspectorTab, revision: 4).isInspectorTabOnly
        )
        XCTAssertFalse(
            SidecarPresentationTransition(from: .minimizedPill, to: .inspectorTab, revision: 5).isInspectorTabOnly
        )
        XCTAssertFalse(
            SidecarPresentationTransition(from: .poppedOutWindow, to: .inspectorTab, revision: 6).isInspectorTabOnly
        )
        XCTAssertFalse(
            SidecarPresentationTransition(
                from: .hidden,
                to: .inspectorTab,
                revision: 7,
                fromInspectorTabOverlay: true
            ).isInspectorTabOnly
        )
    }

    func testUnifiedInspectorAndTerminalVisibilityTransitionsPreserveState() {
        let router = AppSceneRouter(windowsProvider: { [] })
        router.registerOpenWindowHandler { _ in }
        let (state, _, _, _, _, cleanup) = makeIsolatedStateWithMainAndSidecar(sceneRouter: router)
        defer { cleanup() }

        // Opening any Inspector tab reveals the Inspector and clears notifications.
        state.toggleNotifications()
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertTrue(state.isNotificationsVisible)

        state.openReviewTab()
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertFalse(state.isNotificationsVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .changes)

        // Batch-closing dynamic tabs clears the workspace cleanly.
        let terminalID = state.openTerminalTab()
        state.openFilesTab()
        XCTAssertEqual(state.activeInspectorWorkspace.dynamicTabs, [.changes, .terminal(id: terminalID), .files])
        state.closeAllDynamicInspectorTabs()
        XCTAssertTrue(state.activeInspectorWorkspace.dynamicTabs.isEmpty)
        XCTAssertNil(state.activeInspectorWorkspace.activeTab)

        // Explicit visibility helpers update Inspector and Terminal states cleanly.
        state.setInspectorVisible(false)
        XCTAssertFalse(state.isInspectorVisible)
        state.setInspectorVisible(true)
        XCTAssertTrue(state.isInspectorVisible)

        let initialTerminalVisible = state.isTerminalVisible
        state.toggleTerminal()
        XCTAssertEqual(state.isTerminalVisible, !initialTerminalVisible)
        state.setTerminalVisible(initialTerminalVisible)
        XCTAssertEqual(state.isTerminalVisible, initialTerminalVisible)
    }
}
