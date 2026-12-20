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
        let probe = await loginShellProbe(binary: descriptor.binaryName, shell: shell)
        let shellPath = probe.shellPath

        var searched: [String] = []
        var detail: String?

        if let located = probe.whichPath {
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

    /// Single login-shell invocation resolving both `$PATH` and `command -v <binary>`,
    /// cutting cold-launch login-shell spawning in half.
    private func loginShellProbe(binary: String, shell: String) async -> (shellPath: String?, whichPath: String?) {
        let marker = "__PICODE_WHICH_MARKER__"
        let script = "printf '%s\\n\(marker)\\n' \"$PATH\"; command -v \(binary) 2>/dev/null || true"
        let result = await Self.runProcess(
            executable: URL(fileURLWithPath: shell),
            arguments: ["-lc", script],
            directory: URL(fileURLWithPath: NSHomeDirectory()),
            environment: nil,
            timeout: timeout
        )
        guard result.exitCode == 0 else { return (nil, nil) }
        if let markerRange = result.stdout.range(of: marker) {
            let rawPath = result.stdout[..<markerRange.lowerBound]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let shellPath = rawPath.isEmpty ? nil : rawPath
            let whichPath = result.stdout[markerRange.upperBound...]
                .split(whereSeparator: \.isNewline)
                .map { $0.trimmingCharacters(in: .whitespaces) }
                .last { $0.hasPrefix("/") }
            return (shellPath, whichPath)
        }
        let fallbackPath = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return (fallbackPath.isEmpty ? nil : fallbackPath, nil)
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
        var wasTruncated: Bool = false
    }

    /// Runs a short-lived helper process asynchronously without blocking GCD worker
    /// threads, with cooperative `Task` cancellation, optional timeout enforcement,
    /// and streaming output byte capping so huge diffs/logs cannot spike memory.
    static func runProcess(
        executable: URL,
        arguments: [String],
        directory: URL? = nil,
        environment: [String: String]? = nil,
        stdinData: Data? = nil,
        timeout: TimeInterval? = nil,
        maxOutputBytes: Int? = nil
    ) async -> CommandResult {
        final class RunBox: @unchecked Sendable {
            let process = Process()
            let lock = NSLock()
            var stdout = Data()
            var stderr = Data()
            var stdoutTruncated = false
            var finished = false
            var cancelledOrTimedOut = false
            var timeoutWorkItem: DispatchWorkItem?
            var killWorkItem: DispatchWorkItem?
            var continuation: CheckedContinuation<CommandResult, Never>?

            func terminateChild() {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                cancelledOrTimedOut = true
                let running = process.isRunning
                let pid = process.processIdentifier
                lock.unlock()

                guard running else { return }
                process.terminate()
                if pid > 0 {
                    let killItem = DispatchWorkItem { [process] in
                        if process.isRunning {
                            kill(pid, SIGKILL)
                        }
                    }
                    lock.lock()
                    if !finished {
                        killWorkItem?.cancel()
                        killWorkItem = killItem
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2, execute: killItem)
                    }
                    lock.unlock()
                }
            }
        }

        let box = RunBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                box.lock.lock()
                box.continuation = continuation
                box.lock.unlock()

                let process = box.process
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

                let byteCap = maxOutputBytes
                let errCap = 256 * 1024

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    var shouldTerminate = false
                    box.lock.lock()
                    if let byteCap {
                        let remaining = byteCap - box.stdout.count
                        if remaining > 0 {
                            if chunk.count <= remaining {
                                box.stdout.append(chunk)
                            } else {
                                box.stdout.append(chunk.prefix(remaining))
                                box.stdoutTruncated = true
                                shouldTerminate = true
                            }
                        } else {
                            box.stdoutTruncated = true
                            shouldTerminate = true
                        }
                    } else {
                        box.stdout.append(chunk)
                    }
                    box.lock.unlock()
                    if shouldTerminate {
                        handle.readabilityHandler = nil
                        box.terminateChild()
                    }
                }

                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty {
                        handle.readabilityHandler = nil
                        return
                    }
                    box.lock.lock()
                    let remaining = errCap - box.stderr.count
                    if remaining > 0 {
                        box.stderr.append(chunk.prefix(remaining))
                    }
                    box.lock.unlock()
                }

                process.terminationHandler = { proc in
                    // Drain any unread bytes still sitting in kernel pipe buffers
                    // before closing handles and resuming the continuation.
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil

                    var trailingOut = Data()
                    while true {
                        let chunk = outPipe.fileHandleForReading.availableData
                        if chunk.isEmpty { break }
                        if let byteCap {
                            box.lock.lock()
                            let already = box.stdout.count + trailingOut.count
                            box.lock.unlock()
                            let remaining = byteCap - already
                            if remaining <= 0 {
                                box.lock.lock()
                                box.stdoutTruncated = true
                                box.lock.unlock()
                                break
                            }
                            if chunk.count <= remaining {
                                trailingOut.append(chunk)
                            } else {
                                trailingOut.append(chunk.prefix(remaining))
                                box.lock.lock()
                                box.stdoutTruncated = true
                                box.lock.unlock()
                                break
                            }
                        } else {
                            trailingOut.append(chunk)
                        }
                    }

                    var trailingErr = Data()
                    while trailingErr.count < errCap {
                        let chunk = errPipe.fileHandleForReading.availableData
                        if chunk.isEmpty { break }
                        trailingErr.append(chunk.prefix(errCap - trailingErr.count))
                    }

                    try? outPipe.fileHandleForReading.close()
                    try? errPipe.fileHandleForReading.close()

                    box.lock.lock()
                    if !trailingOut.isEmpty { box.stdout.append(trailingOut) }
                    if !trailingErr.isEmpty { box.stderr.append(trailingErr) }
                    let outData = box.stdout
                    let errData = box.stderr
                    let truncated = box.stdoutTruncated
                    let wasCancelled = box.cancelledOrTimedOut
                    box.finished = true
                    let timeoutItem = box.timeoutWorkItem
                    box.timeoutWorkItem = nil
                    let killItem = box.killWorkItem
                    box.killWorkItem = nil
                    let cont = box.continuation
                    box.continuation = nil
                    box.lock.unlock()

                    timeoutItem?.cancel()
                    killItem?.cancel()

                    let exitCode: Int32 = (truncated && wasCancelled) ? 0 : proc.terminationStatus
                    cont?.resume(returning: CommandResult(
                        stdout: String(decoding: outData, as: UTF8.self),
                        stderr: String(decoding: errData, as: UTF8.self),
                        exitCode: exitCode,
                        wasTruncated: truncated
                    ))
                }

                if Task.isCancelled {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    box.lock.lock()
                    box.finished = true
                    let cont = box.continuation
                    box.continuation = nil
                    box.lock.unlock()
                    cont?.resume(returning: CommandResult(stdout: "", stderr: "Cancelled", exitCode: -1))
                    return
                }

                do {
                    try process.run()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    box.lock.lock()
                    box.finished = true
                    let cont = box.continuation
                    box.continuation = nil
                    box.lock.unlock()
                    cont?.resume(returning: CommandResult(
                        stdout: "",
                        stderr: error.localizedDescription,
                        exitCode: -1
                    ))
                    return
                }

                if let timeout, timeout > 0 {
                    let timer = DispatchWorkItem {
                        box.terminateChild()
                    }
                    box.lock.lock()
                    if !box.finished {
                        box.timeoutWorkItem = timer
                        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: timer)
                    }
                    box.lock.unlock()
                }

                if let stdinPipe, let stdinData {
                    DispatchQueue.global(qos: .userInitiated).async {
                        try? stdinPipe.fileHandleForWriting.write(contentsOf: stdinData)
                        try? stdinPipe.fileHandleForWriting.close()
                    }
                }
            }
        } onCancel: {
            box.terminateChild()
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
            environment: environment,
            timeout: timeout
        )
    }
}
