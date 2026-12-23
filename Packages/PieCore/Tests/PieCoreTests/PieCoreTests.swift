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

    @Test("RemoteUnifiedSessionSummary resolves explicit title, firstUserMessage fallback, and legacy payloads")
    func sessionSummaryTitleResolution() throws {
        let json = #"""
        {
          "sessions": [
            {
              "sessionId": "s-named",
              "profile": "interactive",
              "cwd": "/Users/dev/Pie",
              "title": "Fix iOS i18n",
              "firstUserMessage": "Initial prompt",
              "workspacePreset": "MainWorkspace",
              "isRunning": false,
              "inMemory": true,
              "activeSubscribers": 1,
              "pendingApprovals": 0,
              "updatedAtMs": 1700000000000
            },
            {
              "sessionId": "s-prompt",
              "profile": "interactive",
              "cwd": "/Users/dev/Pie",
              "firstUserMessage": "Why aren't sessions showing titles?",
              "isRunning": false,
              "inMemory": false,
              "activeSubscribers": 0,
              "pendingApprovals": 0,
              "updatedAtMs": 1700000000000
            },
            {
              "sessionId": "s-legacy",
              "profile": "background",
              "cwd": "/Users/dev/pi-rs",
              "isRunning": false,
              "inMemory": false,
              "activeSubscribers": 0,
              "pendingApprovals": 0,
              "updatedAtMs": 1700000000000
            }
          ]
        }
        """#
        let decoded = try JSONDecoder().decode(RemoteSessionsResponse.self, from: Data(json.utf8))
        #expect(decoded.sessions.count == 3)
        #expect(decoded.sessions[0].resolvedTitle == "Fix iOS i18n")
        #expect(decoded.sessions[0].projectDisplayName == "MainWorkspace")
        #expect(decoded.sessions[1].resolvedTitle == "Why aren't sessions showing titles?")
        #expect(decoded.sessions[1].projectDisplayName == "Pie")
        #expect(decoded.sessions[2].resolvedTitle == nil)
        #expect(decoded.sessions[2].projectDisplayName == "pi-rs")

        var transcript = RemoteTranscriptState()
        transcript.messages = [
            RemoteTranscriptMessage(
                role: .user,
                text: "<pie-context kind=\"quote\" preview=\"line 1\">quoted</pie-context>\n  Build mobile composer  "
            )
        ]
        #expect(transcript.derivedTitle == "Build mobile composer")
        transcript.sessionTitle = "Custom Session Title"
        #expect(transcript.derivedTitle == "Custom Session Title")
    }

    @Test("RemoteTranscriptTurnBuilder folds multi-step thinking and tool calls into one process group above final prose")
    func turnBuilderFoldsConsecutiveProcessSteps() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let messages: [RemoteTranscriptMessage] = [
            RemoteTranscriptMessage(id: "u1", role: .user, text: "Why is ws dropping?", timestamp: t0),
            RemoteTranscriptMessage(
                id: "a1",
                role: .assistant,
                thinking: "**Inspecting WebSocket handler**\nChecking writer_task select arms.",
                toolCalls: [RemoteToolCallRecord(id: "c1", name: "read", argumentsPreview: "ws.rs", status: .completed, durationMs: 420)],
                timestamp: t0.addingTimeInterval(1),
                completedAt: t0.addingTimeInterval(2.5)
            ),
            RemoteTranscriptMessage(
                id: "a2",
                role: .assistant,
                thinking: "Now running integration tests.",
                toolCalls: [RemoteToolCallRecord(id: "c2", name: "bash", argumentsPreview: "cargo test", status: .completed, durationMs: 1200)],
                timestamp: t0.addingTimeInterval(2.6),
                completedAt: t0.addingTimeInterval(4.2)
            ),
            RemoteTranscriptMessage(
                id: "a3",
                role: .assistant,
                text: "Found and fixed the busy spin in `ws.rs`.",
                thinking: "All 5 tests passed.",
                timestamp: t0.addingTimeInterval(4.3),
                completedAt: t0.addingTimeInterval(5.0)
            ),
        ]

        let segments = RemoteTranscriptTurnBuilder.buildSegments(
            from: messages,
            isSessionStreaming: false,
            thinkingDisplayMode: .summary
        )

        #expect(segments.count == 3)
        guard case .userMessage(let user) = segments[0] else {
            Issue.record("Expected user message first")
            return
        }
        #expect(user.id == "u1")

        guard case .processGroup(let group) = segments[1] else {
            Issue.record("Expected single merged process group")
            return
        }
        #expect(group.id == "turn-work-u1")
        #expect(group.headerStyle == .turnSummary)
        #expect(group.isLive == false)
        #expect(group.steps.count == 5)
        #expect(group.thinkingTexts.count == 3)
        #expect(group.toolCalls.count == 2)
        #expect(group.actionCount == 2)
        #expect(group.focusHeadline == "Inspecting WebSocket handler")
        #expect((group.durationSeconds ?? 0) >= 3.0)

        guard case .assistantProse(let proseID, let text, let streaming, let isError) = segments[2] else {
            Issue.record("Expected final assistant prose")
            return
        }
        #expect(proseID == "a3")
        #expect(text == "Found and fixed the busy spin in `ws.rs`.")
        #expect(!streaming)
        #expect(!isError)

        // Hidden mode drops pure-thinking steps while preserving tool calls in the folded group.
        let hiddenSegments = RemoteTranscriptTurnBuilder.buildSegments(
            from: messages,
            isSessionStreaming: false,
            thinkingDisplayMode: .hidden
        )
        #expect(hiddenSegments.count == 3)
        if case .processGroup(let hiddenGroup) = hiddenSegments[1] {
            #expect(hiddenGroup.steps.count == 2)
            #expect(hiddenGroup.thinkingTexts.isEmpty)
            #expect(hiddenGroup.toolCalls.count == 2)
        } else {
            Issue.record("Expected tool-only group in hidden mode")
        }
    }

    @Test("RemoteTranscriptTurnBuilder folds mid-turn commentary before tool calls in true chronological order")
    func turnBuilderFoldsMidTurnCommentaryInChronologicalOrder() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let messages: [RemoteTranscriptMessage] = [
            RemoteTranscriptMessage(id: "u1", role: .user, text: "Commit the changes", timestamp: t0),
            RemoteTranscriptMessage(
                id: "a1",
                role: .assistant,
                toolCalls: [RemoteToolCallRecord(id: "c1", name: "grep", argumentsPreview: "test", status: .completed)],
                timestamp: t0.addingTimeInterval(1),
                completedAt: t0.addingTimeInterval(2)
            ),
            RemoteTranscriptMessage(
                id: "a2",
                role: .assistant,
                text: "48 tests passed. Running pre-commit hook now.",
                toolCalls: [RemoteToolCallRecord(id: "c2", name: "bash", argumentsPreview: "git commit", status: .completed)],
                timestamp: t0.addingTimeInterval(3),
                completedAt: t0.addingTimeInterval(5)
            ),
            RemoteTranscriptMessage(
                id: "a3",
                role: .assistant,
                thinking: "**Evaluating hook output**",
                toolCalls: [RemoteToolCallRecord(id: "c3", name: "bash", argumentsPreview: "git status", status: .completed)],
                timestamp: t0.addingTimeInterval(6),
                completedAt: t0.addingTimeInterval(8)
            ),
            RemoteTranscriptMessage(
                id: "a4",
                role: .assistant,
                text: "Committed `2a9d5a9c22` cleanly.",
                timestamp: t0.addingTimeInterval(9),
                completedAt: t0.addingTimeInterval(10)
            ),
        ]

        let segments = RemoteTranscriptTurnBuilder.buildSegments(
            from: messages,
            isSessionStreaming: false,
            thinkingDisplayMode: .summary
        )

        #expect(segments.count == 3)
        guard case .processGroup(let folded) = segments[1] else {
            Issue.record("Expected whole-turn folded process group")
            return
        }
        #expect(folded.headerStyle == .turnSummary)
        #expect(folded.steps.count == 5)
        // Verify exact chronological order: c1 -> commentary("48 tests...") -> c2 -> thinking -> c3!
        if case .toolCall(let firstTool) = folded.steps[0] { #expect(firstTool.id == "c1") } else { Issue.record("step 0 should be c1") }
        if case .commentary(_, let note) = folded.steps[1] { #expect(note.contains("48 tests passed")) } else { Issue.record("step 1 should be commentary") }
        if case .toolCall(let secondTool) = folded.steps[2] { #expect(secondTool.id == "c2") } else { Issue.record("step 2 should be c2") }
        if case .thinking(_, let thought, _) = folded.steps[3] { #expect(thought.contains("Evaluating hook output")) } else { Issue.record("step 3 should be thinking") }
        if case .toolCall(let thirdTool) = folded.steps[4] { #expect(thirdTool.id == "c3") } else { Issue.record("step 4 should be c3") }

        guard case .assistantProse(let finalID, let finalText, _, _) = segments[2] else {
            Issue.record("Expected final assistant reply after folded turn work")
            return
        }
        #expect(finalID == "a4")
        #expect(finalText == "Committed `2a9d5a9c22` cleanly.")
    }

    @Test("RemoteThinkingExtractor extracts closed and streaming <think> blocks without touching code fences")
    func inlineThinkExtractionAndStreamingAutoFold() {
        let streamingRaw = "<think>\n**Tracing reconnect loop**\nChecking NWPathMonitor callbacks."
        let streamingExtracted = RemoteThinkingExtractor.extract(from: streamingRaw)
        #expect(streamingExtracted.hasUnclosedThinking)
        #expect(streamingExtracted.visibleText.isEmpty)
        #expect(streamingExtracted.thinking.contains("Tracing reconnect loop"))

        let completedRaw = """
        <think>
        **Comparing routes**
        Picking LAN first.
        </think>

        Here is an example:
        ```xml
        <think>literal inside code fence</think>
        ```
        """
        let completedExtracted = RemoteThinkingExtractor.extract(from: completedRaw)
        #expect(!completedExtracted.hasUnclosedThinking)
        #expect(completedExtracted.thinking.contains("Comparing routes"))
        #expect(completedExtracted.visibleText.contains("<think>literal inside code fence</think>"))
        #expect(!completedExtracted.visibleText.contains("Picking LAN first."))

        // While streaming only `<think>`, group is live; once prose arrives, group settles (auto-fold).
        let liveMsg = RemoteTranscriptMessage(id: "m1", role: .assistant, text: streamingRaw, isStreaming: true)
        let liveSegments = RemoteTranscriptTurnBuilder.buildSegments(from: [liveMsg], isSessionStreaming: true)
        #expect(liveSegments.count == 1)
        if case .processGroup(let g) = liveSegments[0] {
            #expect(g.isLive)
            #expect(g.focusHeadline == "Tracing reconnect loop")
        } else {
            Issue.record("Expected live thinking process group")
        }

        let answeredMsg = RemoteTranscriptMessage(id: "m1", role: .assistant, text: completedRaw, isStreaming: true)
        let answeredSegments = RemoteTranscriptTurnBuilder.buildSegments(from: [answeredMsg], isSessionStreaming: true)
        #expect(answeredSegments.count == 2)
        if case .processGroup(let g) = answeredSegments[0] {
            #expect(g.id == "proc-m1")
            #expect(!g.isLive)
        } else {
            Issue.record("Expected settled process group once visible prose begins")
        }
    }

    @Test("RemoteDeviceRecord computes shortId, revoked state, and dates")
    func remoteDeviceRecordMetadata() {
        let active = RemoteDeviceRecord(
            deviceId: "dev_9f8e7d6c5b4a",
            deviceName: "iPhone",
            platform: .ios,
            role: .owner,
            createdAtMs: 1_700_000_000_000,
            lastUsedAtMs: 1_700_000_600_000
        )
        #expect(active.shortId == "9f8e7d")
        #expect(!active.isRevoked)
        #expect(active.createdDate != nil)
        #expect(active.lastUsedDate != nil)

        let uuidDevice = RemoteDeviceRecord(
            deviceId: "a1b2-c3d4-e5f6",
            deviceName: "MacBook",
            platform: .macos,
            role: .approver,
            revokedAtMs: 1_700_000_900_000
        )
        #expect(uuidDevice.shortId == "a1b2c3")
        #expect(uuidDevice.isRevoked)
        #expect(uuidDevice.createdDate == nil)
    }

    @Test("RemoteHostStore renames host in place and persists to disk")
    @MainActor
    func remoteHostStoreRenameHost() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("piecore-rename-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("hosts.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RemoteHostStore(storageURL: storeURL, tokenStore: InMemoryTokenStore())
        let host = HostDescriptor(
            id: "host-devbox",
            displayName: "devbox.local",
            hostname: "devbox",
            os: "linux",
            arch: "aarch64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .lanDirect, baseURL: URL(string: "https://10.0.0.8:7432")!, priority: 10)],
            capabilities: HostCapabilities(serverCapabilityNames: ["remote_transport"]),
            deviceId: "dev_111111",
            deviceName: "Studio Mac",
            role: .owner,
            scopes: [.sessionRead, .sessionWrite]
        )
        store.upsertHost(host)

        #expect(!store.renameHost(id: host.id, displayName: "   "))
        #expect(store.renameHost(id: host.id, displayName: "  Office Linux Box  "))
        #expect(store.hosts.first?.displayName == "Office Linux Box")

        let reloaded = RemoteHostStore(storageURL: storeURL, tokenStore: InMemoryTokenStore())
        #expect(reloaded.hosts.first?.displayName == "Office Linux Box")
    }

    @Test("RemoteTranscriptReducer tracks suspend, resume, and recovery state across events and snapshots")
    func remoteTranscriptReducerSuspendAndRecoveryLifecycle() {
        var state = RemoteTranscriptState()

        // Snapshot hydration with suspend capability + pending recovery
        RemoteTranscriptReducer.applySnapshot(
            state: &state,
            profile: .interactive,
            epoch: 1,
            seq: 1,
            snapshot: .object([
                "cwd": .string("/tmp/demo"),
                "state": .object([
                    "isStreaming": .bool(true),
                    "isSuspending": .bool(false),
                    "isSuspended": .bool(false),
                    "canContinueStopped": .bool(false),
                    "capabilities": .object(["suspend": .bool(true)]),
                ]),
                "messages": .array([]),
            ])
        )
        #expect(state.supportsSuspend)
        #expect(state.isStreaming)
        #expect(!state.isSuspending)
        #expect(!state.isSuspended)

        // Cooperative pause requested while streaming
        RemoteTranscriptReducer.applyRPCEvent(
            state: &state,
            epoch: 1,
            seq: 2,
            payload: .object([
                "type": .string("suspend_requested"),
                "reason": .object([
                    "kind": .string("user_paused"),
                    "summary": .string("Checking git diff"),
                ]),
            ])
        )
        #expect(state.isSuspending)
        #expect(!state.isSuspended)
        #expect(state.suspendReason?.summary == "Checking git diff")

        // Safepoint reached -> session_suspended then agent_settled
        RemoteTranscriptReducer.applyRPCEvent(
            state: &state,
            epoch: 1,
            seq: 3,
            payload: .object([
                "type": .string("session_suspended"),
                "reason": .object([
                    "kind": .string("user_paused"),
                    "summary": .string("Checking git diff"),
                ]),
            ])
        )
        RemoteTranscriptReducer.applyRPCEvent(
            state: &state,
            epoch: 1,
            seq: 4,
            payload: .object([
                "type": .string("agent_settled"),
                "aborted": .bool(false),
            ])
        )
        #expect(!state.isStreaming)
        #expect(!state.isSuspending)
        #expect(state.isSuspended)
        #expect(state.suspendReason?.summary == "Checking git diff")

        // Resuming starts a new agent run and clears suspended state
        RemoteTranscriptReducer.applyRPCEvent(
            state: &state,
            epoch: 1,
            seq: 5,
            payload: .object(["type": .string("agent_start")])
        )
        #expect(state.isStreaming)
        #expect(!state.isSuspended)
        #expect(state.suspendReason == nil)

        // Snapshot hydration restores suspended state + pendingRecovery after reconnect
        RemoteTranscriptReducer.applySnapshot(
            state: &state,
            profile: .interactive,
            epoch: 2,
            seq: 1,
            snapshot: .object([
                "state": .object([
                    "isStreaming": .bool(false),
                    "isSuspending": .bool(false),
                    "isSuspended": .bool(true),
                    "suspendReason": .object([
                        "kind": .string("user_paused"),
                        "summary": .string("Waiting for user"),
                    ]),
                    "pendingRecovery": .object([
                        "runId": .string("run-99"),
                        "phase": .object(["type": .string("tool_batch")]),
                        "unresolvedTools": .array([
                            .object([
                                "toolName": .string("read"),
                                "resultExists": .bool(false),
                            ]),
                        ]),
                    ]),
                ]),
                "messages": .array([]),
            ])
        )
        #expect(state.isSuspended)
        #expect(state.suspendReason?.summary == "Waiting for user")
        #expect(state.pendingRecovery?.runID == "run-99")
        #expect(state.pendingRecovery?.summaryText == "Interrupted tools: read")
    }
}
