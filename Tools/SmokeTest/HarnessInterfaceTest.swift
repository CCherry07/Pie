//
//  PiCode harness-interface smoke test.
//
//  Verifies the pluggable harness interfaces (custom HarnessID, capability-gated
//  CLI flags, runtime/session provider registration, legacy preference fallback,
//  and pi-rs title arguments) without launching any external agent binary.
//
//      ./Tools/SmokeTest/run-harness.sh
//

import Foundation
import SQLite3

@main
enum HarnessInterfaceTest {
    static func main() {
        exit(run())
    }
}

private final class StubRuntime: AgentRuntime, @unchecked Sendable {
    let descriptor: HarnessDescriptor
    var onEvent: ((PiEvent, JSONValue) -> Void)?
    var onExit: ((Int32, Process.TerminationReason) -> Void)?
    var onStderr: ((String) -> Void)?
    var onProtocolError: ((String) -> Void)?
    var onResponseWithoutID: ((RPCResponse) -> Void)?
    var onPayloadRecord: ((String) -> Void)?
    var recordsPayloads = false

    init(descriptor: HarnessDescriptor) {
        self.descriptor = descriptor
    }

    func start() throws {}
    func stop() {}
    func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
        throw AgentRuntimeError.unsupported(command: command.name, harness: descriptor.displayName)
    }
    func sendRaw(_ payload: JSONValue) {}
}

private struct StubSessionProvider: HarnessSessionProvider {
    let harnessID: HarnessID
    let sessions: [SessionRef]

    func loadSessions() -> [SessionRef] {
        sessions
    }
}

func run() -> Int32 {
    var failures = 0
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("  ok   \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        } else {
            failures += 1
            print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }

    print("== HarnessID Codable & resolution ==")
    let custom = HarnessID(rawValue: "custom-agent")
    let encoded = (try? JSONEncoder().encode(custom)) ?? Data()
    check("HarnessID encodes as bare JSON string",
          String(decoding: encoded, as: UTF8.self) == "\"custom-agent\"",
          String(decoding: encoded, as: UTF8.self))
    check("HarnessID decodes back",
          (try? JSONDecoder().decode(HarnessID.self, from: encoded)) == custom)
    check("HarnessID.resolved accepts built-in pi",
          HarnessID.resolved(.pi, available: [.pi]) == .pi)
    check("HarnessID.resolved falls back for removed id",
          HarnessID.resolved(HarnessID(rawValue: "oh-my-pi"), available: [.pi]) == .pi)
    check("HarnessID.resolved falls back for nil",
          HarnessID.resolved(nil, available: [.pi]) == .pi)

    print("\n== Built-in descriptor & capabilities ==")
    check("only pi is built-in",
          HarnessDescriptor.all.map(\.id) == [.pi],
          HarnessDescriptor.all.map(\.id.rawValue).joined(separator: ", "))
    check("pi-rs disables cliSystemPromptAppend",
          !HarnessDescriptor.descriptor(for: .pi).capabilities.contains(.cliSystemPromptAppend))
    check("HarnessCapabilities.piFamily omits cliSystemPromptAppend",
          !HarnessCapabilities.piFamily.contains(.cliSystemPromptAppend))
    check("unknown descriptor falls back to pi",
          HarnessDescriptor.descriptor(for: custom).id == .pi)

    print("\n== Capability-gated CLI arguments ==")
    let piArgs = HarnessLaunch.piFamilyArguments(
        for: .descriptor(for: .pi),
        sessionFile: nil,
        systemPrompt: "hello",
        model: nil,
        trustArguments: ["--approve"],
        extra: []
    )
    check("pi omits --append-system-prompt",
          !piArgs.contains("--append-system-prompt"),
          piArgs.joined(separator: " "))
    var customDesc = HarnessDescriptor.descriptor(for: .pi)
    customDesc.id = custom
    customDesc.capabilities.insert(.cliSystemPromptAppend)
    let customArgs = HarnessLaunch.piFamilyArguments(
        for: customDesc,
        sessionFile: nil,
        systemPrompt: "hello",
        model: nil,
        trustArguments: [],
        extra: []
    )
    check("capable harness includes --append-system-prompt",
          customArgs.contains("--append-system-prompt"),
          customArgs.joined(separator: " "))

    print("\n== Legacy preference fallback ==")
    check("removed harness falls back to pi",
          PreferencesStore.resolvedHarnessID(HarnessID(rawValue: "claude-code"), available: [.pi]) == .pi)
    check("oh-my-pi falls back to pi",
          PreferencesStore.resolvedHarnessID(HarnessID(rawValue: "oh-my-pi"), available: [.pi]) == .pi)
    check("registered custom harness resolves when available",
          PreferencesStore.resolvedHarnessID(custom, available: [.pi, custom]) == custom)

    print("\n== SessionTitleService arguments ==")
    let titleArgs = SessionTitleService.arguments(for: .descriptor(for: .pi), model: nil, prompt: "hi")
    check("title args omit --no-context-files",
          !titleArgs.contains("--no-context-files"),
          titleArgs.joined(separator: " "))
    check("non-pi title args are empty",
          SessionTitleService.arguments(for: customDesc, model: nil, prompt: "hi").isEmpty)

    print("\n== AgentRuntimeFactory & HarnessSessionIndex extensibility ==")
    let dummyInstall = HarnessInstallation(
        harnessID: custom,
        executableURL: URL(fileURLWithPath: "/usr/bin/true"),
        version: "0.0.1",
        origin: "test"
    )
    let fallbackRuntime = AgentRuntimeFactory.make(
        descriptor: customDesc,
        installation: dummyInstall,
        projectPath: "/tmp",
        sessionFile: nil,
        systemPrompt: nil,
        model: nil,
        trustArguments: [],
        extraArguments: [],
        environment: [:]
    )
    check("unregistered harness returns UnsupportedRuntime",
          fallbackRuntime is UnsupportedRuntime)

    AgentRuntimeFactory.register(custom) { context in
        StubRuntime(descriptor: context.descriptor)
    }
    let registeredRuntime = AgentRuntimeFactory.make(
        descriptor: customDesc,
        installation: dummyInstall,
        projectPath: "/tmp",
        sessionFile: nil,
        systemPrompt: nil,
        model: nil,
        trustArguments: [],
        extraArguments: [],
        environment: [:]
    )
    check("registered harness builds custom runtime",
          registeredRuntime is StubRuntime)

    let stubSession = SessionRef(
        id: "custom-agent:s1",
        sessionId: "s1",
        filePath: nil,
        name: "Stub",
        cwd: "/tmp",
        createdAt: Date(timeIntervalSince1970: 0),
        updatedAt: Date(timeIntervalSince1970: 0),
        messageCount: 0,
        firstUserMessage: nil,
        parentSession: nil,
        harnessID: custom
    )
    HarnessSessionIndex.register(StubSessionProvider(harnessID: custom, sessions: [stubSession]))
    check("HarnessSessionIndex includes registered provider sessions",
          HarnessSessionIndex.load().contains { $0.id == "custom-agent:s1" })

    print("\n== SessionCatalogDatabase stale row filtering ==")
    let tempDir = FileManager.default.temporaryDirectory
        .appendingPathComponent("picode-catalog-test-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tempDir) }
    let dbURL = tempDir.appendingPathComponent("sessions.db")
    var dbHandle: OpaquePointer?
    let opened = sqlite3_open_v2(dbURL.path, &dbHandle, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK
    check("opened temp SQLite catalog db", opened)
    if opened, let dbHandle {
        let seedSQL = """
            CREATE TABLE sessions (
                id TEXT PRIMARY KEY,
                session_id TEXT,
                file_path TEXT,
                name TEXT,
                cwd TEXT NOT NULL,
                created_at REAL NOT NULL,
                updated_at REAL NOT NULL,
                message_count INTEGER NOT NULL,
                first_user_message TEXT,
                parent_session TEXT,
                harness_id TEXT,
                is_pinned INTEGER NOT NULL DEFAULT 0
            );
            INSERT INTO sessions VALUES ('stale-claude', 'c1', '/tmp/claude.jsonl', 'Claude', '/tmp/proj', 1, 4, 1, 'hi', NULL, 'claude-code', 0);
            INSERT INTO sessions VALUES ('pi-row', 'p1', '/tmp/pi.jsonl', 'Pi', '/tmp/proj', 1, 3, 1, 'hi', NULL, 'pi', 0);
            INSERT INTO sessions VALUES ('empty-row', 'e1', '/tmp/empty.jsonl', 'Empty', '/tmp/proj', 1, 2, 1, 'hi', NULL, '', 0);
            INSERT INTO sessions VALUES ('null-row', 'n1', '/tmp/null.jsonl', 'Null', '/tmp/proj', 1, 1, 1, 'hi', NULL, NULL, 0);
            INSERT INTO sessions VALUES ('custom-row', 'u1', NULL, 'Custom', '/tmp/proj', 1, 0, 1, 'hi', NULL, 'custom-agent', 0);
            """
        let seeded = sqlite3_exec(dbHandle, seedSQL, nil, nil, nil) == SQLITE_OK
        sqlite3_close(dbHandle)
        check("seeded temp SQLite catalog db", seeded)

        let catalog = SessionCatalogDatabase(url: dbURL)
        let loaded = catalog.loadProjects().flatMap(\.sessions)
        let loadedByID = Dictionary(uniqueKeysWithValues: loaded.map { ($0.id, $0) })
        check("skips stale claude-code row", loadedByID["stale-claude"] == nil, loaded.map(\.id).joined(separator: ", "))
        check("preserves pi row as .pi", loadedByID["pi-row"]?.harnessID == .pi)
        check("preserves empty harness_id row as .pi", loadedByID["empty-row"]?.harnessID == .pi)
        check("preserves NULL harness_id row as .pi", loadedByID["null-row"]?.harnessID == .pi)
        check("preserves registered custom harness row", loadedByID["custom-row"]?.harnessID == custom)
    }

    print(failures == 0 ? "\nRESULT: all checks passed" : "\nRESULT: \(failures) check(s) failed")
    return failures == 0 ? 0 : 1
}
