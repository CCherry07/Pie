//
//  PiMCPService.swift
//  PiCode
//
//  Manages MCP server configuration and live inspection for `pi-rs`.
//
//  - Adding, removing, OAuth sign-in/out, and live connection probing delegate
//    directly to the user's `pi mcp ...` CLI so GUI state and terminal `pi`
//    stay 100% consistent.
//  - Instant listing reads `<agent>/mcp.json` and `<project>/.pi/mcp.json`
//    directly so the Settings panel renders immediately before live probing
//    finishes.
//  - Policy toggles (`enabled`, `exposure`) atomically patch `mcp.json` using
//    the same semantics as `pi-rs`'s `McpLibrary::patch_policy`.
//

import Foundation

enum PiMCPService {

    // MARK: - Types

    enum Scope: String, CaseIterable, Identifiable, Sendable {
        case global
        case project

        var id: String { rawValue }

        var label: String {
            switch self {
            case .global: return L10n.string("Global")
            case .project: return L10n.string("This project")
            }
        }
    }

    enum Exposure: String, CaseIterable, Identifiable, Sendable {
        case codemode
        case deferred
        case direct
        case hidden

        var id: String { rawValue }

        var label: String {
            switch self {
            case .codemode: return L10n.string("Codemode")
            case .deferred: return L10n.string("Deferred")
            case .direct: return L10n.string("Direct")
            case .hidden: return L10n.string("Hidden")
            }
        }

        var detail: String {
            switch self {
            case .codemode: return L10n.string("Default: callable via code execution")
            case .deferred: return L10n.string("Loaded on demand via tool search")
            case .direct: return L10n.string("Always exposed directly in the tool list")
            case .hidden: return L10n.string("Connected but hidden from the model")
            }
        }
    }

    enum ServerState: String, Equatable, Sendable {
        case configured
        case pending
        case connected
        case disconnected
        case needsAuth
        case disabled
        case failed

        init(wireValue: String) {
            switch wireValue.lowercased() {
            case "pending": self = .pending
            case "connected": self = .connected
            case "disconnected": self = .disconnected
            case "needs-auth", "needsauth", "needs_auth", "needs sign-in": self = .needsAuth
            case "disabled": self = .disabled
            case "failed": self = .failed
            default: self = .configured
            }
        }

        var label: String {
            switch self {
            case .configured: return L10n.string("Configured")
            case .pending: return L10n.string("Pending")
            case .connected: return L10n.string("Connected")
            case .disconnected: return L10n.string("Disconnected")
            case .needsAuth: return L10n.string("Needs sign-in")
            case .disabled: return L10n.string("Disabled")
            case .failed: return L10n.string("Failed")
            }
        }
    }

    enum TransportKind: String, CaseIterable, Identifiable, Sendable {
        case stdio
        case http

        var id: String { rawValue }

        var label: String {
            switch self {
            case .stdio: return "Stdio"
            case .http: return "HTTP"
            }
        }
    }

    struct ServerDraft: Equatable, Sendable {
        var name: String = ""
        var scope: Scope = .global
        var transportKind: TransportKind = .stdio
        var command: String = ""
        var argsText: String = ""
        var cwd: String = ""
        var envText: String = ""
        var url: String = ""
        var bearerTokenEnvVar: String = ""
        var headersText: String = ""
        var exposure: Exposure = .codemode
        var description: String = ""
    }

    struct ServerEntry: Identifiable, Equatable, Sendable {
        var name: String
        var scope: Scope
        var sourcePath: String
        var projectOverridePath: String?
        var enabled: Bool
        var exposure: Exposure
        var transportSummary: String
        var isHTTP: Bool
        var state: ServerState
        var authProvider: String?
        var tools: [String]
        var hasResources: Bool
        var error: String?
        /// Optional parsed draft fields from `mcp.json` to pre-fill the editor sheet.
        var draft: ServerDraft?

        /// Effective scope whose `mcp.json` owns this server's policy (`enabled`/`exposure`).
        /// When a project `.pi/mcp.json` overrides a global server's policy, mutations must
        /// patch the project file rather than `~/.pi/agent/mcp.json`.
        var managementScope: Scope { projectOverridePath != nil ? .project : scope }

        var id: String { "\(scope.rawValue):\(name)" }
    }

    struct InspectionReport: Equatable, Sendable {
        var servers: [ServerEntry]
        var errors: [String]
        var note: String?
    }

    enum MCPError: LocalizedError {
        case piMissing
        case missingProject
        case invalidDraft(String)
        case invalidConfig(String)
        case commandFailed(command: String, output: String)

        var errorDescription: String? {
            switch self {
            case .piMissing:
                return L10n.string("Pi was not found, so MCP servers cannot be managed.")
            case .missingProject:
                return L10n.string("No project is selected for a project-scoped MCP change.")
            case .invalidDraft(let message):
                return message
            case .invalidConfig(let message):
                return message
            case .commandFailed(let command, let output):
                let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? L10n.string("`pi \(command)` failed.")
                    : L10n.string("`pi \(command)` failed:\n\(detail)")
            }
        }
    }

    // MARK: - Paths

    static func globalConfigURL(agentDirectory: URL = PiPaths.agentDirectory) -> URL {
        agentDirectory.appendingPathComponent("mcp.json")
    }

    static func projectConfigURL(projectPath: String) -> URL {
        URL(fileURLWithPath: CanonicalPath.of(projectPath))
            .appendingPathComponent(".pi/mcp.json")
    }

    static func configURL(
        scope: Scope,
        projectPath: String?,
        agentDirectory: URL = PiPaths.agentDirectory
    ) -> URL? {
        switch scope {
        case .global:
            return globalConfigURL(agentDirectory: agentDirectory)
        case .project:
            guard let projectPath else { return nil }
            return projectConfigURL(projectPath: projectPath)
        }
    }

    // MARK: - Fast disk read

    /// Reads `<agent>/mcp.json` and `<project>/.pi/mcp.json` synchronously so the
    /// Settings page can display configured servers immediately before `pi mcp list --json` finishes.
    static func loadConfiguredServers(
        projectPath: String?,
        projectTrusted: Bool,
        agentDirectory: URL = PiPaths.agentDirectory
    ) -> InspectionReport {
        var entriesByName: [String: ServerEntry] = [:]
        var orderedNames: [String] = []
        var errors: [String] = []
        var note: String?

        let globalURL = globalConfigURL(agentDirectory: agentDirectory)
        if FileManager.default.fileExists(atPath: globalURL.path) {
            switch parseConfigFile(at: globalURL, scope: .global) {
            case .success(let parsed):
                for entry in parsed {
                    if entriesByName[entry.name] == nil {
                        orderedNames.append(entry.name)
                    }
                    entriesByName[entry.name] = entry
                }
            case .failure(let error):
                errors.append("\(globalURL.path): \(error.localizedDescription)")
            }
        }

        if let projectPath {
            let projectURL = projectConfigURL(projectPath: projectPath)
            if FileManager.default.fileExists(atPath: projectURL.path) {
                if !projectTrusted {
                    note = L10n.string("\(projectURL.path.abbreviatingHomeDirectory) is ignored until this project is trusted.")
                }
                switch parseConfigFile(at: projectURL, scope: .project) {
                case .success(let parsed):
                    for entry in parsed {
                        if let existing = entriesByName[entry.name], entry.transportSummary.isEmpty {
                            // Policy-only project override on top of a global server.
                            var merged = existing
                            merged.projectOverridePath = projectURL.path
                            merged.enabled = entry.enabled
                            merged.exposure = entry.exposure
                            merged.state = entry.enabled ? .configured : .disabled
                            entriesByName[entry.name] = merged
                        } else {
                            if entriesByName[entry.name] == nil {
                                orderedNames.append(entry.name)
                            }
                            entriesByName[entry.name] = entry
                        }
                    }
                case .failure(let error):
                    errors.append("\(projectURL.path): \(error.localizedDescription)")
                }
            }
        }

        let servers = orderedNames.compactMap { entriesByName[$0] }
        return InspectionReport(servers: servers, errors: errors, note: note)
    }

    private static func parseConfigFile(at url: URL, scope: Scope) -> Result<[ServerEntry], MCPError> {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            return .failure(.invalidConfig(error.localizedDescription))
        }
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return .failure(.invalidConfig("Invalid mcp.json object."))
        }
        guard let serversObj = root["mcpServers"] as? [String: Any] else {
            return .success([])
        }

        var result: [ServerEntry] = []
        for name in serversObj.keys.sorted() {
            guard let config = serversObj[name] as? [String: Any] else { continue }
            let enabled = (config["enabled"] as? Bool) ?? true
            let exposureRaw = (config["exposure"] as? String) ?? "codemode"
            let exposure = Exposure(rawValue: exposureRaw) ?? .codemode
            let description = (config["description"] as? String) ?? ""

            let urlString = (config["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let command = (config["command"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let args = (config["args"] as? [String]) ?? []
            let cwd = (config["cwd"] as? String) ?? ""
            let envMap = (config["env"] as? [String: String]) ?? [:]
            let headersMap = (config["headers"] as? [String: String]) ?? [:]

            let isHTTP = !urlString.isEmpty || ((config["type"] as? String)?.lowercased() == "http")
            let transportSummary: String
            if isHTTP {
                transportSummary = urlString
            } else if !command.isEmpty {
                transportSummary = ([command] + args).joined(separator: " ")
            } else {
                transportSummary = ""
            }

            var bearerEnv = ""
            var filteredHeaders: [String] = []
            for key in headersMap.keys.sorted() {
                let value = headersMap[key] ?? ""
                if key.caseInsensitiveCompare("Authorization") == .orderedSame,
                   value.hasPrefix("Bearer ${"), value.hasSuffix("}") {
                    bearerEnv = String(value.dropFirst(9).dropLast())
                } else {
                    filteredHeaders.append("\(key)=\(value)")
                }
            }

            let envLines = envMap.keys.sorted().map { "\($0)=\(envMap[$0] ?? "")" }

            let draft = ServerDraft(
                name: name,
                scope: scope,
                transportKind: isHTTP ? .http : .stdio,
                command: command,
                argsText: formatShellArguments(args),
                cwd: cwd,
                envText: envLines.joined(separator: "\n"),
                url: urlString,
                bearerTokenEnvVar: bearerEnv,
                headersText: filteredHeaders.joined(separator: "\n"),
                exposure: exposure,
                description: description
            )

            result.append(ServerEntry(
                name: name,
                scope: scope,
                sourcePath: url.path,
                projectOverridePath: nil,
                enabled: enabled,
                exposure: exposure,
                transportSummary: transportSummary,
                isHTTP: isHTTP,
                state: enabled ? .configured : .disabled,
                authProvider: nil,
                tools: [],
                hasResources: false,
                error: nil,
                draft: transportSummary.isEmpty ? nil : draft
            ))
        }
        return .success(result)
    }

    // MARK: - Live JSON decoding (`pi mcp list --json`)

    static func decodeInspectionJSON(_ data: Data) throws -> InspectionReport {
        guard let root = try? JSONCoding.decode(data),
              let object = root.objectValue else {
            throw MCPError.invalidConfig(L10n.string("Could not parse JSON output from `pi mcp list --json`."))
        }

        let errors = (object["errors"]?.arrayValue ?? []).compactMap(\.stringValue)
        let note = object["note"]?.stringValue
        let rawServers = object["servers"]?.arrayValue ?? []

        let servers: [ServerEntry] = rawServers.compactMap { item in
            guard let name = item["name"]?.stringValue else { return nil }
            let scopeRaw = item["scope"]?.stringValue?.lowercased() ?? "global"
            let scope: Scope = (scopeRaw == "project" || scopeRaw == "local") ? .project : .global
            let sourcePath = item["source"]?.stringValue ?? ""
            let overridePath = item["override"]?.stringValue
            let enabled = item["enabled"]?.boolValue ?? true
            let exposure = Exposure(rawValue: item["exposure"]?.stringValue ?? "codemode") ?? .codemode
            let transport = item["transport"]?.stringValue ?? ""
            let state = ServerState(wireValue: item["state"]?.stringValue ?? "configured")
            let authProvider = item["authProvider"]?.stringValue
            let tools = (item["tools"]?.arrayValue ?? []).compactMap(\.stringValue)
            let hasResources = item["resources"]?.boolValue ?? false
            let error = item["error"]?.stringValue
            let isHTTP = transport.lowercased().hasPrefix("http://") || transport.lowercased().hasPrefix("https://")

            return ServerEntry(
                name: name,
                scope: scope,
                sourcePath: sourcePath,
                projectOverridePath: overridePath,
                enabled: enabled,
                exposure: exposure,
                transportSummary: transport,
                isHTTP: isHTTP,
                state: state,
                authProvider: authProvider,
                tools: tools,
                hasResources: hasResources,
                error: error,
                draft: nil
            )
        }

        return InspectionReport(servers: servers, errors: errors, note: note)
    }

    /// Merges disk-parsed drafts onto live inspection entries so clicking Edit
    /// still populates structured command/args/env/headers fields.
    static func mergeLiveReport(_ live: InspectionReport, withDisk disk: InspectionReport) -> InspectionReport {
        let draftByKey = Dictionary(
            disk.servers.map { ($0.id, $0.draft) },
            uniquingKeysWith: { first, _ in first }
        )
        let draftByName = Dictionary(
            disk.servers.map { ($0.name, $0.draft) },
            uniquingKeysWith: { first, _ in first }
        )
        let mergedServers = live.servers.map { server -> ServerEntry in
            var copy = server
            copy.draft = draftByKey[server.id] ?? draftByName[server.name] ?? nil
            if let draft = copy.draft {
                copy.isHTTP = draft.transportKind == .http
            }
            return copy
        }
        return InspectionReport(
            servers: mergedServers,
            errors: live.errors,
            note: live.note ?? disk.note
        )
    }

    // MARK: - CLI commands

    static func inspectLive(
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> InspectionReport {
        let result = try await runRaw(
            ["mcp", "list", "--json"],
            scope: projectPath != nil ? .project : .global,
            projectPath: projectPath,
            installation: installation,
            pinTrust: projectPath != nil
        )
        let trimmedOut = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        // `pi mcp list --json` exits 1 when one or more servers failed, while still
        // emitting valid JSON with per-server errors. Prefer decoding stdout JSON.
        if let data = trimmedOut.data(using: .utf8), !trimmedOut.isEmpty,
           let parsed = try? decodeInspectionJSON(data) {
            return parsed
        }
        let combined = combinedOutput(result)
        throw MCPError.commandFailed(command: "mcp list --json", output: combined)
    }

    /// Builds argv for `pi mcp add ...` from a form draft.
    static func addServerArguments(for draft: ServerDraft) throws -> [String] {
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw MCPError.invalidDraft(L10n.string("Server name cannot be empty."))
        }
        guard !name.contains(where: \.isWhitespace) else {
            throw MCPError.invalidDraft(L10n.string("Server name cannot contain spaces."))
        }
        guard !name.hasPrefix("-"),
              name.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil else {
            throw MCPError.invalidDraft(L10n.string("Server name must contain only letters, digits, hyphens, and underscores."))
        }

        var args = ["mcp", "add", name]
        if draft.scope == .project {
            args.append("--local")
        }
        if draft.exposure != .codemode {
            args.append(contentsOf: ["--exposure", draft.exposure.rawValue])
        }
        let description = draft.description.trimmingCharacters(in: .whitespacesAndNewlines)
        if !description.isEmpty {
            args.append(contentsOf: ["--description", description])
        }

        switch draft.transportKind {
        case .http:
            let url = draft.url.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else {
                throw MCPError.invalidDraft(L10n.string("Enter the HTTP server URL."))
            }
            args.append(contentsOf: ["--url", url])

            let bearer = draft.bearerTokenEnvVar.trimmingCharacters(in: .whitespacesAndNewlines)
            if !bearer.isEmpty {
                args.append(contentsOf: ["--bearer-token-env-var", bearer])
            }
            for pair in parseKeyValueLines(draft.headersText, allowColonSeparator: true) {
                args.append(contentsOf: ["--header", "\(pair.key)=\(pair.value)"])
            }

        case .stdio:
            let command = draft.command.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !command.isEmpty else {
                throw MCPError.invalidDraft(L10n.string("Enter the command to launch this stdio server."))
            }
            let cwd = draft.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
            if !cwd.isEmpty {
                args.append(contentsOf: ["--cwd", cwd])
            }
            for pair in parseKeyValueLines(draft.envText, allowColonSeparator: false) {
                args.append(contentsOf: ["--env", "\(pair.key)=\(pair.value)"])
            }
            let parsedArgs = parseShellArguments(draft.argsText)
            args.append("--")
            args.append(command)
            args.append(contentsOf: parsedArgs)
        }

        return args
    }

    @discardableResult
    static func addServer(
        _ draft: ServerDraft,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        let arguments = try addServerArguments(for: draft)
        return try await runChecked(
            arguments,
            scope: draft.scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    @discardableResult
    static func removeServer(
        name: String,
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        var arguments = ["mcp", "remove", name]
        if scope == .project { arguments.append("--local") }
        return try await runChecked(
            arguments,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    @discardableResult
    static func login(
        name: String,
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        var arguments = ["mcp", "login", name]
        if scope == .project { arguments.append("--local") }
        return try await runChecked(
            arguments,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    @discardableResult
    static func logout(
        name: String,
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        var arguments = ["mcp", "logout", name]
        if scope == .project { arguments.append("--local") }
        return try await runChecked(
            arguments,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    // MARK: - Atomic policy patching (`enabled` / `exposure`)

    /// Patches `enabled` and/or `exposure` in `<agent>/mcp.json` or `<project>/.pi/mcp.json`
    /// atomically, mirroring `pi-rs` `McpLibrary::patch_policy`.
    static func patchPolicy(
        name: String,
        scope: Scope,
        projectPath: String?,
        enabled: Bool? = nil,
        exposure: Exposure? = nil,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws {
        guard let url = configURL(scope: scope, projectPath: projectPath, agentDirectory: agentDirectory) else {
            throw MCPError.missingProject
        }

        // Matches `pi-rs` `McpLibrary::save_document` sibling lock file `.mcp.json.lock`.
        let lockURL = url.deletingLastPathComponent().appendingPathComponent(".mcp.json.lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.MCP") {
            var root: [String: Any] = ["version": 1, "mcpServers": [String: Any]()]
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw MCPError.invalidConfig(L10n.string("Invalid JSON in \(url.lastPathComponent)."))
                }
                root = parsed
            }

            var servers = (root["mcpServers"] as? [String: Any]) ?? [:]
            guard var server = servers[name] as? [String: Any] else {
                throw MCPError.invalidConfig(L10n.string("Server “\(name)” was not found in \(url.lastPathComponent)."))
            }

            let isOverride = server["command"] == nil && server["url"] == nil && server["type"] == nil
            if let enabled {
                if enabled && !isOverride {
                    server.removeValue(forKey: "enabled")
                } else {
                    server["enabled"] = enabled
                }
            }
            if let exposure {
                if exposure == .codemode && !isOverride {
                    server.removeValue(forKey: "exposure")
                } else {
                    server["exposure"] = exposure.rawValue
                }
            }

            servers[name] = server
            root["mcpServers"] = servers

            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            var withNewline = encoded
            withNewline.append(0x0A)
            try PiFileLock.writeAtomically(withNewline, to: url, permissions: 0o600, fsync: true)
        }
    }

    // MARK: - Parsing helpers

    static func parseShellArguments(_ raw: String) -> [String] {
        var result: [String] = []
        var current = ""
        var quote: Character?
        var escaping = false

        for ch in raw {
            if escaping {
                current.append(ch)
                escaping = false
                continue
            }
            if ch == "\\", quote != "'" {
                escaping = true
                continue
            }
            if let activeQuote = quote {
                if ch == activeQuote {
                    quote = nil
                } else {
                    current.append(ch)
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                continue
            }
            if ch.isWhitespace {
                if !current.isEmpty {
                    result.append(current)
                    current = ""
                }
            } else {
                current.append(ch)
            }
        }
        if escaping {
            current.append("\\")
        }
        if !current.isEmpty {
            result.append(current)
        }
        return result
    }

    static func formatShellArguments(_ args: [String]) -> String {
        args.map { arg in
            if arg.isEmpty || arg.contains(where: { $0.isWhitespace || $0 == "\"" || $0 == "'" }) {
                let escaped = arg.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "\"", with: "\\\"")
                return "\"\(escaped)\""
            }
            return arg
        }.joined(separator: " ")
    }

    static func parseKeyValueLines(_ raw: String, allowColonSeparator: Bool) -> [(key: String, value: String)] {
        var pairs: [(String, String)] = []
        for line in raw.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if let eq = trimmed.firstIndex(of: "=") {
                let key = trimmed[..<eq].trimmingCharacters(in: .whitespaces)
                let value = trimmed[trimmed.index(after: eq)...].trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { pairs.append((key, value)) }
            } else if allowColonSeparator, let colon = trimmed.firstIndex(of: ":") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let value = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !key.isEmpty { pairs.append((key, value)) }
            }
        }
        return pairs
    }

    // MARK: - Process runner

    private static func runChecked(
        _ arguments: [String],
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        let result = try await runRaw(
            arguments,
            scope: scope,
            projectPath: projectPath,
            installation: installation,
            pinTrust: scope == .project && projectPath != nil
        )
        let combined = combinedOutput(result)
        guard result.exitCode == 0 else {
            throw MCPError.commandFailed(
                command: redactedArgumentsForDisplay(arguments).joined(separator: " "),
                output: combined
            )
        }
        return combined
    }

    private static func redactedArgumentsForDisplay(_ arguments: [String]) -> [String] {
        var redacted: [String] = []
        redacted.reserveCapacity(arguments.count)
        var redactNext = false
        for arg in arguments {
            if redactNext {
                if let eq = arg.firstIndex(of: "=") {
                    redacted.append("\(arg[..<eq])=<redacted>")
                } else {
                    redacted.append("<redacted>")
                }
                redactNext = false
            } else if arg == "--env" || arg == "--header" {
                redacted.append(arg)
                redactNext = true
            } else {
                redacted.append(arg)
            }
        }
        return redacted
    }

    private static func runRaw(
        _ arguments: [String],
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation,
        pinTrust: Bool
    ) async throws -> HarnessDiscoveryService.CommandResult {
        let directory: URL
        switch scope {
        case .global:
            directory = projectPath.map { URL(fileURLWithPath: CanonicalPath.of($0)) }
                ?? URL(fileURLWithPath: NSHomeDirectory())
        case .project:
            guard let projectPath else { throw MCPError.missingProject }
            directory = URL(fileURLWithPath: CanonicalPath.of(projectPath))
        }

        var fullArgs: [String] = []
        if pinTrust, let projectPath {
            fullArgs += ProjectTrustService().launchArguments(cwd: projectPath)
        }
        fullArgs += arguments

        let environment = HarnessDiscoveryService.launchEnvironment(
            executable: installation.executableURL,
            shellPath: installation.shellPath
        )
        return await HarnessDiscoveryService.runProcess(
            executable: installation.executableURL,
            arguments: fullArgs,
            directory: directory,
            environment: environment
        )
    }

    private static func combinedOutput(_ result: HarnessDiscoveryService.CommandResult) -> String {
        let raw = result.stderr.isEmpty
            ? result.stdout
            : result.stdout + (result.stdout.isEmpty ? "" : "\n") + result.stderr
        return String(ANSIParser.plainText(raw).suffix(1_500))
    }
}
