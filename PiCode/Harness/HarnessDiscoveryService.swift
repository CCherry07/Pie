//
//  HarnessDiscoveryService.swift
//  PiCode
//
//  Resolves an installed harness executable and its login-shell PATH.
//
//  A harness may be installed through npm, bun, pnpm, Homebrew, or a version
//  manager, so the authoritative answer comes from the user's login shell.
//  PiCode never installs silently; when a harness is missing it reports what it
//  searched and how to add it.
//

import Foundation
import Synchronization

enum HarnessDiscoveryResult: Equatable {
    case found(HarnessInstallation)
    case missing(searched: [String], detail: String?)
}

struct HarnessDiscoveryService {
    let descriptor: HarnessDescriptor
    var timeout: TimeInterval = 20

    /// PATH used to launch a harness: the login-shell PATH with the executable's
    /// own directory first, so the Node/Bun runtime it was installed with wins.
    static func launchEnvironment(executable: URL, shellPath: String?) -> [String: String] {
        let fallback = ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"
        let directory = executable.deletingLastPathComponent().path
        let runtimeDirectory = HarnessInstallEnvironment.preferredNodeBinDirectory()
        let entries = (shellPath ?? fallback)
            .split(separator: ":")
            .map(String.init)
            .filter { !$0.isEmpty && $0 != directory && $0 != runtimeDirectory }
        let path = ([directory] + [runtimeDirectory].compactMap { $0 } + entries)
            .joined(separator: ":")
        var environment = ["PATH": path]
        if let raw = ProcessInfo.processInfo.environment["PI_AGENT_DIR"], !raw.isEmpty {
            environment["PI_AGENT_DIR"] = PiPaths.agentDirectory.path
        }
        return environment
    }

    func discover() async -> HarnessDiscoveryResult {
        let shell = ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh"
        let shellPath = await loginShellPath(shell: shell)

        var searched: [String] = []
        var detail: String?

        if let located = await loginShellWhich(binary: descriptor.binaryName, shell: shell) {
            searched.append(located)
            if let installation = await makeInstallation(
                path: located,
                shellPath: shellPath,
                shell: shell,
                origin: "login shell"
            ) {
                return .found(installation)
            }
            detail = L10n.string("The login shell reported \(located) but it could not be executed.")
        } else {
            detail = L10n.string("The login shell did not report a `\(descriptor.binaryName)` executable.")
        }

        for candidate in fallbackCandidates(shellPath: shellPath) {
            guard !searched.contains(candidate) else { continue }
            searched.append(candidate)
            guard FileManager.default.isExecutableFile(atPath: candidate) else { continue }
            if let installation = await makeInstallation(
                path: candidate,
                shellPath: shellPath,
                shell: shell,
                origin: "fallback scan"
            ) {
                return .found(installation)
            }
        }

        return .missing(searched: searched, detail: detail)
    }

    /// Verifies `--version` runs before handing the path to a runtime adapter.
    private func makeInstallation(path: String,
                                  shellPath: String?,
                                  shell: String,
                                  origin: String) async -> HarnessInstallation? {
        let url = URL(fileURLWithPath: path)
        guard FileManager.default.isExecutableFile(atPath: path) else { return nil }
        // A name collision is common for short binaries such as `pi`.  Do not
        // accept an executable merely because it exists: a stale Python `pi`
        // launcher, for example, can be executable while failing immediately at
        // import time.  Keep scanning until a candidate answers `--version`.
        guard let version = await version(at: url, shellPath: shellPath) else { return nil }
        let resolvedURL = url.resolvingSymlinksInPath()
        return HarnessInstallation(
            harnessID: descriptor.id,
            executableURL: url,
            resolvedExecutableURL: resolvedURL,
            installSource: HarnessInstallation.classifyInstallSource(
                executableURL: url,
                resolvedURL: resolvedURL
            ),
            version: version.trimmingCharacters(in: .whitespacesAndNewlines),
            shellPath: shellPath,
            shell: shell,
            origin: origin
        )
    }

    func version(at executable: URL, shellPath: String?) async -> String? {
        guard !descriptor.versionArguments.isEmpty else { return nil }
        let result = await run(
            executable: executable,
            arguments: descriptor.versionArguments,
            directory: URL(fileURLWithPath: NSHomeDirectory()),
            environment: Self.launchEnvironment(executable: executable, shellPath: shellPath)
        )
        guard result.exitCode == 0 else { return nil }
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return output.isEmpty ? nil : output
    }

    // MARK: - Shell probing

    private func loginShellWhich(binary: String, shell: String) async -> String? {
        let result = await run(
            executable: URL(fileURLWithPath: shell),
            arguments: ["-lc", "command -v \(binary)"],
            directory: URL(fileURLWithPath: NSHomeDirectory()),
            environment: nil
        )
        guard result.exitCode == 0 else { return nil }
        let path = result.stdout
            .split(whereSeparator: \.isNewline)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .last { !$0.isEmpty }
        guard let path, path.hasPrefix("/") else { return nil }
        return path
    }

    private func loginShellPath(shell: String) async -> String? {
        let result = await run(
            executable: URL(fileURLWithPath: shell),
            arguments: ["-lc", "printf %s \"$PATH\""],
            directory: URL(fileURLWithPath: NSHomeDirectory()),
            environment: nil
        )
        guard result.exitCode == 0 else { return nil }
        let path = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.isEmpty ? nil : path
    }

    /// GUI apps often start before a version manager or package manager has
    /// amended PATH. Search their user-owned bin directories as well as every
    /// directory the login shell reported, so a later `bun install -g` (for
    /// example) is visible without relaunching PiCode.
    private func fallbackCandidates(shellPath: String?) -> [String] {
        let home = NSHomeDirectory()
        let userBinDirectories = [
            "\(home)/.local/bin",
            "\(home)/.cargo/bin",
            "\(home)/.bun/bin",
            "\(home)/.npm-global/bin",
            "\(home)/.volta/bin",
            "\(home)/.yarn/bin",
            "\(home)/.config/yarn/global/node_modules/.bin",
            "\(home)/Library/pnpm"
        ]
        let shellBinDirectories = (shellPath ?? "")
            .split(separator: ":")
            .map(String.init)
        let extraPiCandidates = descriptor.id == .pi
            ? ["\(home)/.local/bin/pi", "\(home)/.local/bin/pi-rs", "\(home)/.cargo/bin/pi"]
            : []
        let discovered = (userBinDirectories + shellBinDirectories)
            .map { URL(fileURLWithPath: $0).appendingPathComponent(descriptor.binaryName).path }
        return (descriptor.fallbackBinaries + extraPiCandidates + discovered + nvmCandidates())
            .reduce(into: []) { paths, path in
                if !paths.contains(path) { paths.append(path) }
            }
    }

    private func nvmCandidates() -> [String] {
        let root = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent(".nvm/versions/node")
        guard let versions = try? FileManager.default.contentsOfDirectory(
            at: root,
            includingPropertiesForKeys: nil
        ) else { return [] }
        return versions
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
            .map { $0.appendingPathComponent("bin/\(descriptor.binaryName)").path }
    }

    // MARK: - Direct process execution

    struct CommandResult {
        var stdout: String
        var stderr: String
        var exitCode: Int32
    }

    /// Runs a short-lived helper process with concurrent stdin write and stdout/stderr
    /// draining on `.userInitiated` QoS so large payloads (>64KB pipe buffer) cannot
    /// deadlock and waiting threads never suffer QoS priority inversion.
    static func runProcess(
        executable: URL,
        arguments: [String],
        directory: URL? = nil,
        environment: [String: String]? = nil,
        stdinData: Data? = nil
    ) async -> CommandResult {
        await withCheckedContinuation { continuation in
            let queue = DispatchQueue.global(qos: .userInitiated)
            queue.async {
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                if let directory {
                    process.currentDirectoryURL = directory
                }
                if let environment {
                    var merged = ProcessInfo.processInfo.environment
                    for (key, value) in environment { merged[key] = value }
                    process.environment = merged
                }

                let stdinPipe = stdinData != nil ? Pipe() : nil
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardInput = stdinPipe ?? FileHandle.nullDevice
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: CommandResult(
                        stdout: "",
                        stderr: error.localizedDescription,
                        exitCode: -1
                    ))
                    return
                }

                let stdout = Mutex(Data())
                let stderr = Mutex(Data())
                let group = DispatchGroup()

                if let stdinPipe, let stdinData {
                    group.enter()
                    queue.async {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                        group.leave()
                    }
                }
                group.enter()
                queue.async {
                    let data = (try? outPipe.fileHandleForReading.readToEnd()) ?? Data()
                    stdout.withLock { $0 = data }
                    group.leave()
                }
                group.enter()
                queue.async {
                    let data = (try? errPipe.fileHandleForReading.readToEnd()) ?? Data()
                    stderr.withLock { $0 = data }
                    group.leave()
                }

                group.wait()
                process.waitUntilExit()

                let outData = stdout.withLock { $0 }
                let errData = stderr.withLock { $0 }
                continuation.resume(returning: CommandResult(
                    stdout: String(data: outData, encoding: .utf8) ?? "",
                    stderr: String(data: errData, encoding: .utf8) ?? "",
                    exitCode: process.terminationStatus
                ))
            }
        }
    }

    /// Runs a short-lived helper process. Never used for a harness itself.
    func run(executable: URL,
             arguments: [String],
             directory: URL,
             environment: [String: String]?) async -> CommandResult {
        await Self.runProcess(
            executable: executable,
            arguments: arguments,
            directory: directory,
            environment: environment
        )
    }
}
