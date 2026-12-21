//
//  ProjectScriptsService.swift
//  PiCode
//
//  Zero-dependency loader, writer, trust gate, and runner for Stage 9A project
//  lifecycle scripts. Reads `<project>/.pi/settings.json` (`scripts` + `worktree`)
//  as the single canonical source of truth, with read-only fallback to
//  `<project>/t3.json` (or `.t3/t3.json`). All script executions are strictly
//  gated behind `ProjectTrustService`.
//

import Foundation
import Synchronization

struct ProjectScriptsService: Sendable {
    private let trustService: ProjectTrustService
    private let shellExecutable: URL

    init(
        trustService: ProjectTrustService = ProjectTrustService(),
        shellExecutable: URL = URL(fileURLWithPath: "/bin/zsh")
    ) {
        self.trustService = trustService
        self.shellExecutable = shellExecutable
    }

    // MARK: - Trust Gate

    /// Scripts execute arbitrary shell commands, so they ALWAYS require an
    /// explicit positive trust decision (or global `defaultProjectTrust == "always"`),
    /// even when loaded via the read-only `t3.json` fallback where `.pi/` may not exist.
    func isTrustedToRunScripts(projectRoot: String) -> Bool {
        let canonical = CanonicalPath.of(projectRoot)
        if let saved = trustService.savedDecision(cwd: canonical) {
            return saved.decision
        }
        return trustService.defaultProjectTrust() == "always"
    }

    @discardableResult
    func trustProject(projectRoot: String) throws -> Bool {
        try trustService.setDecision(cwd: projectRoot, decision: true)
    }

    // MARK: - Discovery & Parsing

    func settingsFileURL(for projectRoot: String) -> URL {
        URL(fileURLWithPath: CanonicalPath.of(projectRoot))
            .appendingPathComponent(".pi", isDirectory: true)
            .appendingPathComponent("settings.json")
    }

    func loadConfiguration(projectRoot: String) -> ProjectScriptsConfiguration {
        let canonical = CanonicalPath.of(projectRoot)
        let fm = FileManager.default

        let piSettingsURL = settingsFileURL(for: canonical)
        if fm.fileExists(atPath: piSettingsURL.path),
           let data = try? Data(contentsOf: piSettingsURL),
           let json = try? JSONCoding.decode(data) {
            let parsed = Self.parsePiSettings(json: json, projectRoot: canonical, filePath: piSettingsURL.path)
            if !parsed.isEmpty {
                return parsed
            }
        }

        // Read-only fallback to `t3.json` or `.t3/t3.json` when `.pi/settings.json`
        // defines no scripts.
        let t3Candidates = [
            URL(fileURLWithPath: canonical).appendingPathComponent("t3.json"),
            URL(fileURLWithPath: canonical).appendingPathComponent(".t3/t3.json")
        ]
        for candidate in t3Candidates where fm.fileExists(atPath: candidate.path) {
            if let data = try? Data(contentsOf: candidate),
               let json = try? JSONCoding.decode(data) {
                let parsed = Self.parseT3Fallback(json: json, projectRoot: canonical, filePath: candidate.path)
                if !parsed.isEmpty {
                    return parsed
                }
            }
        }

        return ProjectScriptsConfiguration(
            projectRoot: canonical,
            scripts: [],
            worktree: .default,
            source: nil,
            configFilePath: nil
        )
    }

    static func parsePiSettings(
        json: JSONValue,
        projectRoot: String,
        filePath: String
    ) -> ProjectScriptsConfiguration {
        var worktree = ProjectWorktreeScriptsConfig.default
        if let wt = json["worktree"] {
            if let setup = wt.string("setupScript")?.trimmingCharacters(in: .whitespacesAndNewlines), !setup.isEmpty {
                worktree.setupScript = setup
            } else if let setup = wt.string("setup")?.trimmingCharacters(in: .whitespacesAndNewlines), !setup.isEmpty {
                worktree.setupScript = setup
            }
            if let cleanup = wt.string("cleanupScript")?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanup.isEmpty {
                worktree.cleanupScript = cleanup
            } else if let cleanup = wt.string("cleanup")?.trimmingCharacters(in: .whitespacesAndNewlines), !cleanup.isEmpty {
                worktree.cleanupScript = cleanup
            }
            if let autoSetup = wt.bool("autoRunSetup") {
                worktree.autoRunSetup = autoSetup
            }
            if let autoCleanup = wt.bool("autoRunCleanup") {
                worktree.autoRunCleanup = autoCleanup
            }
        }

        let scripts = parseScriptsNode(json["scripts"], source: .piSettings)
        let hasAny = !scripts.isEmpty || worktree.setupScript != nil || worktree.cleanupScript != nil
        return ProjectScriptsConfiguration(
            projectRoot: projectRoot,
            scripts: scripts,
            worktree: worktree,
            source: hasAny ? .piSettings : nil,
            configFilePath: hasAny ? filePath : nil
        )
    }

    static func parseT3Fallback(
        json: JSONValue,
        projectRoot: String,
        filePath: String
    ) -> ProjectScriptsConfiguration {
        let scripts = parseScriptsNode(json["scripts"], source: .t3Fallback)
        return ProjectScriptsConfiguration(
            projectRoot: projectRoot,
            scripts: scripts,
            worktree: .default,
            source: scripts.isEmpty ? nil : .t3Fallback,
            configFilePath: scripts.isEmpty ? nil : filePath
        )
    }

    private static func parseScriptsNode(
        _ node: JSONValue?,
        source: ProjectScriptSource
    ) -> [ProjectScriptDefinition] {
        guard let node else { return [] }
        var scripts: [ProjectScriptDefinition] = []

        if let object = node.objectValue {
            for key in object.keys.sorted() {
                guard let value = object[key] else { continue }
                if let command = value.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !command.isEmpty {
                    let lowerKey = key.lowercased()
                    scripts.append(ProjectScriptDefinition(
                        id: key,
                        name: key,
                        command: command,
                        icon: ProjectScriptDefinition.normalizedHugeIcon(for: nil, scriptID: key),
                        runOnWorktreeCreate: lowerKey == "setup",
                        runOnWorktreeRemove: lowerKey == "cleanup",
                        source: source
                    ))
                } else if let defObj = value.objectValue,
                          let command = defObj["command"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                          !command.isEmpty {
                    let name = defObj["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)
                    let displayName = (name?.isEmpty == false) ? name! : key
                    let icon = ProjectScriptDefinition.normalizedHugeIcon(
                        for: defObj["icon"]?.stringValue,
                        scriptID: key
                    )
                    let onCreate = defObj["runOnWorktreeCreate"]?.boolValue ?? (key.lowercased() == "setup")
                    let onRemove = defObj["runOnWorktreeRemove"]?.boolValue ?? (key.lowercased() == "cleanup")
                    scripts.append(ProjectScriptDefinition(
                        id: key,
                        name: displayName,
                        command: command,
                        icon: icon,
                        runOnWorktreeCreate: onCreate,
                        runOnWorktreeRemove: onRemove,
                        source: source
                    ))
                }
            }
        } else if let array = node.arrayValue {
            for (index, item) in array.enumerated() {
                guard let command = item.string("command")?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !command.isEmpty else { continue }
                let rawID = item.string("id")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let rawName = item.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines)
                let id = (rawID?.isEmpty == false) ? rawID! : ((rawName?.isEmpty == false) ? rawName! : "script-\(index + 1)")
                let name = (rawName?.isEmpty == false) ? rawName! : id
                let icon = ProjectScriptDefinition.normalizedHugeIcon(
                    for: item.string("icon"),
                    scriptID: id
                )
                let onCreate = item.bool("runOnWorktreeCreate") ?? false
                let onRemove = item.bool("runOnWorktreeRemove") ?? false
                scripts.append(ProjectScriptDefinition(
                    id: id,
                    name: name,
                    command: command,
                    icon: icon,
                    runOnWorktreeCreate: onCreate,
                    runOnWorktreeRemove: onRemove,
                    source: source
                ))
            }
        }

        return scripts
    }

    // MARK: - Writing to `.pi/settings.json`

    /// Merges or inserts a script entry into `<project>/.pi/settings.json` while
    /// preserving every unrelated top-level setting key.
    func saveScript(
        projectRoot: String,
        id: String,
        name: String,
        command: String,
        runOnWorktreeCreate: Bool,
        runOnWorktreeRemove: Bool
    ) throws {
        let trimmedID = id.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedCmd = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedID.isEmpty, !trimmedCmd.isEmpty else {
            throw ProjectScriptError.emptyCommand(trimmedID.isEmpty ? "script" : trimmedID)
        }
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)

        let url = settingsFileURL(for: projectRoot)
        var rootObject = try readMutableSettingsObject(at: url)

        var scriptsObject = rootObject["scripts"]?.objectValue ?? [:]
        let isSimpleDefault = (trimmedName.isEmpty || trimmedName == trimmedID)
            && (runOnWorktreeCreate == (trimmedID.lowercased() == "setup"))
            && (runOnWorktreeRemove == (trimmedID.lowercased() == "cleanup"))
        if isSimpleDefault {
            scriptsObject[trimmedID] = .string(trimmedCmd)
        } else {
            var entry: [String: JSONValue] = [
                "command": .string(trimmedCmd)
            ]
            if !trimmedName.isEmpty && trimmedName != trimmedID {
                entry["name"] = .string(trimmedName)
            }
            if runOnWorktreeCreate {
                entry["runOnWorktreeCreate"] = .bool(true)
            }
            if runOnWorktreeRemove {
                entry["runOnWorktreeRemove"] = .bool(true)
            }
            scriptsObject[trimmedID] = .object(entry)
        }
        rootObject["scripts"] = .object(scriptsObject)

        try writeSettingsObject(rootObject, to: url)
    }

    func deleteScript(projectRoot: String, id: String) throws {
        let url = settingsFileURL(for: projectRoot)
        guard FileManager.default.fileExists(atPath: url.path) else { return }
        var rootObject = try readMutableSettingsObject(at: url)
        guard var scriptsObject = rootObject["scripts"]?.objectValue else { return }
        scriptsObject.removeValue(forKey: id)
        if scriptsObject.isEmpty {
            rootObject.removeValue(forKey: "scripts")
        } else {
            rootObject["scripts"] = .object(scriptsObject)
        }
        try writeSettingsObject(rootObject, to: url)
    }

    private func readMutableSettingsObject(at url: URL) throws -> [String: JSONValue] {
        guard FileManager.default.fileExists(atPath: url.path) else { return [:] }
        let data = try Data(contentsOf: url)
        guard let json = try? JSONCoding.decode(data),
              let object = json.objectValue else {
            throw ProjectScriptError.invalidSettingsJSON(url.path)
        }
        return object
    }

    private func writeSettingsObject(_ object: [String: JSONValue], to url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var data = Data(JSONScanner.serialize(.object(object), pretty: true).utf8)
        data.append(0x0A)
        try data.write(to: url, options: .atomic)
    }

    // MARK: - Execution

    /// Builds a clean shell command line with Pie context env exports for
    /// interactive execution inside an embedded PTY terminal.
    static func buildTerminalCommandLine(
        for script: ProjectScriptDefinition,
        mainRepositoryRoot: String,
        workingDirectory: String,
        branch: String?
    ) -> String {
        var exports = [
            "PIE_PROJECT_ROOT=\(shellQuote(mainRepositoryRoot))",
            "PIE_WORKTREE_PATH=\(shellQuote(workingDirectory))",
            "PIE_SCRIPT_ID=\(shellQuote(script.id))"
        ]
        if let branch, !branch.isEmpty {
            exports.append("PIE_WORKTREE_BRANCH=\(shellQuote(branch))")
        }
        return exports.joined(separator: " ") + " " + script.command
    }

    /// Runs a project script headlessly (e.g. worktree cleanup hook before
    /// directory removal) with strict trust enforcement and bounded timeout.
    func runScript(
        _ script: ProjectScriptDefinition,
        in workingDirectory: String,
        mainRepositoryRoot: String,
        branch: String? = nil,
        timeoutSeconds: TimeInterval = 60
    ) async throws -> ProjectScriptExecutionResult {
        guard isTrustedToRunScripts(projectRoot: mainRepositoryRoot) else {
            throw ProjectScriptError.untrustedProject(mainRepositoryRoot)
        }
        let trimmedCmd = script.command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedCmd.isEmpty else {
            throw ProjectScriptError.emptyCommand(script.id)
        }

        let shell = shellExecutable
        let cwd = CanonicalPath.of(workingDirectory)
        let mainRoot = CanonicalPath.of(mainRepositoryRoot)

        return try await Task.detached(priority: .userInitiated) {
            try Self.runScriptSync(
                script: script,
                shell: shell,
                command: trimmedCmd,
                cwd: cwd,
                mainRoot: mainRoot,
                branch: branch,
                timeoutSeconds: timeoutSeconds
            )
        }.value
    }

    private static func runScriptSync(
        script: ProjectScriptDefinition,
        shell: URL,
        command: String,
        cwd: String,
        mainRoot: String,
        branch: String?,
        timeoutSeconds: TimeInterval
    ) throws -> ProjectScriptExecutionResult {
        let process = Process()
        process.executableURL = shell
        process.arguments = ["-lc", command]
        process.currentDirectoryURL = URL(fileURLWithPath: cwd)

        var env = ProcessInfo.processInfo.environment
        env["PIE_PROJECT_ROOT"] = mainRoot
        env["PIE_WORKTREE_PATH"] = cwd
        env["PIE_SCRIPT_ID"] = script.id
        if let branch, !branch.isEmpty {
            env["PIE_WORKTREE_BRANCH"] = branch
        }
        process.environment = env

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        let outBox = LockedDataBox()
        let errBox = LockedDataBox()
        let group = DispatchGroup()

        do {
            try process.run()
        } catch {
            throw ProjectScriptError.launchFailed(error.localizedDescription)
        }

        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .userInitiated).async {
            errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
            group.leave()
        }

        let timedOutBox = Mutex<Bool>(false)
        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .utility))
        timer.schedule(deadline: .now() + max(1, timeoutSeconds))
        timer.setEventHandler {
            if process.isRunning {
                timedOutBox.withLock { $0 = true }
                process.terminate()
            }
        }
        timer.resume()

        process.waitUntilExit()
        timer.cancel()
        group.wait()

        let stdout = String(data: outBox.get(), encoding: .utf8) ?? ""
        let stderr = String(data: errBox.get(), encoding: .utf8) ?? ""
        let timedOut = timedOutBox.withLock { $0 }

        return ProjectScriptExecutionResult(
            script: script,
            workingDirectory: cwd,
            exitCode: process.terminationStatus,
            stdout: stdout,
            stderr: stderr,
            timedOut: timedOut
        )
    }

    private static func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
