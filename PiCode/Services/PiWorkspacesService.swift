//
//  PiWorkspacesService.swift
//  PiCode
//
//  Lossless, atomic, schema-strict reader/writer for `<agent_dir>/workspaces.json`.
//  Synchronizes multi-root workspaces bidirectionally with `pi-rs` CLI and `pi-daemon`
//  while strictly respecting `pi-rs`'s `deny_unknown_fields` validation and preserving
//  unmodified fields (such as `settings`, `baseRef`, `allowlistedBuildCommands`).
//

import Foundation

enum PiWorkspacesError: LocalizedError, Equatable, Sendable {
    case invalidJSON(String)
    case emptyWorkspaceName
    case duplicateWorkspaceName(String)
    case emptyPrimaryRoot(String)
    case missingDirectory(String)
    case multipleDefaults
    case presetNotFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidJSON(let detail):
            return L10n.string("Invalid workspaces.json: \(detail)")
        case .emptyWorkspaceName:
            return L10n.string("Workspace name cannot be empty.")
        case .duplicateWorkspaceName(let name):
            return L10n.string("A workspace named “\(name)” already exists.")
        case .emptyPrimaryRoot(let name):
            return L10n.string("Workspace “\(name)” must have a primary root folder.")
        case .missingDirectory(let path):
            return L10n.string("Folder does not exist on disk: \(path.abbreviatingHomeDirectory)")
        case .multipleDefaults:
            return L10n.string("At most one workspace may be marked as default.")
        case .presetNotFound(let name):
            return L10n.string("Workspace “\(name)” was not found in workspaces.json.")
        }
    }
}

enum PiWorkspacesService {
    static let fileName = "workspaces.json"

    static func fileURL(agentDirectory: URL = PiPaths.agentDirectory) -> URL {
        agentDirectory.appendingPathComponent(fileName)
    }

    /// Reads and parses `<agent_dir>/workspaces.json`. Returns an empty document when absent.
    static func load(agentDirectory: URL = PiPaths.agentDirectory) throws -> WorkspacesDocument {
        let url = fileURL(agentDirectory: agentDirectory)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return WorkspacesDocument()
        }
        let data = try Data(contentsOf: url)
        return try parse(data: data)
    }

    /// Best-effort read for sidebar/index paths where a corrupt file shouldn't crash startup.
    static func loadBestEffort(agentDirectory: URL = PiPaths.agentDirectory) -> (document: WorkspacesDocument, error: String?) {
        do {
            return (try load(agentDirectory: agentDirectory), nil)
        } catch {
            return (WorkspacesDocument(), error.localizedDescription)
        }
    }

    /// Creates or updates a preset inside `<agent_dir>/workspaces.json` under an exclusive lock.
    /// Pass `replacingName` when renaming an existing preset so its untouched fields
    /// (`settings`, `baseRef`, `allowlistedBuildCommands`, `instructionsFile`, `default`)
    /// are preserved seamlessly.
    @discardableResult
    static func upsert(
        _ preset: WorkspacePreset,
        replacingName: String? = nil,
        verifyDirectoriesExist: Bool = true,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> WorkspacesDocument {
        try mutateDocument(agentDirectory: agentDirectory) { doc in
            var normalized = try normalizeAndValidatePreset(
                preset,
                verifyDirectoriesExist: verifyDirectoriesExist,
                agentDirectory: agentDirectory
            )

            let lookupName = replacingName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? normalized.name
            if let existingIndex = doc.workspaces.firstIndex(where: { $0.name == lookupName }) {
                let existing = doc.workspaces[existingIndex]
                // Preserve fields not explicitly set when editing from a partial form.
                if normalized.settings == nil { normalized.settings = existing.settings }
                if normalized.instructionsFile == nil { normalized.instructionsFile = existing.instructionsFile }
                if normalized.baseRef == nil { normalized.baseRef = existing.baseRef }
                if normalized.allowlistedBuildCommands.isEmpty && !existing.allowlistedBuildCommands.isEmpty {
                    normalized.allowlistedBuildCommands = existing.allowlistedBuildCommands
                }
                if normalized.name != existing.name,
                   doc.workspaces.contains(where: { $0.name == normalized.name }) {
                    throw PiWorkspacesError.duplicateWorkspaceName(normalized.name)
                }
                if normalized.isDefault {
                    for idx in doc.workspaces.indices where idx != existingIndex {
                        doc.workspaces[idx].isDefault = false
                    }
                }
                doc.workspaces[existingIndex] = normalized
            } else {
                if doc.workspaces.contains(where: { $0.name == normalized.name }) {
                    throw PiWorkspacesError.duplicateWorkspaceName(normalized.name)
                }
                if normalized.isDefault {
                    for idx in doc.workspaces.indices {
                        doc.workspaces[idx].isDefault = false
                    }
                }
                doc.workspaces.append(normalized)
            }
        }
    }

    /// Removes a preset by exact name from `<agent_dir>/workspaces.json`.
    @discardableResult
    static func delete(
        named name: String,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> WorkspacesDocument {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return try mutateDocument(agentDirectory: agentDirectory) { doc in
            let before = doc.workspaces.count
            doc.workspaces.removeAll { $0.name == trimmed }
            if doc.workspaces.count == before {
                throw PiWorkspacesError.presetNotFound(trimmed)
            }
        }
    }

    /// Suggests a unique preset name based on `baseName` against existing presets.
    static func uniquePresetName(
        basedOn baseName: String,
        existingNames: Set<String>
    ) -> String {
        let cleaned = baseName
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let stem = cleaned.isEmpty ? "workspace" : cleaned
        if !existingNames.contains(stem) { return stem }
        var suffix = 2
        while existingNames.contains("\(stem)-\(suffix)") {
            suffix += 1
        }
        return "\(stem)-\(suffix)"
    }

    // MARK: - Parse & Serialize

    static func parse(data: Data) throws -> WorkspacesDocument {
        let root: JSONValue
        do {
            root = try JSONCoding.decode(data)
        } catch {
            throw PiWorkspacesError.invalidJSON(error.localizedDescription)
        }

        let schema: String?
        let usesObjectEnvelope: Bool
        let rawEntries: [JSONValue]

        switch root {
        case .array(let array):
            schema = nil
            usesObjectEnvelope = false
            rawEntries = array
        case .object(let dict):
            let allowedTopLevel: Set<String> = ["$schema", "workspaces"]
            for key in dict.keys where !allowedTopLevel.contains(key) {
                throw PiWorkspacesError.invalidJSON("unknown top-level key '\(key)'")
            }
            guard let workspacesVal = dict["workspaces"], case .array(let array) = workspacesVal else {
                throw PiWorkspacesError.invalidJSON("missing \"workspaces\" array")
            }
            schema = dict["$schema"]?.stringValue
            usesObjectEnvelope = true
            rawEntries = array
        default:
            throw PiWorkspacesError.invalidJSON("top-level value must be a JSON array or object containing \"workspaces\"")
        }

        var presets: [WorkspacePreset] = []
        presets.reserveCapacity(rawEntries.count)
        var seenNames: Set<String> = []
        var defaultCount = 0

        for entry in rawEntries {
            let preset = try parsePreset(entry)
            if !seenNames.insert(preset.name).inserted {
                throw PiWorkspacesError.duplicateWorkspaceName(preset.name)
            }
            if preset.isDefault {
                defaultCount += 1
            }
            presets.append(preset)
        }
        if defaultCount > 1 {
            throw PiWorkspacesError.multipleDefaults
        }

        return WorkspacesDocument(
            schema: schema,
            usesObjectEnvelope: usesObjectEnvelope,
            workspaces: presets
        )
    }

    static func serialize(_ document: WorkspacesDocument) throws -> Data {
        try validateDocument(document)
        let serializedPresets: [Any] = document.workspaces.map(encodePresetObject)
        let topLevel: Any
        if document.usesObjectEnvelope {
            var obj: [String: Any] = ["workspaces": serializedPresets]
            if let schema = document.schema, !schema.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                obj["$schema"] = schema
            }
            topLevel = obj
        } else {
            topLevel = serializedPresets
        }

        let data = try JSONSerialization.data(
            withJSONObject: topLevel,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        var withNewline = data
        withNewline.append(0x0A)
        return withNewline
    }

    // MARK: - Validation & Atomic Mutation

    private static func mutateDocument(
        agentDirectory: URL,
        mutate: (inout WorkspacesDocument) throws -> Void
    ) throws -> WorkspacesDocument {
        let url = fileURL(agentDirectory: agentDirectory)
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        return try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Workspaces") {
            try FileManager.default.createDirectory(at: agentDirectory, withIntermediateDirectories: true)
            var doc: WorkspacesDocument
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                doc = try parse(data: data)
            } else {
                doc = WorkspacesDocument(
                    schema: WorkspacesDocument.defaultSchemaPath,
                    usesObjectEnvelope: true,
                    workspaces: []
                )
            }
            try mutate(&doc)
            let encoded = try serialize(doc)
            try PiFileLock.writeAtomically(encoded, to: url, permissions: 0o644, fsync: true)
            return doc
        }
    }

    private static func validateDocument(_ doc: WorkspacesDocument) throws {
        var seenNames: Set<String> = []
        var defaultCount = 0
        for preset in doc.workspaces {
            let trimmedName = preset.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedName.isEmpty else {
                throw PiWorkspacesError.emptyWorkspaceName
            }
            guard seenNames.insert(trimmedName).inserted else {
                throw PiWorkspacesError.duplicateWorkspaceName(trimmedName)
            }
            guard !preset.primaryRoot.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw PiWorkspacesError.emptyPrimaryRoot(trimmedName)
            }
            if preset.isDefault { defaultCount += 1 }
        }
        if defaultCount > 1 {
            throw PiWorkspacesError.multipleDefaults
        }
    }

    private static func normalizeAndValidatePreset(
        _ raw: WorkspacePreset,
        verifyDirectoriesExist: Bool,
        agentDirectory: URL
    ) throws -> WorkspacePreset {
        let trimmedName = raw.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedName.isEmpty else { throw PiWorkspacesError.emptyWorkspaceName }

        let trimmedPrimary = raw.primaryRoot.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrimary.isEmpty else { throw PiWorkspacesError.emptyPrimaryRoot(trimmedName) }

        let resolvedPrimary = raw.resolvedPrimaryRoot(agentDirectory: agentDirectory)
        if verifyDirectoriesExist {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: resolvedPrimary, isDirectory: &isDir),
                  isDir.boolValue else {
                throw PiWorkspacesError.missingDirectory(resolvedPrimary)
            }
        }

        var normalizedRoots: [WorkspacePresetRootEntry] = []
        var seenCanonical: Set<String> = [resolvedPrimary]
        for entry in raw.roots {
            let trimmedPath = entry.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else { continue }
            var copy = entry
            copy.path = trimmedPath
            copy.name = entry.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            copy.description = entry.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty

            let resolved = copy.resolvedCanonicalPath(relativeTo: resolvedPrimary)
            if verifyDirectoriesExist {
                var isDir: ObjCBool = false
                guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDir),
                      isDir.boolValue else {
                    throw PiWorkspacesError.missingDirectory(resolved)
                }
            }
            guard seenCanonical.insert(resolved).inserted else { continue }
            if copy.name != nil || copy.description != nil {
                copy.prefersCompactStringEncoding = false
            }
            normalizedRoots.append(copy)
        }

        var out = raw
        out.name = trimmedName
        out.primaryRoot = trimmedPrimary
        out.roots = normalizedRoots
        out.description = raw.description?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        out.instructions = raw.instructions?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        out.instructionsFile = raw.instructionsFile?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        out.baseRef = raw.baseRef?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        out.allowlistedBuildCommands = raw.allowlistedBuildCommands
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return out
    }

    private static let allowedPresetKeys: Set<String> = [
        "name", "primaryRoot", "roots", "confineToRoots", "default",
        "description", "instructions", "instructionsFile",
        "baseRef", "allowlistedBuildCommands", "settings"
    ]

    private static let allowedRootKeys: Set<String> = [
        "name", "path", "description"
    ]

    private static func parsePreset(_ value: JSONValue) throws -> WorkspacePreset {
        guard case .object(let dict) = value else {
            throw PiWorkspacesError.invalidJSON("each workspace entry must be a JSON object")
        }
        for key in dict.keys where !allowedPresetKeys.contains(key) {
            throw PiWorkspacesError.invalidJSON("unknown field '\(key)' in workspace preset")
        }
        guard let rawName = dict["name"]?.stringValue else {
            throw PiWorkspacesError.invalidJSON("workspace preset missing string \"name\"")
        }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            throw PiWorkspacesError.emptyWorkspaceName
        }
        guard let rawPrimary = dict["primaryRoot"]?.stringValue else {
            throw PiWorkspacesError.invalidJSON("workspace '\(name)' missing string \"primaryRoot\"")
        }
        let primaryRoot = rawPrimary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primaryRoot.isEmpty else {
            throw PiWorkspacesError.emptyPrimaryRoot(name)
        }

        var roots: [WorkspacePresetRootEntry] = []
        if let rawRoots = dict["roots"], !rawRoots.isNull {
            guard case .array(let array) = rawRoots else {
                throw PiWorkspacesError.invalidJSON("workspace '\(name)' \"roots\" must be an array")
            }
            for item in array {
                roots.append(try parseRootEntry(item, workspaceName: name))
            }
        }

        let confineToRoots = dict["confineToRoots"]?.boolValue ?? false
        let isDefault = dict["default"]?.boolValue ?? false
        let description = dict["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let instructions = dict["instructions"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let instructionsFile = dict["instructionsFile"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let baseRef = dict["baseRef"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
        let allowlisted = (dict["allowlistedBuildCommands"]?.arrayValue ?? [])
            .compactMap(\.stringValue)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let settings: [String: JSONValue]?
        if let rawSettings = dict["settings"], !rawSettings.isNull {
            guard case .object(let settingsMap) = rawSettings else {
                throw PiWorkspacesError.invalidJSON("workspace '\(name)' \"settings\" must be an object")
            }
            settings = settingsMap
        } else {
            settings = nil
        }

        return WorkspacePreset(
            name: name,
            primaryRoot: primaryRoot,
            roots: roots,
            confineToRoots: confineToRoots,
            isDefault: isDefault,
            description: description,
            instructions: instructions,
            instructionsFile: instructionsFile,
            baseRef: baseRef,
            allowlistedBuildCommands: allowlisted,
            settings: settings
        )
    }

    private static func parseRootEntry(_ value: JSONValue, workspaceName: String) throws -> WorkspacePresetRootEntry {
        switch value {
        case .string(let path):
            let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else {
                throw PiWorkspacesError.invalidJSON("workspace '\(workspaceName)' root path must not be empty")
            }
            return WorkspacePresetRootEntry(
                name: nil,
                path: trimmed,
                description: nil,
                prefersCompactStringEncoding: true
            )
        case .object(let dict):
            for key in dict.keys where !allowedRootKeys.contains(key) {
                throw PiWorkspacesError.invalidJSON("unknown field '\(key)' in workspace '\(workspaceName)' root")
            }
            guard let rawPath = dict["path"]?.stringValue else {
                throw PiWorkspacesError.invalidJSON("workspace '\(workspaceName)' root missing \"path\"")
            }
            let trimmedPath = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedPath.isEmpty else {
                throw PiWorkspacesError.invalidJSON("workspace '\(workspaceName)' root path must not be empty")
            }
            let name = dict["name"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            let description = dict["description"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            return WorkspacePresetRootEntry(
                name: name,
                path: trimmedPath,
                description: description,
                prefersCompactStringEncoding: false
            )
        default:
            throw PiWorkspacesError.invalidJSON("workspace '\(workspaceName)' root must be a path string or object")
        }
    }

    private static func encodePresetObject(_ preset: WorkspacePreset) -> [String: Any] {
        var obj: [String: Any] = [
            "name": preset.name,
            "primaryRoot": preset.primaryRoot
        ]
        if !preset.roots.isEmpty {
            obj["roots"] = preset.roots.map { entry -> Any in
                if entry.prefersCompactStringEncoding && entry.name == nil && entry.description == nil {
                    return entry.path
                }
                var rootObj: [String: Any] = ["path": entry.path]
                if let name = entry.name { rootObj["name"] = name }
                if let description = entry.description { rootObj["description"] = description }
                return rootObj
            }
        }
        if preset.confineToRoots {
            obj["confineToRoots"] = true
        }
        if preset.isDefault {
            obj["default"] = true
        }
        if let description = preset.description {
            obj["description"] = description
        }
        if let instructions = preset.instructions {
            obj["instructions"] = instructions
        }
        if let instructionsFile = preset.instructionsFile {
            obj["instructionsFile"] = instructionsFile
        }
        if let baseRef = preset.baseRef {
            obj["baseRef"] = baseRef
        }
        if !preset.allowlistedBuildCommands.isEmpty {
            obj["allowlistedBuildCommands"] = preset.allowlistedBuildCommands
        }
        if let settings = preset.settings {
            obj["settings"] = convertJSONValue(.object(settings))
        }
        return obj
    }

    private static func convertJSONValue(_ value: JSONValue) -> Any {
        switch value {
        case .null: return NSNull()
        case .bool(let b): return b
        case .number(let n):
            if n.rounded() == n, abs(n) < 9_007_199_254_740_992 {
                return Int64(n)
            }
            return n
        case .string(let s): return s
        case .array(let arr): return arr.map(convertJSONValue)
        case .object(let dict): return dict.mapValues(convertJSONValue)
        }
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}
