import Foundation
import Synchronization
import Testing
@testable import PieCore

private final class StubGatewayURLProtocol: URLProtocol, @unchecked Sendable {
    struct RecordedRequest: Sendable {
        let method: String
        let path: String
        let query: String?
        let body: Data?
    }

    struct StubResponse: Sendable {
        let statusCode: Int
        let jsonBody: String
    }

    private struct State: Sendable {
        var requests: [RecordedRequest] = []
        var handler: (@Sendable (RecordedRequest) -> StubResponse)?
    }

    private static let state = Mutex<State>(State())

    static func configure(handler: @escaping @Sendable (RecordedRequest) -> StubResponse) {
        state.withLock {
            $0.requests.removeAll()
            $0.handler = handler
        }
    }

    static var recordedRequests: [RecordedRequest] {
        state.withLock { $0.requests }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url ?? URL(string: "https://stub.invalid/")!
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let bodyData = request.httpBody ?? Self.readBodyStream(request.httpBodyStream)
        let recorded = RecordedRequest(
            method: request.httpMethod ?? "GET",
            path: components?.path ?? url.path,
            query: components?.percentEncodedQuery,
            body: bodyData
        )
        let responseSpec = Self.state.withLock { s -> StubResponse in
            s.requests.append(recorded)
            return s.handler?(recorded) ?? StubResponse(statusCode: 500, jsonBody: #"{"error":{"code":"unhandled","message":"unhandled"}}"#)
        }

        let http = HTTPURLResponse(
            url: url,
            statusCode: responseSpec.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        )!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(responseSpec.jsonBody.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    private static func readBodyStream(_ stream: InputStream?) -> Data? {
        guard let stream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: bufferSize)
        defer { buffer.deallocate() }
        while stream.hasBytesAvailable {
            let count = stream.read(buffer, maxLength: bufferSize)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }
}

private final class StubTokenStore: RemoteTokenStore, @unchecked Sendable {
    func saveToken(_ token: String, for hostID: String) throws {}
    func loadToken(for hostID: String) -> String? { "test-token" }
    func deleteToken(for hostID: String) {}
}

@Suite("PieCore RemoteWorkspaceBackend & Protocol Extensions", .serialized)
struct RemoteWorkspaceBackendTests {
    private func makeStubTarget(
        workspaceID: String? = "ws_demo",
        cwd: String = "/remote/repos/demo",
        scopes: Set<RemoteScope> = [
            .hostRead, .sessionRead, .sessionWrite, .approvalDecide,
            .gitRead, .gitWrite, .filesRead, .permissionMode,
        ]
    ) -> (RemoteSessionTarget, RemoteGatewayClient) {
        let baseURL = URL(string: "https://remote-dev.local:8443")!
        let host = HostDescriptor(
            id: "host_1",
            displayName: "Devbox",
            hostname: "devbox.local",
            os: "linux",
            arch: "aarch64",
            serverVersion: "0.9.0",
            certSPKIFingerprint: nil,
            routes: [HostRoute(kind: .lanDirect, baseURL: baseURL, priority: 10)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs],
            deviceId: "dev_1",
            deviceName: "Test Mac",
            role: scopes.contains(.sessionWrite) ? .owner : .observer,
            scopes: Array(scopes)
        )
        let supervisor = RemoteConnectionSupervisor(host: host, tokenStore: StubTokenStore())
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubGatewayURLProtocol.self]
        let client = RemoteGatewayClient(
            baseURL: baseURL,
            bearerToken: "test-token",
            sessionConfiguration: config
        )
        let target = RemoteSessionTarget(
            hostID: host.id,
            hostDisplayName: host.displayName,
            sessionID: "sess_main_1",
            workspaceID: workspaceID,
            cwd: cwd,
            initialProfile: .interactive,
            isLocalManagedDaemon: false,
            grantedScopes: scopes,
            hostCapabilities: host.capabilities,
            supervisor: supervisor
        )
        return (target, client)
    }

    @Test("Maps remote git status, branches, and branch changes keyed to remote cwd without touching local disk")
    func testRemoteWorkspaceBackendMapsGitStatusAndBranchChanges() async {
        let (target, client) = makeStubTarget(cwd: "/nonexistent/remote/repo")
        StubGatewayURLProtocol.configure { req in
            switch (req.method, req.path) {
            case ("GET", "/v1/workspaces/ws_demo/git/status"):
                return .init(statusCode: 200, jsonBody: """
                {
                  "workspaceId": "ws_demo",
                  "isGitRepo": true,
                  "branch": "feat/remote-branch",
                  "files": [
                    { "path": "src/app.swift", "indexStatus": "M", "worktreeStatus": " ", "originalPath": null },
                    { "path": "src/deleted.swift", "indexStatus": " ", "worktreeStatus": "D", "originalPath": null },
                    { "path": "README.md", "indexStatus": "?", "worktreeStatus": "?", "originalPath": null }
                  ]
                }
                """)
            case ("GET", "/v1/workspaces/ws_demo/git/branches"):
                return .init(statusCode: 200, jsonBody: """
                {
                  "workspaceId": "ws_demo",
                  "currentBranch": "feat/remote-branch",
                  "defaultBaseRef": "main",
                  "branches": ["main", "feat/remote-branch", "origin/main"]
                }
                """)
            case ("GET", "/v1/workspaces/ws_demo/git/branch-changes"):
                return .init(statusCode: 200, jsonBody: """
                {
                  "workspaceId": "ws_demo",
                  "baseRef": "main",
                  "files": [
                    { "path": "src/app.swift", "status": "modified", "staged": false, "unstaged": true, "additions": 14, "deletions": 3 },
                    { "path": "src/new.swift", "status": "added", "staged": false, "unstaged": true, "additions": 25, "deletions": 0 }
                  ]
                }
                """)
            default:
                return .init(statusCode: 404, jsonBody: #"{"error":{"code":"not_found","message":"nope"}}"#)
            }
        }

        let backend = RemoteWorkspaceBackend(target: target, clientProvider: { client })
        let gitState = await backend.fetchWorkspaceGitState(
            projectPath: target.cwd,
            workspaceRoots: [],
            previousSelectedRoot: nil
        )
        #expect(gitState.hasAnyRepository)
        #expect(gitState.repositories.count == 1)
        #expect(gitState.repositories[0].rootPath == "/nonexistent/remote/repo")
        #expect(gitState.repositories[0].branch == "feat/remote-branch")
        #expect(gitState.repositories[0].changes.count == 3)
        #expect(gitState.repositories[0].changes[0].hasStagedChanges == true)
        #expect(gitState.repositories[0].changes[1].status == .deleted)
        #expect(gitState.repositories[0].changes[2].status == .untracked)

        let branchInfo = await backend.branches(directory: target.cwd)
        #expect(branchInfo.defaultBaseRef == "main")
        #expect(branchInfo.branches == ["main", "feat/remote-branch", "origin/main"])

        let branchChanges = await backend.branchChanges(directory: target.cwd, baseRef: "main")
        #expect(branchChanges.count == 2)
        #expect(branchChanges[0].path == "src/app.swift")
        #expect(branchChanges[0].additions == 14)
        #expect(branchChanges[0].deletions == 3)
        #expect(branchChanges[0].repositoryRoot == "/nonexistent/remote/repo")
        #expect(branchChanges[1].status == .added)
        #expect(branchChanges[1].additions == 25)
    }

    @Test("Maps hunk apply cached/reverse combinations to stage, unstage, and revert")
    func testRemoteWorkspaceBackendAppliesHunkMappings() async {
        let (target, client) = makeStubTarget()
        StubGatewayURLProtocol.configure { req in
            if req.method == "POST", req.path == "/v1/workspaces/ws_demo/git/hunk" {
                return .init(statusCode: 200, jsonBody: #"{"applied":true}"#)
            }
            return .init(statusCode: 404, jsonBody: #"{"error":{"code":"not_found","message":"nope"}}"#)
        }

        let backend = RemoteWorkspaceBackend(target: target, clientProvider: { client })
        let patch = "@@ -1,1 +1,1 @@\n-old\n+new\n"
        #expect(await backend.applyHunk(directory: target.cwd, patch: patch, cached: true, reverse: false) == nil)
        #expect(await backend.applyHunk(directory: target.cwd, patch: patch, cached: true, reverse: true) == nil)
        #expect(await backend.applyHunk(directory: target.cwd, patch: patch, cached: false, reverse: true) == nil)

        let actions = StubGatewayURLProtocol.recordedRequests.compactMap { req -> String? in
            guard let body = req.body,
                  let json = try? JSONValue.decode(from: body) else { return nil }
            return json.string("action")
        }
        #expect(actions == ["stage", "unstage", "revert"])
    }

    @Test("Uploads image attachments to /v1/blobs and serializes blobIds on RPCCommand")
    func testRemoteWorkspaceBackendUploadsImageBlobsInsteadOfInlineBase64() async throws {
        let (target, client) = makeStubTarget()
        StubGatewayURLProtocol.configure { req in
            if req.method == "POST", req.path == "/v1/blobs" {
                return .init(statusCode: 200, jsonBody: """
                {"blobId":"blob_1","mimeType":"image/png","sizeBytes":4,"sha256":"deadbeef"}
                """)
            }
            return .init(statusCode: 404, jsonBody: #"{"error":{"code":"not_found","message":"nope"}}"#)
        }

        let backend = RemoteWorkspaceBackend(target: target, clientProvider: { client })
        let pngBytes = Data([0x89, 0x50, 0x4E, 0x47])
        let imageAttachment = Attachment(
            kind: .image,
            fileName: "screenshot.png",
            mimeType: "image/png",
            byteSize: pngBytes.count,
            imageData: pngBytes.base64EncodedString()
        )
        let prepared = try await backend.preparePromptImages([imageAttachment])
        #expect(prepared.inlineImages.isEmpty)
        #expect(prepared.blobIds == ["blob_1"])

        let promptJSON = RPCCommand.prompt(
            message: "Check this screenshot",
            images: prepared.inlineImages,
            blobIds: prepared.blobIds,
            behavior: nil
        ).json(id: "req-1")
        #expect(promptJSON["images"] == nil)
        #expect(promptJSON.array("blobIds")?.compactMap(\.stringValue) == ["blob_1"])

        let steerJSON = RPCCommand.steer(
            message: "Steer with image",
            images: [],
            blobIds: ["blob_2"]
        ).json(id: "req-2")
        #expect(steerJSON.array("blobIds")?.compactMap(\.stringValue) == ["blob_2"])

        let followUpJSON = RPCCommand.followUp(
            message: "Follow up",
            images: [],
            blobIds: ["blob_3"]
        ).json(id: "req-3")
        #expect(followUpJSON.array("blobIds")?.compactMap(\.stringValue) == ["blob_3"])
    }

    @Test("Observer scopes gate write capabilities and block mutations without issuing HTTP requests")
    func testObserverScopesGateCapabilitiesAndBlockWrites() async {
        let observerScopes: Set<RemoteScope> = [.hostRead, .sessionRead, .gitRead, .filesRead]
        let (target, client) = makeStubTarget(scopes: observerScopes)
        StubGatewayURLProtocol.configure { _ in
            Issue.record("Observer write call must not issue any HTTP request")
            return .init(statusCode: 500, jsonBody: #"{"error":{"code":"unexpected","message":"unexpected"}}"#)
        }

        let backend = RemoteWorkspaceBackend(target: target, clientProvider: { client })
        let caps = backend.capabilities
        #expect(caps.contains(.gitStatusAndDiff))
        #expect(caps.contains(.gitBranchReview))
        #expect(caps.contains(.fileTreeAndRead))
        #expect(caps.contains(.fileSearch))
        #expect(!caps.contains(.gitHunkWrite))
        #expect(!caps.contains(.gitCommit))
        #expect(!caps.contains(.isolatedSidecar))
        #expect(!caps.contains(.blobAttachments))
        #expect(!caps.contains(.backgroundTakeover))
        #expect(!caps.contains(.localFilesystem))
        #expect(!caps.contains(.turnCheckpoints))

        let hunkErr = await backend.applyHunk(directory: target.cwd, patch: "diff", cached: true, reverse: false)
        #expect(hunkErr != nil)

        let commitRes = await backend.commitChanges(directory: target.cwd, message: "test", stageAll: true, amend: false)
        #expect(!commitRes.success)
        #expect(commitRes.errorMessage != nil)

        do {
            _ = try await backend.createIsolatedSidecarSession(parentSessionID: "sess_main_1", model: nil, permissionMode: nil)
            Issue.record("Observer createIsolatedSidecarSession should throw")
        } catch {
            // Expected forbidden error without hitting network
        }

        #expect(StubGatewayURLProtocol.recordedRequests.isEmpty)
    }

    @Test("Creates isolated remote sidecar with sessionKind='sidecar' and promotes via /v1/sessions/:id/promote")
    func testRemoteIsolatedSidecarCreateAndPromotePayload() async throws {
        let (target, client) = makeStubTarget()
        StubGatewayURLProtocol.configure { req in
            switch (req.method, req.path) {
            case ("POST", "/v1/sessions"):
                return .init(statusCode: 200, jsonBody: """
                {
                  "sessionId": "sess_sidecar_99",
                  "epoch": 1,
                  "seq": 0,
                  "snapshot": {
                    "sessionId": "sess_sidecar_99",
                    "profile": "interactive",
                    "sessionKind": "sidecar",
                    "parentSessionId": "sess_main_1",
                    "cwd": "/remote/repos/demo",
                    "workspacePreset": null,
                    "jsonlPath": "/remote/.pi/agent/daemon/sidecar-sessions/sess_sidecar_99.jsonl",
                    "state": {},
                    "messages": [],
                    "pendingPermissions": [],
                    "pendingExtensionUi": []
                  }
                }
                """)
            case ("POST", "/v1/sessions/sess_sidecar_99/promote"):
                return .init(statusCode: 200, jsonBody: """
                {
                  "sessionId": "sess_sidecar_99",
                  "sessionKind": "main",
                  "jsonlPath": "/remote/.pi/agent/sessions/sess_sidecar_99.jsonl"
                }
                """)
            default:
                return .init(statusCode: 404, jsonBody: #"{"error":{"code":"not_found","message":"nope"}}"#)
            }
        }

        let backend = RemoteWorkspaceBackend(target: target, clientProvider: { client })
        let created = try await backend.createIsolatedSidecarSession(
            parentSessionID: "sess_main_1",
            model: "anthropic/claude-sonnet-4-5",
            permissionMode: "readOnly"
        )
        #expect(created.sessionId == "sess_sidecar_99")
        #expect(created.snapshot.sessionKind == .sidecar)
        #expect(created.snapshot.parentSessionId == "sess_main_1")

        let createBody = try #require(StubGatewayURLProtocol.recordedRequests.first?.body)
        let createJSON = try JSONValue.decode(from: createBody)
        #expect(createJSON.string("sessionKind") == "sidecar")
        #expect(createJSON.string("parentSessionId") == "sess_main_1")
        #expect(createJSON.string("cwd") == "/remote/repos/demo")

        let promoted = try await backend.promoteSidecarSession("sess_sidecar_99")
        #expect(promoted.sessionId == "sess_sidecar_99")
        #expect(promoted.sessionKind == .main)
        #expect(promoted.jsonlPath == "/remote/.pi/agent/sessions/sess_sidecar_99.jsonl")
    }

    @Test("Decodes exact Rust pi-rs GitBranchChangesResponse wire format without staged/unstaged and preserves originalPath")
    func testDecodesExactRustGitBranchChangesWireFormat() async {
        let (target, client) = makeStubTarget()
        StubGatewayURLProtocol.configure { req in
            if req.method == "GET", req.path == "/v1/workspaces/ws_demo/git/branch-changes" {
                // Exact JSON emitted by `pi-rs` `GitBranchChangesResponse` (`protocol.rs:206-225`):
                // NO `staged` / `unstaged` fields, optional `originalPath` on renames.
                return .init(statusCode: 200, jsonBody: """
                {
                  "workspaceId": "ws_demo",
                  "baseRef": "main",
                  "files": [
                    { "path": "src/renamed.rs", "status": "R", "originalPath": "src/old.rs", "additions": 10, "deletions": 2 },
                    { "path": "src/added.rs", "status": "A", "additions": 40, "deletions": 0 }
                  ]
                }
                """)
            }
            return .init(statusCode: 404, jsonBody: #"{"error":{"code":"not_found","message":"nope"}}"#)
        }

        let backend = RemoteWorkspaceBackend(target: target, clientProvider: { client })
        let changes = await backend.branchChanges(directory: target.cwd, baseRef: "main")
        #expect(changes.count == 2)
        #expect(changes[0].path == "src/renamed.rs")
        #expect(changes[0].oldPath == "src/old.rs")
        #expect(changes[0].status == .renamed)
        #expect(changes[0].additions == 10)
        #expect(changes[0].deletions == 2)
        #expect(changes[1].path == "src/added.rs")
        #expect(changes[1].oldPath == nil)
        #expect(changes[1].status == .added)
    }

    @Test("Decodes deeply nested OpenRemoteSessionResponse iteratively via JSONValue without stack overflow")
    func testDecodesDeeplyNestedOpenRemoteSessionResponseIteratively() async throws {
        let (target, client) = makeStubTarget()
        // Build a depth-120 nested JSON object inside `snapshot.messages`
        let depth = 120
        let nestedOpen = String(repeating: #"{"n":"#, count: depth)
        let nestedClose = String(repeating: "}", count: depth)
        let payload = """
        {
          "sessionId": "sess_deep_1",
          "epoch": 7,
          "seq": 42,
          "snapshot": {
            "sessionId": "sess_deep_1",
            "profile": "interactive",
            "sessionKind": "main",
            "cwd": "/remote/repos/demo",
            "state": { "thinkingLevel": "high" },
            "messages": [\(nestedOpen)"leaf"\(nestedClose)],
            "pendingPermissions": [],
            "pendingExtensionUi": []
          }
        }
        """
        StubGatewayURLProtocol.configure { _ in
            .init(statusCode: 200, jsonBody: payload)
        }
        let decoded = try await client.takeoverSession("sess_deep_1")
        #expect(decoded.sessionId == "sess_deep_1")
        #expect(decoded.epoch == 7)
        #expect(decoded.seq == 42)
        #expect(decoded.snapshot.cwd == "/remote/repos/demo")
        // Verify iterative initializer exists directly on OpenRemoteSessionResponse
        let viaIterative = try OpenRemoteSessionResponse.decodeIteratively(from: Data(payload.utf8))
        #expect(viaIterative == decoded)
    }
}
