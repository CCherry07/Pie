//
//  ProjectScriptModels.swift
//  PiCode
//
//  Zero-dependency models for Stage 9A project lifecycle scripts stored in
//  `<project>/.pi/settings.json` (with read-only compatibility fallback to
//  `<project>/t3.json`).
//

import Foundation

enum ProjectScriptSource: String, Codable, Equatable, Sendable {
    case piSettings = "pi_settings"
    case t3Fallback = "t3_json"

    var displayFileName: String {
        switch self {
        case .piSettings: return ".pi/settings.json"
        case .t3Fallback: return "t3.json"
        }
    }
}

struct ProjectScriptDefinition: Identifiable, Equatable, Hashable, Sendable {
    var id: String
    var name: String
    var command: String
    var icon: String
    var runOnWorktreeCreate: Bool
    var runOnWorktreeRemove: Bool
    var source: ProjectScriptSource

    init(
        id: String,
        name: String,
        command: String,
        icon: String = "terminal",
        runOnWorktreeCreate: Bool = false,
        runOnWorktreeRemove: Bool = false,
        source: ProjectScriptSource = .piSettings
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.icon = icon
        self.runOnWorktreeCreate = runOnWorktreeCreate
        self.runOnWorktreeRemove = runOnWorktreeRemove
        self.source = source
    }

    /// Maps arbitrary script icon names (including T3 Code icons) onto valid
    /// Hugeicons bundled in `Pie`.
    static func normalizedHugeIcon(for raw: String?, scriptID: String) -> String {
        let candidate = (raw ?? scriptID).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch candidate {
        case "test", "tests", "check", "lint", "list-checks":
            return "list-checks"
        case "build", "compile", "setup", "install", "wrench", "wrench-01":
            return "wrench-01"
        case "code", "dev", "start", "serve":
            return "code"
        case "cleanup", "clean", "delete", "delete-01":
            return "delete-01"
        case "settings", "configure", "settings-02":
            return "settings-02"
        case "web", "browser", "globe":
            return "globe"
        default:
            return "terminal"
        }
    }
}

struct ProjectWorktreeScriptsConfig: Equatable, Sendable {
    var setupScript: String?
    var cleanupScript: String?
    var autoRunSetup: Bool
    var autoRunCleanup: Bool

    static let `default` = ProjectWorktreeScriptsConfig(
        setupScript: nil,
        cleanupScript: nil,
        autoRunSetup: true,
        autoRunCleanup: true
    )
}

struct ProjectScriptsConfiguration: Equatable, Sendable {
    var projectRoot: String
    var scripts: [ProjectScriptDefinition]
    var worktree: ProjectWorktreeScriptsConfig
    var source: ProjectScriptSource?
    var configFilePath: String?

    var isEmpty: Bool {
        scripts.isEmpty && setupScripts.isEmpty && cleanupScripts.isEmpty
    }

    /// Scripts triggered when a new linked Git worktree is created.
    var setupScripts: [ProjectScriptDefinition] {
        var result: [ProjectScriptDefinition] = scripts.filter(\.runOnWorktreeCreate)
        if let setupRef = worktree.setupScript?.trimmingCharacters(in: .whitespacesAndNewlines),
           !setupRef.isEmpty {
            if let existing = scripts.first(where: { $0.id == setupRef }) {
                if !result.contains(where: { $0.id == existing.id }) {
                    result.append(existing)
                }
            } else {
                result.append(ProjectScriptDefinition(
                    id: "worktree-setup",
                    name: L10n.string("Worktree Setup"),
                    command: setupRef,
                    icon: "wrench-01",
                    runOnWorktreeCreate: true,
                    runOnWorktreeRemove: false,
                    source: source ?? .piSettings
                ))
            }
        } else if result.isEmpty,
                  let namedSetup = scripts.first(where: { $0.id.lowercased() == "setup" }) {
            result.append(namedSetup)
        }
        return result
    }

    /// Scripts triggered right before a linked Git worktree is removed.
    var cleanupScripts: [ProjectScriptDefinition] {
        var result: [ProjectScriptDefinition] = scripts.filter(\.runOnWorktreeRemove)
        if let cleanupRef = worktree.cleanupScript?.trimmingCharacters(in: .whitespacesAndNewlines),
           !cleanupRef.isEmpty {
            if let existing = scripts.first(where: { $0.id == cleanupRef }) {
                if !result.contains(where: { $0.id == existing.id }) {
                    result.append(existing)
                }
            } else {
                result.append(ProjectScriptDefinition(
                    id: "worktree-cleanup",
                    name: L10n.string("Worktree Cleanup"),
                    command: cleanupRef,
                    icon: "delete-01",
                    runOnWorktreeCreate: false,
                    runOnWorktreeRemove: true,
                    source: source ?? .piSettings
                ))
            }
        } else if result.isEmpty,
                  let namedCleanup = scripts.first(where: { $0.id.lowercased() == "cleanup" }) {
            result.append(namedCleanup)
        }
        return result
    }
}

struct ProjectScriptExecutionResult: Equatable, Sendable {
    var script: ProjectScriptDefinition
    var workingDirectory: String
    var exitCode: Int32
    var stdout: String
    var stderr: String
    var timedOut: Bool

    var succeeded: Bool {
        !timedOut && exitCode == 0
    }

    var combinedOutput: String {
        [stdout, stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
    }
}

enum ProjectScriptError: LocalizedError, Equatable, Sendable {
    case untrustedProject(String)
    case emptyCommand(String)
    case invalidSettingsJSON(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .untrustedProject(let path):
            return L10n.string("Project scripts are blocked until “\(path)” is trusted.")
        case .emptyCommand(let id):
            return L10n.string("Script “\(id)” has an empty command.")
        case .invalidSettingsJSON(let path):
            return L10n.string("Could not parse project settings JSON at \(path).")
        case .launchFailed(let message):
            return message
        }
    }
}
