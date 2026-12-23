import Foundation
import Synchronization
import Testing
@testable import PieCore

@MainActor
private final class StubPreferencesPort: SessionPreferencesPort {
    var defaultModelByHarness: [String: String] = [:]
    var defaultModelQualifiedID: String? = nil
    var defaultThinkingLevel: String? = nil
    var extraLaunchArguments: String = ""
    var browserAgentAutomationEnabled: Bool = false
    var visualRepliesPromptHintEnabled: Bool = false
    var recordRPCPayloads: Bool = false
    var checkpointEnabled: Bool = false
    func persist() {}
}

private final class StubTokenStoreForUnified: RemoteTokenStore, @unchecked Sendable {
    func saveToken(_ token: String, for hostID: String) throws {}
    func loadToken(for hostID: String) -> String? { "stub-token" }
    func deleteToken(for hostID: String) {}
}

private final class StubAgentRuntime: AgentRuntime, @unchecked Sendable {
    var descriptor: HarnessDescriptor = .descriptor(for: .pi)
    var recordsPayloads: Bool = false

    private let lock = NSLock()
    private var _sentCommands: [RPCCommand] = []
    private var _sentRaw: [JSONValue] = []
    private var _resubscribeCalls = 0
    private var _resubscribeBeforeFirstRPCCommand = false
    private var _onEvent: ((PiEvent, JSONValue) -> Void)?
    private var _onDisconnect: ((RuntimeDisconnectReason) -> Void)?
    private var _onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
    private var _onStderr: ((String) -> Void)?
    private var _onProtocolError: ((String) -> Void)?
    private var _onResponseWithoutID: ((RPCResponse) -> Void)?
    private var _onPayloadRecord: ((String) -> Void)?
    private var _onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)?
    private var _onDaemonEvent: ((JSONValue) -> Void)?

    var sentCommands: [RPCCommand] { lock.withLock { _sentCommands } }
    var sentRaw: [JSONValue] { lock.withLock { _sentRaw } }
    var resubscribeCalls: Int { lock.withLock { _resubscribeCalls } }
    var resubscribeBeforeFirstRPCCommand: Bool { lock.withLock { _resubscribeBeforeFirstRPCCommand } }

    var onEvent: ((PiEvent, JSONValue) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }
    var onDisconnect: ((RuntimeDisconnectReason) -> Void)? {
        get { lock.withLock { _onDisconnect } }
        set { lock.withLock { _onDisconnect = newValue } }
    }
    var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)? {
        get { lock.withLock { _onConnectionStateChanged } }
        set { lock.withLock { _onConnectionStateChanged = newValue } }
    }
    var onStderr: ((String) -> Void)? {
        get { lock.withLock { _onStderr } }
        set { lock.withLock { _onStderr = newValue } }
    }
    var onProtocolError: ((String) -> Void)? {
        get { lock.withLock { _onProtocolError } }
        set { lock.withLock { _onProtocolError = newValue } }
    }
    var onResponseWithoutID: ((RPCResponse) -> Void)? {
        get { lock.withLock { _onResponseWithoutID } }
        set { lock.withLock { _onResponseWithoutID = newValue } }
    }
    var onPayloadRecord: ((String) -> Void)? {
        get { lock.withLock { _onPayloadRecord } }
        set { lock.withLock { _onPayloadRecord = newValue } }
    }
    var onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)? {
        get { lock.withLock { _onSnapshotSynced } }
        set { lock.withLock { _onSnapshotSynced = newValue } }
    }
    var onDaemonEvent: ((JSONValue) -> Void)? {
        get { lock.withLock { _onDaemonEvent } }
        set { lock.withLock { _onDaemonEvent = newValue } }
    }

    func start() throws {}
    func stop() {}
    func resubscribe() async {
        lock.withLock {
            _resubscribeCalls += 1
            if _sentCommands.isEmpty {
                _resubscribeBeforeFirstRPCCommand = true
            }
        }
    }

    func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
        lock.withLock { _sentCommands.append(command) }
        switch command {
        case .getState:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string("get_state"),
                "success": .bool(true),
                "data": .object([
                    "sessionId": .string("sess_1"),
                    "isStreaming": .bool(false),
                ]),
            ]))
        case .getMessages:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string("get_messages"),
                "success": .bool(true),
                "data": .object(["messages": .array([])]),
            ]))
        case .prompt:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string("prompt"),
                "success": .bool(true),
                "data": .object(["disposition": .string("started")]),
            ]))
        default:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string(command.name),
                "success": .bool(true),
                "data": .object([:]),
            ]))
        }
    }

    func sendRaw(_ payload: JSONValue) {
        lock.withLock { _sentRaw.append(payload) }
    }
}

private final class StubRuntimeFactory: SessionRuntimeFactory, @unchecked Sendable {
    let remoteTarget: RemoteSessionTarget?
    let runtime: StubAgentRuntime

    init(remoteTarget: RemoteSessionTarget?, runtime: StubAgentRuntime) {
        self.remoteTarget = remoteTarget
        self.runtime = runtime
    }

    @MainActor
    func makeRuntime(context: SessionRuntimeLaunchContext) throws -> any AgentRuntime {
        runtime
    }
}

private final class StubWorkspaceBackend: WorkspaceBackend, @unchecked Sendable {
    let capabilities: WorkspaceCapabilities
    let remoteTarget: RemoteSessionTarget?
    var preparedBlobIDs: [String]
    var takeoverCalled = false

    init(
        capabilities: WorkspaceCapabilities,
        remoteTarget: RemoteSessionTarget?,
        preparedBlobIDs: [String] = []
    ) {
        self.capabilities = capabilities
        self.remoteTarget = remoteTarget
        self.preparedBlobIDs = preparedBlobIDs
    }

    func fetchWorkspaceGitState(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor],
        previousSelectedRoot: String?
    ) async -> GitWorkspaceState {
        GitWorkspaceState()
    }

    func branches(directory: String) async -> (branches: [String], defaultBaseRef: String?) { ([], nil) }
    func resolveDefaultBaseRef(directory: String) async -> String? { nil }
    func diff(directory: String, path: String, source: DiffSource, status: GitFileChange.Status, ignoreWhitespace: Bool) async -> String { "" }
    func fullDiff(directory: String) async -> String { "" }
    func branchChanges(directory: String, baseRef: String) async -> [GitFileChange] { [] }
    func branchDiff(directory: String, path: String, baseRef: String, ignoreWhitespace: Bool) async -> String { "" }
    func applyHunk(directory: String, patch: String, cached: Bool, reverse: Bool) async -> String? { nil }
    func commitChanges(directory: String, message: String, stageAll: Bool, amend: Bool) async -> GitWriteResult {
        GitWriteResult(success: true, output: "ok", errorMessage: nil, commitSHA: nil)
    }
    func listFileTree(path: String?, maxDepth: Int?, maxEntries: Int?) async throws -> RemoteFileTreeResponse {
        RemoteFileTreeResponse(workspaceId: "ws_1", basePath: path ?? "", entries: [], truncated: false)
    }
    func readFileContent(path: String, startLine: Int?, endLine: Int?, maxBytes: Int?) async throws -> RemoteFileContentResponse {
        RemoteFileContentResponse(workspaceId: "ws_1", path: path, content: "", totalLines: 0, startLine: 1, endLine: 0, truncated: false)
    }
    func searchFiles(query: String, limit: Int) async throws -> [WorkspaceFileSearchMatch] { [] }
    func preparePromptImages(_ attachments: [PieCore.Attachment]) async throws -> PreparedPromptImages {
        PreparedPromptImages(inlineImages: [], blobIds: preparedBlobIDs)
    }
    func takeoverSession(_ sessionID: String) async throws -> OpenRemoteSessionResponse {
        takeoverCalled = true
        return OpenRemoteSessionResponse(
            sessionId: sessionID,
            epoch: 1,
            seq: 0,
            snapshot: RemoteInteractiveSnapshot(
                sessionId: sessionID,
                profile: .interactive,
                sessionKind: .main,
                cwd: remoteTarget?.cwd ?? "/srv/demo"
            )
        )
    }
}

@Suite("PieCore Unified PiSessionController")
struct UnifiedSessionControllerTests {
    private func makeRemoteTarget(
        profile: RemoteSessionProfile,
        scopes: Set<RemoteScope> = [
            .hostRead, .sessionRead, .sessionWrite, .approvalDecide,
            .gitRead, .gitWrite, .filesRead, .permissionMode,
        ]
    ) -> RemoteSessionTarget {
        let baseURL = URL(string: "https://remote.local:8443")!
        let host = HostDescriptor(
            id: "host_1",
            displayName: "Devbox",
            hostname: "devbox.local",
            os: "linux",
            arch: "aarch64",
            serverVersion: "0.9.0",
            routes: [HostRoute(kind: .lanDirect, baseURL: baseURL, priority: 10)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs],
            deviceId: "dev_1",
            deviceName: "Test Client",
            role: scopes.contains(.sessionWrite) ? .owner : .observer,
            scopes: Array(scopes)
        )
        let supervisor = RemoteConnectionSupervisor(host: host, tokenStore: StubTokenStoreForUnified())
        return RemoteSessionTarget(
            hostID: host.id,
            hostDisplayName: host.displayName,
            sessionID: "sess_bg_1",
            workspaceID: "ws_1",
            cwd: "/srv/demo",
            initialProfile: profile,
            isLocalManagedDaemon: false,
            grantedScopes: scopes,
            hostCapabilities: host.capabilities,
            supervisor: supervisor
        )
    }

    @Test("Background profile suppresses RPC refresh, hydrates DaemonSessionSnapshot, streams DaemonEvents, and takes over cleanly")
    @MainActor
    func testBackgroundProfileSuppressesRPCRefreshHydratesSnapshotStreamsDaemonEventsAndTakeover() async {
        let target = makeRemoteTarget(profile: .background)
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: target, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .gitBranchReview, .fileTreeAndRead, .fileSearch, .blobAttachments, .backgroundTakeover],
            remoteTarget: target
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: target.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )

        await controller.start()

        // 1. Background profile must NOT fire pi-rpc refresh commands before takeover.
        #expect(controller.sessionProfile == .background)
        #expect(controller.isBackgroundDaemonSession == true)
        #expect(runtime.sentCommands.isEmpty)

        // 2. Deliver DaemonSessionSnapshot with 2 messages + 1 pending approval.
        let snapshot: JSONValue = .object([
            "sessionId": .string("sess_bg_1"),
            "cwd": .string("/srv/demo"),
            "isRunning": .bool(true),
            "messages": .array([
                .object([
                    "role": .string("user"),
                    "content": .string("Run the test suite"),
                ]),
                .object([
                    "role": .string("assistant"),
                    "content": .array([
                        .object(["type": .string("text"), "text": .string("Starting tests now.")]),
                    ]),
                ]),
            ]),
            "pendingApprovals": .array([
                .object([
                    "approvalId": .string("appr_1"),
                    "sessionId": .string("sess_bg_1"),
                    "runId": .string("run_1"),
                    "toolCallId": .string("tc_1"),
                    "toolName": .string("bash"),
                    "canonicalArgsJson": .string("{\"command\":\"cargo test\"}"),
                    "summary": .string("Run cargo test"),
                    "status": .string("pending"),
                    "createdAtMs": .number(1_700_000_000_000),
                    "expiresAtMs": .number(1_700_000_600_000),
                ]),
            ]),
        ])
        controller.applyDaemonSnapshot(snapshot)

        #expect(controller.transcript.items.count == 2)
        #expect(controller.pendingDaemonApprovals.count == 1)
        #expect(controller.pendingDaemonApprovals.first?.id == "appr_1")
        #expect(controller.pendingDaemonApprovals.first?.toolName == "bash")

        // 3. Stream live DaemonEvents (ToolStart, ToolEnd, TextDelta, ApprovalResolved).
        controller.applyDaemonEvent(.object([
            "event": .string("toolStart"),
            "sessionId": .string("sess_bg_1"),
            "toolCallId": .string("tc_1"),
            "toolName": .string("bash"),
            "argsJson": .string("{\"command\":\"cargo test\"}"),
        ]))
        controller.applyDaemonEvent(.object([
            "event": .string("toolEnd"),
            "sessionId": .string("sess_bg_1"),
            "toolCallId": .string("tc_1"),
            "toolName": .string("bash"),
            "outputPreview": .string("test result: ok."),
            "isError": .bool(false),
        ]))
        controller.applyDaemonEvent(.object([
            "event": .string("textDelta"),
            "sessionId": .string("sess_bg_1"),
            "delta": .string("All tests passed!"),
        ]))
        controller.applyDaemonEvent(.object([
            "event": .string("approvalResolved"),
            "sessionId": .string("sess_bg_1"),
            "approval": .object([
                "approvalId": .string("appr_1"),
                "status": .string("approved"),
            ]),
        ]))

        #expect(controller.pendingDaemonApprovals.isEmpty)
        let hasCompletedTool = controller.transcript.items.contains { item in
            item.kind == .toolCall && item.toolCallId == "tc_1" && item.toolStatus == .success
        }
        let hasAssistantText = controller.transcript.items.contains { item in
            item.kind == .assistant && item.text.contains("All tests passed!")
        }
        #expect(hasCompletedTool)
        #expect(hasAssistantText)
        #expect(runtime.sentCommands.isEmpty)

        // 4. Take over background session -> flips to .interactive and runs refreshAll() RPCs.
        let tookOver = await controller.takeoverBackgroundSession()
        #expect(tookOver == true)
        #expect(backend.takeoverCalled == true)
        #expect(controller.sessionProfile == .interactive)
        #expect(controller.isBackgroundDaemonSession == false)
        #expect(runtime.sentCommands.contains(where: { $0.name == "get_state" }))
    }

    @Test("Remote prompt send uploads image attachments via WorkspaceBackend and transmits blobIds")
    @MainActor
    func testRemoteImageAttachmentsUseBlobIdsOnPrompt() async {
        let target = makeRemoteTarget(profile: .interactive)
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: target, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .fileTreeAndRead, .fileSearch, .blobAttachments],
            remoteTarget: target,
            preparedBlobIDs: ["blob_42"]
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: target.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )

        await controller.start()

        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let pngAttachment = PieCore.Attachment(
            kind: .image,
            fileName: "snap.png",
            mimeType: "image/png",
            byteSize: pngBytes.count,
            imageData: pngBytes.base64EncodedString()
        )
        let sent = await controller.send(text: "check this", attachments: [pngAttachment])
        #expect(sent == true)

        let promptCmd = runtime.sentCommands.first { $0.name == "prompt" }
        #expect(promptCmd != nil)
        if case .prompt(_, let images, let blobIds, _) = promptCmd {
            #expect(images.isEmpty)
            #expect(blobIds == ["blob_42"])
        } else {
            Issue.record("Expected RPCCommand.prompt")
        }
    }

    @Test("Observer remote session blocks send and write mutations without dispatching RPC")
    @MainActor
    func testObserverRemoteSessionBlocksSendAndMutations() async {
        let target = makeRemoteTarget(profile: .interactive, scopes: [.hostRead, .sessionRead, .gitRead, .filesRead])
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: target, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .gitBranchReview, .fileTreeAndRead, .fileSearch],
            remoteTarget: target
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: target.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )

        await controller.start()
        let commandsBeforeSend = runtime.sentCommands.count

        #expect(controller.canWriteSession == false)
        #expect(controller.canWriteGit == false)
        #expect(controller.canReadGit == true)
        #expect(controller.canReadFiles == true)

        let sent = await controller.send(text: "attempt write", attachments: [])
        #expect(sent == false)
        #expect(runtime.sentCommands.count == commandsBeforeSend)
    }

    @Test("Interactive snapshot hydrates pending tool permissions and extension dialogs")
    @MainActor
    func testInteractiveSnapshotHydratesPendingInteractions() async {
        let target = makeRemoteTarget(profile: .interactive)
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: target, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .fileTreeAndRead],
            remoteTarget: target
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: target.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )

        controller.applyInteractiveSnapshotInteractions(.object([
            "pendingPermissions": .array([
                .object([
                    "id": .string("perm-snap-1"),
                    "toolCallId": .string("tc-1"),
                    "toolName": .string("write"),
                    "summary": .string("Write src/main.rs"),
                    "risk": .string("high"),
                    "mode": .string("default"),
                    "args": .object(["path": .string("src/main.rs")]),
                ]),
            ]),
            "pendingExtensionUi": .array([
                .object([
                    "id": .string("dlg-1"),
                    "method": .string("confirm"),
                    "title": .string("Proceed?"),
                    "message": .string("Confirm migration"),
                ]),
            ]),
        ]))

        #expect(controller.pendingPermissionRequests.count == 1)
        #expect(controller.pendingPermissionRequests.first?.id == "perm-snap-1")
        #expect(controller.pendingPermissionRequests.first?.primaryDetail == "src/main.rs")
        #expect(controller.dialogs.count == 1)
        #expect(controller.dialogs.first?.id == "dlg-1")
        #expect(controller.dialogs.first?.title == "Proceed?")
    }

    @Test("Takeover re-subscribes runtime off background stream before hydrating interactive RPC")
    @MainActor
    func testTakeoverResubscribesRuntimeBeforeHydratingInteractiveState() async {
        let target = makeRemoteTarget(profile: .background)
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: target, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .backgroundTakeover],
            remoteTarget: target
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: target.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )

        await controller.start()
        #expect(runtime.resubscribeCalls == 0)

        let tookOver = await controller.takeoverBackgroundSession()
        #expect(tookOver == true)
        #expect(runtime.resubscribeCalls == 1)
        #expect(runtime.resubscribeBeforeFirstRPCCommand == true)
    }

    @Test("Controller mutation methods enforce canDecideApprovals, canChangePermissionMode, and canWriteSession")
    @MainActor
    func testControllerMutationMethodsEnforceRemoteScopes() async {
        let observerTarget = makeRemoteTarget(profile: .interactive, scopes: [.hostRead, .sessionRead, .gitRead, .filesRead])
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: observerTarget, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .fileTreeAndRead],
            remoteTarget: observerTarget
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: observerTarget.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )
        await controller.start()

        // Seed a pending permission + dialog via interactive snapshot.
        controller.applyInteractiveSnapshotInteractions(.object([
            "pendingPermissions": .array([
                .object([
                    "id": .string("perm-obs-1"),
                    "toolCallId": .string("tc-1"),
                    "toolName": .string("bash"),
                    "summary": .string("Run rm"),
                    "risk": .string("high"),
                    "mode": .string("default"),
                ]),
            ]),
            "pendingExtensionUi": .array([
                .object([
                    "id": .string("dlg-obs-1"),
                    "method": .string("confirm"),
                    "title": .string("Delete?"),
                ]),
            ]),
        ]))
        let rawBefore = runtime.sentRaw.count
        let cmdBefore = runtime.sentCommands.count
        let modeBefore = controller.permissionMode

        // Observer cannot decide permissions, change permission mode, answer dialogs, or mutate session.
        let perm = try! #require(controller.pendingPermissionRequests.first)
        controller.respondToPermission(perm, decision: .allowOnce)
        #expect(controller.pendingPermissionRequests.count == 1)
        #expect(runtime.sentRaw.count == rawBefore)

        await controller.setPermissionMode(.bypass)
        #expect(controller.permissionMode == modeBefore)
        #expect(runtime.sentCommands.count == cmdBefore)

        let dlg = try! #require(controller.dialogs.first)
        controller.confirm(dlg, confirmed: true)
        #expect(controller.dialogs.count == 1)
        #expect(runtime.sentRaw.count == rawBefore)

        await controller.setThinkingLevel("high")
        await controller.newSession()
        #expect(runtime.sentCommands.count == cmdBefore)
    }

    @Test("Background messageAdded preserves transient tool/error items and runFinished handles deferredForApproval")
    @MainActor
    func testBackgroundMessageAddedPreservesTransientItemsAndDeferredApproval() async {
        let target = makeRemoteTarget(profile: .background)
        let runtime = StubAgentRuntime()
        let factory = StubRuntimeFactory(remoteTarget: target, runtime: runtime)
        let backend = StubWorkspaceBackend(
            capabilities: [.gitStatusAndDiff, .backgroundTakeover],
            remoteTarget: target
        )
        let drafts = DraftStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("drafts-\(UUID().uuidString).json"))
        let controller = PiSessionController(
            projectPath: target.cwd,
            sessionFile: nil,
            runtimeFactory: factory,
            workspaceBackend: backend,
            preferences: StubPreferencesPort(),
            drafts: drafts
        )

        await controller.start()
        controller.applyDaemonEvent(.object([
            "event": .string("toolStart"),
            "toolCallId": .string("tc-bg-1"),
            "toolName": .string("bash"),
            "argsJson": .string(#"{"command":"cargo check"}"#),
        ]))
        controller.applyDaemonEvent(.object([
            "event": .string("toolEnd"),
            "toolCallId": .string("tc-bg-1"),
            "toolName": .string("bash"),
            "outputPreview": .string("Finished"),
            "isError": .bool(false),
        ]))
        // Next messageAdded (e.g. assistant prose without embedded toolCall block) must NOT erase bg-tool-tc-bg-1!
        controller.applyDaemonEvent(.object([
            "event": .string("messageAdded"),
            "message": .object([
                "role": .string("assistant"),
                "content": .string("Checked the build."),
            ]),
        ]))
        #expect(controller.items.contains(where: { $0.kind == .toolCall && $0.toolCallId == "tc-bg-1" }))
        #expect(controller.items.contains(where: { $0.kind == .assistant && $0.text == "Checked the build." }))

        // runFinished with deferredForApproval: true settles streaming cleanly without crashing or fabricating fake summary prose.
        controller.applyDaemonEvent(.object([
            "event": .string("runFinished"),
            "claimId": .string("claim-1"),
            "deferredForApproval": .bool(true),
        ]))
        #expect(controller.isStreaming == false)
        #expect(controller.lastError == nil)
    }
}
