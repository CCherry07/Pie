//
//  PiSkillsService.swift
//  PiCode
//
//  Discovers and manages `SKILL.md` skills across Pi's standard global,
//  project, and configured directories.
//
//  Safety rules aligned with `pi-rs` `SkillLibrary`:
//  - Never permanently deletes files (uses Finder Trash only).
//  - Refuses to trash symlinks, read-only files, or directory roots.
//  - Respects project trust status when annotating project-scoped skills.
//

import Foundation

enum PiSkillsService {

    // MARK: - Types

    enum Origin: String, CaseIterable, Identifiable, Sendable {
        case userPi
        case userAgents
        case projectPi
        case projectAgents
        case projectHermes
        case workspaceConfigured
        case configured

        var id: String { rawValue }

        var isProjectScoped: Bool {
            switch self {
            case .projectPi, .projectAgents, .projectHermes: return true
            case .userPi, .userAgents, .workspaceConfigured, .configured: return false
            }
        }

        /// True for skills tied to the active repository or named workspace preset
        /// (distinct from global `~/.pi` / `~/.agents` skills).
        var isWorkspaceOrProjectScoped: Bool {
            isProjectScoped || self == .workspaceConfigured
        }

        var label: String {
            switch self {
            case .userPi: return L10n.string("Global (~/.pi/agent/skills)")
            case .userAgents: return L10n.string("Global (~/.agents/skills)")
            case .projectPi: return L10n.string("Project (.pi/skills)")
            case .projectAgents: return L10n.string("Project (.agents/skills)")
            case .projectHermes: return L10n.string("Project (.hermes/skills)")
            case .workspaceConfigured: return L10n.string("Workspace (workspaces.json)")
            case .configured: return L10n.string("Configured path")
            }
        }

        var shortBadge: String {
            switch self {
            case .userPi: return "~/.pi"
            case .userAgents: return "~/.agents"
            case .projectPi: return ".pi"
            case .projectAgents: return ".agents"
            case .projectHermes: return ".hermes"
            case .workspaceConfigured: return "workspaces.json"
            case .configured: return L10n.string("Configured")
            }
        }
    }

    enum DestinationScope: String, CaseIterable, Identifiable, Sendable {
        case user
        case project

        var id: String { rawValue }

        var label: String {
            switch self {
            case .user: return L10n.string("Global")
            case .project: return L10n.string("This project")
            }
        }
    }

    struct SkillItem: Identifiable, Equatable, Sendable {
        var name: String
        var description: String
        var filePath: String
        var deletePath: String
        var origin: Origin
        var modelVisible: Bool
        var writable: Bool
        var isSymlink: Bool
        var requiresTrust: Bool
        var diagnostic: String?

        var id: String { filePath }
        var slashCommand: String { "/skill:\(name)" }
    }

    struct DiscoveryResult: Equatable, Sendable {
        var skills: [SkillItem]
        var enableSkillCommands: Bool
        var untrustedProjectSkillsCount: Int
    }

    struct ParsedFrontmatter: Equatable, Sendable {
        var name: String?
        var description: String?
        var disableModelInvocation: Bool
        var diagnostic: String?
    }

    enum SkillError: LocalizedError {
        case missingProject
        case invalidName(String)
        case alreadyExists(String)
        case invalidImport(String)
        case notDeletable(String)
        case io(String)

        var errorDescription: String? {
            switch self {
            case .missingProject:
                return L10n.string("No project is selected for a project-scoped skill.")
            case .invalidName(let message):
                return message
            case .alreadyExists(let path):
                return L10n.string("A skill already exists at \(path.abbreviatingHomeDirectory).")
            case .invalidImport(let message):
                return message
            case .notDeletable(let message):
                return message
            case .io(let message):
                return message
            }
        }
    }

    private static let maxImportBytes: Int64 = 32 * 1024 * 1024
    private static let maxScanDepth = 3

    // MARK: - Roots

    static func destinationRoot(
        scope: DestinationScope,
        projectPath: String?,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> URL {
        switch scope {
        case .user:
            return agentDirectory.appendingPathComponent("skills", isDirectory: true)
        case .project:
            guard let projectPath else { throw SkillError.missingProject }
            return URL(fileURLWithPath: CanonicalPath.of(projectPath))
                .appendingPathComponent(".pi/skills", isDirectory: true)
        }
    }

    // MARK: - Discovery

    /// Extracts plain skill directory/file paths from a named `workspaces.json`
    /// preset's inline `settings.skills` array, resolving relative paths against
    /// `preset.resolvedPrimaryRoot()`.
    static func configuredSkillPaths(
        from workspacePreset: WorkspacePreset,
        agentDirectory: URL = PiPaths.agentDirectory
    ) -> [String] {
        guard let array = workspacePreset.settings?["skills"]?.arrayValue else {
            return []
        }
        let primaryURL = URL(fileURLWithPath: workspacePreset.resolvedPrimaryRoot(agentDirectory: agentDirectory))
        var resolved: [String] = []
        var seen: Set<String> = []
        for entry in array {
            guard let raw = entry.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { continue }
            if raw.hasPrefix("+") || raw.hasPrefix("-") || raw.hasPrefix("!") { continue }
            let expanded = raw.expandedTildePath
            let fullPath: String
            if expanded.isAbsolutePath {
                fullPath = URL(fileURLWithPath: expanded).standardizedFileURL.path
            } else {
                fullPath = primaryURL.appendingPathComponent(expanded).standardizedFileURL.path
            }
            if seen.insert(CanonicalPath.of(fullPath)).inserted {
                resolved.append(fullPath)
            }
        }
        return resolved
    }

    static func discover(
        projectPath: String?,
        projectTrusted: Bool,
        additionalProjectPaths: [String] = [],
        workspaceSkillPaths: [String] = [],
        includeGlobal: Bool = true,
        agentDirectory: URL = PiPaths.agentDirectory,
        homeDirectory: URL = PiPaths.home
    ) -> DiscoveryResult {
        var roots: [(url: URL, origin: Origin, writableOrigin: Bool)] = []
        var seenRootDirs: Set<String> = []

        func appendRoot(_ url: URL, origin: Origin, writable: Bool) {
            let key = "\(origin.rawValue)::\(CanonicalPath.of(url.path))"
            if seenRootDirs.insert(key).inserted {
                roots.append((url, origin, writable))
            }
        }

        // 1. Named workspace `settings.skills` paths from `~/.pi/agent/workspaces.json`
        //    (matches `pi-rs` `SkillPrecedenceTier::ProjectConfig` — higher than auto-discovered
        //    project roots, and user-authored so never blocked by repo trust).
        for path in workspaceSkillPaths {
            let expanded = path.expandedTildePath
            let url: URL
            if expanded.isAbsolutePath {
                url = URL(fileURLWithPath: expanded)
            } else if let projectPath {
                url = URL(fileURLWithPath: CanonicalPath.of(projectPath)).appendingPathComponent(expanded)
            } else {
                url = agentDirectory.appendingPathComponent(expanded)
            }
            appendRoot(url.standardizedFileURL, origin: .workspaceConfigured, writable: false)
        }

        // 2. Project auto-discovered roots across primary and any supplemental workspace roots
        //    (matches `pi-rs` `SkillPrecedenceTier::ProjectAuto`):
        //    `<root>/.pi/skills`, ancestor `.agents/skills` up to `.git`, and `<gitRoot>/.hermes/skills`.
        var orderedProjectPaths: [String] = []
        var seenProjectPaths: Set<String> = []
        if let projectPath, seenProjectPaths.insert(CanonicalPath.of(projectPath)).inserted {
            orderedProjectPaths.append(CanonicalPath.of(projectPath))
        }
        for extra in additionalProjectPaths {
            let canonical = CanonicalPath.of(extra)
            if seenProjectPaths.insert(canonical).inserted {
                orderedProjectPaths.append(canonical)
            }
        }
        for canonicalProject in orderedProjectPaths {
            let projectURL = URL(fileURLWithPath: canonicalProject)
            appendRoot(projectURL.appendingPathComponent(".pi/skills", isDirectory: true), origin: .projectPi, writable: true)

            // Walk ancestor `.agents/skills` up to enclosing `.git` root (matching `pi-rs`
            // `ancestor_agent_skill_dirs`), so monorepo subdirectories inherit repo `.agents/skills`.
            for agentsSkillsDir in ancestorAgentSkillDirs(for: canonicalProject, homeDirectory: homeDirectory) {
                appendRoot(agentsSkillsDir, origin: .projectAgents, writable: true)
            }

            // Enclosing Git checkout `.hermes/skills` (owned by pi-plugin-memory-hermes).
            if let gitRoot = enclosingGitRoot(for: canonicalProject) {
                appendRoot(gitRoot.appendingPathComponent(".hermes/skills", isDirectory: true), origin: .projectHermes, writable: true)
            }
        }

        if includeGlobal {
            appendRoot(agentDirectory.appendingPathComponent("skills", isDirectory: true), origin: .userPi, writable: true)
            appendRoot(homeDirectory.appendingPathComponent(".agents/skills", isDirectory: true), origin: .userAgents, writable: true)

            // Additional plain directory/file paths from settings.json `skills` array.
            // Only read `<project>/.pi/settings.json` when the project is trusted and no
            // named workspace preset overrides it (`pi-rs` skips `<cwd>/.pi/settings.json`
            // for active workspace presets).
            for path in configuredPlainSkillPaths(
                projectPath: workspaceSkillPaths.isEmpty ? projectPath : nil,
                projectTrusted: projectTrusted,
                agentDirectory: agentDirectory
            ) {
                appendRoot(URL(fileURLWithPath: path), origin: .configured, writable: false)
            }
        }

        let canonicalRoots = roots.map { CanonicalPath.of($0.url.path) }
        var seenFiles: Set<String> = []
        var seenNames: Set<String> = []
        var items: [SkillItem] = []
        var untrustedCount = 0

        for entry in roots {
            let candidates = scanSkillFiles(in: entry.url)
            for fileURL in candidates {
                let canonicalFile = CanonicalPath.of(fileURL.path)
                guard seenFiles.insert(canonicalFile).inserted else { continue }

                let symlink = isSymlinkPath(fileURL.path) || isSymlinkPath(fileURL.deletingLastPathComponent().path)
                let parentURL = fileURL.deletingLastPathComponent()
                let isSkillMD = fileURL.lastPathComponent == "SKILL.md"
                let parentCanonical = CanonicalPath.of(parentURL.path)
                let parentIsRoot = canonicalRoots.contains { root in
                    root == parentCanonical || root.hasPrefix(parentCanonical + "/")
                }
                let deleteURL = (isSkillMD && !parentIsRoot) ? parentURL : fileURL

                let fallbackName = isSkillMD
                    ? parentURL.lastPathComponent
                    : fileURL.deletingPathExtension().lastPathComponent
                let parsed = parseSkillFile(at: fileURL)
                let resolvedName = (parsed.name?.isEmpty == false) ? parsed.name! : fallbackName

                var diagnostics: [String] = []
                if let parseDiag = parsed.diagnostic {
                    diagnostics.append(parseDiag)
                }
                if !seenNames.insert(resolvedName).inserted {
                    diagnostics.append(L10n.string("Shadowed by another skill named “\(resolvedName)” with higher precedence."))
                }

                let requiresTrust = entry.origin.isProjectScoped && !projectTrusted
                if requiresTrust {
                    untrustedCount += 1
                }

                let writable = entry.writableOrigin
                    && !symlink
                    && FileManager.default.isWritableFile(atPath: fileURL.path)

                items.append(SkillItem(
                    name: resolvedName,
                    description: parsed.description ?? "",
                    filePath: fileURL.path,
                    deletePath: deleteURL.path,
                    origin: entry.origin,
                    modelVisible: !parsed.disableModelInvocation,
                    writable: writable,
                    isSymlink: symlink,
                    requiresTrust: requiresTrust,
                    diagnostic: diagnostics.isEmpty ? nil : diagnostics.joined(separator: " ")
                ))
            }
        }

        return DiscoveryResult(
            skills: items,
            enableSkillCommands: readEnableSkillCommands(agentDirectory: agentDirectory),
            untrustedProjectSkillsCount: untrustedCount
        )
    }

    private static func scanSkillFiles(in root: URL) -> [URL] {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: root.path, isDirectory: &isDir) else { return [] }
        if !isDir.boolValue {
            return root.pathExtension.lowercased() == "md" ? [root] : []
        }

        var found: [URL] = []
        var visitedDirs: Set<String> = []

        func walk(_ directory: URL, depth: Int) {
            guard depth <= maxScanDepth else { return }
            let canonicalDir = CanonicalPath.of(directory.path)
            guard visitedDirs.insert(canonicalDir).inserted else { return }
            guard let children = try? fm.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey],
                    options: [.skipsHiddenFiles]
                  ) else { return }

            let sorted = children.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            let directSkill = sorted.first { $0.lastPathComponent == "SKILL.md" }
            if let directSkill {
                found.append(directSkill)
                return
            }

            for child in sorted {
                let name = child.lastPathComponent
                if name == "node_modules" || name == ".git" { continue }
                var childIsDir: ObjCBool = false
                if fm.fileExists(atPath: child.path, isDirectory: &childIsDir) {
                    if childIsDir.boolValue {
                        walk(child, depth: depth + 1)
                    } else if depth == 0 && child.pathExtension.lowercased() == "md" {
                        found.append(child)
                    }
                }
            }
        }

        walk(root, depth: 0)
        return found
    }

    /// Mirrors `pi-rs` `ancestor_agent_skill_dirs`: walks from `projectPath` up to
    /// its enclosing `.git` root (or filesystem root) collecting `.agents/skills`
    /// directories, excluding the global `~/.agents/skills`.
    private static func ancestorAgentSkillDirs(for projectPath: String, homeDirectory: URL) -> [URL] {
        let userAgentsCanonical = CanonicalPath.of(
            homeDirectory.appendingPathComponent(".agents/skills").path
        )
        let gitRootPath = enclosingGitRoot(for: projectPath)?.path
        var results: [URL] = []
        var cursor = URL(fileURLWithPath: projectPath).standardizedFileURL
        while true {
            let candidate = cursor.appendingPathComponent(".agents/skills", isDirectory: true)
            if CanonicalPath.of(candidate.path) != userAgentsCanonical {
                results.append(candidate)
            }
            if let gitRootPath, CanonicalPath.of(cursor.path) == gitRootPath {
                break
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path || parent.path.isEmpty { break }
            cursor = parent
        }
        return results
    }

    private static func enclosingGitRoot(for directory: String) -> URL? {
        let fm = FileManager.default
        var cursor = URL(fileURLWithPath: CanonicalPath.of(directory)).standardizedFileURL
        while true {
            if fm.fileExists(atPath: cursor.appendingPathComponent(".git").path) {
                return URL(fileURLWithPath: CanonicalPath.of(cursor.path))
            }
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path || parent.path.isEmpty { return nil }
            cursor = parent
        }
    }

    private static func configuredPlainSkillPaths(
        projectPath: String?,
        projectTrusted: Bool,
        agentDirectory: URL
    ) -> [String] {
        var result: [String] = []
        func appendFrom(settingsURL: URL, baseDir: URL) {
            guard let data = try? Data(contentsOf: settingsURL),
                  let root = try? JSONCoding.decode(data),
                  let array = root["skills"]?.arrayValue else { return }
            for entry in array {
                guard let raw = entry.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !raw.isEmpty else { continue }
                // Skip `+`/`-`/`!` override patterns; only resolve plain paths here.
                if raw.hasPrefix("+") || raw.hasPrefix("-") || raw.hasPrefix("!") { continue }
                let expanded = raw.expandedTildePath
                if expanded.isAbsolutePath {
                    result.append(expanded)
                } else {
                    result.append(baseDir.appendingPathComponent(expanded).standardizedFileURL.path)
                }
            }
        }

        if let projectPath, projectTrusted {
            let projectBase = URL(fileURLWithPath: CanonicalPath.of(projectPath)).appendingPathComponent(".pi")
            appendFrom(settingsURL: projectBase.appendingPathComponent("settings.json"), baseDir: projectBase)
        }
        appendFrom(settingsURL: agentDirectory.appendingPathComponent("settings.json"), baseDir: agentDirectory)
        return result
    }

    // MARK: - Frontmatter parser

    /// Prefix size sufficient for almost all YAML frontmatter headers without
    /// reading entire multi-hundred-KB skill instruction documents into memory.
    private static let frontmatterPrefixBytes = 16 * 1024

    static func parseSkillFile(at url: URL) -> ParsedFrontmatter {
        if let handle = try? FileHandle(forReadingFrom: url) {
            defer { try? handle.close() }
            if let chunk = try? handle.read(upToCount: frontmatterPrefixBytes) {
                let isPossiblyTruncated = chunk.count == frontmatterPrefixBytes
                if let prefixText = decodeUTF8Prefix(chunk, trimIncompleteTrailingScalar: isPossiblyTruncated) {
                    let parsed = parseFrontmatter(prefixText)
                    // If the file wasn't truncated, or frontmatter terminated cleanly inside the prefix,
                    // avoid reading the remainder of the file.
                    if !isPossiblyTruncated || parsed.diagnostic != L10n.string("Unterminated YAML frontmatter.") {
                        return parsed
                    }
                }
            }
        }
        guard let data = try? Data(contentsOf: url),
              let content = String(data: data, encoding: .utf8) else {
            return ParsedFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: false,
                diagnostic: L10n.string("Could not read skill file as UTF-8 text.")
            )
        }
        return parseFrontmatter(content)
    }

    /// Decodes a prefix `Data` slice as UTF-8, trimming up to 3 trailing bytes
    /// if a fixed-size read split a multi-byte UTF-8 scalar.
    private static func decodeUTF8Prefix(_ data: Data, trimIncompleteTrailingScalar: Bool) -> String? {
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        guard trimIncompleteTrailingScalar, !data.isEmpty else { return nil }
        for trim in 1...min(3, data.count) {
            if let text = String(data: data.dropLast(trim), encoding: .utf8) {
                return text
            }
        }
        return nil
    }

    static func parseFrontmatter(_ content: String) -> ParsedFrontmatter {
        let normalized = content.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard let first = lines.first?.trimmingCharacters(in: .whitespaces), first == "---" else {
            return ParsedFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: false,
                diagnostic: L10n.string("Missing YAML frontmatter (`---`).")
            )
        }
        guard let endIndex = lines.dropFirst().firstIndex(where: {
            let t = $0.trimmingCharacters(in: .whitespaces)
            return t == "---" || t == "..."
        }) else {
            return ParsedFrontmatter(
                name: nil,
                description: nil,
                disableModelInvocation: false,
                diagnostic: L10n.string("Unterminated YAML frontmatter.")
            )
        }

        var fields: [String: String] = [:]
        var activeMultilineKey: String?
        var multilineBuffer: [String] = []

        func flushMultiline() {
            if let key = activeMultilineKey {
                fields[key] = multilineBuffer.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
            }
            activeMultilineKey = nil
            multilineBuffer = []
        }

        for line in lines[1..<endIndex] {
            if activeMultilineKey != nil {
                if line.hasPrefix(" ") || line.hasPrefix("\t") || line.trimmingCharacters(in: .whitespaces).isEmpty {
                    let trimmed = line.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { multilineBuffer.append(trimmed) }
                    continue
                } else {
                    flushMultiline()
                }
            }

            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            guard let colon = trimmed.firstIndex(of: ":") else { continue }
            let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let rawValue = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if rawValue == "|" || rawValue == ">" || rawValue == "|-" || rawValue == ">-" {
                activeMultilineKey = key
                multilineBuffer = []
            } else {
                fields[key] = unquoteYAML(rawValue)
            }
        }
        flushMultiline()

        let name = fields["name"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let description = fields["description"]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let disableModelRaw = (fields["disable-model-invocation"] ?? fields["disable_model_invocation"] ?? "").lowercased()
        let disableModelInvocation = disableModelRaw == "true" || disableModelRaw == "yes" || disableModelRaw == "1"

        var diagnostic: String?
        if description == nil || description?.isEmpty == true {
            diagnostic = L10n.string("Missing `description` in frontmatter.")
        }
        return ParsedFrontmatter(
            name: (name?.isEmpty == false) ? name : nil,
            description: (description?.isEmpty == false) ? description : nil,
            disableModelInvocation: disableModelInvocation,
            diagnostic: diagnostic
        )
    }

    private static func unquoteYAML(_ value: String) -> String {
        if value.count >= 2,
           (value.hasPrefix("\"") && value.hasSuffix("\""))
           || (value.hasPrefix("'") && value.hasSuffix("'")) {
            return String(value.dropFirst().dropLast())
        }
        return value
    }

    // MARK: - Create / Import / Trash

    static func slugify(_ raw: String) -> String {
        let lower = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var slug = ""
        var previousHyphen = false
        for scalar in lower.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) && scalar.isASCII {
                slug.unicodeScalars.append(scalar)
                previousHyphen = false
            } else if !previousHyphen && !slug.isEmpty {
                slug.append("-")
                previousHyphen = true
            }
        }
        return slug.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    @discardableResult
    static func createSkill(
        name: String,
        description: String,
        instructions: String,
        disableModelInvocation: Bool = false,
        scope: DestinationScope,
        projectPath: String?,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> URL {
        let slug = slugify(name)
        guard !slug.isEmpty else {
            throw SkillError.invalidName(L10n.string("Enter a skill name using letters, digits, or hyphens."))
        }
        let cleanDescription = description.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanDescription.isEmpty else {
            throw SkillError.invalidName(L10n.string("Enter a short description so Pi knows when to use this skill."))
        }

        let root = try destinationRoot(scope: scope, projectPath: projectPath, agentDirectory: agentDirectory)
        let skillDir = root.appendingPathComponent(slug, isDirectory: true)
        let skillFile = skillDir.appendingPathComponent("SKILL.md")
        if FileManager.default.fileExists(atPath: skillDir.path) {
            throw SkillError.alreadyExists(skillDir.path)
        }

        var lines: [String] = [
            "---",
            "name: \(slug)",
            "description: \(yamlQuoted(cleanDescription))"
        ]
        if disableModelInvocation {
            lines.append("disable-model-invocation: true")
        }
        lines.append("---")
        lines.append("")
        let cleanBody = instructions.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleanBody.isEmpty {
            lines.append("# \(slug)")
            lines.append("")
            lines.append("Describe the workflow, rules, and steps this skill provides.")
        } else {
            lines.append(cleanBody)
        }
        let document = lines.joined(separator: "\n") + "\n"

        do {
            try FileManager.default.createDirectory(at: skillDir, withIntermediateDirectories: true)
            try Data(document.utf8).write(to: skillFile, options: .atomic)
            return skillFile
        } catch {
            throw SkillError.io(error.localizedDescription)
        }
    }

    @discardableResult
    static func importSkill(
        from sourceURL: URL,
        scope: DestinationScope,
        projectPath: String?,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> URL {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: sourceURL.path, isDirectory: &isDir) else {
            throw SkillError.invalidImport(L10n.string("Selected file or folder does not exist."))
        }
        guard !isSymlinkPath(sourceURL.path) else {
            throw SkillError.invalidImport(L10n.string("Refusing to import a symlink directly. Select the real skill directory or Markdown file."))
        }

        let root = try destinationRoot(scope: scope, projectPath: projectPath, agentDirectory: agentDirectory)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)

        if isDir.boolValue {
            let sourceSkillMD = sourceURL.appendingPathComponent("SKILL.md")
            guard fm.fileExists(atPath: sourceSkillMD.path) else {
                throw SkillError.invalidImport(L10n.string("The selected folder must contain a SKILL.md file."))
            }
            let totalSize = directoryByteSize(at: sourceURL)
            guard totalSize <= maxImportBytes else {
                throw SkillError.invalidImport(L10n.string("Skill folder exceeds the 32 MB import limit."))
            }
            let slug = slugify(sourceURL.lastPathComponent)
            guard !slug.isEmpty else {
                throw SkillError.invalidImport(L10n.string("Could not derive a valid skill folder name."))
            }
            let targetDir = root.appendingPathComponent(slug, isDirectory: true)
            if fm.fileExists(atPath: targetDir.path) {
                throw SkillError.alreadyExists(targetDir.path)
            }
            try fm.copyItem(at: sourceURL, to: targetDir)
            return targetDir.appendingPathComponent("SKILL.md")
        } else {
            guard sourceURL.pathExtension.lowercased() == "md" else {
                throw SkillError.invalidImport(L10n.string("Select a skill folder containing SKILL.md or a Markdown (.md) file."))
            }
            if let fileSize = (try? sourceURL.resourceValues(forKeys: [.fileSizeKey]).fileSize),
               Int64(fileSize) > maxImportBytes {
                throw SkillError.invalidImport(L10n.string("Skill folder exceeds the 32 MB import limit."))
            }
            let parsed = parseSkillFile(at: sourceURL)
            let baseName = parsed.name ?? sourceURL.deletingPathExtension().lastPathComponent
            let slug = slugify(baseName)
            guard !slug.isEmpty else {
                throw SkillError.invalidImport(L10n.string("Could not derive a valid skill name from this file."))
            }
            let targetDir = root.appendingPathComponent(slug, isDirectory: true)
            let targetFile = targetDir.appendingPathComponent("SKILL.md")
            if fm.fileExists(atPath: targetDir.path) {
                throw SkillError.alreadyExists(targetDir.path)
            }
            try fm.createDirectory(at: targetDir, withIntermediateDirectories: true)
            try fm.copyItem(at: sourceURL, to: targetFile)
            return targetFile
        }
    }

    static func trashSkill(_ skill: SkillItem) throws {
        guard skill.writable else {
            throw SkillError.notDeletable(L10n.string("This skill is read-only and cannot be deleted from PiCode."))
        }
        guard !skill.isSymlink, !isSymlinkPath(skill.deletePath) else {
            throw SkillError.notDeletable(L10n.string("Refusing to delete a symlinked skill. Manage it from its original location."))
        }
        let targetURL = URL(fileURLWithPath: skill.deletePath)
        var trashedURL: NSURL?
        do {
            try FileManager.default.trashItem(at: targetURL, resultingItemURL: &trashedURL)
        } catch {
            throw SkillError.io(error.localizedDescription)
        }
    }

    // MARK: - `enableSkillCommands` in `<agent>/settings.json`

    static func readEnableSkillCommands(agentDirectory: URL = PiPaths.agentDirectory) -> Bool {
        let url = agentDirectory.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONCoding.decode(data),
              let value = root["enableSkillCommands"]?.boolValue else {
            return true
        }
        return value
    }

    static func setEnableSkillCommands(_ enabled: Bool, agentDirectory: URL = PiPaths.agentDirectory) throws {
        let url = agentDirectory.appendingPathComponent("settings.json")
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Settings") {
            var root: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw SkillError.io(L10n.string("Could not parse settings.json."))
                }
                root = parsed
            }
            root["enableSkillCommands"] = enabled
            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            var withNewline = encoded
            withNewline.append(0x0A)
            try PiFileLock.writeAtomically(withNewline, to: url, permissions: 0o644, fsync: true)
        }
    }

    // MARK: - Utilities

    private static func isSymlinkPath(_ path: String) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let type = attrs[.type] as? FileAttributeType else {
            return false
        }
        return type == .typeSymbolicLink
    }

    private static func directoryByteSize(at url: URL) -> Int64 {
        guard let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]
        ) else { return 0 }
        var total: Int64 = 0
        for case let fileURL as URL in enumerator {
            if let values = try? fileURL.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]),
               values.isRegularFile == true,
               let size = values.fileSize {
                total += Int64(size)
            }
        }
        return total
    }

    private static func yamlQuoted(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: " ")
        return "\"\(escaped)\""
    }
}
