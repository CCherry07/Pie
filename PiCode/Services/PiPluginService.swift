//
//  PiPluginService.swift
//  PiCode
//
//  Manages `pi-rs` native Rust plugins via the user's own `pi plugin ...` CLI
//  (`list`, `install`, `remove`, `sync`) for both global and project scopes.
//

import Foundation

enum PiPluginService {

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

    struct InstalledPlugin: Identifiable, Equatable, Sendable {
        var pluginID: String
        var version: String
        var kind: String
        var source: String
        var scope: Scope

        var id: String { "\(scope.rawValue):\(pluginID)" }
    }

    enum PluginError: LocalizedError {
        case piMissing
        case missingProject
        case invalidInput(String)
        case commandFailed(command: String, output: String)

        var errorDescription: String? {
            switch self {
            case .piMissing:
                return L10n.string("Pi was not found, so native plugins cannot be managed.")
            case .missingProject:
                return L10n.string("No project is selected for a project-scoped plugin action.")
            case .invalidInput(let message):
                return message
            case .commandFailed(let command, let output):
                let detail = output.trimmingCharacters(in: .whitespacesAndNewlines)
                return detail.isEmpty
                    ? L10n.string("`pi \(command)` failed.")
                    : L10n.string("`pi \(command)` failed:\n\(detail)")
            }
        }
    }

    // MARK: - Parsing

    /// Parses tab-separated lines emitted by `pi plugin list`:
    /// `<id>\t<version>\t<kind>\t<source>`
    static func parseListOutput(_ output: String, scope: Scope) -> [InstalledPlugin] {
        var plugins: [InstalledPlugin] = []
        let clean = ANSIParser.plainText(output)
        for line in clean.split(whereSeparator: \.isNewline) {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("No ") { continue }
            let columns = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            guard columns.count >= 4 else { continue }
            let pluginID = columns[0].trimmingCharacters(in: .whitespaces)
            guard !pluginID.isEmpty else { continue }
            plugins.append(InstalledPlugin(
                pluginID: pluginID,
                version: columns[1].trimmingCharacters(in: .whitespaces),
                kind: columns[2].trimmingCharacters(in: .whitespaces),
                source: columns[3].trimmingCharacters(in: .whitespaces),
                scope: scope
            ))
        }
        return plugins
    }

    // MARK: - Commands

    static func list(
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> [InstalledPlugin] {
        var args = ["plugin", "list"]
        if scope == .project { args.append("--local") }
        let output = try await run(
            args,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
        return parseListOutput(output, scope: scope)
    }

    @discardableResult
    static func install(
        source: String,
        version: String?,
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        let trimmedSource = source.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedSource.isEmpty else {
            throw PluginError.invalidInput(L10n.string("Enter a plugin source (github:owner/repo@tag, registry:id@version, URL, or local path)."))
        }
        var args = ["plugin", "install", trimmedSource]
        if let version {
            let trimmedVersion = version.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedVersion.isEmpty {
                args.append(contentsOf: ["--version", trimmedVersion])
            }
        }
        if scope == .project { args.append("--local") }
        return try await run(
            args,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    @discardableResult
    static func remove(
        id: String,
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        var args = ["plugin", "remove", id]
        if scope == .project { args.append("--local") }
        return try await run(
            args,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    @discardableResult
    static func sync(
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        var args = ["plugin", "sync"]
        if scope == .project { args.append("--local") }
        return try await run(
            args,
            scope: scope,
            projectPath: projectPath,
            installation: installation
        )
    }

    private static func run(
        _ arguments: [String],
        scope: Scope,
        projectPath: String?,
        installation: PiInstallation
    ) async throws -> String {
        let directory: URL
        switch scope {
        case .global:
            directory = URL(fileURLWithPath: NSHomeDirectory())
        case .project:
            guard let projectPath else { throw PluginError.missingProject }
            directory = URL(fileURLWithPath: CanonicalPath.of(projectPath))
        }

        var fullArgs: [String] = []
        if scope == .project, let projectPath {
            fullArgs += ProjectTrustService().launchArguments(cwd: projectPath)
        }
        fullArgs += arguments

        let environment = HarnessDiscoveryService.launchEnvironment(
            executable: installation.executableURL,
            shellPath: installation.shellPath
        )
        let result = await HarnessDiscoveryService.runProcess(
            executable: installation.executableURL,
            arguments: fullArgs,
            directory: directory,
            environment: environment
        )
        let combined = result.stderr.isEmpty
            ? result.stdout
            : result.stdout + (result.stdout.isEmpty ? "" : "\n") + result.stderr
        guard result.exitCode == 0 else {
            throw PluginError.commandFailed(
                command: arguments.joined(separator: " "),
                output: String(ANSIParser.plainText(combined).suffix(1_500))
            )
        }
        return String(ANSIParser.plainText(result.stdout).suffix(4_000))
    }
}
