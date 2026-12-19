//
//  PiCode path-resolution smoke test.
//
//  `pi-rs` relocates `~/.pi/agent` via `PI_AGENT_DIR` (not legacy
//  `PI_CODING_AGENT_DIR`), and moves the session directory via `sessionDir` in
//  `<agent>/settings.json`. PiCode must resolve those exactly like `pi-rs`,
//  because PiCode writes trust decisions into `trust.json` — if `pi-rs` reads a
//  different file, the user's answer is silently ignored while PiCode reports
//  the project as trusted.
//
//  This harness checks both sides of that contract:
//
//    1. `PiPaths` resolution, in a child process (environment variables and
//       `settings.json` are evaluated per process, so each case needs a fresh one).
//    2. What `pi-rs` itself does, by launching a throwaway `pi --mode rpc` against
//       temp directories and watching where it actually writes.
//
//  Nothing outside the temporary directory is created or modified, and no model
//  request is ever sent.
//
//      ./Tools/SmokeTest/run-paths.sh
//

import Foundation

@main
enum PiPathsTest {
    static func main() async {
        if CommandLine.arguments.contains("--resolve") {
            // Child mode: print how this process resolves Pi's paths.
            print(PiPaths.agentDirectory.path)
            print(PiPaths.sessionsDirectory.path)
            exit(0)
        }
        if CommandLine.arguments.contains("--launch-env") {
            let executable = URL(fileURLWithPath: "/usr/local/bin/pi")
            let piEnv = PiDiscoveryService.launchEnvironment(executable: executable, shellPath: "/usr/bin:/bin")
            let harnessEnv = HarnessDiscoveryService.launchEnvironment(executable: executable, shellPath: "/usr/bin:/bin")
            print(piEnv["PI_AGENT_DIR"] ?? "<unset>")
            print(harnessEnv["PI_AGENT_DIR"] ?? "<unset>")
            exit(0)
        }
        exit(await run())
    }
}

@MainActor
func run() async -> Int32 {
    var failures = 0
    func check(_ name: String, _ condition: Bool, _ detail: String = "") {
        if condition {
            print("  ok   \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        } else {
            failures += 1
            print("  FAIL \(name)\(detail.isEmpty ? "" : " — \(detail)")")
        }
    }

    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("picode-paths-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    /// Resolves Pi's paths the way the app would, in a fresh process with the
    /// given environment. The parent's own environment is replaced, not merged,
    /// so a developer machine with these variables exported cannot skew results.
    func resolve(_ environment: [String: String] = [:]) -> (agent: String, sessions: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--resolve"]
        var env: [String: String] = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        for (key, value) in environment { env[key] = value }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            print("  FAIL could not re-launch harness: \(error)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        guard lines.count >= 2 else { return nil }
        return (lines[0], lines[1])
    }

    func resolveLaunchEnv(_ environment: [String: String] = [:]) -> (pi: String, harness: String)? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
        process.arguments = ["--launch-env"]
        var env: [String: String] = ["HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin"]
        for (key, value) in environment { env[key] = value }
        process.environment = env
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = Pipe()
        do {
            try process.run()
        } catch {
            print("  FAIL could not re-launch harness for launch-env: \(error)")
            return nil
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let lines = String(decoding: data, as: UTF8.self)
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map(String.init)
        guard lines.count >= 2 else { return nil }
        return (lines[0], lines[1])
    }

    /// Reads absolute `sessionDir` from a settings file independently of `PiPaths`.
    func sessionDirInSettings(at url: URL) -> String? {
        guard let data = try? Data(contentsOf: url),
              let value = try? JSONCoding.decode(data),
              let raw = value["sessionDir"]?.stringValue,
              !raw.isEmpty
        else { return nil }
        let expanded = (raw as NSString).expandingTildeInPath
        guard expanded.isAbsolutePath else { return nil }
        return URL(fileURLWithPath: expanded).standardizedFileURL.path
    }

    print("== default resolution (no overrides) ==")
    let defaultAgent = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".pi/agent")
    if let resolved = resolve() {
        check("agent directory is ~/.pi/agent", resolved.agent == defaultAgent.path, resolved.agent.abbreviatingHomeDirectory)
        let expectedSessions = sessionDirInSettings(at: defaultAgent.appendingPathComponent("settings.json"))
            ?? defaultAgent.appendingPathComponent("sessions").path
        check("session directory matches pi-rs rules", resolved.sessions == expectedSessions,
              resolved.sessions.abbreviatingHomeDirectory)
    } else {
        check("default resolution available", false)
    }

    print("== PI_AGENT_DIR ==")
    let agentOnly = root.appendingPathComponent("agent-only", isDirectory: true)
    try? FileManager.default.createDirectory(at: agentOnly, withIntermediateDirectories: true)
    if let resolved = resolve(["PI_AGENT_DIR": agentOnly.path]) {
        check("agent directory follows PI_AGENT_DIR", resolved.agent == agentOnly.standardizedFileURL.path, resolved.agent)
        check("session directory follows PI_AGENT_DIR",
              resolved.sessions == agentOnly.appendingPathComponent("sessions").path, resolved.sessions)
    } else {
        check("PI_AGENT_DIR resolution available", false)
    }

    print("== legacy env vars ignored ==")
    let legacyAgent = root.appendingPathComponent("legacy-agent", isDirectory: true)
    let legacySessions = root.appendingPathComponent("legacy-sessions", isDirectory: true)
    if let resolved = resolve([
        "PI_CODING_AGENT_DIR": legacyAgent.path,
        "PI_CODING_AGENT_SESSION_DIR": legacySessions.path
    ]) {
        check("PI_CODING_AGENT_DIR is ignored", resolved.agent == defaultAgent.path, resolved.agent.abbreviatingHomeDirectory)
        let expectedSessions = sessionDirInSettings(at: defaultAgent.appendingPathComponent("settings.json"))
            ?? defaultAgent.appendingPathComponent("sessions").path
        check("PI_CODING_AGENT_SESSION_DIR is ignored", resolved.sessions == expectedSessions,
              resolved.sessions.abbreviatingHomeDirectory)
    }

    print("== settings.json sessionDir ==")
    let configured = root.appendingPathComponent("configured-sessions", isDirectory: true)
    let settingsAgent = root.appendingPathComponent("agent-settings", isDirectory: true)
    try? FileManager.default.createDirectory(at: settingsAgent, withIntermediateDirectories: true)
    let settingsJSON = "{\n  \"sessionDir\": \"\(configured.path)\"\n}\n"
    try? settingsJSON.data(using: .utf8)?.write(to: settingsAgent.appendingPathComponent("settings.json"))
    if let resolved = resolve(["PI_AGENT_DIR": settingsAgent.path]) {
        check("session directory follows settings.json",
              resolved.sessions == configured.standardizedFileURL.path, resolved.sessions)
    }

    let relativeSettingsAgent = root.appendingPathComponent("agent-relative-settings", isDirectory: true)
    try? FileManager.default.createDirectory(at: relativeSettingsAgent, withIntermediateDirectories: true)
    try? "{\n  \"sessionDir\": \"relative/sessions\"\n}\n".data(using: .utf8)?
        .write(to: relativeSettingsAgent.appendingPathComponent("settings.json"))
    if let resolved = resolve(["PI_AGENT_DIR": relativeSettingsAgent.path]) {
        check("relative sessionDir in settings.json is ignored",
              resolved.sessions == relativeSettingsAgent.appendingPathComponent("sessions").path,
              resolved.sessions)
    }

    print("== input sanitizing ==")
    if let resolved = resolve(["PI_AGENT_DIR": "~/picode-paths-tilde"]) {
        let expected = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("picode-paths-tilde").path
        check("tilde is expanded in PI_AGENT_DIR", resolved.agent == expected, resolved.agent.abbreviatingHomeDirectory)
    }
    let fileURLAgent = root.appendingPathComponent("file-url-agent", isDirectory: true)
    if let resolved = resolve(["PI_AGENT_DIR": fileURLAgent.absoluteString]) {
        check("file:// URL is accepted in PI_AGENT_DIR",
              resolved.agent == fileURLAgent.standardizedFileURL.path, resolved.agent)
    }
    if let resolved = resolve(["PI_AGENT_DIR": "relative/agent"]) {
        check("relative PI_AGENT_DIR is ignored",
              resolved.agent == defaultAgent.path, resolved.agent.abbreviatingHomeDirectory)
    }

    print("== launchEnvironment forwards resolved PI_AGENT_DIR ==")
    if let launch = resolveLaunchEnv() {
        check("PiDiscoveryService.launchEnvironment omits PI_AGENT_DIR when unset",
              launch.pi == "<unset>", launch.pi)
        check("HarnessDiscoveryService.launchEnvironment omits PI_AGENT_DIR when unset",
              launch.harness == "<unset>", launch.harness)
    } else {
        check("launchEnvironment unset check available", false)
    }
    let expectedTildeAgent = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("picode-paths-tilde").path
    if let launch = resolveLaunchEnv(["PI_AGENT_DIR": "~/picode-paths-tilde"]) {
        check("PiDiscoveryService.launchEnvironment forwards expanded ~ PI_AGENT_DIR",
              launch.pi == expectedTildeAgent, launch.pi.abbreviatingHomeDirectory)
        check("HarnessDiscoveryService.launchEnvironment forwards expanded ~ PI_AGENT_DIR",
              launch.harness == expectedTildeAgent, launch.harness.abbreviatingHomeDirectory)
    } else {
        check("launchEnvironment ~ check available", false)
    }
    if let launch = resolveLaunchEnv(["PI_AGENT_DIR": fileURLAgent.absoluteString]) {
        check("PiDiscoveryService.launchEnvironment forwards resolved file:// PI_AGENT_DIR",
              launch.pi == fileURLAgent.standardizedFileURL.path, launch.pi)
        check("HarnessDiscoveryService.launchEnvironment forwards resolved file:// PI_AGENT_DIR",
              launch.harness == fileURLAgent.standardizedFileURL.path, launch.harness)
    } else {
        check("launchEnvironment file:// check available", false)
    }

    // pi-rs may be absent on a bare machine; the resolution checks above still
    // stand, so treat absence as a skip rather than a failure.
    print("== pi-rs agrees (throwaway config directory) ==")
    let installation: HarnessInstallation
    if let overridePath = ProcessInfo.processInfo.environment["PI_TEST_BINARY"], !overridePath.isEmpty {
        let url = URL(fileURLWithPath: overridePath)
        installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: url,
            version: "override",
            origin: "PI_TEST_BINARY"
        )
    } else {
        let discovery = HarnessDiscoveryService(descriptor: .descriptor(for: .pi))
        guard case .found(let discovered) = await discovery.discover() else {
            print("  skip pi not installed")
            return failures == 0 ? 0 : 1
        }
        installation = discovered
    }

    /// Launches `pi --mode rpc` in a throwaway config directory and asks where it
    /// intends to write this session.
    func piSessionFile(environment: [String: String], cwd: URL) async -> (sessionFile: String?, stderr: String) {
        final class StderrCapture: @unchecked Sendable {
            private let lock = NSLock()
            private var lines: [String] = []
            func append(_ line: String) {
                lock.lock()
                lines.append(line)
                lock.unlock()
            }
            var text: String {
                lock.lock()
                defer { lock.unlock() }
                return lines.joined(separator: "\n")
            }
        }
        let stderrCapture = StderrCapture()
        let client = PiRPCClient(
            executableURL: installation.executableURL,
            workingDirectory: cwd,
            arguments: ["--mode", "rpc", "--approve"],
            environment: HarnessDiscoveryService.launchEnvironment(
                executable: installation.executableURL,
                shellPath: installation.shellPath
            ).merging(environment) { _, override in override }
        )
        client.recordsPayloads = false
        client.onEvent = { _, _ in }
        client.onStderr = { line in stderrCapture.append(line) }
        do {
            try client.start()
        } catch {
            return (nil, error.localizedDescription)
        }
        defer { client.stop() }
        try? await Task.sleep(nanoseconds: 500_000_000)
        guard let response = try? await client.send(.getState, timeout: 30), response.success else {
            return (nil, stderrCapture.text)
        }
        return (response.data?.string("sessionFile"), stderrCapture.text)
    }

    let project = root.appendingPathComponent("project", isDirectory: true)
    try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)

    // (a) PI_AGENT_DIR must match where pi-rs writes its session file.
    let liveAgent = root.appendingPathComponent("live-agent", isDirectory: true)
    let liveResult = await piSessionFile(environment: ["PI_AGENT_DIR": liveAgent.path], cwd: project)
    if let file = liveResult.sessionFile, let resolved = resolve(["PI_AGENT_DIR": liveAgent.path]) {
        check("pi-rs writes sessions under PiPaths.sessionsDirectory",
              file.hasPrefix(resolved.sessions + "/"),
              file.replacingOccurrences(of: root.path, with: "<temp>"))
    } else {
        check("pi-rs reported a session file for PI_AGENT_DIR", false,
              liveResult.stderr.split(separator: "\n").prefix(5).joined(separator: " | "))
    }

    // (b) `sessionDir` in settings.json must match between pi-rs and PiPaths.
    let liveSettingsAgent = root.appendingPathComponent("live-agent-settings", isDirectory: true)
    let liveConfigured = root.appendingPathComponent("live-configured-sessions", isDirectory: true)
    try? FileManager.default.createDirectory(at: liveSettingsAgent, withIntermediateDirectories: true)
    let liveSettings = "{\n  \"sessionDir\": \"\(liveConfigured.path)\"\n}\n"
    try? liveSettings.data(using: .utf8)?.write(to: liveSettingsAgent.appendingPathComponent("settings.json"))
    let settingsResult = await piSessionFile(environment: ["PI_AGENT_DIR": liveSettingsAgent.path], cwd: project)
    if let file = settingsResult.sessionFile, let resolved = resolve(["PI_AGENT_DIR": liveSettingsAgent.path]) {
        check("pi-rs honours settings.json sessionDir",
              file.hasPrefix(liveConfigured.standardizedFileURL.path + "/"),
              file.replacingOccurrences(of: root.path, with: "<temp>"))
        check("PiPaths agrees with pi-rs on settings.json sessionDir",
              resolved.sessions == liveConfigured.standardizedFileURL.path,
              resolved.sessions)
    } else {
        check("pi-rs reported a session file for settings.json sessionDir", false,
              settingsResult.stderr.split(separator: "\n").prefix(5).joined(separator: " | "))
    }

    print(failures == 0 ? "RESULT: all checks passed" : "RESULT: \(failures) check(s) failed")
    return failures == 0 ? 0 : 1
}
