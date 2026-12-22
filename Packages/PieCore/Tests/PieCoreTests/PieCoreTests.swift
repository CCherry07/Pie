import Foundation
import Testing
@testable import PieCore

@Suite("PieCore Remote Protocol and Host Models")
struct PieCoreTests {
    @Test("Parses pi-daemon pie-pair://v1 URI with multiple routes and cert pin")
    func parsePairingURI() throws {
        let uri = "pie-pair://v1?host=host-uuid-123&code=482910&exp=1797956400000&pin=sha256%3Aabcdef01&route=https%3A%2F%2Fmac.local%3A7432&route=https%3A%2F%2Fmybox.ts.net%3A7432"
        let parsed = try RemotePairingURI.parse(uri)
        #expect(parsed.hostID == "host-uuid-123")
        #expect(parsed.code == "482910")
        #expect(parsed.expiresAtMs == 1797956400000)
        #expect(parsed.certPin == "sha256:abcdef01")
        #expect(parsed.routes.count == 2)
        #expect(parsed.routes[0].absoluteString == "https://mac.local:7432")
        #expect(parsed.routes[1].absoluteString == "https://mybox.ts.net:7432")
    }

    @Test("Rejects malformed pairing URIs")
    func rejectInvalidPairingURIs() {
        #expect(throws: RemotePairingURI.ParseError.invalidScheme) {
            try RemotePairingURI.parse("https://example.com?host=a&code=123456&route=https://a")
        }
        #expect(throws: RemotePairingURI.ParseError.invalidCode) {
            try RemotePairingURI.parse("pie-pair://v1?host=a&code=12ab56&route=https://a")
        }
        #expect(throws: RemotePairingURI.ParseError.missingRoutes) {
            try RemotePairingURI.parse("pie-pair://v1?host=a&code=123456")
        }
    }

    @Test("Orders inferred routes LAN Bonjour -> LAN IP -> Tailscale -> Custom HTTPS")
    func inferredRoutePriority() {
        let urls = [
            URL(string: "https://dev.example.com")!,
            URL(string: "https://macbook.tail123.ts.net:7432")!,
            URL(string: "http://192.168.1.50:7432")!,
            URL(string: "https://macbook.local:7432")!,
        ]
        let routes = urls.enumerated().map { HostRoute.inferred(from: $0.element, index: $0.offset) }
        let sorted = routes.sorted { $0.priority < $1.priority }
        #expect(sorted.map(\.kind) == [.lanBonjour, .lanDirect, .tailscale, .httpsCustom])
    }

    @Test("Roundtrips WS client and server envelopes matching pi-rs wire format")
    func wsEnvelopeWireFormat() throws {
        let subText = try WsClientEnvelope.subscribe(
            reqId: "sub-1",
            sessionId: "sess-42",
            epoch: 3,
            fromSeqExclusive: 108
        ).encodedJSONString()
        let subJSON = try RemoteJSONValue.decode(from: Data(subText.utf8))
        #expect(subJSON.string("type") == "subscribe")
        #expect(subJSON.string("reqId") == "sub-1")
        #expect(subJSON.string("sessionId") == "sess-42")
        #expect(subJSON.int("epoch") == 3)
        #expect(subJSON.int("fromSeqExclusive") == 108)

        let authOkRaw = #"{"type":"auth_ok","hostId":"h1","deviceId":"dev_1","serverVersion":"1.0.6","grantedScopes":["host:read","session:write"]}"#
        let authOk = try WsServerEnvelope.decode(from: authOkRaw)
        #expect(authOk == .authOk(
            hostId: "h1",
            deviceId: "dev_1",
            serverVersion: "1.0.6",
            grantedScopes: [.hostRead, .sessionWrite]
        ))

        let replayRaw = #"{"type":"subscribed_replay","reqId":"sub-1","sessionId":"sess-42","epoch":3,"replayedCount":4,"currentSeq":112}"#
        let replay = try WsServerEnvelope.decode(from: replayRaw)
        #expect(replay == .subscribedReplay(
            reqId: "sub-1",
            sessionId: "sess-42",
            epoch: 3,
            replayedCount: 4,
            currentSeq: 112
        ))

        let resolvedRaw = #"{"type":"interaction_resolved","sessionId":"sess-42","interactionId":"perm_9","resolvedByDevice":"MacBook"}"#
        let resolved = try WsServerEnvelope.decode(from: resolvedRaw)
        #expect(resolved == .interactionResolved(
            sessionId: "sess-42",
            interactionId: "perm_9",
            resolvedByDevice: "MacBook"
        ))
    }

    @Test("Maps server capability strings into HostCapabilities OptionSet")
    func capabilityMapping() {
        let caps = HostCapabilities(serverCapabilityNames: [
            "remote_transport", "interactive_rpc", "ws_multiplex", "seq_replay", "daemon_background_sync",
        ])
        #expect(caps.contains(.remoteTransport))
        #expect(caps.contains(.interactiveRPC))
        #expect(caps.contains(.wsMultiplex))
        #expect(caps.contains(.seqReplay))
        #expect(caps.contains(.daemonBackgroundSync))
        #expect(!caps.contains(.localFilesystem))
        #expect(!caps.contains(.developerBrowser))
    }

    @Test("RemoteHostStore persists host descriptors and cleans up on remove")
    @MainActor
    func hostStorePersistence() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("piecore-tests-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("hosts.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tokenStore = InMemoryTokenStore()
        try tokenStore.saveToken("pir_secret", for: "host-1")

        let store = RemoteHostStore(storageURL: storeURL, tokenStore: tokenStore)
        let descriptor = HostDescriptor(
            id: "host-1",
            displayName: "Devbox",
            hostname: "devbox.ts.net",
            os: "linux",
            arch: "aarch64",
            serverVersion: "1.0.6",
            routes: [HostRoute(kind: .tailscale, baseURL: URL(string: "https://devbox.ts.net:7432")!, priority: 30)],
            capabilities: [.remoteTransport, .interactiveRPC],
            deviceId: "dev_1",
            deviceName: "iPhone",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite]
        )
        store.upsertHost(descriptor)
        #expect(store.hosts.count == 1)

        // Reload from disk.
        let reloaded = RemoteHostStore(storageURL: storeURL, tokenStore: tokenStore)
        #expect(reloaded.hosts.count == 1)
        #expect(reloaded.hosts[0].displayName == "Devbox")

        await reloaded.removeHost(id: "host-1", revokeRemotely: false)
        #expect(reloaded.hosts.isEmpty)
        #expect(tokenStore.loadToken(for: "host-1") == nil)
    }

    @Test("RemoteTranscriptReducer hydrates snapshots, reduces streaming deltas, and syncs approvals")
    func transcriptReducerLifecycle() throws {
        var state = RemoteTranscriptState()
        let snapshotJSON = try RemoteJSONValue.decode(from: Data(#"""
        {
          "cwd": "/repo/app",
          "state": {
            "sessionName": "Refactor Gateway",
            "isStreaming": false,
            "thinkingLevel": "medium",
            "permissionMode": "accept-edits",
            "model": { "provider": "anthropic", "id": "claude-sonnet-4" }
          },
          "messages": {
            "messages": [
              { "role": "user", "content": [{ "type": "text", "text": "Fix the build" }] },
              {
                "role": "assistant",
                "content": [
                  { "type": "thinking", "thinking": "Inspecting Cargo.toml" },
                  { "type": "text", "text": "Let me check." },
                  { "type": "toolCall", "id": "tc-1", "name": "bash", "arguments": { "command": "cargo check" } }
                ]
              },
              {
                "role": "toolResult",
                "toolCallId": "tc-1",
                "content": [{ "type": "text", "text": "Finished dev profile" }],
                "isError": false
              }
            ]
          },
          "pendingPermissions": [
            {
              "id": "perm-1",
              "toolCallId": "tc-2",
              "toolName": "write",
              "summary": "Write src/main.rs",
              "risk": "high",
              "mode": "default",
              "args": { "path": "src/main.rs" }
            }
          ],
          "pendingExtensionUi": []
        }
        """#.utf8))

        RemoteTranscriptReducer.applySnapshot(
            state: &state,
            profile: .interactive,
            epoch: 2,
            seq: 10,
            snapshot: snapshotJSON
        )

        #expect(state.sessionTitle == "Refactor Gateway")
        #expect(state.cwd == "/repo/app")
        #expect(state.modelLabel == "anthropic/claude-sonnet-4")
        #expect(state.thinkingLevel == "medium")
        #expect(state.permissionMode == "accept-edits")
        #expect(state.messages.count == 2)
        #expect(state.messages[0].role == .user)
        #expect(state.messages[0].text == "Fix the build")
        #expect(state.messages[1].thinking == "Inspecting Cargo.toml")
        #expect(state.messages[1].toolCalls.count == 1)
        #expect(state.messages[1].toolCalls[0].outputText == "Finished dev profile")
        #expect(state.pendingPermissions.count == 1)
        #expect(state.pendingPermissions[0].primaryDetail == "src/main.rs")

        // Multi-device resolution dismisses pending permission immediately.
        RemoteTranscriptReducer.applyInteractionResolved(state: &state, interactionID: "perm-1")
        #expect(state.pendingPermissions.isEmpty)

        // Streaming turn with text + thinking + tool execution + idempotent duplicate seq check.
        RemoteTranscriptReducer.applyRPCEvent(state: &state, epoch: 2, seq: 11, payload: .object(["type": .string("agent_start")]))
        #expect(state.isStreaming)

        let delta1: RemoteJSONValue = .object([
            "type": .string("message_update"),
            "assistantMessageEvent": .object(["type": .string("text_delta"), "delta": .string("Done ")]),
        ])
        RemoteTranscriptReducer.applyRPCEvent(state: &state, epoch: 2, seq: 12, payload: delta1)
        // Duplicate seq 12 must be ignored.
        RemoteTranscriptReducer.applyRPCEvent(state: &state, epoch: 2, seq: 12, payload: delta1)

        let delta2: RemoteJSONValue = .object([
            "type": .string("message_update"),
            "assistantMessageEvent": .object(["type": .string("text_delta"), "delta": .string("cleanly!")]),
        ])
        RemoteTranscriptReducer.applyRPCEvent(state: &state, epoch: 2, seq: 13, payload: delta2)
        RemoteTranscriptReducer.applyRPCEvent(state: &state, epoch: 2, seq: 14, payload: .object(["type": .string("agent_end"), "willRetry": .bool(false)]))

        #expect(!state.isStreaming)
        #expect(state.messages.last?.text == "Done cleanly!")
        #expect(state.messages.last?.isStreaming == false)
    }

    @Test("DiscoveredLanHost builds proper IPv4, IPv6, and Bonjour .local base URLs")
    func discoveredLanHostURLs() {
        let ipv4 = DiscoveredLanHost(
            id: "h1",
            serviceName: "MacBook Pro",
            scheme: "https",
            resolvedHost: "192.168.1.42",
            port: 7432,
            certPin: "sha256:abcd"
        )
        #expect(ipv4.baseURL?.absoluteString == "https://192.168.1.42:7432")

        let ipv6 = DiscoveredLanHost(
            id: "h2",
            serviceName: "Devbox",
            scheme: "https",
            resolvedHost: "fe80::1",
            port: 7432
        )
        #expect(ipv6.baseURL?.absoluteString == "https://[fe80::1]:7432")

        let unresolved = DiscoveredLanHost(
            id: "h3",
            serviceName: "Studio Mac",
            scheme: "http"
        )
        #expect(unresolved.baseURL?.absoluteString == "http://Studio-Mac.local")
    }

    @Test(
        "Live end-to-end against real Rust pi-daemon (opt-in via PIE_LIVE_PAIR_URI)",
        .enabled(if: ProcessInfo.processInfo.environment["PIE_LIVE_PAIR_URI"] != nil)
    )
    @MainActor
    func liveRustDaemonEndToEnd() async throws {
        let env = ProcessInfo.processInfo.environment
        let pairURI = try #require(env["PIE_LIVE_PAIR_URI"])
        let workspaceDir = try #require(env["PIE_LIVE_WORKSPACE_DIR"])

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("piecore-live-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("hosts.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let tokenStore = InMemoryTokenStore()
        let store = RemoteHostStore(storageURL: storeURL, tokenStore: tokenStore)

        // 1. Pair using real pie-pair://v1 URI issued by `pi daemon pair --device`.
        let host = try await store.pair(
            pairingURI: pairURI,
            deviceName: "PieCore-Live-Smoke",
            platform: .macos
        )
        #expect(host.role == .owner)
        #expect(host.capabilities.contains(.remoteTransport))
        #expect(host.capabilities.contains(.interactiveRPC))
        #expect(host.capabilities.contains(.wsMultiplex))

        // 2. Wait for RemoteConnectionSupervisor to complete WS ticket + auth_ok handshake.
        let supervisor = try #require(store.supervisor(for: host.id))
        var connected = false
        for _ in 0..<50 {
            if case .live = await supervisor.currentDiagnosis() {
                connected = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        let diagAfterConnect = await supervisor.currentDiagnosis()
        #expect(connected, "Supervisor failed to reach .live state: \(diagAfterConnect)")

        // 3. Verify REST endpoints against real Rust pi-daemon.
        let client = try await supervisor.makeRestClient()
        let hostInfo = try await client.hostInfo()
        #expect(hostInfo.hostId == host.id)

        let projects = try await client.listProjects()
        let workspace = try #require(projects.first)

        let tree = try await client.fileTree(workspaceID: workspace.id)
        #expect(tree.entries.contains(where: { $0.path == "hello.txt" }))

        let read = try await client.fileContent(workspaceID: workspace.id, path: "hello.txt")
        #expect(read.content.contains("hello from rust daemon"))

        let git = try await client.gitStatus(workspaceID: workspace.id)
        #expect(git.isGitRepo)
        #expect(git.branch != nil)

        let blobPayload = Data("swift-to-rust-blob".utf8)
        let blob = try await client.uploadBlob(data: blobPayload, mimeType: "text/plain")
        #expect(!blob.blobId.isEmpty)
        #expect(blob.sizeBytes == blobPayload.count)
        let downloaded = try await client.downloadBlob(blob.blobId)
        #expect(downloaded == blobPayload)

        let approvals = try await client.listApprovals()
        #expect(approvals.isEmpty)

        let devices = try await client.listDevices()
        #expect(devices.contains(where: { $0.deviceId == host.deviceId }))

        // 4. Create an InteractiveProfile session and subscribe via multiplexed WebSocket.
        let created = try await client.createSession(CreateRemoteSessionRequest(cwd: workspaceDir))
        #expect(!created.sessionId.isEmpty)
        #expect(created.snapshot.profile == .interactive)

        final class SnapshotBox: @unchecked Sendable {
            var profile: RemoteSessionProfile?
            var epoch: UInt64 = 0
            var seq: UInt64 = 0
            var state: RemoteJSONValue?
        }
        let box = SnapshotBox()

        let token = await supervisor.subscribe(
            sessionID: created.sessionId,
            subscriber: RemoteSessionSubscriber(
                onSnapshot: { profile, epoch, seq, state in
                    box.profile = profile
                    box.epoch = epoch
                    box.seq = seq
                    box.state = state
                },
                onRPCEvent: { _, _, _ in }
            )
        )
        for _ in 0..<50 {
            if box.profile != nil { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(box.profile == .interactive)
        #expect(box.epoch >= 1)
        #expect(box.state != nil)

        // 5. Round-trip an interactive `get_state` RPC command over the multiplexed socket.
        let getStateCmd: RemoteJSONValue = .object(["type": .string("get_state")])
        let rpcResp = try await supervisor.sendRPCCommand(
            sessionID: created.sessionId,
            command: getStateCmd
        )
        #expect(rpcResp.bool("success") == true)
        #expect(rpcResp.string("command") == "get_state")

        // 6. Trigger mobile foreground zombie-socket ping/pong probe.
        await supervisor.handleApplicationDidBecomeActive()
        let diagAfterProbe = await supervisor.currentDiagnosis()
        if case .live = diagAfterProbe {
            // Expected: ping/pong succeeded within 1.5s.
        } else {
            Issue.record("Expected supervisor to stay .live after foreground probe, got \(diagAfterProbe)")
        }

        // 7. Unsubscribe and remotely revoke device.
        await supervisor.unsubscribe(sessionID: created.sessionId, token: token)
        await store.removeHost(id: host.id, revokeRemotely: true)
        #expect(store.hosts.isEmpty)
    }
}
