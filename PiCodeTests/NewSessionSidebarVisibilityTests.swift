//
//  NewSessionSidebarVisibilityTests.swift
//  PiCodeTests
//
//  Regression tests ensuring a newly created session stays visible in the left
//  sidebar across every phase: deferred `sessionFile` allocation before first
//  send, immediate persistence on user `message_end` (while the turn is still
//  streaming), background switching, auto-title updates, aborted turns, and
//  collapsed-project auto-expansion.
//

import Foundation
import PieCore
import XCTest
@testable import Pie

@MainActor
final class NewSessionSidebarVisibilityTests: XCTestCase {

    // MARK: - Mock Runtime

    private final class MockAgentRuntime: AgentRuntime, @unchecked Sendable {
        let descriptor: HarnessDescriptor = .descriptor(for: .pi)
        var onEvent: ((PiEvent, JSONValue) -> Void)?
        var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
        var onDisconnect: ((RuntimeDisconnectReason) -> Void)?
        var onStderr: ((String) -> Void)?
        var onProtocolError: ((String) -> Void)?
        var onResponseWithoutID: ((RPCResponse) -> Void)?
        var onPayloadRecord: ((String) -> Void)?
        var recordsPayloads = false

        private let lock = NSLock()
        private var _sessionFile: String?
        private var _sessionId: String?
        private var _sessionName: String?

        func configureState(sessionFile: String?, sessionId: String?, sessionName: String? = nil) {
            lock.withLock {
                _sessionFile = sessionFile
                _sessionId = sessionId
                _sessionName = sessionName
            }
        }

        func start() throws {}
        func stop() {}
        func sendRaw(_ payload: JSONValue) {}

        func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
            switch command {
            case .getState:
                let (file, sid, name): (String?, String?, String?) = lock.withLock {
                    (_sessionFile, _sessionId, _sessionName)
                }
                var data: [String: JSONValue] = [
                    "isStreaming": .bool(false),
                    "isCompacting": .bool(false),
                    "messageCount": .number(0)
                ]
                if let file { data["sessionFile"] = .string(file) }
                if let sid { data["sessionId"] = .string(sid) }
                if let name { data["sessionName"] = .string(name) }
                return RPCResponse(json: .object([
                    "type": .string("response"),
                    "command": .string("get_state"),
                    "success": .bool(true),
                    "data": .object(data)
                ]))

            case .setSessionName(let name):
                lock.withLock { _sessionName = name }
                return RPCResponse(json: .object([
                    "type": .string("response"),
                    "command": .string("set_session_name"),
                    "success": .bool(true),
                    "data": .object([:])
                ]))

            default:
                return RPCResponse(json: .object([
                    "type": .string("response"),
                    "command": .string(command.name),
                    "success": .bool(true),
                    "data": .object([:])
                ]))
            }
        }
    }

    // MARK: - Helpers

    private func makeSandbox() throws -> (
        state: AppState,
        preferences: PreferencesStore,
        drafts: DraftStore,
        installation: HarnessInstallation,
        sandbox: URL,
        projectPath: String,
        sessionsDir: URL,
        cleanup: () -> Void
    ) {
        let suiteName = "app.picode.newsession.sidebar.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let sandbox = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-newsession-\(UUID().uuidString)", isDirectory: true)
        let projectDir = sandbox.appendingPathComponent("DemoProject", isDirectory: true)
        let agentDir = sandbox.appendingPathComponent("agent", isDirectory: true)
        let sessionsDir = agentDir.appendingPathComponent("sessions", isDirectory: true)
        try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: sessionsDir, withIntermediateDirectories: true)

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: sandbox.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: sandbox.appendingPathComponent("sessions.db"))
        let router = AppSceneRouter(windowsProvider: { [] })
        let index = SessionIndex(agentDirectory: agentDir, sessionsDirectory: sessionsDir)
        let state = AppState(
            preferences: preferences,
            drafts: drafts,
            catalog: catalog,
            sceneRouter: router,
            index: index
        )

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.6",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let projectPath = CanonicalPath.of(projectDir.path)
        preferences.rememberAddedProject(projectPath)
        preferences.persist()

        let cleanup: () -> Void = {
            state.stopAllSessions()
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: sandbox)
        }
        return (state, preferences, drafts, installation, sandbox, projectPath, sessionsDir, cleanup)
    }

    // MARK: - Tests

    func testEphemeralRowRemainsVisibleWhenDeferredSessionFileIsAllocatedBeforeDiskMaterialization() async throws {
        let (state, preferences, drafts, installation, _, projectPath, sessionsDir, cleanup) = try makeSandbox()
        defer { cleanup() }

        let deferredPath = sessionsDir
            .appendingPathComponent(PiPaths.workspaceBucketName(for: projectPath), isDirectory: true)
            .appendingPathComponent("2026-12-22T06-00-00-000Z_deferred-1.jsonl")
            .path

        let controller = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        let mock = MockAgentRuntime()
        mock.configureState(sessionFile: deferredPath, sessionId: "deferred-1")
        controller.debugAttachMockRuntime(mock)

        // Simulate `pi-rs` startup `get_state` returning a pre-allocated deferred path
        // before any `.jsonl` file exists on disk.
        await controller.refreshState()
        XCTAssertEqual(controller.sessionFile, deferredPath)
        XCTAssertEqual(controller.sessionId, "deferred-1")

        let key = AppState.ephemeralKey(projectPath: projectPath, id: "abcd1234")
        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "DemoProject",
            sessions: [],
            addedAt: Date()
        )
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: key,
            controllers: [key: controller]
        )

        // Before the user sends anything: an empty selected `"new:..."` draft must NOT
        // appear as a placeholder "New session · in memory" row in the sidebar.
        let beforeSend = state.ephemeralSessions(
            forProjectID: projectPath,
            projectPath: projectPath,
            persistedSessions: []
        )
        XCTAssertTrue(beforeSend.isEmpty, "Empty unsent new-chat draft should not show an in-memory sidebar row")

        // Once the user sends a prompt (turn started / transcript item recorded) but
        // before disk persistence: ephemeral row MUST remain visible even though `sessionFile != nil`.
        controller.configureForPreview(
            sessionId: "deferred-1",
            connection: .connected,
            runtime: .working,
            items: [TranscriptItem(id: "u1", kind: .user, text: "Hello")],
            isStreaming: true
        )
        let beforeIndex = state.ephemeralSessions(
            forProjectID: projectPath,
            projectPath: projectPath,
            persistedSessions: []
        )
        XCTAssertEqual(beforeIndex.count, 1)
        XCTAssertEqual(beforeIndex[0].id, key)
        XCTAssertEqual(beforeIndex[0].controllerKey, key)
        XCTAssertNil(beforeIndex[0].filePath)
        XCTAssertTrue(beforeIndex[0].isEphemeral)
        XCTAssertEqual(beforeIndex[0].firstUserMessage, "Hello")

        // Once the persisted session appears in `project.sessions`, no duplicate ephemeral row is emitted.
        let persisted = SessionRef(
            id: "deferred-1",
            sessionId: "deferred-1",
            filePath: deferredPath,
            name: nil,
            cwd: projectPath,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: "Hello",
            harnessID: .pi
        )
        let afterIndex = state.ephemeralSessions(
            forProjectID: projectPath,
            projectPath: projectPath,
            persistedSessions: [persisted]
        )
        XCTAssertTrue(afterIndex.isEmpty)
    }

    func testUserMessageEndNotifiesMetadataChangedAndMigratesNewSessionIntoSidebarImmediately() async throws {
        let (state, preferences, drafts, installation, _, projectPath, sessionsDir, cleanup) = try makeSandbox()
        defer { cleanup() }

        let bucketDir = sessionsDir.appendingPathComponent(
            PiPaths.workspaceBucketName(for: projectPath),
            isDirectory: true
        )
        try FileManager.default.createDirectory(at: bucketDir, withIntermediateDirectories: true)
        let sessionFileURL = bucketDir.appendingPathComponent("2026-12-22T06-05-00-000Z_live-001.jsonl")

        let controller = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        let mock = MockAgentRuntime()
        mock.configureState(sessionFile: sessionFileURL.path, sessionId: "live-001")
        controller.debugAttachMockRuntime(mock)
        await controller.refreshState()

        let ephemeralKey = AppState.ephemeralKey(projectPath: projectPath, id: "live0001")
        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "DemoProject",
            sessions: [],
            addedAt: Date()
        )
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: ephemeralKey,
            controllers: [ephemeralKey: controller]
        )

        var metadataChangedCount = 0
        controller.onSessionMetadataChanged = {
            metadataChangedCount += 1
        }

        // Simulate user clicking Send: `pi-rs` starts the agent, materializes the v4 JSONL
        // journal on disk with the first user message, and emits `message_end` (user)
        // while the assistant response is still in flight.
        controller.debugHandleEvent(.agentStart())
        let jsonl = """
        {"kind":"header","version":4,"id":"live-001","createdAt":1766383500000,"cwd":"\(projectPath)"}
        {"kind":"entry","lane":"main","id":"e1","seq":1,"timestamp":1766383500100,"type":"message","message":{"role":"user","content":[{"type":"text","text":"Explain sidebar indexing"}]}}
        """
        try Data((jsonl + "\n").utf8).write(to: sessionFileURL)

        let userMessage = PiMessage(raw: .object([
            "role": .string("user"),
            "content": .array([.object(["type": .string("text"), "text": .string("Explain sidebar indexing")])])
        ]))
        controller.debugHandleEvent(.messageEnd(userMessage))

        XCTAssertEqual(metadataChangedCount, 1, "User message_end must trigger sidebar index refresh immediately after Send")

        // Run index refresh while the turn is still streaming (before agent_end).
        await state.refreshIndex()

        let indexedProject = try XCTUnwrap(state.project(for: projectPath))
        XCTAssertEqual(indexedProject.sessions.count, 1)
        let indexedSession = indexedProject.sessions[0]
        XCTAssertEqual(indexedSession.sessionId, "live-001")
        XCTAssertEqual(indexedSession.firstUserMessage, "Explain sidebar indexing")
        XCTAssertEqual(
            CanonicalPath.of(try XCTUnwrap(indexedSession.filePath)),
            CanonicalPath.of(sessionFileURL.path)
        )

        let persistedKey = indexedSession.controllerKey
        XCTAssertEqual(state.selectedSessionKey, persistedKey)
        XCTAssertTrue(state.controllers[persistedKey] === controller)
        XCTAssertNil(state.controllers[ephemeralKey])
        XCTAssertTrue(state.isRunning(indexedSession), "Persisted sidebar row should reflect live streaming state")
        XCTAssertTrue(
            state.ephemeralSessions(
                forProjectID: projectPath,
                projectPath: projectPath,
                persistedSessions: indexedProject.sessions
            ).isEmpty
        )
    }

    func testBackgroundRunningNewSessionStaysVisibleAndClickableWhileEmptyAbandonedNewSessionHides() async throws {
        let (state, preferences, drafts, installation, _, projectPath, sessionsDir, cleanup) = try makeSandbox()
        defer { cleanup() }

        let persistedPath = sessionsDir.appendingPathComponent("existing.jsonl").path
        let persistedSession = SessionRef(
            id: "existing-1",
            sessionId: "existing-1",
            filePath: persistedPath,
            name: "Existing",
            cwd: projectPath,
            createdAt: Date().addingTimeInterval(-60),
            updatedAt: Date().addingTimeInterval(-60),
            messageCount: 2,
            firstUserMessage: "Earlier chat",
            harnessID: .pi
        )

        let runningNew = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        runningNew.configureForPreview(
            sessionId: "bg-new-1",
            connection: .connected,
            runtime: .working,
            items: [TranscriptItem(id: "u1", kind: .user, text: "Background running prompt")],
            isStreaming: true
        )

        let emptyAbandonedNew = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        emptyAbandonedNew.configureForPreview(
            sessionId: "bg-empty-1",
            connection: .connected,
            runtime: .idle,
            items: [],
            isStreaming: false
        )

        let runningKey = AppState.ephemeralKey(projectPath: projectPath, id: "running1")
        let emptyKey = AppState.ephemeralKey(projectPath: projectPath, id: "empty001")
        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "DemoProject",
            sessions: [persistedSession],
            addedAt: Date()
        )
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: persistedSession.controllerKey,
            controllers: [
                runningKey: runningNew,
                emptyKey: emptyAbandonedNew
            ]
        )

        let ephemerals = state.ephemeralSessions(
            forProjectID: projectPath,
            projectPath: projectPath,
            persistedSessions: [persistedSession]
        )
        XCTAssertEqual(ephemerals.count, 1)
        XCTAssertEqual(ephemerals[0].id, runningKey)
        XCTAssertEqual(ephemerals[0].firstUserMessage, "Background running prompt")
        XCTAssertTrue(state.isRunning(ephemerals[0]))

        // Clicking the background ephemeral row switches directly back to it.
        await state.open(session: ephemerals[0])
        XCTAssertEqual(state.selectedSessionKey, runningKey)
    }

    func testSetSessionNameAndNonCompletedSettledTurnNotifyMetadataChangedWithoutDuplicatingCompletedTurn() async throws {
        let (_, preferences, drafts, installation, _, projectPath, _, cleanup) = try makeSandbox()
        defer { cleanup() }

        let controller = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        let mock = MockAgentRuntime()
        controller.debugAttachMockRuntime(mock)

        var metadataChanges = 0
        var completions = 0
        controller.onSessionMetadataChanged = { metadataChanges += 1 }
        controller.onAgentCompleted = { completions += 1 }

        // 1. Naming a session (e.g., auto-generated title) triggers a sidebar refresh.
        await controller.setSessionName("Auto Generated Title")
        XCTAssertEqual(metadataChanges, 1)

        // 2. Normal assistant-completed turn fires `onAgentCompleted`, so `agentSettled`
        //    does not fire a redundant second metadata-change refresh.
        controller.debugHandleEvent(.agentStart())
        let assistantMsg = PiMessage(raw: .object([
            "role": .string("assistant"),
            "content": .array([.object(["type": .string("text"), "text": .string("Done")])])
        ]))
        controller.debugHandleEvent(.agentEnd(messages: [assistantMsg], willRetry: false))
        controller.debugHandleEvent(.agentSettled())
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(metadataChanges, 1)

        // 3. Aborted/errored turn settling without assistant completion DOES trigger
        //    `onSessionMetadataChanged` so a newly persisted file never stays hidden.
        controller.debugHandleEvent(.agentStart())
        controller.debugHandleEvent(.agentEnd(messages: [], willRetry: false))
        controller.debugHandleEvent(.agentSettled())
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(completions, 1)
        XCTAssertEqual(metadataChanges, 2)
    }

    func testStartNewSessionExpandsCollapsedProjectInSidebar() async throws {
        let (state, _, _, _, _, projectPath, _, cleanup) = try makeSandbox()
        defer { cleanup() }

        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "DemoProject",
            sessions: [],
            addedAt: Date()
        )
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [],
            selectedProjectPath: projectPath,
            selectedSessionKey: nil,
            controllers: [:]
        )
        XCTAssertFalse(state.showsChats(of: project))

        await state.startNewSession(projectPath: projectPath)

        XCTAssertTrue(state.preferences.expandedProjects.contains(projectPath))
        XCTAssertTrue(state.showsChats(of: project))
        XCTAssertTrue(state.selectedSessionKey?.hasPrefix("new:") == true)
    }
}
