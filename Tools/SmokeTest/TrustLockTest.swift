//
//  TrustLockTest.swift
//  SmokeTest
//
//  Verifies:
//    1. `ProjectTrustService` locks `<agent>/trust.json.lock` as a regular file
//       with POSIX `flock()` and retains the lock file after unlocking.
//    2. Legacy empty `trust.json.lock/` directories from pre-Stage-1 Pie are
//       safely removed via `rmdir` and replaced with a regular lock file.
//    3. Non-empty `trust.json.lock/` directories are NOT deleted and surface a
//       clear error.
//    4. Concurrent `flock()` writers serialize cleanly with no lost updates.
//    5. `HarnessInstallation` install-source classification and update channel
//       targeting `@pi-rs/cli`.
//    6. `PiRuntimeDiagnostics.diagnosticHint(forStderr:)` recognizes `pi-rs`'s
//       native-only Rust adapter error for JS/TS extensions.
//
//  Runs exclusively inside a temporary `PI_AGENT_DIR`.
//
//      ./Tools/SmokeTest/run-trust-lock.sh
//

import Darwin
import Foundation

@_silgen_name("flock")
private func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

@main
enum TrustLockTest {
    static func main() {
        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--set-decision"), index + 2 < args.count {
            let cwd = args[index + 1]
            let decision = args[index + 2] == "true"
            do {
                try ProjectTrustService().setDecision(cwd: cwd, decision: decision)
                exit(0)
            } catch {
                fputs("child setDecision failed: \(error.localizedDescription)\n", stderr)
                exit(2)
            }
        }
        exit(run())
    }
}

@MainActor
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

    let root = URL(fileURLWithPath: NSTemporaryDirectory())
        .appendingPathComponent("picode-trust-lock-test-\(UUID().uuidString.prefix(8))", isDirectory: true)
    let agentDir = PiPaths.agentDirectory
    guard agentDir.path.hasPrefix(NSTemporaryDirectory())
        || ProcessInfo.processInfo.environment["PI_AGENT_DIR"] != nil else {
        print("  FAIL PI_AGENT_DIR must point to a temporary directory, got \(agentDir.path)")
        return 1
    }
    try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }

    let projectDir = root.appendingPathComponent("project", isDirectory: true)
    let parentProjectDir = root.appendingPathComponent("parent-project", isDirectory: true)
    try? FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: parentProjectDir, withIntermediateDirectories: true)

    let service = ProjectTrustService()
    let lockPath = PiPaths.trustFile.path + ".lock"

    print("== regular flock file lock ==")
    do {
        try service.setDecision(cwd: projectDir.path, decision: true)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: lockPath, isDirectory: &isDir)
        check("lock path exists as regular file and is retained", exists && !isDir.boolValue, lockPath)
        check("savedDecision matches true", service.savedDecision(cwd: projectDir.path)?.decision == true)
    } catch {
        check("setDecision succeeded", false, error.localizedDescription)
    }

    print("== legacy empty lock directory recovery ==")
    do {
        try? FileManager.default.removeItem(atPath: lockPath)
        try FileManager.default.createDirectory(atPath: lockPath, withIntermediateDirectories: false)
        try service.setDecision(cwd: projectDir.path, decision: false)
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: lockPath, isDirectory: &isDir)
        check("legacy empty dir replaced by regular file", exists && !isDir.boolValue)
        check("recovered from legacy lock directory", service.savedDecision(cwd: projectDir.path)?.decision == false)
    } catch {
        check("recovered from legacy lock directory", false, error.localizedDescription)
    }

    print("== non-empty lock directory safety ==")
    do {
        try? FileManager.default.removeItem(atPath: lockPath)
        try FileManager.default.createDirectory(atPath: lockPath, withIntermediateDirectories: false)
        let sentinel = URL(fileURLWithPath: lockPath).appendingPathComponent("keep.txt")
        try Data("user-data".utf8).write(to: sentinel)
        var threw = false
        do {
            try service.setDecision(cwd: projectDir.path, decision: true)
        } catch {
            threw = true
        }
        check("throws on non-empty lock directory", threw)
        check("preserves file inside non-empty lock directory", FileManager.default.fileExists(atPath: sentinel.path))
        try? FileManager.default.removeItem(atPath: lockPath)
    } catch {
        check("setup non-empty directory test", false, error.localizedDescription)
    }

    print("== concurrent flock mutual exclusion ==")
    do {
        try service.setDecision(cwd: projectDir.path, decision: false)
        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
        check("parent opened lock file", fd >= 0)
        if fd >= 0 {
            let locked = posixFlock(fd, LOCK_EX) == 0
            check("parent acquired LOCK_EX", locked)

            let child = Process()
            child.executableURL = URL(fileURLWithPath: CommandLine.arguments[0])
            child.arguments = ["--set-decision", projectDir.path, "true"]
            child.environment = ProcessInfo.processInfo.environment
            let errPipe = Pipe()
            child.standardError = errPipe
            let startedAt = Date()
            try child.run()

            // Hold LOCK_EX long enough to prove the child blocks instead of racing or failing.
            Thread.sleep(forTimeInterval: 0.35)
            check("child is still blocked while parent holds LOCK_EX", child.isRunning)

            // Update trust.json while holding the lock (simulating pi-rs).
            var store = service.trustStore()
            store[CanonicalPath.of(parentProjectDir.path)] = true
            var object: [String: JSONValue] = [:]
            for (key, value) in store { object[key] = .bool(value) }
            var data = Data(JSONScanner.serialize(.object(object), pretty: true).utf8)
            data.append(0x0A)
            try data.write(to: PiPaths.trustFile, options: .atomic)

            _ = posixFlock(fd, LOCK_UN)
            _ = Darwin.close(fd)

            child.waitUntilExit()
            let elapsed = Date().timeIntervalSince(startedAt)
            let childErr = String(decoding: errPipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
            check("child exited cleanly after unlock", child.terminationStatus == 0, childErr)
            check("child waited for LOCK_EX release", elapsed >= 0.30, String(format: "%.2fs", elapsed))
            let finalStore = service.trustStore()
            check("parent write preserved", finalStore[CanonicalPath.of(parentProjectDir.path)] == true)
            check("child write preserved", finalStore[CanonicalPath.of(projectDir.path)] == true)
        }
    } catch {
        check("concurrent flock test", false, error.localizedDescription)
    }

    print("== HarnessInstallation source classification ==")
    let home = NSHomeDirectory()
    let localLink = URL(fileURLWithPath: "\(home)/.local/bin/pi")
    let localTarget = URL(fileURLWithPath: "\(home)/.local/bin/pi-rs")
    let localInstall = HarnessInstallation(
        harnessID: .pi,
        executableURL: localLink,
        resolvedExecutableURL: localTarget,
        version: "1.0.2",
        origin: "test"
    )
    check("~/.local/bin/pi -> ~/.local/bin/pi-rs is .localBinary",
          localInstall.installSource == .localBinary, localInstall.installSource.rawValue)
    check("localBinary disables in-app update", !localInstall.supportsInAppUpdate)
    check("resolvedExecutableURL preserved", localInstall.resolvedExecutableURL == localTarget)

    let cargoInstall = HarnessInstallation(
        harnessID: .pi,
        executableURL: URL(fileURLWithPath: "\(home)/.cargo/bin/pi"),
        resolvedExecutableURL: URL(fileURLWithPath: "\(home)/.cargo/bin/pi"),
        version: "1.0.2",
        origin: "test"
    )
    check("~/.cargo/bin/pi is .localBinary", cargoInstall.installSource == .localBinary)
    check("cargo localBinary disables in-app update", !cargoInstall.supportsInAppUpdate)

    let npmInstall = HarnessInstallation(
        harnessID: .pi,
        executableURL: URL(fileURLWithPath: "/opt/homebrew/bin/pi"),
        resolvedExecutableURL: URL(fileURLWithPath: "/opt/homebrew/lib/node_modules/@pi-rs/cli/bin/pi.js"),
        version: "1.0.2",
        origin: "test"
    )
    check("homebrew node_modules path is .npm", npmInstall.installSource == .npm, npmInstall.installSource.rawValue)
    check("npm supports in-app update", npmInstall.supportsInAppUpdate)

    let npmGlobalInstall = HarnessInstallation(
        harnessID: .pi,
        executableURL: URL(fileURLWithPath: "\(home)/.npm-global/bin/pi"),
        resolvedExecutableURL: URL(fileURLWithPath: "\(home)/.npm-global/lib/node_modules/@pi-rs/cli/bin/pi.js"),
        version: "1.0.2",
        origin: "test"
    )
    check("~/.npm-global/bin/pi is .npm", npmGlobalInstall.installSource == .npm)

    let bunInstall = HarnessInstallation(
        harnessID: .pi,
        executableURL: URL(fileURLWithPath: "\(home)/.bun/bin/pi"),
        resolvedExecutableURL: URL(fileURLWithPath: "\(home)/.bun/install/global/node_modules/@pi-rs/cli/bin/pi.js"),
        version: "1.0.2",
        origin: "test"
    )
    check("~/.bun/bin/pi is .bun", bunInstall.installSource == .bun, bunInstall.installSource.rawValue)
    check("bun supports in-app update", bunInstall.supportsInAppUpdate)

    print("== @pi-rs/cli update & install channel ==")
    let descriptor = HarnessDescriptor.descriptor(for: .pi)
    check("npm install command targets @pi-rs/cli",
          descriptor.installMethods.contains { $0.kind == .npm && $0.command == "npm install --global @pi-rs/cli" },
          descriptor.installMethods.map(\.command).joined(separator: " | "))
    check("bun install command targets @pi-rs/cli",
          descriptor.installMethods.contains { $0.kind == .bun && $0.command == "bun install -g @pi-rs/cli" },
          descriptor.installMethods.map(\.command).joined(separator: " | "))
    check("npmPackage is @pi-rs/cli",
          HarnessUpdateChecker.npmPackage(of: descriptor) == "@pi-rs/cli",
          HarnessUpdateChecker.npmPackage(of: descriptor) ?? "nil")
    check("updateMethod returns nil for localBinary",
          HarnessUpdateChecker.updateMethod(for: descriptor, installation: localInstall, tag: "latest") == nil)
    check("updateMethod uses npm for .npm",
          HarnessUpdateChecker.updateMethod(for: descriptor, installation: npmInstall, tag: "latest")?.command
            == "npm install --global @pi-rs/cli@latest")
    check("updateMethod uses bun for .bun",
          HarnessUpdateChecker.updateMethod(for: descriptor, installation: bunInstall, tag: "latest")?.command
            == "bun install -g @pi-rs/cli@latest")

    print("== PiRuntimeDiagnostics stderr parsing ==")
    let jsExtStderr = """
    JavaScript/TypeScript extensions are active for this run, but this executable uses the native-only Rust adapter.
    From a pi-rs source checkout, run `./scripts/pi-dev ...`; installed users should run the `@pi-rs/cli` npm launcher.
    Pass `--no-extensions` to disable configured and automatic extensions; explicit `-e`/`--extension` sources must also be removed.
    """
    let hint = PiRuntimeDiagnostics.diagnosticHint(forStderr: jsExtStderr)
    check("recognizes native-only Rust adapter stderr", hint != nil, hint ?? "nil")
    if let hint {
        check("hint mentions @pi-rs/cli and --no-extensions",
              hint.contains("@pi-rs/cli") && hint.contains("--no-extensions"), hint)
    }
    check("unrelated stderr returns nil",
          PiRuntimeDiagnostics.diagnosticHint(forStderr: "warning: unknown model") == nil)
    check("empty stderr returns nil",
          PiRuntimeDiagnostics.diagnosticHint(forStderr: "") == nil)

    print(failures == 0 ? "RESULT: all checks passed" : "RESULT: \(failures) check(s) failed")
    return failures == 0 ? 0 : 1
}
