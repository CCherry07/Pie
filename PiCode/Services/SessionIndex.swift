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
import Synchronization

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
/// silently ignored while PiCode claims the project is trusted.
/// `HarnessDiscoveryService.launchEnvironment` forwards the resolved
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

    /// Managed Git worktrees created for isolated coding sessions.
    static var worktreesDirectory: URL {
        agentDirectory.appendingPathComponent("worktrees", isDirectory: true)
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

    /// Canonical per-project session bucket under `sessions/` passed to `pi --session-dir`
    /// when a session runs inside an isolated Git worktree so its JSONL file stays beside
    /// the main project's regular sessions and remains discoverable by CLI `pi --resume`.
    static func sessionBucketDirectory(for mainProjectPath: String) -> URL {
        sessionsDirectory.appendingPathComponent(
            workspaceBucketName(for: mainProjectPath),
            isDirectory: true
        )
    }

    /// Exact `pi-rs` session bucket name for a named preset in `workspaces.json`.
    static func workspacePresetBucketName(for presetName: String) -> String {
        ProjectIdentity.workspaceSessionBucketName(for: presetName)
    }

    /// Session directory under `sessions/` for a named workspace preset.
    static func workspacePresetSessionBucketDirectory(for presetName: String) -> URL {
        sessionsDirectory.appendingPathComponent(
            workspacePresetBucketName(for: presetName),
            isDirectory: true
        )
    }

    static var settingsFile: URL { agentDirectory.appendingPathComponent("settings.json") }
    static var workspacesFile: URL { agentDirectory.appendingPathComponent("workspaces.json") }
    static var mcpFile: URL { agentDirectory.appendingPathComponent("mcp.json") }
    static var skillsDirectory: URL { agentDirectory.appendingPathComponent("skills") }
    static var userAgentsSkillsDirectory: URL { home.appendingPathComponent(".agents/skills") }
    static var trustFile: URL { agentDirectory.appendingPathComponent("trust.json") }
    static var authFile: URL { agentDirectory.appendingPathComponent("auth.json") }
    static var modelsFile: URL { agentDirectory.appendingPathComponent("models.json") }
    static var budgetConfigFile: URL { agentDirectory.appendingPathComponent("budget.json") }
    static var budgetDatabaseFile: URL { agentDirectory.appendingPathComponent("budget.db") }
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

    /// Optional override for tests; defaults to `PiPaths.agentDirectory`.
    var agentDirectory: URL? = nil
    /// Optional override for tests; defaults to `PiPaths.sessionsDirectory`.
    var sessionsDirectory: URL? = nil
    private let fileManager = FileManager.default

    // MARK: - Directory discovery

    func sessionDirectories() -> [URL] {
        guard let contents = try? fileManager.contentsOfDirectory(
            at: sessionsDirectory ?? PiPaths.sessionsDirectory,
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
                includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                options: [.skipsHiddenFiles]
            ) else { continue }
            files.append(contentsOf: entries.filter { $0.pathExtension == "jsonl" })
        }
        return files
    }

    // MARK: - Loading

    /// Loads every session (incrementally reusing cached entries whose `(mtime, size)`
    /// are unchanged on disk) and groups it by canonical working directory.
    func loadAllProjects(cachedByPath: [String: SessionRef] = [:]) async -> [ProjectGroup] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let sp = PiPerfSignpost.begin("index.loadAllProjects")
                let refs = self.loadAllSessions(cachedByPath: cachedByPath)
                let grouped = self.group(refs)
                PiPerfSignpost.end("index.loadAllProjects", sp)
                continuation.resume(returning: grouped)
            }
        }
    }

    func loadAllSessions(cachedByPath: [String: SessionRef] = [:]) -> [SessionRef] {
        let urls = sessionFileURLs()
        var reused: [SessionRef] = []
        reused.reserveCapacity(urls.count)
        var toParse: [(url: URL, modified: Date?, size: Int?)] = []

        for url in urls {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
            let modified = values?.contentModificationDate
            let size = values?.fileSize
            if let modified,
               let size,
               size > 0,
               let cached = cachedByPath[url.path],
               cached.fileSize == Int64(size),
               abs(cached.updatedAt.timeIntervalSince1970 - modified.timeIntervalSince1970) < 0.001 {
                reused.append(cached)
            } else {
                toParse.append((url, modified, size))
            }
        }

        if toParse.count <= 8 {
            for item in toParse {
                if let parsed = PiSessionJSONLDecoder.parseMetadata(
                    fileURL: item.url,
                    headBytes: headBytes,
                    tailBytes: tailBytes,
                    knownModified: item.modified,
                    knownSize: item.size
                ) {
                    reused.append(parsed)
                }
            }
        } else {
            // Bounded parallel parsing across cold/modified files.
            let parseItems = toParse
            let workerCount = min(6, parseItems.count)
            let chunkSize = (parseItems.count + workerCount - 1) / workerCount
            let buckets = Mutex<[[SessionRef]]>(Array(repeating: [], count: workerCount))
            let headLimit = headBytes
            let tailLimit = tailBytes
            DispatchQueue.concurrentPerform(iterations: workerCount) { worker in
                let start = worker * chunkSize
                let end = min(parseItems.count, start + chunkSize)
                guard start < end else { return }
                var local: [SessionRef] = []
                local.reserveCapacity(end - start)
                for idx in start..<end {
                    let item = parseItems[idx]
                    if let parsed = PiSessionJSONLDecoder.parseMetadata(
                        fileURL: item.url,
                        headBytes: headLimit,
                        tailBytes: tailLimit,
                        knownModified: item.modified,
                        knownSize: item.size
                    ) {
                        local.append(parsed)
                    }
                }
                buckets.withLock { $0[worker] = local }
            }
            for bucket in buckets.withLock({ $0 }) {
                reused.append(contentsOf: bucket)
            }
        }

        return reused.sorted { $0.updatedAt > $1.updatedAt }
    }

    func group(_ refs: [SessionRef]) -> [ProjectGroup] {
        let resolvedAgentDir = agentDirectory ?? PiPaths.agentDirectory
        let presets = PiWorkspacesService.loadBestEffort(agentDirectory: resolvedAgentDir).document.workspaces
        return Self.groupByProject(refs, workspacePresets: presets, agentDirectory: resolvedAgentDir)
    }

    /// Groups sessions into projects using O(1) `.git` gitfile inspection and
    /// `workspaces.json` preset metadata so:
    /// 1. Named workspace sessions (`metadata["pi-rs.workspace-preset"]` or
    ///    `--workspace-<encoded>--` buckets) group cleanly under `"workspace:<name>"`
    ///    without colliding with standalone folder projects sharing the same primary root.
    /// 2. Linked Git worktrees (live or deleted) collapse cleanly under their main
    ///    repository (or their owning workspace preset) without needing a separate DB.
    static func groupByProject(
        _ refs: [SessionRef],
        workspacePresets: [WorkspacePreset] = [],
        agentDirectory: URL = PiPaths.agentDirectory
    ) -> [ProjectGroup] {
        var identityCache: [String: WorktreeIdentity?] = [:]
        var canonicalCache: [String: String] = [:]
        var knownProjectByBucket: [String: String] = [:]

        let presetByName: [String: WorkspacePreset] = Dictionary(
            workspacePresets.map { ($0.name, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        var presetNameByBucket: [String: String] = [:]
        for preset in workspacePresets {
            let bucket = ProjectIdentity.workspaceSessionBucketName(for: preset.name)
            presetNameByBucket[bucket] = preset.name
        }

        func cachedCanonical(_ path: String) -> String {
            if let hit = canonicalCache[path] { return hit }
            let resolved = CanonicalPath.of(path)
            canonicalCache[path] = resolved
            return resolved
        }

        func cachedIdentity(_ path: String) -> WorktreeIdentity? {
            if let hit = identityCache[path] { return hit }
            let resolved = GitWorktreeLocator.identity(for: path)
            identityCache[path] = resolved
            return resolved
        }

        // Pass 1: discover live main repository roots so sessions whose worktree
        // directories were later removed still collapse via their session bucket.
        for ref in refs {
            if let wt = cachedIdentity(ref.cwd) {
                let bucket = PiPaths.workspaceBucketName(for: wt.mainRepositoryRoot)
                knownProjectByBucket[bucket] = wt.mainRepositoryRoot
            } else {
                let canonical = cachedCanonical(ref.cwd)
                if FileManager.default.fileExists(atPath: canonical) {
                    let bucket = PiPaths.workspaceBucketName(for: canonical)
                    knownProjectByBucket[bucket] = canonical
                }
            }
        }

        // Pass 2: group sessions under either their named workspace preset or
        // their resolved folder project, while annotating linked-worktree metadata.
        var sessionsByWorkspace: [String: [SessionRef]] = [:]
        var sessionsByFolderPath: [String: [SessionRef]] = [:]

        for rawRef in refs {
            var ref = rawRef
            let liveIdentity = cachedIdentity(ref.cwd)
            let canonicalCWD = cachedCanonical(ref.cwd)
            if let liveIdentity {
                ref.mainRepositoryRoot = liveIdentity.mainRepositoryRoot
                ref.worktreeBranch = liveIdentity.branch
            }

            var resolvedPreset = ref.workspacePresetName?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if (resolvedPreset ?? "").isEmpty,
               let filePath = ref.filePath, !filePath.isEmpty {
                let bucket = URL(fileURLWithPath: filePath)
                    .deletingLastPathComponent()
                    .lastPathComponent
                if let matchedPreset = presetNameByBucket[bucket] {
                    resolvedPreset = matchedPreset
                }
            }

            if let presetName = resolvedPreset, !presetName.isEmpty {
                ref.workspacePresetName = presetName
                sessionsByWorkspace[presetName, default: []].append(ref)
                continue
            }

            let groupingPath = GitWorktreeLocator.resolveGroupingProjectPath(
                cwd: canonicalCWD,
                sessionFilePath: ref.filePath,
                liveIdentity: liveIdentity,
                knownProjectByBucket: knownProjectByBucket
            )
            if liveIdentity == nil, groupingPath != canonicalCWD {
                ref.mainRepositoryRoot = groupingPath
            }
            sessionsByFolderPath[groupingPath, default: []].append(ref)
        }

        var groups: [ProjectGroup] = []
        groups.reserveCapacity(sessionsByWorkspace.count + sessionsByFolderPath.count)

        for (presetName, rawSessions) in sessionsByWorkspace {
            let sortedSessions = rawSessions.sorted { $0.updatedAt > $1.updatedAt }
            let preset = presetByName[presetName]
            let primaryPath: String
            let resolvedRoots: [WorkspaceRootDescriptor]
            if let preset {
                primaryPath = preset.resolvedPrimaryRoot(agentDirectory: agentDirectory)
                resolvedRoots = preset.resolvedRoots(agentDirectory: agentDirectory)
            } else {
                let newest = sortedSessions.first
                primaryPath = CanonicalPath.of(newest?.mainRepositoryRoot ?? newest?.cwd ?? "/")
                resolvedRoots = newest?.workspaceRoots ?? []
            }
            groups.append(ProjectGroup(
                id: ProjectIdentity.workspaceProjectID(for: presetName),
                path: primaryPath,
                name: presetName,
                sessions: sortedSessions,
                kind: .workspace(presetName: presetName),
                roots: resolvedRoots
            ))
        }

        for (path, rawSessions) in sessionsByFolderPath {
            groups.append(ProjectGroup(
                id: path,
                path: path,
                name: URL(fileURLWithPath: path).lastPathComponent,
                sessions: rawSessions.sorted { $0.updatedAt > $1.updatedAt },
                kind: .folder,
                roots: []
            ))
        }

        return groups.sorted { $0.mostRecentActivity > $1.mostRecentActivity }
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
                || project.roots.contains {
                    $0.name.lowercased().contains(needle) || $0.path.lowercased().contains(needle)
                }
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
/// through a symlink groups with the same sessions Pi recorded. Results are
/// cached briefly in memory (5s TTL, bounded to 4,096 entries) to eliminate
/// redundant POSIX `realpath`/`lstat` syscalls inside hot loops and SwiftUI views.
enum CanonicalPath {
    private struct CacheState: Sendable {
        var entries: [String: (resolved: String, expiresAt: Double)] = [:]
    }

    private static let cache = Mutex<CacheState>(CacheState())
    private static let ttlSeconds: Double = 5.0
    private static let maxEntries = 4_096

    static func of(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        let now = CFAbsoluteTimeGetCurrent()
        if let hit = cache.withLock({ state -> String? in
            guard let entry = state.entries[path], entry.expiresAt > now else { return nil }
            return entry.resolved
        }) {
            return hit
        }

        let resolved = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path

        cache.withLock { state in
            if state.entries.count >= maxEntries {
                state.entries.removeAll(keepingCapacity: true)
            }
            state.entries[path] = (resolved, now + ttlSeconds)
        }
        return resolved
    }

    static func invalidateCache() {
        cache.withLock { $0.entries.removeAll(keepingCapacity: true) }
    }
}
