//
//  PiFeaturesService.swift
//  PiCode
//
//  Reads and atomically updates Pi's runtime capability flags (`features`) across:
//   - Global defaults: `<agentDir>/settings.json`
//   - Trusted project overrides: `<project>/.pi/settings.json`
//   - Named workspace preset overrides: `<agentDir>/workspaces.json` (`settings.features`)
//
//  Semantics match `pi-rs` (`domains/coding/settings` & `features_command.rs`):
//   - `skills`, `promptTemplates`, `sessionTransfer` default to `true`.
//   - `memory`, `subagents`, `schedule`, `hashline` default to `false`.
//   - Active workspace presets merge `Built-in < Global < Workspace` and skip
//     `<cwd>/.pi/settings.json`.
//   - Regular folder projects merge `Built-in < Global < Project` only when trusted.
//   - Writes patch only the edited key under an exclusive file lock, preserving all
//     unrelated settings and any unknown keys inside `features`.
//

import Foundation

enum PiFeaturesService {

    // MARK: - Types

    /// The seven first-party `pi-rs` runtime capability switches, in exact `/features` order.
    enum FeatureKey: String, CaseIterable, Identifiable, Hashable, Sendable {
        case memory
        case subagents
        case schedule
        case skills
        case promptTemplates
        case sessionTransfer
        case hashline

        var id: String { rawValue }

        var defaultValue: Bool {
            switch self {
            case .memory, .subagents, .schedule, .hashline:
                return false
            case .skills, .promptTemplates, .sessionTransfer:
                return true
            }
        }

        var title: String {
            switch self {
            case .memory: return L10n.string("Memory")
            case .subagents: return L10n.string("Subagents")
            case .schedule: return L10n.string("Schedule")
            case .skills: return L10n.string("Skills")
            case .promptTemplates: return L10n.string("Prompt Templates")
            case .sessionTransfer: return L10n.string("Session Transfer")
            case .hashline: return L10n.string("Hashline")
            }
        }

        var detail: String {
            switch self {
            case .memory:
                return L10n.string("Persistent recall, Wiki/Hermes memory providers, Dreaming, and cross-session search.")
            case .subagents:
                return L10n.string("Delegate subtasks to specialized background subagents.")
            case .schedule:
                return L10n.string("Run recurring or one-shot scheduled background tasks and timers.")
            case .skills:
                return L10n.string("Discover and invoke reusable SKILL.md workflows and /skill commands.")
            case .promptTemplates:
                return L10n.string("Load reusable prompt template slash commands from prompts directories.")
            case .sessionTransfer:
                return L10n.string("Export, import, and share session transcripts across devices.")
            case .hashline:
                return L10n.string("Enable hashline_edit and validated line-hash anchors on read/grep.")
            }
        }

        var iconName: String {
            switch self {
            case .memory: return "bookmark-02"
            case .subagents: return "user-multiple"
            case .schedule: return "clock-01"
            case .skills: return "bulb"
            case .promptTemplates: return "slash"
            case .sessionTransfer: return "file-01"
            case .hashline: return "code"
            }
        }

        var jsonPathLabel: String {
            "features.\(rawValue)"
        }
    }

    enum Scope: String, CaseIterable, Identifiable, Hashable, Sendable {
        case global
        case project
        case workspace

        var id: String { rawValue }
    }

    enum ValueSource: String, Equatable, Hashable, Sendable {
        case builtInDefault
        case global
        case project
        case workspace

        var label: String {
            switch self {
            case .builtInDefault: return L10n.string("Default")
            case .global: return L10n.string("Global")
            case .project: return L10n.string("Project")
            case .workspace: return L10n.string("Workspace")
            }
        }
    }

    struct FeatureResolution: Identifiable, Equatable, Sendable {
        var key: FeatureKey
        var effectiveValue: Bool
        var effectiveSource: ValueSource
        var globalValue: Bool?
        var projectValue: Bool?
        var workspaceValue: Bool?
        var hasWorkspacePreset: Bool
        var projectTrusted: Bool

        var id: FeatureKey { key }

        /// Explicit value written in `scope`, or `nil` when inheriting from lower precedence.
        func explicitValue(in scope: Scope) -> Bool? {
            switch scope {
            case .global: return globalValue
            case .project: return projectValue
            case .workspace: return workspaceValue
            }
        }

        /// Toggle value shown when editing `scope` (falls back to inherited value when unset).
        func displayedValue(in scope: Scope) -> Bool {
            switch scope {
            case .global:
                return globalValue ?? key.defaultValue
            case .project:
                return projectValue ?? globalValue ?? key.defaultValue
            case .workspace:
                return workspaceValue ?? globalValue ?? key.defaultValue
            }
        }

        /// True when editing Global while the active Workspace or trusted Project overrides this flag.
        func isShadowedByHigherScope(whenEditing scope: Scope) -> Bool {
            switch scope {
            case .global:
                if hasWorkspacePreset {
                    return workspaceValue != nil
                }
                return projectTrusted && projectValue != nil
            case .project:
                return hasWorkspacePreset
            case .workspace:
                return false
            }
        }
    }

    struct Snapshot: Equatable, Sendable {
        var items: [FeatureResolution]
        var globalSettingsURL: URL
        var projectSettingsURL: URL?
        var workspaceFileURL: URL?
        var workspacePresetName: String?
        var projectPath: String?
        var projectTrusted: Bool
        var hasWorkspacePreset: Bool
        var parseError: String?

        var enabledCount: Int {
            items.filter(\.effectiveValue).count
        }

        func explicitOverrideCount(in scope: Scope) -> Int {
            items.filter { $0.explicitValue(in: scope) != nil }.count
        }

        var hasHigherScopeOverridesForGlobal: Bool {
            items.contains { $0.isShadowedByHigherScope(whenEditing: .global) }
        }
    }

    enum FeaturesError: LocalizedError {
        case missingProject
        case untrustedProject
        case missingWorkspacePreset(String)
        case invalidJSON(String)

        var errorDescription: String? {
            switch self {
            case .missingProject:
                return L10n.string("No project is selected for project-scoped features.")
            case .untrustedProject:
                return L10n.string("Trust this project before writing feature overrides to .pi/settings.json.")
            case .missingWorkspacePreset(let name):
                return L10n.string("Workspace “\(name)” was not found in workspaces.json.")
            case .invalidJSON(let path):
                return L10n.string("Could not parse JSON in \(path.abbreviatingHomeDirectory).")
            }
        }
    }

    // MARK: - Loading

    static func load(
        projectPath: String? = nil,
        workspacePreset: WorkspacePreset? = nil,
        agentDirectory: URL = PiPaths.agentDirectory
    ) -> Snapshot {
        let globalURL = agentDirectory.appendingPathComponent("settings.json")
        let globalRead = readFeaturesMap(at: globalURL)

        let canonicalProject = projectPath.map(CanonicalPath.of)
        let projectSettingsURL = canonicalProject.map {
            URL(fileURLWithPath: $0).appendingPathComponent(".pi/settings.json")
        }

        // Reload the freshest workspace preset from disk when named so external edits appear immediately.
        let resolvedWorkspace: WorkspacePreset? = {
            guard let preset = workspacePreset else { return nil }
            return PiWorkspacesService.loadBestEffort(agentDirectory: agentDirectory)
                .document.workspaces
                .first(where: { $0.name == preset.name }) ?? preset
        }()

        let hasWorkspace = resolvedWorkspace != nil
        let trustService = ProjectTrustService(agentDirectory: agentDirectory)
        let workspaceTrustAlways = resolvedWorkspace?.settings?["defaultProjectTrust"]?.stringValue == "always"
        let projectTrusted: Bool = {
            if workspaceTrustAlways { return true }
            guard let canonicalProject else { return false }
            return isProjectAuthorizedForSettings(cwd: canonicalProject, trustService: trustService)
        }()

        let projectRead: (flags: [FeatureKey: Bool], error: String?) = {
            guard let projectSettingsURL, !hasWorkspace else { return ([:], nil) }
            return readFeaturesMap(at: projectSettingsURL)
        }()

        let workspaceFlags: [FeatureKey: Bool] = {
            guard let featuresObj = resolvedWorkspace?.settings?["features"]?.objectValue else {
                return [:]
            }
            var result: [FeatureKey: Bool] = [:]
            for key in FeatureKey.allCases {
                if let boolVal = featuresObj[key.rawValue]?.boolValue {
                    result[key] = boolVal
                }
            }
            return result
        }()

        let items: [FeatureResolution] = FeatureKey.allCases.map { key in
            let gVal = globalRead.flags[key]
            let pVal = projectRead.flags[key]
            let wVal = workspaceFlags[key]

            let effectiveValue: Bool
            let effectiveSource: ValueSource

            if hasWorkspace, let wVal {
                effectiveValue = wVal
                effectiveSource = .workspace
            } else if !hasWorkspace, projectTrusted, let pVal {
                effectiveValue = pVal
                effectiveSource = .project
            } else if let gVal {
                effectiveValue = gVal
                effectiveSource = .global
            } else {
                effectiveValue = key.defaultValue
                effectiveSource = .builtInDefault
            }

            return FeatureResolution(
                key: key,
                effectiveValue: effectiveValue,
                effectiveSource: effectiveSource,
                globalValue: gVal,
                projectValue: pVal,
                workspaceValue: wVal,
                hasWorkspacePreset: hasWorkspace,
                projectTrusted: projectTrusted
            )
        }

        return Snapshot(
            items: items,
            globalSettingsURL: globalURL,
            projectSettingsURL: hasWorkspace ? nil : projectSettingsURL,
            workspaceFileURL: hasWorkspace ? PiWorkspacesService.fileURL(agentDirectory: agentDirectory) : nil,
            workspacePresetName: resolvedWorkspace?.name,
            projectPath: canonicalProject,
            projectTrusted: projectTrusted,
            hasWorkspacePreset: hasWorkspace,
            parseError: globalRead.error ?? projectRead.error
        )
    }

    // MARK: - Saving (Lossless, Atomic)

    /// Sets or removes (`value == nil`) a single feature flag in the requested scope.
    static func setFeature(
        _ key: FeatureKey,
        value: Bool?,
        scope: Scope,
        projectPath: String? = nil,
        workspacePresetName: String? = nil,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws {
        try patchFeatures(
            [key: value],
            scope: scope,
            projectPath: projectPath,
            workspacePresetName: workspacePresetName,
            agentDirectory: agentDirectory
        )
    }

    /// Clears all known first-party feature overrides in `scope`, preserving unknown keys.
    static func resetScope(
        _ scope: Scope,
        projectPath: String? = nil,
        workspacePresetName: String? = nil,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws {
        var patch: [FeatureKey: Bool?] = [:]
        for key in FeatureKey.allCases {
            patch[key] = .some(nil)
        }
        try patchFeatures(
            patch,
            scope: scope,
            projectPath: projectPath,
            workspacePresetName: workspacePresetName,
            agentDirectory: agentDirectory
        )
    }

    static func patchFeatures(
        _ patch: [FeatureKey: Bool?],
        scope: Scope,
        projectPath: String? = nil,
        workspacePresetName: String? = nil,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws {
        guard !patch.isEmpty else { return }

        switch scope {
        case .global:
            let url = agentDirectory.appendingPathComponent("settings.json")
            try patchSettingsFile(at: url, patch: patch)

        case .project:
            guard let projectPath, !projectPath.isEmpty else {
                throw FeaturesError.missingProject
            }
            let canonical = CanonicalPath.of(projectPath)
            let trustService = ProjectTrustService(agentDirectory: agentDirectory)
            guard isProjectAuthorizedForSettings(cwd: canonical, trustService: trustService) else {
                throw FeaturesError.untrustedProject
            }
            let url = URL(fileURLWithPath: canonical).appendingPathComponent(".pi/settings.json")
            try patchSettingsFile(at: url, patch: patch)

        case .workspace:
            guard let name = workspacePresetName?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !name.isEmpty else {
                throw FeaturesError.missingWorkspacePreset("")
            }
            let doc = try PiWorkspacesService.load(agentDirectory: agentDirectory)
            guard var preset = doc.workspaces.first(where: { $0.name == name }) else {
                throw FeaturesError.missingWorkspacePreset(name)
            }
            var settings = preset.settings ?? [:]
            var features = settings["features"]?.objectValue ?? [:]
            for (key, value) in patch {
                if let boolValue = value {
                    features[key.rawValue] = .bool(boolValue)
                } else {
                    features.removeValue(forKey: key.rawValue)
                }
            }
            if features.isEmpty {
                settings.removeValue(forKey: "features")
            } else {
                settings["features"] = .object(features)
            }
            // Keep `settings` explicitly populated (or empty dict if previously populated) so
            // `PiWorkspacesService.upsert` replaces the edited `settings` object cleanly.
            preset.settings = settings
            try PiWorkspacesService.upsert(
                preset,
                replacingName: preset.name,
                verifyDirectoriesExist: false,
                agentDirectory: agentDirectory
            )
        }
    }

    // MARK: - Private JSON Helpers

    /// Creating or modifying `<project>/.pi/settings.json` introduces a trust-gated resource,
    /// so we require an explicit positive trust decision or `defaultProjectTrust == "always"`
    /// (matching `pi-rs` `/features project`).
    private static func isProjectAuthorizedForSettings(cwd: String, trustService: ProjectTrustService) -> Bool {
        if let saved = trustService.savedDecision(cwd: cwd) {
            return saved.decision
        }
        return trustService.defaultProjectTrust() == "always"
    }

    private static func readFeaturesMap(at url: URL) -> (flags: [FeatureKey: Bool], error: String?) {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ([:], nil)
        }
        guard let data = try? Data(contentsOf: url) else {
            return ([:], FeaturesError.invalidJSON(url.path).localizedDescription)
        }
        guard let root = try? JSONCoding.decode(data), root.objectValue != nil else {
            return ([:], FeaturesError.invalidJSON(url.path).localizedDescription)
        }
        guard let featuresObj = root["features"]?.objectValue else {
            return ([:], nil)
        }
        var result: [FeatureKey: Bool] = [:]
        for key in FeatureKey.allCases {
            if let boolVal = featuresObj[key.rawValue]?.boolValue {
                result[key] = boolVal
            }
        }
        return (result, nil)
    }

    private static func patchSettingsFile(at url: URL, patch: [FeatureKey: Bool?]) throws {
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Features") {
            var root: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw FeaturesError.invalidJSON(url.path)
                }
                root = parsed
            }

            var features = (root["features"] as? [String: Any]) ?? [:]
            for (key, value) in patch {
                if let boolValue = value {
                    features[key.rawValue] = boolValue
                } else {
                    features.removeValue(forKey: key.rawValue)
                }
            }

            if features.isEmpty {
                root.removeValue(forKey: "features")
            } else {
                root["features"] = features
            }

            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            var withNewline = encoded
            withNewline.append(0x0A)
            try PiFileLock.writeAtomically(withNewline, to: url, permissions: 0o644, fsync: true)
        }
    }
}
