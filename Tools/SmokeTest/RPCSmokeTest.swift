//
//  PiCode RPC smoke test.
//
//  Compiles the Foundation-only parts of PiCode (Models, Harness, Services,
//  Shared) together with MockOpenAIServer and this file, launches a real
//  `pi --mode rpc --approve` child inside an isolated temporary `PI_AGENT_DIR`
//  pointed at the local loopback mock provider, and exercises:
//
//    1. Outgoing RPC wire format encoding checks.
//    2. Read-only & session metadata RPC commands: get_state,
//       get_available_models, get_commands, get_available_thinking_levels,
//       get_session_stats, get_tree, get_fork_messages, get_messages, bash,
//       set_session_name, unknown-command rejection.
//    3. Live streaming `prompt` + persisted v4 JSONL decoded by SessionIndex.
//    4. Mid-turn `SLOW_TURN` + `steer` + `follow_up`, then `SLOW_TURN` + `abort`.
//    5. Session evolution: `compact`, `fork`, `switch_session` (valid v4 and
//       rejected legacy v3 without corrupting the active session).
//    6. Tree navigation: `navigate_tree` (`summarize: false` leaf switch +
//       `get_tree` `leafId` check, and `summarize: true` with
//       `customInstructions` + branch summary verification).
//
//  Supports `PI_TEST_BINARY` to override executable discovery (matching
//  `PiPathsTest.swift`). Zero API credits are spent and the user's real
//  `~/.pi/agent` directory is never modified.
//

import Darwin
import Foundation

@main
enum RPCSmokeTest {
    static func main() async {
        exit(await runSmokeTest())
    }
}

@MainActor
func runSmokeTest() async -> Int32 {
    var failures = 0
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("  ok   \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        } else {
            failures += 1
            print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }

    print("== outgoing wire format ==")
    checkWireFormat(check)

    print("== isolation & real ~/.pi/agent guard ==")
    let realAgent = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".pi/agent")
    let realFiles = [
        realAgent.appendingPathComponent("trust.json"),
        realAgent.appendingPathComponent("auth.json"),
        realAgent.appendingPathComponent("models.json")
    ]
    func fileStamp(_ url: URL) -> String {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else {
            return "missing"
        }
        let size = (attrs[.size] as? NSNumber)?.intValue ?? 0
        let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        return "\(size)-\(mtime)"
    }
    let realStampsBefore = realFiles.map(fileStamp)

    let envAgentDir = ProcessInfo.processInfo.environment["PI_AGENT_DIR"] ?? ""
    let ownsAgentDir: Bool
    let agentDir: URL
    if !envAgentDir.isEmpty {
        agentDir = URL(fileURLWithPath: envAgentDir).standardizedFileURL
        ownsAgentDir = false
    } else {
        agentDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("picode-smoke-agent-\(UUID().uuidString.prefix(8))", isDirectory: true)
        ownsAgentDir = true
    }
    try? FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
    let isIsolated = PiPaths.agentDirectory.standardizedFileURL.path == agentDir.path
        && agentDir.path != realAgent.standardizedFileURL.path
    check("PI_AGENT_DIR isolated from ~/.pi/agent", isIsolated, PiPaths.agentDirectory.path)
    if !isIsolated {
        print("  FAIL refusing to run mutating smoke test against non-isolated agent dir")
        return 1
    }

    let sandbox = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("picode-smoke-project-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: sandbox, withIntermediateDirectories: true)
    defer {
        try? FileManager.default.removeItem(at: sandbox)
        if ownsAgentDir {
            try? FileManager.default.removeItem(at: agentDir)
        }
    }

    print("== binary discovery ==")
    let executableURL: URL
    let shellPath: String?
    if let overridePath = ProcessInfo.processInfo.environment["PI_TEST_BINARY"], !overridePath.isEmpty {
        executableURL = URL(fileURLWithPath: overridePath)
        shellPath = nil
        let executableExists = FileManager.default.isExecutableFile(atPath: executableURL.path)
        check("PI_TEST_BINARY executable exists", executableExists, executableURL.path)
        guard executableExists else { return 1 }
    } else {
        let discovery = PiDiscoveryService()
        let result = await discovery.discover()
        guard case .found(let installation) = result else {
            print("  FAIL pi not found: \(result)")
            return 1
        }
        executableURL = installation.executableURL
        shellPath = installation.shellPath
        check("pi found", true, "\(installation.displayPath) v\(installation.version) via \(installation.origin)")
    }

    print("== loopback mock OpenAI server ==")
    let mockServer = MockOpenAIServer(slowChunkCount: 20, slowChunkDelayMilliseconds: 120)
    do {
        try mockServer.start()
        check("mock server listening", mockServer.port > 0, mockServer.baseURL.absoluteString)
    } catch {
        check("mock server listening", false, "\(error)")
        return 1
    }
    defer { mockServer.stop() }
    checkMockServerFraming(port: mockServer.port, check)
    mockServer.resetRequests()

    let mockProviderID = "mock-local"
    let mockModelID = "mock-model"
    let mockAPIKey = "sk-mock-smoke-token"
    let modelsFile = agentDir.appendingPathComponent("models.json")
    let authFile = agentDir.appendingPathComponent("auth.json")
    let settingsFile = agentDir.appendingPathComponent("settings.json")

    let customProvider = PiProviderService.CustomProvider(
        id: mockProviderID,
        baseURL: mockServer.baseURL.absoluteString,
        api: "openai-completions",
        apiKey: mockAPIKey,
        models: [
            PiProviderService.CustomModel(
                id: mockModelID,
                name: "Mock Smoke Model",
                reasoning: false,
                acceptsImages: false,
                contextWindow: 128_000,
                maxTokens: 4096
            )
        ]
    )
    do {
        try PiProviderService.saveCustomProviders([customProvider], at: modelsFile)
        try PiProviderService.setAPIKey(mockAPIKey, for: mockProviderID, at: authFile)
        let settingsPayload: JSONValue = .object([
            "defaultProvider": .string(mockProviderID),
            "defaultModel": .string(mockModelID),
            "compaction": .object([
                "enabled": .bool(false),
                "reserveTokens": .number(1),
                "keepRecentTokens": .number(1)
            ])
        ])
        let settingsData = try JSONCoding.line(settingsPayload)
        try settingsData.write(to: settingsFile, options: .atomic)
        check("isolated config written", true, "models.json + auth.json + settings.json")
    } catch {
        check("isolated config written", false, "\(error)")
        return 1
    }

    print("== launch `pi --mode rpc --approve` ==")
    var launchEnv = PiDiscoveryService.launchEnvironment(executable: executableURL, shellPath: shellPath)
    launchEnv["PI_AGENT_DIR"] = agentDir.path
    let client = PiRPCClient(
        executableURL: executableURL,
        workingDirectory: sandbox,
        arguments: ["--mode", "rpc", "--approve"],
        environment: launchEnv
    )

    let eventRecorder = EventRecorder()
    let stderrBox = StringBox()
    client.onEvent = { event, _ in
        eventRecorder.record(event.typeName)
    }
    client.onStderr = { text in
        stderrBox.append(text)
    }
    client.recordsPayloads = false

    do {
        try client.start()
        check("process started", true, executableURL.lastPathComponent)
    } catch {
        check("process started", false, "\(error)")
        return 1
    }
    defer { client.stop() }

    try? await Task.sleep(nanoseconds: 400_000_000)

    func request(_ command: RPCCommand, _ label: String, timeout: TimeInterval = 30) async -> JSONValue? {
        do {
            let response = try await client.send(command, timeout: timeout)
            check("\(label) answered", response.success, response.error ?? "")
            return response.data
        } catch {
            check("\(label) answered", false, "\(error)")
            return nil
        }
    }

    func waitUntil(timeout: TimeInterval = 15, _ predicate: () async -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if await predicate() { return true }
            try? await Task.sleep(nanoseconds: 25_000_000)
        }
        return await predicate()
    }

    func waitForIdle(timeout: TimeInterval = 15) async -> JSONValue? {
        var lastState: JSONValue?
        let idle = await waitUntil(timeout: timeout) {
            guard let response = try? await client.send(.getState, timeout: 10),
                  response.success,
                  let data = response.data
            else { return false }
            lastState = data
            return data.bool("isStreaming") == false
        }
        if !idle { return nil }
        return lastState
    }

    print("== phase 1: read-only & session metadata ==")
    var state = await request(.getState, "get_state")
    let initialSessionFile = state?.string("sessionFile")
    if let state {
        check("state has session info", state.string("sessionFile") != nil || state.string("sessionId") != nil,
              state.string("sessionFile") ?? state.string("sessionId") ?? "")
        let activeProvider = state.object("model")?.string("provider") ?? ""
        let activeModel = state.object("model")?.string("id") ?? ""
        check("state reports mock model", activeProvider == mockProviderID && activeModel == mockModelID,
              "\(activeProvider)/\(activeModel)")
        if activeProvider != mockProviderID || activeModel != mockModelID {
            _ = await request(.setModel(provider: mockProviderID, modelId: mockModelID), "set_model(mock)")
        }
    }

    let models = await request(.getAvailableModels, "get_available_models")
    let modelList = models?.array("models")?.compactMap(PiModel.init(json:)) ?? []
    check("models parsed by PiModel", !modelList.isEmpty, "\(modelList.count) model(s)")
    check("mock model listed in catalog",
          modelList.contains { $0.provider == mockProviderID && $0.id == mockModelID },
          modelList.first?.qualifiedID ?? "-")

    let commands = await request(.getCommands, "get_commands")
    let commandList = commands?.array("commands")?.map(PiCommand.init(json:)) ?? []
    check("commands parsed by PiCommand", !commandList.isEmpty,
          "\(commandList.count) command(s), first: \(commandList.first?.invocation ?? "-")")

    let levels = await request(.getAvailableThinkingLevels, "get_available_thinking_levels")
    check("thinking levels returned", levels != nil,
          (levels?.array("levels")?.compactMap(\.stringValue) ?? []).joined(separator: ","))

    if let stats = await request(.getSessionStats, "get_session_stats") {
        let parsed = PiSessionStats(json: stats)
        check("stats parsed", parsed.totalMessages >= 0, "messages \(parsed.totalMessages)")
    }

    if let tree = await request(.getTree, "get_tree") {
        let nodes = tree.array("tree")?.map(PiTreeNode.init(json:)) ?? []
        check("tree parsed", true, "\(nodes.count) root node(s), leaf \(tree.string("leafId") ?? "-")")
    }

    let initialForks = await request(.getForkMessages, "get_fork_messages")
    let initialForkPoints = initialForks?.array("messages")?.map(PiForkPoint.init(json:)) ?? []
    check("fork points parsed", initialForks != nil, "\(initialForkPoints.count) fork point(s)")

    if let messages = await request(.getMessages, "get_messages") {
        let decoded = messages.array("messages")?.map(PiMessage.init(raw:)) ?? []
        check("messages parsed", true, "\(decoded.count) message(s)")
    }

    if let bash = await request(.bash(command: "echo picode-smoke:$(pwd)"), "bash") {
        let output = bash.string("output") ?? ""
        check("bash output captured", output.contains("picode-smoke:"),
              output.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    let expectedSessionName = "Smoke Session Title"
    _ = await request(.setSessionName(name: expectedSessionName), "set_session_name")
    state = await request(.getState, "get_state (after rename)")
    check("state reflects sessionName", state?.string("sessionName") == expectedSessionName,
          state?.string("sessionName") ?? "-")

    print("== unknown command rejected ==")
    do {
        _ = try await client.sendAwaitingResponse(
            .object(["id": .string("smoke-unknown"), "type": .string("picode_no_such_command")]),
            timeout: 20
        )
        check("unknown command reports failure", false, "Pi accepted an unknown command")
    } catch let error as PiRPCError {
        switch error {
        case .commandFailed(let command, let message):
            check("unknown command reports failure", true, "\(command): \(message)")
        default:
            check("unknown command reports failure", false, "\(error)")
        }
    } catch {
        check("unknown command reports failure", false, "\(error)")
    }

    print("== phase 2: streaming prompt & v4 persistence ==")
    eventRecorder.reset()
    mockServer.resetRequests()
    let firstPromptText = "Hello mock smoke prompt"
    _ = await request(.prompt(message: firstPromptText, images: [], behavior: nil), "prompt(normal)", timeout: 30)

    let firstTurnEnded = await waitUntil(timeout: 15) {
        eventRecorder.count("agent_end") >= 1
    }
    check("normal prompt emitted agent_end", firstTurnEnded, eventRecorder.summary)
    check("normal prompt emitted agent_start", eventRecorder.count("agent_start") >= 1,
          "count=\(eventRecorder.count("agent_start"))")
    check("normal prompt emitted message_update", eventRecorder.count("message_update") >= 1,
          "count=\(eventRecorder.count("message_update"))")
    check("normal prompt emitted message_end", eventRecorder.count("message_end") >= 1,
          "count=\(eventRecorder.count("message_end"))")

    let stateAfterPrompt = await waitForIdle(timeout: 10)
    check("session idle after normal prompt", stateAfterPrompt != nil)
    let activeSessionFile = stateAfterPrompt?.string("sessionFile") ?? initialSessionFile

    let normalRequests = mockServer.snapshotRequests()
    check("mock server received normal prompt",
          normalRequests.contains { $0.allText.contains(firstPromptText) },
          "requests=\(normalRequests.count)")

    let index = SessionIndex()
    if let sessionPath = activeSessionFile {
        let sessionURL = URL(fileURLWithPath: sessionPath)
        let parsed = await waitUntil(timeout: 5) {
            guard let ref = index.parse(fileURL: sessionURL) else { return false }
            return ref.formatVersion == .v4
                && ref.name == expectedSessionName
                && (ref.firstUserMessage?.contains(firstPromptText) ?? false)
                && ref.messageCount >= 2
        }
        let ref = index.parse(fileURL: sessionURL)
        check("persisted v4 JSONL parsed by SessionIndex", parsed,
              ref.map { "format=\($0.formatVersion.rawValue) name=\($0.name ?? "-") first=\($0.firstUserMessage ?? "-") msgs=\($0.messageCount)" } ?? "nil")
        let rawContent = (try? String(contentsOf: sessionURL, encoding: .utf8)) ?? ""
        let firstLineData = rawContent.split(separator: "\n", omittingEmptySubsequences: true).first?.data(using: .utf8)
        let header = firstLineData.flatMap { try? JSONCoding.decode($0) }
        check("v4 header has kind/version/cwd",
              header?.string("kind") == "header"
                && header?.int("version") == 4
                && header?.string("cwd").map(CanonicalPath.of) == CanonicalPath.of(sandbox.path),
              header.map { "kind=\($0.string("kind") ?? "-") version=\($0.int("version") ?? -1)" } ?? "missing")
    } else {
        check("session file path available", false, "nil")
    }

    print("== phase 3: SLOW_TURN + steer + follow_up, then abort ==")
    eventRecorder.reset()
    let beforeControlCount = mockServer.snapshotRequests().count
    let steerMarker = "STEER_MARKER_SMOKE"
    let followUpMarker = "FOLLOW_UP_MARKER_SMOKE"

    _ = await request(.prompt(message: "SLOW_TURN steer-and-followup", images: [], behavior: nil), "prompt(SLOW_TURN #1)", timeout: 30)
    let streamingStarted = await waitUntil(timeout: 10) {
        eventRecorder.count("message_update") >= 1
    }
    check("SLOW_TURN #1 started streaming", streamingStarted, eventRecorder.summary)

    _ = await request(.steer(message: steerMarker, images: []), "steer", timeout: 15)
    _ = await request(.followUp(message: followUpMarker, images: []), "follow_up", timeout: 15)

    let controlsDelivered = await waitUntil(timeout: 20) {
        let recent = Array(mockServer.snapshotRequests().dropFirst(beforeControlCount))
        let sawSteer = recent.contains { $0.allText.contains(steerMarker) }
        let sawFollowUp = recent.contains { $0.allText.contains(followUpMarker) }
        return sawSteer && sawFollowUp
    }
    let recentRequests = Array(mockServer.snapshotRequests().dropFirst(beforeControlCount))
    check("steer delivered to model", recentRequests.contains { $0.allText.contains(steerMarker) },
          "requests_since=\(recentRequests.count)")
    check("follow_up delivered to model", recentRequests.contains { $0.allText.contains(followUpMarker) },
          "requests_since=\(recentRequests.count)")
    check("steer + follow_up completed", controlsDelivered)
    let idleAfterControls = await waitForIdle(timeout: 15)
    check("session idle after steer/follow_up", idleAfterControls != nil)

    // Second slow turn specifically to exercise abort.
    eventRecorder.reset()
    let beforeAbortCount = mockServer.snapshotRequests().count
    let abortTurnStart = Date()
    _ = await request(.prompt(message: "SLOW_TURN abort-me", images: [], behavior: nil), "prompt(SLOW_TURN #2)", timeout: 30)
    let secondStreamingStarted = await waitUntil(timeout: 10) {
        eventRecorder.count("message_update") >= 1
    }
    check("SLOW_TURN #2 started streaming", secondStreamingStarted, eventRecorder.summary)

    _ = await request(.abort, "abort", timeout: 15)
    let idleAfterAbort = await waitForIdle(timeout: 15)
    let abortTurnElapsed = Date().timeIntervalSince(abortTurnStart)
    let fullSlowDuration = Double(mockServer.slowChunkCount - 1) * Double(mockServer.slowChunkDelayMilliseconds) / 1000.0
    check("session recovered to idle after abort", idleAfterAbort != nil && idleAfterAbort?.bool("isStreaming") == false,
          idleAfterAbort.map { "isStreaming=\($0.bool("isStreaming") ?? true), elapsed=\(String(format: "%.2f", abortTurnElapsed))s" } ?? "timeout")
    let abortRequest = mockServer.snapshotRequests().dropFirst(beforeAbortCount).last(where: \.isSlowTurn)
    let abortEmitted = abortRequest?.emittedChunks ?? -1
    let abortCompleted = abortRequest?.completed ?? true
    check("abort terminated slow stream early",
          abortRequest != nil && !abortCompleted && abortEmitted < mockServer.slowChunkCount && abortTurnElapsed < min(1.5, fullSlowDuration * 0.7),
          "emitted=\(abortEmitted)/\(mockServer.slowChunkCount) completed=\(abortCompleted) elapsed=\(String(format: "%.2f", abortTurnElapsed))s full=\(String(format: "%.2f", fullSlowDuration))s")

    print("== phase 4: compact, fork, switch_session (v4 & v3) ==")
    let compactData = await request(.compact(customInstructions: "Focus on smoke test verification"), "compact", timeout: 60)
    let sawCompactionRequest = mockServer.snapshotRequests().contains(where: \.isCompaction)
    check("mock server received compaction request", sawCompactionRequest)
    let compactSummary = compactData?.string("summary") ?? ""
    check("compact returned mock summary", compactSummary.contains("Mock compaction summary ok"),
          String(compactSummary.prefix(80)))

    let originalSessionPath = idleAfterAbort?.string("sessionFile") ?? activeSessionFile
    let forksData = await request(.getForkMessages, "get_fork_messages (populated)")
    let forkPoints = forksData?.array("messages")?.map(PiForkPoint.init(json:)) ?? []
    check("fork points populated", !forkPoints.isEmpty, "\(forkPoints.count) fork point(s)")

    let targetFork = forkPoints.first { $0.text.contains(firstPromptText) } ?? forkPoints.first
    if let targetFork {
        if let forkData = await request(.fork(entryId: targetFork.entryId), "fork", timeout: 30) {
            let forkText = forkData.string("text") ?? ""
            check("fork not cancelled", forkData.bool("cancelled") == false, "text=\(forkText)")
            check("fork returned original prompt text", forkText.contains(firstPromptText), forkText)
        }
        if let originalSessionPath, let afterFork = await request(.getState, "get_state (after fork)") {
            let forkedPath = afterFork.string("sessionFile")
            check("fork switched active session to new file",
                  forkedPath.map { CanonicalPath.of($0) != CanonicalPath.of(originalSessionPath) } ?? false,
                  forkedPath ?? "nil")
        } else {
            check("fork switched active session to new file", false, "missing session path")
        }
    } else {
        check("fork executed", false, "no user fork entry available")
    }

    if let originalSessionPath {
        if let switched = await request(.switchSession(path: originalSessionPath), "switch_session(v4)", timeout: 30) {
            check("switch_session(v4) not cancelled", switched.bool("cancelled") == false)
        }
        let afterSwitchV4 = await request(.getState, "get_state (after v4 switch)")
        let switchedPath = afterSwitchV4?.string("sessionFile")
        check("active session points to v4 file",
              switchedPath.map(CanonicalPath.of) == CanonicalPath.of(originalSessionPath),
              switchedPath ?? "-")

        let legacyV3URL = sandbox.appendingPathComponent("legacy-v3-smoke.jsonl")
        let legacyV3Content = [
            #"{"type":"session","id":"legacy-v3-smoke","timestamp":"2026-01-01T00:00:00.000Z","cwd":"\#(sandbox.path)"}"#,
            #"{"type":"message","id":"m1","parentId":null,"timestamp":"2026-01-01T00:00:01.000Z","message":{"role":"user","content":"old v3 message"}}"#
        ].joined(separator: "\n") + "\n"
        try? Data(legacyV3Content.utf8).write(to: legacyV3URL, options: .atomic)
        check("synthetic v3 detected as legacyV3",
              PiSessionJSONLDecoder.detectFormat(fileURL: legacyV3URL) == .legacyV3)

        var v3Rejected = false
        var v3Detail = ""
        do {
            let response = try await client.send(.switchSession(path: legacyV3URL.path), timeout: 20)
            v3Rejected = !response.success
            v3Detail = response.error ?? "unexpected success"
        } catch let error as PiRPCError {
            if case .commandFailed(_, let message) = error {
                v3Rejected = true
                v3Detail = message
            } else {
                v3Detail = "\(error)"
            }
        } catch {
            v3Detail = "\(error)"
        }
        check("switch_session(v3) rejected", v3Rejected, v3Detail)

        let afterV3Attempt = await request(.getState, "get_state (after v3 rejection)")
        let preservedPath = afterV3Attempt?.string("sessionFile")
        check("active session preserved after v3 rejection",
              preservedPath.map(CanonicalPath.of) == CanonicalPath.of(originalSessionPath),
              preservedPath ?? "-")
        if let messagesAfterV3 = await request(.getMessages, "get_messages (after v3 rejection)") {
            let count = messagesAfterV3.array("messages")?.count ?? 0
            check("messages intact after v3 rejection", count >= 2, "\(count) message(s)")
        }
    } else {
        check("original v4 session path available for switch_session", false, "nil")
    }

    print("== phase 5: navigate_tree (branch jump & branch summary) ==")
    func runQuickTurn(_ message: String, label: String) async -> String? {
        eventRecorder.reset()
        guard await request(.prompt(message: message, images: [], behavior: nil), label, timeout: 30) != nil else {
            return nil
        }
        let ended = await waitUntil(timeout: 15) {
            eventRecorder.count("agent_end") >= 1
        }
        check("\(label) emitted agent_end", ended, eventRecorder.summary)
        let idle = await waitForIdle(timeout: 10)
        check("\(label) idle", idle != nil)
        guard let tree = await request(.getTree, "get_tree (\(label))") else { return nil }
        return tree.string("leafId")
    }

    let baseLeafId = await runQuickTurn("TREE_BRANCH_BASE_SMOKE", label: "prompt(tree base)")
    let alphaLeafId = await runQuickTurn("TREE_BRANCH_ALPHA_SMOKE", label: "prompt(tree branch A)")
    check("branch A advanced tree leaf",
          baseLeafId != nil && alphaLeafId != nil && baseLeafId != alphaLeafId,
          "base=\(baseLeafId ?? "nil") alpha=\(alphaLeafId ?? "nil")")

    if let baseLeafId, let alphaLeafId, baseLeafId != alphaLeafId {
        if let navNoSummary = await request(
            .navigateTree(
                entryId: baseLeafId,
                summarize: false,
                customInstructions: nil,
                replaceInstructions: false,
                label: nil
            ),
            "navigate_tree(summarize: false)",
            timeout: 30
        ) {
            check("navigate_tree(summarize: false) not cancelled", navNoSummary.bool("cancelled") == false)
        }
        if let treeAfterJump = await request(.getTree, "get_tree (after navigate_tree)") {
            let currentLeaf = treeAfterJump.string("leafId")
            check("get_tree leafId matches target after navigate_tree",
                  currentLeaf == baseLeafId,
                  "expected=\(baseLeafId) actual=\(currentLeaf ?? "nil")")
        }

        // Create a second sibling branch from baseLeafId so branch summarization
        // has real abandoned-branch turns to summarize.
        let betaLeafId = await runQuickTurn("TREE_BRANCH_BETA_SMOKE", label: "prompt(tree branch B)")
        check("branch B created distinct sibling leaf",
              betaLeafId != nil && betaLeafId != baseLeafId && betaLeafId != alphaLeafId,
              "beta=\(betaLeafId ?? "nil")")

        let beforeBranchSummaryCount = mockServer.snapshotRequests().count
        let branchInstructions = "Highlight the beta branch smoke findings."
        let branchLabel = "smoke-branch-summary"
        if let navWithSummary = await request(
            .navigateTree(
                entryId: alphaLeafId,
                summarize: true,
                customInstructions: branchInstructions,
                replaceInstructions: false,
                label: branchLabel
            ),
            "navigate_tree(summarize: true)",
            timeout: 60
        ) {
            check("navigate_tree(summarize: true) not cancelled", navWithSummary.bool("cancelled") == false)
        }

        let summaryRequests = Array(mockServer.snapshotRequests().dropFirst(beforeBranchSummaryCount))
        check("mock server received branch summary request with customInstructions",
              summaryRequests.contains { $0.isCompaction && $0.allText.contains(branchInstructions) },
              "requests_since=\(summaryRequests.count)")

        var summaryEntryId: String?
        var labelEntryId: String?
        if let entriesData = await request(.getEntries(since: nil), "get_entries (after branch summary)") {
            let entries = entriesData.array("entries") ?? []
            let summaryEntry = entries.last { entry in
                entry.string("type") == "branch_summary"
                    && entry.string("parentId") == alphaLeafId
                    && (entry.string("summary")?.contains("Mock compaction summary ok") ?? false)
            }
            summaryEntryId = summaryEntry?.string("id")
            check("branch_summary entry recorded under target branch",
                  summaryEntryId != nil,
                  summaryEntry.map { "id=\($0.string("id") ?? "-") parent=\($0.string("parentId") ?? "-")" } ?? "missing")
            let labelEntry = entries.last { entry in
                entry.string("type") == "label"
                    && entry.string("label") == branchLabel
                    && (entry.string("targetId") == summaryEntryId || entry.string("parentId") == summaryEntryId)
            }
            labelEntryId = labelEntry?.string("id")
            check("navigate_tree label recorded on branch summary",
                  labelEntryId != nil,
                  labelEntry.map { "id=\($0.string("id") ?? "-") label=\($0.string("label") ?? "-")" } ?? "missing")
        }

        if let treeAfterSummary = await request(.getTree, "get_tree (after branch summary)") {
            let currentLeaf = treeAfterSummary.string("leafId")
            let expectedLeaves = [summaryEntryId, labelEntryId].compactMap { $0 }
            check("get_tree leafId moved to new branch summary chain",
                  !expectedLeaves.isEmpty && currentLeaf.map(expectedLeaves.contains) == true,
                  "leaf=\(currentLeaf ?? "nil") expected=\(expectedLeaves.joined(separator: "|"))")
        }
    } else {
        check("navigate_tree prerequisites satisfied", false, "could not establish two distinct leaves")
    }

    print("== trust & real ~/.pi/agent untouched ==")
    check("no trust decision written in temp PI_AGENT_DIR",
          !FileManager.default.fileExists(atPath: PiPaths.trustFile.path),
          PiPaths.trustFile.path)
    let realStampsAfter = realFiles.map(fileStamp)
    check("real ~/.pi/agent files untouched", realStampsBefore == realStampsAfter,
          realStampsBefore == realStampsAfter ? "unchanged" : "before=\(realStampsBefore) after=\(realStampsAfter)")

    client.stop()
    try? await Task.sleep(nanoseconds: 250_000_000)

    if !stderrBox.text.isEmpty {
        print("== pi stderr ==")
        print(stderrBox.text.prefix(2000))
    }

    print(failures == 0 ? "\nRESULT: all checks passed" : "\nRESULT: \(failures) check(s) failed")
    return failures == 0 ? 0 : 1
}

final class EventRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    func record(_ key: String) {
        lock.lock()
        counts[key, default: 0] += 1
        lock.unlock()
    }

    func reset() {
        lock.lock()
        counts.removeAll()
        lock.unlock()
    }

    func count(_ key: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return counts[key] ?? 0
    }

    var total: Int {
        lock.lock()
        defer { lock.unlock() }
        return counts.values.reduce(0, +)
    }

    var summary: String {
        lock.lock()
        defer { lock.unlock() }
        return counts.sorted { $0.value > $1.value }.prefix(6).map { "\($0.key)×\($0.value)" }.joined(separator: ", ")
    }
}

final class StringBox: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = ""
    func append(_ text: String) { lock.lock(); storage += text; lock.unlock() }
    var text: String { lock.lock(); defer { lock.unlock() }; return storage }
}

/// Sends raw HTTP/1.1 requests straight over loopback POSIX sockets so we verify
/// MockOpenAIServer's chunked framing state machine, strict JSON validation, and
/// body-size caps without URLSession normalizing malformed inputs.
func checkMockServerFraming(port: UInt16, _ check: (String, Bool, String) -> Void) {
    func sendRaw(_ rawRequest: String) -> String {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { return "" }
        defer { Darwin.close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        addr.sin_addr = in_addr(s_addr: UInt32(INADDR_LOOPBACK).bigEndian)
        let connected = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return "" }
        let bytes = Array(rawRequest.utf8)
        var sent = 0
        while sent < bytes.count {
            let n = bytes.withUnsafeBufferPointer {
                Darwin.send(fd, $0.baseAddress!.advanced(by: sent), bytes.count - sent, 0)
            }
            if n <= 0 { return "" }
            sent += n
        }
        Darwin.shutdown(fd, SHUT_WR)
        var response = Data()
        var buf = [UInt8](repeating: 0, count: 4096)
        while true {
            let n = Darwin.recv(fd, &buf, buf.count, 0)
            if n < 0 && errno == EINTR { continue }
            if n <= 0 { break }
            response.append(contentsOf: buf[0..<n])
        }
        return String(data: response, encoding: .utf8) ?? ""
    }

    let jsonPart1 = "\r\n{\"model\":\"mock"
    let jsonPart2 = "-model\",\"stream\":false,\"messages\":[{\"role\":\"user\",\"content\":\"split chunk ok\"}]}"
    precondition(jsonPart1.utf8.count == 0x10)
    let validChunked = [
        "POST /v1/chat/completions HTTP/1.1",
        "Host: 127.0.0.1:\(port)",
        "Transfer-Encoding: chunked",
        "Content-Type: application/json",
        "Connection: close",
        "",
        "10",
        jsonPart1,
        String(jsonPart2.utf8.count, radix: 16),
        jsonPart2,
        "0",
        "",
        ""
    ].joined(separator: "\r\n")
    let validStatus = sendRaw(validChunked).components(separatedBy: "\r\n").first ?? ""
    check("split chunked body containing 10\\r\\n\\r\\n accepted", validStatus.contains("200 OK"), validStatus)

    let truncatedChunked = [
        "POST /v1/chat/completions HTTP/1.1",
        "Host: 127.0.0.1:\(port)",
        "Transfer-Encoding: chunked",
        "Connection: close",
        "",
        "5",
        "hello"
    ].joined(separator: "\r\n")
    let truncatedStatus = sendRaw(truncatedChunked).components(separatedBy: "\r\n").first ?? ""
    check("truncated chunked body returns 400", truncatedStatus.contains("400 Bad Request"), truncatedStatus)

    let negativeChunk = [
        "POST /v1/chat/completions HTTP/1.1",
        "Host: 127.0.0.1:\(port)",
        "Transfer-Encoding: chunked",
        "Connection: close",
        "",
        "-1",
        "x",
        "0",
        "",
        ""
    ].joined(separator: "\r\n")
    let negativeStatus = sendRaw(negativeChunk).components(separatedBy: "\r\n").first ?? ""
    check("malformed negative chunk size returns 400", negativeStatus.contains("400 Bad Request"), negativeStatus)

    let invalidJSONBody = "{not valid json"
    let invalidJSON = [
        "POST /v1/chat/completions HTTP/1.1",
        "Host: 127.0.0.1:\(port)",
        "Content-Length: \(invalidJSONBody.utf8.count)",
        "Content-Type: application/json",
        "Connection: close",
        "",
        invalidJSONBody
    ].joined(separator: "\r\n")
    let invalidJSONStatus = sendRaw(invalidJSON).components(separatedBy: "\r\n").first ?? ""
    check("invalid JSON body returns 400", invalidJSONStatus.contains("400 Bad Request"), invalidJSONStatus)

    let oversized = [
        "POST /v1/chat/completions HTTP/1.1",
        "Host: 127.0.0.1:\(port)",
        "Content-Length: 99999999",
        "Content-Type: application/json",
        "Connection: close",
        "",
        ""
    ].joined(separator: "\r\n")
    let oversizedStatus = sendRaw(oversized).components(separatedBy: "\r\n").first ?? ""
    check("oversized Content-Length returns 413", oversizedStatus.contains("413 Payload Too Large"), oversizedStatus)
}

/// Pi silently ignores unknown and misspelled fields, so an encoding mistake
/// looks like success in the app and does nothing on the wire. These checks pin
/// the documented shape of every field we depend on.
///
/// Reference: `docs/rpc.md` in the installed Pi package.
func checkWireFormat(_ report: (String, Bool, String) -> Void) {
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        report(name, condition, detail)
    }

    let image = PiImagePayload(data: "aGk=", mimeType: "image/png")
    let cases: [RPCCommand] = [
        .getState, .getMessages, .getAvailableModels, .getAvailableThinkingLevels,
        .getCommands, .getSessionStats, .getEntries(since: "abc"), .getTree,
        .getForkMessages, .getLastAssistantText,
        .setModel(provider: "anthropic", modelId: "claude"), .cycleModel,
        .setThinkingLevel(level: "high"), .cycleThinkingLevel,
        .setSteeringMode(mode: "one-at-a-time"), .setFollowUpMode(mode: "one-at-a-time"),
        .setAutoCompaction(enabled: true), .setAutoRetry(enabled: false),
        .setSessionName(name: "n"),
        .prompt(message: "m", images: [image], behavior: .steer),
        .steer(message: "m", images: []), .followUp(message: "m", images: []),
        .abort, .abortRetry, .abortBash, .clearQueue,
        .newSession(parentSession: "/tmp/p.jsonl"), .switchSession(path: "/tmp/s.jsonl"),
        .fork(entryId: "e"), .clone,
        .navigateTree(entryId: "e1", summarize: true, customInstructions: "focus", replaceInstructions: false, label: "lbl"),
        .compact(customInstructions: "focus"),
        .exportHTML(outputPath: "/tmp/o.html"), .bash(command: "ls"),
    ]

    let mismatched = cases.filter { $0.json(id: "x").string("type") != $0.name }
    check("every command encodes its method name", mismatched.isEmpty,
          mismatched.map(\.name).joined(separator: ", "))

    let expectations: [(String, RPCCommand, JSONValue)] = [
        ("prompt+images+behavior",
         .prompt(message: "hi", images: [image], behavior: .followUp),
         .object(["id": .string("1"), "type": .string("prompt"), "message": .string("hi"),
                  "images": .array([image.json]), "streamingBehavior": .string("followUp")])),
        ("set_model", .setModel(provider: "anthropic", modelId: "claude"),
         .object(["id": .string("1"), "type": .string("set_model"),
                  "provider": .string("anthropic"), "modelId": .string("claude")])),
        ("set_thinking_level", .setThinkingLevel(level: "high"),
         .object(["id": .string("1"), "type": .string("set_thinking_level"), "level": .string("high")])),
        ("set_steering_mode", .setSteeringMode(mode: "all"),
         .object(["id": .string("1"), "type": .string("set_steering_mode"), "mode": .string("all")])),
        ("set_follow_up_mode", .setFollowUpMode(mode: "all"),
         .object(["id": .string("1"), "type": .string("set_follow_up_mode"), "mode": .string("all")])),
        ("set_auto_compaction", .setAutoCompaction(enabled: true),
         .object(["id": .string("1"), "type": .string("set_auto_compaction"), "enabled": .bool(true)])),
        ("set_session_name", .setSessionName(name: "x"),
         .object(["id": .string("1"), "type": .string("set_session_name"), "name": .string("x")])),
        ("new_session+parent", .newSession(parentSession: "/tmp/p.jsonl"),
         .object(["id": .string("1"), "type": .string("new_session"), "parentSession": .string("/tmp/p.jsonl")])),
        ("switch_session", .switchSession(path: "/tmp/s.jsonl"),
         .object(["id": .string("1"), "type": .string("switch_session"), "sessionPath": .string("/tmp/s.jsonl")])),
        ("fork", .fork(entryId: "e1"),
         .object(["id": .string("1"), "type": .string("fork"), "entryId": .string("e1")])),
        ("navigate_tree minimal",
         .navigateTree(entryId: "e1", summarize: false, customInstructions: nil, replaceInstructions: false, label: nil),
         .object(["id": .string("1"), "type": .string("navigate_tree"), "entryId": .string("e1"),
                  "summarize": .bool(false), "replaceInstructions": .bool(false)])),
        ("navigate_tree with summary and instructions",
         .navigateTree(entryId: "e1", summarize: true, customInstructions: "focus", replaceInstructions: true, label: "bookmark"),
         .object(["id": .string("1"), "type": .string("navigate_tree"), "entryId": .string("e1"),
                  "summarize": .bool(true), "customInstructions": .string("focus"),
                  "replaceInstructions": .bool(true), "label": .string("bookmark")])),
        ("compact", .compact(customInstructions: "focus"),
         .object(["id": .string("1"), "type": .string("compact"), "customInstructions": .string("focus")])),
        ("export_html", .exportHTML(outputPath: "/tmp/o.html"),
         .object(["id": .string("1"), "type": .string("export_html"), "outputPath": .string("/tmp/o.html")])),
        ("bash", .bash(command: "ls"),
         .object(["id": .string("1"), "type": .string("bash"), "command": .string("ls")])),
        ("get_entries+since", .getEntries(since: "abc"),
         .object(["id": .string("1"), "type": .string("get_entries"), "since": .string("abc")])),
        ("compact without instructions", .compact(customInstructions: nil),
         .object(["id": .string("1"), "type": .string("compact")])),
        ("new_session without parent", .newSession(parentSession: nil),
         .object(["id": .string("1"), "type": .string("new_session")])),
    ]

    for (label, command, expected) in expectations {
        let actual = command.json(id: "1")
        check("encodes \(label)", actual == expected,
              actual == expected ? "" : "got \(actual.prettyDescription)")
    }

    let request = ExtensionUIRequest(
        json: .object([
            "type": .string("extension_ui_request"),
            "id": .string("dlg-1"),
            "method": .string("select"),
            "title": .string("Pick"),
            "options": .array([.string("a"), .string("b")]),
        ])
    )
    check("decodes a select dialog", request.methodName == "select" && request.id == "dlg-1",
          "\(request.methodName) \(request.options)")
    check("encodes a value response",
          request.valueResponse("b") == .object(["type": .string("extension_ui_response"),
                                                 "id": .string("dlg-1"), "value": .string("b")]))
    check("encodes a confirm response",
          request.confirmResponse(true) == .object(["type": .string("extension_ui_response"),
                                                    "id": .string("dlg-1"), "confirmed": .bool(true)]))
    check("encodes a cancel response",
          request.cancelResponse() == .object(["type": .string("extension_ui_response"),
                                               "id": .string("dlg-1"), "cancelled": .bool(true)]))
}
