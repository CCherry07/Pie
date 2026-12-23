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
public enum ProjectKind: Equatable, Hashable, Codable, Sendable {
    case folder
    case workspace(presetName: String)

    public var workspacePresetName: String? {
        if case .workspace(let name) = self { return name }
        return nil
    }

    public var isWorkspace: Bool {
        if case .workspace = self { return true }
        return false
    }
}

/// Namespace helpers for collision-free `ProjectGroup.id` keys and `pi-rs` bucket parity.
public enum ProjectIdentity {
    public static let workspaceIDPrefix = "workspace:"

    public static func workspaceProjectID(for presetName: String) -> String {
        workspaceIDPrefix + presetName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public static func workspacePresetName(fromProjectID id: String) -> String? {
        guard id.hasPrefix(workspaceIDPrefix) else { return nil }
        let tail = String(id.dropFirst(workspaceIDPrefix.count))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? nil : tail
    }

    public static func isWorkspaceProjectID(_ id: String) -> Bool {
        workspacePresetName(fromProjectID: id) != nil
    }

    /// Normalizes any project key without corrupting `"workspace:<name>"` IDs.
    public static func normalizeProjectKey(_ key: String) -> String {
        if let preset = workspacePresetName(fromProjectID: key) {
            return workspaceProjectID(for: preset)
        }
        return CanonicalPath.of(key)
    }

    /// Encodes a workspace preset name into the exact single-segment session bucket
    /// directory name produced by `pi-rs` (`workspace_session_directory_name`),
    /// including FNV-1a 32-bit hashing for names containing spaces or punctuation.
    public static func workspaceSessionBucketName(for presetName: String) -> String {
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

    public static func fnv1a32(_ text: String) -> UInt32 {
        var hash: UInt32 = 0x811c_9dc5
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 0x0100_0193
        }
        return hash
    }

    /// Mirrors `pi-rs` `sanitize_root_id` so synthesized root IDs match runtime IDs.
    public static func sanitizeRootID(_ label: String) -> String {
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
public struct WorkspaceRootDescriptor: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// Canonical absolute path on disk.
    public var path: String
    public var description: String? = nil
    public var isPrimary: Bool = false

    public init(
        id: String,
        name: String,
        path: String,
        description: String? = nil,
        isPrimary: Bool = false
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.description = description
        self.isPrimary = isPrimary
    }

    public var displayPath: String {
        path.abbreviatingHomeDirectory
    }
}

/// Runtime / persisted workspace snapshot carried by a session header
/// (`metadata["pi-rs.workspace"]`) or RPC `get_state` (`data.workspace`).
public struct SessionWorkspaceSnapshot: Equatable, Hashable, Codable, Sendable {
    public var presetName: String? = nil
    public var confineToRoots: Bool = false
    public var primaryRootID: String = "primary"
    public var executionDir: String
    public var roots: [WorkspaceRootDescriptor]

    public init(
        presetName: String? = nil,
        confineToRoots: Bool = false,
        primaryRootID: String = "primary",
        executionDir: String,
        roots: [WorkspaceRootDescriptor]
    ) {
        self.presetName = presetName
        self.confineToRoots = confineToRoots
        self.primaryRootID = primaryRootID
        self.executionDir = executionDir
        self.roots = roots
    }

    public var isMultiRoot: Bool {
        roots.count > 1
    }

    public var primaryRoot: WorkspaceRootDescriptor? {
        roots.first(where: { $0.id == primaryRootID })
            ?? roots.first(where: \.isPrimary)
            ?? roots.first
    }

    /// Resolves a `SessionWorkspaceSnapshot` from either `metadata["pi-rs.workspace"]`
    /// or `get_state.data.workspace`.
    public static func decode(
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
    public static func build(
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
public struct WorkspacePresetRootEntry: Identifiable, Equatable, Hashable, Codable, Sendable {
    public var id: UUID = UUID()
    public var name: String? = nil
    public var path: String
    public var description: String? = nil
    /// Preserves bare-string encoding when unchanged from disk.
    public var prefersCompactStringEncoding: Bool = false

    public init(
        id: UUID = UUID(),
        name: String? = nil,
        path: String,
        description: String? = nil,
        prefersCompactStringEncoding: Bool = false
    ) {
        self.id = id
        self.name = name
        self.path = path
        self.description = description
        self.prefersCompactStringEncoding = prefersCompactStringEncoding
    }

    public func resolvedCanonicalPath(relativeTo primaryRootPath: String) -> String {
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
public struct WorkspacePreset: Identifiable, Equatable, Sendable {
    public var id: String { name }
    public var name: String
    public var primaryRoot: String
    public var roots: [WorkspacePresetRootEntry] = []
    public var confineToRoots: Bool = false
    public var isDefault: Bool = false
    public var description: String? = nil
    public var instructions: String? = nil
    public var instructionsFile: String? = nil
    public var baseRef: String? = nil
    public var allowlistedBuildCommands: [String] = []
    /// Losslessly preserved inline `settings` overlay (`$ref: ./settings.schema.json`).
    public var settings: [String: JSONValue]? = nil

    public init(
        name: String,
        primaryRoot: String,
        roots: [WorkspacePresetRootEntry] = [],
        confineToRoots: Bool = false,
        isDefault: Bool = false,
        description: String? = nil,
        instructions: String? = nil,
        instructionsFile: String? = nil,
        baseRef: String? = nil,
        allowlistedBuildCommands: [String] = [],
        settings: [String: JSONValue]? = nil
    ) {
        self.name = name
        self.primaryRoot = primaryRoot
        self.roots = roots
        self.confineToRoots = confineToRoots
        self.isDefault = isDefault
        self.description = description
        self.instructions = instructions
        self.instructionsFile = instructionsFile
        self.baseRef = baseRef
        self.allowlistedBuildCommands = allowlistedBuildCommands
        self.settings = settings
    }

    public func resolvedPrimaryRoot(agentDirectory: URL = PiPaths.agentDirectory) -> String {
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
    public func resolvedRoots(agentDirectory: URL = PiPaths.agentDirectory) -> [WorkspaceRootDescriptor] {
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

    public func snapshot(agentDirectory: URL = PiPaths.agentDirectory) -> SessionWorkspaceSnapshot {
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
public struct WorkspacesDocument: Equatable, Sendable {
    public static let defaultSchemaPath = "./schemas/workspaces.schema.json"

    public var schema: String? = Self.defaultSchemaPath
    public var usesObjectEnvelope: Bool = true
    public var workspaces: [WorkspacePreset] = []

    public init(
        schema: String? = Self.defaultSchemaPath,
        usesObjectEnvelope: Bool = true,
        workspaces: [WorkspacePreset] = []
    ) {
        self.schema = schema
        self.usesObjectEnvelope = usesObjectEnvelope
        self.workspaces = workspaces
    }

    public func preset(named name: String) -> WorkspacePreset? {
        workspaces.first { $0.name == name }
    }

    public var defaultPreset: WorkspacePreset? {
        workspaces.first(where: \.isDefault)
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
