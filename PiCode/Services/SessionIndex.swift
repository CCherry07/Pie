//
//  SessionIndex.swift
//  PiCode
//
//  Read-only index of Pi's session files. Pi owns session storage; PiCode only
//  discovers, groups, and searches metadata so the sidebar can render quickly.
//
//  Files are never modified here. Deleting a session file is a separate,
//  explicitly confirmed action.
//

import Foundation

/// Well-known locations under Pi's agent directory. Credentials live here and
/// are read only to detect whether authentication exists; secrets are never
/// copied into PiCode storage or logs.
///
/// `pi-rs` can be relocated, so these paths **must** resolve the way `pi-rs`
/// resolves them (`default_agent_dir`, `resolve_configured_session_dir`):
///
/// 1. `PI_AGENT_DIR` (tilde-expanded or `file://`) replaces `~/.pi/agent`.
/// 2. The session directory is `settings.json` `sessionDir` (when absolute),
///    else `<agent>/sessions`.
///
/// Getting this wrong is not cosmetic: PiCode writes trust decisions into
/// `trust.json`, so if `pi-rs` reads a different file the user's answer is
/// silently ignored while PiCode claims the project is trusted. Both
/// `PiDiscoveryService.launchEnvironment` and
/// `HarnessDiscoveryService.launchEnvironment` forward the resolved
/// `PI_AGENT_DIR` path so `pi-rs` does not diverge on `~` or `file://`.
enum PiPaths {
    static var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    static var agentDirectory: URL {
        if let override = directory(fromEnvironment: "PI_AGENT_DIR") { return override }
        return home.appendingPathComponent(".pi/agent")
    }

    static var sessionsDirectory: URL {
        if let configured = configuredSessionDirectory { return configured }
        return agentDirectory.appendingPathComponent("sessions")
    }

    /// Isolated storage directory for Sidecar sessions (sibling of `sessions/` so
    /// `SessionIndex` never mixes Sidecar chats into the main sidebar session list).
    static var sidecarSessionsDirectory: URL {
        agentDirectory.appendingPathComponent("sidecar-sessions")
    }

    /// Encodes a canonical project path into Pi's `--<sanitized-path>--` bucket name.
    static func workspaceBucketName(for projectPath: String) -> String {
        let canonical = CanonicalPath.of(projectPath)
        let stripped = canonical.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        let sanitized = stripped.map { ch -> Character in
            switch ch {
            case "/", "\\", ":": return "-"
            default: return ch
            }
        }
        let body = String(sanitized)
        return "--\(body.isEmpty ? "root" : body)--"
    }

    /// Per-project directory passed to `pi --session-dir` for isolated Sidecar sessions.
    static func sidecarSessionDirectory(for projectPath: String) -> URL {
        sidecarSessionsDirectory.appendingPathComponent(
            workspaceBucketName(for: projectPath),
            isDirectory: true
        )
    }

    static var settingsFile: URL { agentDirectory.appendingPathComponent("settings.json") }
    static var mcpFile: URL { agentDirectory.appendingPathComponent("mcp.json") }
    static var skillsDirectory: URL { agentDirectory.appendingPathComponent("skills") }
    static var userAgentsSkillsDirectory: URL { home.appendingPathComponent(".agents/skills") }
    static var trustFile: URL { agentDirectory.appendingPathComponent("trust.json") }
    static var authFile: URL { agentDirectory.appendingPathComponent("auth.json") }
    static var modelsFile: URL { agentDirectory.appendingPathComponent("models.json") }
    /// Pi's cache of provider model lists. Read-only for PiCode.
    static var modelsStoreFile: URL { agentDirectory.appendingPathComponent("models-store.json") }

    /// `sessionDir` from Pi's `settings.json`, if the user set one. PiCode only
    /// reads this file, never writes it. Relative paths are ignored: Pi resolves
    /// them against the working directory, which changes per project, so PiCode
    /// cannot know which directory they mean.
    private static let configuredSessionDirectory: URL? = {
        guard let data = try? Data(contentsOf: settingsFile),
              let root = try? JSONCoding.decode(data),
              let raw = root["sessionDir"]?.stringValue
        else { return nil }
        return directory(fromUserPath: raw)
    }()

    /// Expands an environment override the way Pi does: `~`, `$HOME`, `file://`
    /// and absolute paths are understood; anything else is rejected rather than
    /// guessed at.
    private static func directory(fromEnvironment key: String) -> URL? {
        guard let raw = ProcessInfo.processInfo.environment[key], !raw.isEmpty else { return nil }
        return directory(fromUserPath: raw)
    }

    private static func directory(fromUserPath raw: String) -> URL? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("file://"), let url = URL(string: path) { return url.standardizedFileURL }
        path = (path as NSString).expandingTildeInPath
        guard path.isAbsolutePath else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}

/// Reads Pi's session directory. This type is safe to use off the main actor:
/// it holds only byte limits set at construction time and a `FileManager`,
/// which is itself thread-safe.
struct SessionIndex: @unchecked Sendable {
    /// Bytes read from the head of a session file when scanning.
    var headBytes = 512 * 1024
    /// Bytes read from the tail, which is where the newest name/activity lives.
    var tailBytes = 128 * 1024

    private let fileManager = FileManager.default

    // MARK: - Directory discovery

    func sessionDirectories() -> [URL] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: PiPaths.sessionsDirectory,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }
        return contents.filter { url in
            (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
        }
    }

    func sessionFileURLs() -> [URL] {
        var files: [URL] = []
        for directory in sessionDirectories() {
            guard let entries = try? fileManager.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.contentModificationDateKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            files.append(contentsOf: entries.filter { $0.pathExtension == "jsonl" })
        }
        return files
    }

    // MARK: - Loading

    /// Loads every session and groups it by canonical working directory.
    func loadAllProjects() async -> [ProjectGroup] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let refs = self.loadAllSessions()
                continuation.resume(returning: self.group(refs))
            }
        }
    }

    func loadSessions(in directory: URL) async -> [SessionRef] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                guard let entries = try? self.fileManager.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [.contentModificationDateKey],
                    options: [.skipsHiddenFiles]
                ) else {
                    continuation.resume(returning: [])
                    return
                }
                let refs = entries
                    .filter { $0.pathExtension == "jsonl" }
                    .compactMap { self.parse(fileURL: $0) }
                    .sorted { $0.updatedAt > $1.updatedAt }
                continuation.resume(returning: refs)
            }
        }
    }

    func loadAllSessions() -> [SessionRef] {
        (sessionFileURLs().compactMap { parse(fileURL: $0) }
            + HarnessSessionIndex.load())
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    func group(_ refs: [SessionRef]) -> [ProjectGroup] {
        var byPath: [String: [SessionRef]] = [:]
        for ref in refs {
            let canonical = CanonicalPath.of(ref.cwd)
            byPath[canonical, default: []].append(ref)
        }
        return byPath.map { path, sessions in
            ProjectGroup(
                id: path,
                path: path,
                name: URL(fileURLWithPath: path).lastPathComponent,
                sessions: sessions.sorted { $0.updatedAt > $1.updatedAt }
            )
        }
        .sorted { $0.mostRecentActivity > $1.mostRecentActivity }
    }

    // MARK: - Single file parsing

    /// Parses only the metadata the sidebar needs. The full transcript is always
    /// loaded from Pi over RPC, never from the file.
    func parse(fileURL: URL) -> SessionRef? {
        PiSessionJSONLDecoder.parseMetadata(fileURL: fileURL, headBytes: headBytes, tailBytes: tailBytes)
    }

    /// Reconstructs an absolute path from Pi's session directory naming scheme
    /// (`--Users-name-project--`). Lossy when the path contains `-`, so it is
    /// only used when the session header is unavailable.
    static func decodeDirectoryName(_ name: String) -> String {
        var trimmed = name
        if trimmed.hasPrefix("--") { trimmed.removeFirst(2) }
        if trimmed.hasSuffix("--") { trimmed.removeLast(2) }
        guard !trimmed.isEmpty else { return "/" }
        let path = "/" + trimmed.replacingOccurrences(of: "-", with: "/")
        return path
    }

    // MARK: - Search

    /// Local substring search across names, project paths, and prompt text.
    func search(_ query: String, in projects: [ProjectGroup]) -> [ProjectGroup] {
        let needle = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !needle.isEmpty else { return projects }
        return projects.compactMap { project in
            var project = project
            let projectMatches = project.name.lowercased().contains(needle)
                || project.path.lowercased().contains(needle)
            let sessions = project.sessions.filter { ref in
                projectMatches
                    || (ref.name ?? "").lowercased().contains(needle)
                    || (ref.firstUserMessage ?? "").lowercased().contains(needle)
            }
            guard projectMatches || !sessions.isEmpty else { return nil }
            project.sessions = sessions
            return project
        }
    }
}

/// Canonical path helper. Uses `resolvingSymlinksInPath` so a project reached
/// through a symlink groups with the same sessions Pi recorded.
enum CanonicalPath {
    static func of(_ path: String) -> String {
        URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path
    }
}
