//
//  Stage5Tests.swift
//  PiCodeTests
//
//  Host-app unit tests for Stage 5 embedded developer browser panel:
//  - AppSceneRouter 4-scene routing (`main`, `settings`, `sidecar`, `browser`).
//  - Zero-reload pop-out & dock-back preserving exact `ObjectIdentifier(tab.webView)`.
//  - Ephemeral session key migration preserving live browser tabs & detected dev URLs.
//  - Programmatic Composer attachment injection & Undo for Main and Sidecar.
//  - Smart link routing policy dispatch (`localDevOnly` / `allInPanel` / `alwaysExternal`).
//  - Dynamic Browser Inspector max width negotiation preserving min center column.
//  - Browser `ReviewAnnotation` creation & `jumpToAnnotation` navigation.
//

import AppKit
import XCTest
@testable import Pie

@MainActor
final class Stage5Tests: XCTestCase {
    private func makeIsolatedState(
        sceneRouter: AppSceneRouter = AppSceneRouter(windowsProvider: { [] })
    ) -> (
        state: AppState,
        main: PiSessionController,
        sidecar: PiSessionController,
        mainKey: String,
        projectPath: String,
        cleanup: () -> Void
    ) {
        let suiteName = "app.picode.stage5tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage5-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog, sceneRouter: sceneRouter)

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "1.0.3",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let projectPath = CanonicalPath.of(tempDir.appendingPathComponent("repo").path)
        try? FileManager.default.createDirectory(atPath: projectPath, withIntermediateDirectories: true)

        let sessionRef = SessionRef(
            id: "stage5-main-1",
            sessionId: "stage5-main-1",
            filePath: nil,
            name: "Stage 5 Browser Session",
            cwd: projectPath,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: "Preview the dashboard locally",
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
        main.configureForPreview(sessionName: "Stage 5 Browser Session", sessionId: "stage5-main-1", connection: .connected)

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
        sidecar.configureForPreview(sessionName: "Sidecar", sessionId: "stage5-sidecar-1", connection: .connected)

        let mainKey = sessionRef.controllerKey
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: mainKey,
            controllers: [mainKey: main]
        )
        _ = state.registerSidecarControllerForTesting(sidecar, forMainKey: mainKey)

        return (state, main, sidecar, mainKey, projectPath, {
            state.browserSessions.stopAll()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        })
    }

    // MARK: - AppSceneRouter (4 single-instance scenes)

    func testAppSceneRouterSupportsAllFourScenesAndExcludesBrowserFromMainLookup() {
        let browserWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 680),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: true
        )
        browserWindow.identifier = NSUserInterfaceItemIdentifier(BrowserWindowScene.id)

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

        let router = AppSceneRouter(windowsProvider: { [browserWindow, sidecarWindow, settingsWindow] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }

        XCTAssertNil(router.findMainWindow(), "Browser, Sidecar, and Settings windows must never be matched as MainWindow")
        XCTAssertFalse(router.isBrowserWindowVisible)

        router.openBrowserWindow()
        router.openSidecarWindow()
        router.openSettings()
        router.showMainWindow()

        XCTAssertEqual(
            openedIDs,
            [BrowserWindowScene.id, SidecarWindowScene.id, SettingsWindowScene.id, MainWindowScene.id]
        )
    }

    // MARK: - Zero-reload pop-out & dock-back

    func testBrowserPopOutAndDockBackPreservesExactWebViewInstance() {
        let router = AppSceneRouter(windowsProvider: { [] })
        var openedIDs: [String] = []
        router.registerOpenWindowHandler { id in
            openedIDs.append(id)
        }
        let (state, _, _, _, _, cleanup) = makeIsolatedState(sceneRouter: router)
        defer { cleanup() }

        guard let tab = state.openBrowserTab(url: nil, profileMode: .ephemeral) else {
            XCTFail("Expected browser tab to open")
            return
        }
        let originalWebViewIdentity = ObjectIdentifier(tab.webView)
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .browser(id: tab.id))

        state.popOutBrowserTab(tab.id)
        XCTAssertEqual(state.poppedOutBrowserTabID, tab.id)
        XCTAssertEqual(openedIDs, [BrowserWindowScene.id])
        XCTAssertEqual(ObjectIdentifier(state.browserSessions.tab(id: tab.id)!.webView), originalWebViewIdentity)

        state.dockBackBrowserTab()
        XCTAssertNil(state.poppedOutBrowserTabID)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .browser(id: tab.id))
        XCTAssertEqual(ObjectIdentifier(state.browserSessions.tab(id: tab.id)!.webView), originalWebViewIdentity)

        // Closing the standalone Browser window via red traffic light also preserves the live tab.
        state.popOutBrowserTab(tab.id)
        state.handleBrowserWindowDidClose()
        XCTAssertNil(state.poppedOutBrowserTabID)
        XCTAssertNotNil(state.browserSessions.tab(id: tab.id))
        XCTAssertEqual(ObjectIdentifier(state.browserSessions.tab(id: tab.id)!.webView), originalWebViewIdentity)
    }

    // MARK: - Ephemeral session key migration

    func testBrowserSessionMigrationPreservesTabsAndDetectedURLs() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage5-migrate-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let manager = BrowserSessionManager(historyFileURL: tempDir.appendingPathComponent("history.json"))
        defer { manager.stopAll() }

        let oldKey = "new:/tmp/demo-app"
        let newKey = "/tmp/sessions/persisted-1.jsonl"
        let tab = manager.createTab(forSessionKey: oldKey, projectPath: "/tmp/demo-app", profileMode: .ephemeral)
        let webViewID = ObjectIdentifier(tab.webView)
        manager.recordDetectedDevURLs([URL(string: "http://localhost:5173")!], forSessionKey: oldKey)

        manager.migrate(from: oldKey, to: newKey)

        XCTAssertTrue(manager.tabs(forSessionKey: oldKey).isEmpty)
        XCTAssertEqual(manager.tabs(forSessionKey: newKey).map(\.id), [tab.id])
        XCTAssertEqual(ObjectIdentifier(manager.tab(id: tab.id)!.webView), webViewID)
        XCTAssertEqual(
            manager.detectedDevURLs(forSessionKey: newKey).map(\.absoluteString),
            ["http://localhost:5173"]
        )
    }

    // MARK: - Programmatic Composer attachment injection & Undo

    func testComposerAttachmentInjectionAndUndo() {
        let (_, main, sidecar, _, _, cleanup) = makeIsolatedState()
        defer { cleanup() }

        let pngPayload = Data([0x89, 0x50, 0x4E, 0x47]).base64EncodedString()
        let attachment = Attachment(
            kind: .image,
            fileName: "browser-screenshot-test.png",
            mimeType: "image/png",
            byteSize: 4,
            path: nil,
            imageData: pngPayload,
            textContent: nil,
            error: nil
        )

        let undoMain = main.injectComposerAttachment(attachment)
        let firstBatch = main.consumeComposerAttachmentMutations()
        XCTAssertEqual(firstBatch.added.map(\.id), [attachment.id])
        XCTAssertTrue(firstBatch.removedIDs.isEmpty)

        // Sidecar remains completely isolated.
        let sidecarBatch = sidecar.consumeComposerAttachmentMutations()
        XCTAssertTrue(sidecarBatch.added.isEmpty)

        // Undo schedules clean removal.
        undoMain()
        let undoBatch = main.consumeComposerAttachmentMutations()
        XCTAssertTrue(undoBatch.added.isEmpty)
        XCTAssertEqual(undoBatch.removedIDs, [attachment.id])
    }

    // MARK: - Link routing policy dispatch

    func testLinkRoutingPolicyOpensLocalDevURLInBuiltInPanel() {
        let (state, _, _, mainKey, _, cleanup) = makeIsolatedState()
        defer { cleanup() }

        state.preferences.browserLinkRoutingPolicy = .localDevOnly
        state.openWebURL(URL(string: "http://localhost:5173/dashboard")!)

        let tabs = state.browserSessions.tabs(forSessionKey: mainKey)
        XCTAssertEqual(tabs.count, 1)
        XCTAssertEqual(tabs.first?.currentURL?.absoluteString, "http://localhost:5173/dashboard")
        XCTAssertTrue(state.isInspectorVisible)

        // Re-opening the same URL reuses the existing tab instead of duplicating.
        state.openWebURL(URL(string: "http://localhost:5173/dashboard")!)
        XCTAssertEqual(state.browserSessions.tabs(forSessionKey: mainKey).count, 1)
    }

    // MARK: - Dynamic Browser Inspector width cap

    func testBrowserInspectorMaxWidthExceedsStaticCapWhilePreservingCenterRoom() {
        let normalCap = AppState.maxInspectorWidth(
            windowWidth: 1600,
            sidebarVisible: true,
            sidebarWidth: 268,
            isBrowserActive: false
        )
        let browserCap = AppState.maxInspectorWidth(
            windowWidth: 1600,
            sidebarVisible: true,
            sidebarWidth: 268,
            isBrowserActive: true
        )

        XCTAssertEqual(normalCap, AppState.maxInspectorWidthCap)
        XCTAssertGreaterThan(browserCap, AppState.maxInspectorWidthCap)
        XCTAssertEqual(browserCap, 1600 - 268 - AppState.minCenterColumnWidth)
    }

    // MARK: - Browser annotation creation & jump-to-source

    func testBrowserElementAnnotationAndJumpToAnnotation() {
        let (state, main, _, _, _, cleanup) = makeIsolatedState()
        defer { cleanup() }

        guard let tab = state.openBrowserTab(url: nil, profileMode: .ephemeral) else {
            XCTFail("Expected browser tab")
            return
        }
        state.openInspectorTab(.changes, line: nil)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .changes)

        let element = BrowserPickedElement(
            pageURL: "http://localhost:5173/settings",
            pageTitle: "Settings",
            selector: "button.save-btn",
            tagName: "button",
            idAttribute: nil,
            classNames: ["save-btn"],
            textPreview: "Save",
            outerHTMLSnippet: "<button class=\"save-btn\">Save</button>",
            boundingRect: CGRect(x: 10, y: 20, width: 80, height: 32),
            computedStyles: ["display": "inline-flex"],
            frameworkHint: "React <SaveButton> (src/Settings.tsx:48)",
            pickToken: nil
        )

        state.addBrowserElementToAnnotations(element, tabID: tab.id)
        XCTAssertEqual(main.reviewAnnotations.count, 1)
        let annotation = main.reviewAnnotations[0]

        state.jumpToAnnotation(annotation)
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .browser(id: tab.id))
    }
}
