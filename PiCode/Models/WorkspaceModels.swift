//
//  WorkspaceModels.swift
//  PiCode
//
//  Pure Foundation models for multi-root workspaces (`~/.pi/agent/workspaces.json`,
//  v4 JSONL header `metadata["pi-rs.workspace"]`, and RPC `get_state` workspace snapshots).
//

import Foundation

/// Distinguishes a single-directory project from a named multi-root workspace
/// backed by `<agent_dir>/workspaces.json`.
enum ProjectKind: Equatable, Hashable, Codable, Sendable {
    case folder
    case workspace(presetName: String)

    var workspacePresetName: String? {
        if case .workspace(let name) = self { return name }
        return nil
    }

    var isWorkspace: Bool {
        if case .workspace = self { return true }
        return false
    }
}

/// Namespace helpers for collision-free `ProjectGroup.id` keys and `pi-rs` bucket parity.
enum ProjectIdentity {
    static let workspaceIDPrefix = "workspace:"

    static func workspaceProjectID(for presetName: String) -> String {
        workspaceIDPrefix + presetName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func workspacePresetName(fromProjectID id: String) -> String? {
        guard id.hasPrefix(workspaceIDPrefix) else { return nil }
        let tail = String(id.dropFirst(workspaceIDPrefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? nil : tail
    }

    static func isWorkspaceProjectID(_ id: String) -> Bool {
        workspacePresetName(fromProjectID: id) != nil
    }

    /// Normalizes any project key without corrupting `"workspace:<name>"` IDs.
    static func normalizeProjectKey(_ key: String) -> String {
        if let preset = workspacePresetName(fromProjectID: key) {
            return workspaceProjectID(for: preset)
        }
        return CanonicalPath.of(key)
    }

    /// Encodes a workspace preset name into the exact single-segment session bucket
    /// directory name produced by `pi-rs` (`workspace_session_directory_name`),
    /// including FNV-1a 32-bit hashing for names containing spaces or punctuation.
    static func workspaceSessionBucketName(for presetName: String) -> String {
        let trimmed = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
        let isPlainSafe = !trimmed.isEmpty && trimmed.unicodeScalars.allSatisfy { scalar in
            isRustAlphanumeric(scalar) || scalar == "-" || scalar == "_"
        }
        if isPlainSafe {
            return "--workspace-\(trimmed)--"
        }

        var sanitized = ""
        sanitized.reserveCapacity(trimmed.count)
        var prevDash = false
        for scalar in trimmed.unicodeScalars {
            if isRustAlphanumeric(scalar) || scalar == "_" {
                sanitized.unicodeScalars.append(scalar)
                prevDash = false
            } else if !prevDash {
                sanitized.append("-")
                prevDash = true
            }
        }
        let stemRaw = sanitized.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let stem = stemRaw.isEmpty ? "preset" : stemRaw
        let hash = fnv1a32(trimmed)
        return String(format: "--workspace-%@-%08x--", stem, hash)
    }

    private static func isRustAlphanumeric(_ scalar: UnicodeScalar) -> Bool {
        if scalar.properties.isAlphabetic { return true }
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber:
            return true
        default:
            return false
        }
    }

    static func fnv1a32(_ text: String) -> UInt32 {
        var hash: UInt32 = 0x811c_9dc5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return hash
    }

    /// Mirrors `pi-rs` `sanitize_root_id` so synthesized root IDs match runtime IDs.
    static func sanitizeRootID(_ label: String) -> String {
        var out = ""
        out.reserveCapacity(label.count)
        for ch in label {
            if ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_") {
                out.append(ch.lowercased())
            } else {
                out.append("-")
            }
        }
        let trimmed = out.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "root" : trimmed
    }
}

/// One resolved directory root inside a project or active session workspace.
struct WorkspaceRootDescriptor: Identifiable, Equatable, Hashable, Codable, Sendable {
    var id: String
    var name: String
    /// Canonical absolute path on disk.
    var path: String
    var description: String? = nil
    var isPrimary: Bool = false

    var displayPath: String {
        path.abbreviatingHomeDirectory
    }
}

/// Runtime / persisted workspace snapshot carried by a session header
/// (`metadata["pi-rs.workspace"]`) or RPC `get_state` (`data.workspace`).
struct SessionWorkspaceSnapshot: Equatable, Hashable, Codable, Sendable {
    var presetName: String? = nil
    var confineToRoots: Bool = false
    var primaryRootID: String = "primary"
    var executionDir: String
    var roots: [WorkspaceRootDescriptor]

    var isMultiRoot: Bool {
        roots.count > 1
    }

    var primaryRoot: WorkspaceRootDescriptor? {
        roots.first(where: { $0.id == primaryRootID })
            ?? roots.first(where: \.isPrimary)
            ?? roots.first
    }

    /// Resolves a `SessionWorkspaceSnapshot` from either `metadata["pi-rs.workspace"]`
    /// or `get_state.data.workspace`.
    static func decode(
        workspaceJSON: JSONValue?,
        presetName: String? = nil,
        confineToRoots: Bool = false
    ) -> SessionWorkspaceSnapshot? {
        let resolvedPreset = presetName?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty
            ?? workspaceJSON?.string("presetName")?
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .nilIfEmpty
        let resolvedConfine = confineToRoots || (workspaceJSON?.bool("confineToRoots") ?? false)

        guard let workspaceJSON else {
            return nil
        }

        let primaryID = workspaceJSON.string("primaryRoot")?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .nilIfEmpty ?? "primary"
        let rawExecDir = workspaceJSON.string("executionDir")?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let rawRoots = workspaceJSON.array("roots") ?? []

        var parsedRoots: [WorkspaceRootDescriptor] = []
        parsedRoots.reserveCapacity(rawRoots.count)
        for item in rawRoots {
            guard let rawPath = item.string("path")?
                .trimmingCharacters(in: .whitespacesAndNewlines),
                  !rawPath.isEmpty else { continue }
            let canonical = CanonicalPath.of(rawPath)
            let id = item.string("id")?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? ProjectIdentity.sanitizeRootID(URL(fileURLWithPath: canonical).lastPathComponent)
            let name = item.string("name")?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? URL(fileURLWithPath: canonical).lastPathComponent
            let desc = item.string("description")?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            parsedRoots.append(WorkspaceRootDescriptor(
                id: id,
                name: name,
                path: canonical,
                description: desc,
                isPrimary: id == primaryID
            ))
        }

        let execDir: String
        if !rawExecDir.isEmpty {
            execDir = CanonicalPath.of(rawExecDir)
        } else if let primary = parsedRoots.first(where: \.isPrimary) ?? parsedRoots.first {
            execDir = primary.path
        } else {
            return nil
        }

        if parsedRoots.isEmpty {
            let label = URL(fileURLWithPath: execDir).lastPathComponent
            parsedRoots = [
                WorkspaceRootDescriptor(
                    id: primaryID,
                    name: label.isEmpty ? "primary" : label,
                    path: execDir,
                    description: nil,
                    isPrimary: true
                )
            ]
        } else if !parsedRoots.contains(where: \.isPrimary) {
            parsedRoots[0].isPrimary = true
        }

        return SessionWorkspaceSnapshot(
            presetName: resolvedPreset,
            confineToRoots: resolvedConfine,
            primaryRootID: primaryID,
            executionDir: execDir,
            roots: parsedRoots
        )
    }

    /// Builds a validated multi-root snapshot from a primary execution directory
    /// plus supplemental directory paths.
    static func build(
        primaryDir: String,
        additionalRoots: [WorkspaceRootDescriptor] = [],
        presetName: String? = nil,
        confineToRoots: Bool = false
    ) -> SessionWorkspaceSnapshot {
        let canonicalPrimary = CanonicalPath.of(primaryDir)
        let primaryLabel = URL(fileURLWithPath: canonicalPrimary).lastPathComponent
        var roots: [WorkspaceRootDescriptor] = [
            WorkspaceRootDescriptor(
                id: "primary",
                name: primaryLabel.isEmpty ? "primary" : primaryLabel,
                path: canonicalPrimary,
                description: nil,
                isPrimary: true
            )
        ]
        var seenPaths: Set<String> = [canonicalPrimary]
        var usedIDs: Set<String> = ["primary"]

        for entry in additionalRoots {
            let canonical = CanonicalPath.of(entry.path)
            if canonical == canonicalPrimary {
                if !entry.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    roots[0].name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                if let desc = entry.description?.trimmingCharacters(in: .whitespacesAndNewlines), !desc.isEmpty {
                    roots[0].description = desc
                }
                continue
            }
            guard seenPaths.insert(canonical).inserted else { continue }
            let defaultName = URL(fileURLWithPath: canonical).lastPathComponent
            let displayName = entry.name.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
                ?? (defaultName.isEmpty ? "root" : defaultName)
            let baseID = ProjectIdentity.sanitizeRootID(displayName)
            var candidateID = baseID
            var suffix = 2
            while !usedIDs.insert(candidateID).inserted {
                candidateID = "\(baseID)-\(suffix)"
                suffix += 1
            }
            roots.append(WorkspaceRootDescriptor(
                id: candidateID,
                name: displayName,
                path: canonical,
                description: entry.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                isPrimary: false
            ))
        }

        return SessionWorkspaceSnapshot(
            presetName: presetName?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
            confineToRoots: confineToRoots,
            primaryRootID: "primary",
            executionDir: canonicalPrimary,
            roots: roots
        )
    }
}

/// One additional root entry inside `<agent_dir>/workspaces.json`.
struct WorkspacePresetRootEntry: Identifiable, Equatable, Hashable, Codable, Sendable {
    var id: UUID = UUID()
    var name: String? = nil
    var path: String
    var description: String? = nil
    /// Preserves bare-string encoding when unchanged from disk.
    var prefersCompactStringEncoding: Bool = false

    func resolvedCanonicalPath(relativeTo primaryRootPath: String) -> String {
        let expanded = path.expandedTildePath
        if expanded.isAbsolutePath {
            return CanonicalPath.of(expanded)
        }
        let combined = URL(fileURLWithPath: primaryRootPath)
            .appendingPathComponent(expanded)
            .standardizedFileURL
            .path
        return CanonicalPath.of(combined)
    }
}

/// One named workspace preset stored in `<agent_dir>/workspaces.json`.
/// Only schema-approved `pi-rs` fields are modeled; Pie-private preferences
/// live strictly in `PreferencesStore` because `pi-rs` enforces `deny_unknown_fields`.
struct WorkspacePreset: Identifiable, Equatable, Sendable {
    var id: String { name }
    var name: String
    var primaryRoot: String
    var roots: [WorkspacePresetRootEntry] = []
    var confineToRoots: Bool = false
    var isDefault: Bool = false
    var description: String? = nil
    var instructions: String? = nil
    var instructionsFile: String? = nil
    var baseRef: String? = nil
    var allowlistedBuildCommands: [String] = []
    /// Losslessly preserved inline `settings` overlay (`$ref: ./settings.schema.json`).
    var settings: [String: JSONValue]? = nil

    func resolvedPrimaryRoot(agentDirectory: URL = PiPaths.agentDirectory) -> String {
        let expanded = primaryRoot.expandedTildePath
        if expanded.isAbsolutePath {
            return CanonicalPath.of(expanded)
        }
        let combined = agentDirectory
            .appendingPathComponent(expanded)
            .standardizedFileURL
            .path
        return CanonicalPath.of(combined)
    }

    /// Expands this preset into normalized `WorkspaceRootDescriptor` items
    /// (primary root first, followed by deduplicated supplemental roots).
    func resolvedRoots(agentDirectory: URL = PiPaths.agentDirectory) -> [WorkspaceRootDescriptor] {
        let canonicalPrimary = resolvedPrimaryRoot(agentDirectory: agentDirectory)
        let extras: [WorkspaceRootDescriptor] = roots.map { entry in
            let canonical = entry.resolvedCanonicalPath(relativeTo: canonicalPrimary)
            let fallbackName = URL(fileURLWithPath: canonical).lastPathComponent
            return WorkspaceRootDescriptor(
                id: "",
                name: entry.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackName,
                path: canonical,
                description: entry.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                isPrimary: false
            )
        }
        return SessionWorkspaceSnapshot.build(
            primaryDir: canonicalPrimary,
            additionalRoots: extras,
            presetName: name,
            confineToRoots: confineToRoots
        ).roots
    }

    func snapshot(agentDirectory: URL = PiPaths.agentDirectory) -> SessionWorkspaceSnapshot {
        let canonicalPrimary = resolvedPrimaryRoot(agentDirectory: agentDirectory)
        let extras: [WorkspaceRootDescriptor] = roots.map { entry in
            let canonical = entry.resolvedCanonicalPath(relativeTo: canonicalPrimary)
            let fallbackName = URL(fileURLWithPath: canonical).lastPathComponent
            return WorkspaceRootDescriptor(
                id: "",
                name: entry.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? fallbackName,
                path: canonical,
                description: entry.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty,
                isPrimary: false
            )
        }
        return SessionWorkspaceSnapshot.build(
            primaryDir: canonicalPrimary,
            additionalRoots: extras,
            presetName: name,
            confineToRoots: confineToRoots
        )
    }
}

/// Parsed `<agent_dir>/workspaces.json` document preserving its top-level wire shape.
struct WorkspacesDocument: Equatable, Sendable {
    static let defaultSchemaPath = "./schemas/workspaces.schema.json"

    var schema: String? = Self.defaultSchemaPath
    var usesObjectEnvelope: Bool = true
    var workspaces: [WorkspacePreset] = []

    func preset(named name: String) -> WorkspacePreset? {
        workspaces.first { $0.name == name }
    }

    var defaultPreset: WorkspacePreset? {
        workspaces.first(where: \.isDefault)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
