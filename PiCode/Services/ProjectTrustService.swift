//
//  ProjectTrustService.swift
//  PiCode
//
//  Mirrors Pi's project trust semantics instead of inventing a new promise.
//
//  Pi considers a directory to have trust-requiring resources when it finds:
//    - .pi/settings.json
//    - .pi/extensions, .pi/skills, .pi/prompts, .pi/themes
//    - .pi/SYSTEM.md, .pi/APPEND_SYSTEM.md
//    - a project .agents/skills directory in this or an ancestor directory
//      (the user-global ~/.agents/skills is always trusted)
//
//  Saved decisions live in `~/.pi/agent/trust.json` as `{ "<canonical path>": true|false }`
//  with nearest-ancestor lookup. That file is Pi's supported store (`/trust`
//  writes it), so PiCode writes the same format and does not maintain a rival
//  source of truth. Trust is an input-loading guard, not a sandbox.
//

import Darwin
import Foundation
import Synchronization

struct ProjectTrustService: Sendable {
    private struct TrustFileCache: Sendable {
        var path: String = ""
        var mtimeSec: Int = 0
        var mtimeNsec: Int = 0
        var size: Int64 = -1
        var inode: UInt64 = 0
        var store: [String: Bool] = [:]
    }

    private struct SettingsTrustCache: Sendable {
        var path: String = ""
        var exists: Bool = false
        var mtimeSec: Int = 0
        var mtimeNsec: Int = 0
        var size: Int64 = -1
        var inode: UInt64 = 0
        var defaultTrust: String = "ask"
    }

    private static let trustCache = Mutex<TrustFileCache>(TrustFileCache())
    private static let settingsCache = Mutex<SettingsTrustCache>(SettingsTrustCache())
    private var fileManager: FileManager { FileManager.default }
    private let customAgentDirectory: URL?

    init(agentDirectory: URL? = nil) {
        self.customAgentDirectory = agentDirectory
    }

    private var agentDirectory: URL {
        customAgentDirectory ?? PiPaths.agentDirectory
    }

    private var trustFileURL: URL {
        agentDirectory.appendingPathComponent("trust.json")
    }

    private var settingsFileURL: URL {
        agentDirectory.appendingPathComponent("settings.json")
    }

    /// Resource names under `.pi` that `pi-rs` gates behind project trust.
    /// Kept in sync with `pi-rs/domains/coding/src/host/trust/discovery.rs`.
    static let trustRequiringResources = [
        "mcp.json",
        "settings.json",
        "extensions",
        "plugins",
        "plugins.json",
        "plugins.lock",
        "agents",
        "skills",
        "prompts",
        "themes",
        "SYSTEM.md",
        "APPEND_SYSTEM.md"
    ]

    // MARK: - Resource detection

    func hasTrustRequiringResources(cwd: String) -> Bool {
        let home = CanonicalPath.of(NSHomeDirectory())
        let userAgentsSkills = URL(fileURLWithPath: home)
            .appendingPathComponent(".agents/skills").path

        let canonicalCwd = CanonicalPath.of(cwd)
        let configDirectory = URL(fileURLWithPath: canonicalCwd).appendingPathComponent(".pi")
        for resource in Self.trustRequiringResources where fileManager.fileExists(
            atPath: configDirectory.appendingPathComponent(resource).path
        ) {
            return true
        }

        // Locate nearest `.git` root (if any) to match `pi-rs`'s `.hermes/skills`
        // and ancestor `.pi/agents` discovery rules.
        var gitRoot: String?
        do {
            var cursor = canonicalCwd
            while true {
                if fileManager.fileExists(atPath: URL(fileURLWithPath: cursor).appendingPathComponent(".git").path) {
                    gitRoot = cursor
                    break
                }
                let parent = (cursor as NSString).deletingLastPathComponent
                if parent == cursor || parent.isEmpty { break }
                cursor = parent
            }
        }

        if let gitRoot,
           fileManager.fileExists(atPath: URL(fileURLWithPath: gitRoot).appendingPathComponent(".hermes/skills").path) {
            return true
        }

        // Ancestor `.pi/agents` up to the Git root (mirrors `pi-rs` discovery.rs).
        do {
            var cursor = canonicalCwd
            while true {
                if fileManager.fileExists(atPath: URL(fileURLWithPath: cursor).appendingPathComponent(".pi/agents").path) {
                    return true
                }
                if let gitRoot, cursor == gitRoot { break }
                let parent = (cursor as NSString).deletingLastPathComponent
                if parent == cursor || parent.isEmpty { break }
                cursor = parent
            }
        }

        var current = canonicalCwd
        while true {
            let agentsSkills = URL(fileURLWithPath: current)
                .appendingPathComponent(".agents/skills").path
            if agentsSkills != userAgentsSkills, fileManager.fileExists(atPath: agentsSkills) {
                return true
            }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty { return false }
            current = parent
        }
    }

    // MARK: - Saved decisions

    /// Contents of the trust store, or an empty dictionary when absent.
    /// Cached by POSIX `(mtime, size, inode)` so `AppState.decorate` does not
    /// re-read and re-parse `trust.json` once per sidebar project.
    func trustStore() -> [String: Bool] {
        let trustPath = trustFileURL.path
        var st = stat()
        guard stat(trustPath, &st) == 0 else {
            return [:]
        }
        let sec = Int(st.st_mtimespec.tv_sec)
        let nsec = Int(st.st_mtimespec.tv_nsec)
        let size = st.st_size
        let inode = UInt64(st.st_ino)

        if let cached = Self.trustCache.withLock({ cache -> [String: Bool]? in
            guard cache.path == trustPath,
                  cache.mtimeSec == sec,
                  cache.mtimeNsec == nsec,
                  cache.size == size,
                  cache.inode == inode else { return nil }
            return cache.store
        }) {
            return cached
        }

        guard let data = try? Data(contentsOf: trustFileURL),
              let json = try? JSONCoding.decode(data),
              let object = json.objectValue else { return [:] }
        var result: [String: Bool] = [:]
        for (key, value) in object {
            if let decision = value.boolValue { result[key] = decision }
        }
        Self.trustCache.withLock { cache in
            cache.path = trustPath
            cache.mtimeSec = sec
            cache.mtimeNsec = nsec
            cache.size = size
            cache.inode = inode
            cache.store = result
        }
        return result
    }

    /// Nearest saved decision for `cwd` or one of its ancestors.
    func savedDecision(cwd: String) -> (path: String, decision: Bool)? {
        let store = trustStore()
        var current = CanonicalPath.of(cwd)
        while true {
            if let decision = store[current] { return (current, decision) }
            let parent = (current as NSString).deletingLastPathComponent
            if parent == current || parent.isEmpty { return nil }
            current = parent
        }
    }

    /// Global `defaultProjectTrust` setting from Pi's settings file.
    /// Cached by POSIX `(mtime, size, inode)` to avoid repeated disk reads on session switches.
    func defaultProjectTrust() -> String {
        let path = settingsFileURL.path
        var st = stat()
        guard stat(path, &st) == 0 else {
            return "ask"
        }
        let sec = Int(st.st_mtimespec.tv_sec)
        let nsec = Int(st.st_mtimespec.tv_nsec)
        let size = st.st_size
        let inode = UInt64(st.st_ino)

        if let cached = Self.settingsCache.withLock({ cache -> String? in
            guard cache.exists,
                  cache.path == path,
                  cache.mtimeSec == sec,
                  cache.mtimeNsec == nsec,
                  cache.size == size,
                  cache.inode == inode else { return nil }
            return cache.defaultTrust
        }) {
            return cached
        }

        let resolved: String
        if let data = try? Data(contentsOf: settingsFileURL),
           let json = try? JSONCoding.decode(data) {
            resolved = json.string("defaultProjectTrust") ?? "ask"
        } else {
            resolved = "ask"
        }

        Self.settingsCache.withLock { cache in
            cache.path = path
            cache.exists = true
            cache.mtimeSec = sec
            cache.mtimeNsec = nsec
            cache.size = size
            cache.inode = inode
            cache.defaultTrust = resolved
        }
        return resolved
    }

    // MARK: - State

    func state(for cwd: String) -> ProjectTrustState {
        guard hasTrustRequiringResources(cwd: cwd) else { return .notRequired }
        guard let saved = savedDecision(cwd: cwd) else { return .asked }
        return saved.decision ? .trusted : .untrusted
    }

    /// Effective decision for a run, matching `resolveProjectTrusted` in RPC mode:
    /// non-interactive modes never prompt, so an unresolved project falls back to
    /// `defaultProjectTrust` (`ask`/`never` ignore resources, `always` trusts).
    func effectiveTrust(cwd: String) -> Bool {
        guard hasTrustRequiringResources(cwd: cwd) else { return true }
        if let saved = savedDecision(cwd: cwd) { return saved.decision }
        switch defaultProjectTrust() {
        case "always": return true
        default: return false
        }
    }

    /// Arguments that pin Pi's trust behavior for one RPC/CLI run without ever
    /// granting implicit `--approve` to projects that have no explicit positive
    /// trust decision (defense-in-depth against resource discovery drift and
    /// `pi-rs`'s `evaluate_resource_access` guard).
    func launchArguments(cwd: String) -> [String] {
        if let saved = savedDecision(cwd: cwd) {
            return [saved.decision ? "--approve" : "--no-approve"]
        }
        if defaultProjectTrust() == "always" {
            return ["--approve"]
        }
        return hasTrustRequiringResources(cwd: cwd) ? ["--no-approve"] : []
    }

    // MARK: - Writing

    /// Persists a decision using Pi's store. `nil` clears the entry so the
    /// ancestor/default rules apply again.
    @discardableResult
    func setDecision(cwd: String, decision: Bool?) throws -> Bool {
        let path = CanonicalPath.of(cwd)
        return try withTrustLock {
            var store = try readTrustStoreLocked()
            if let decision {
                store[path] = decision
            } else {
                store.removeValue(forKey: path)
            }
            try write(store: store)
            return true
        }
    }

    /// Trusts the immediate parent folder, matching Pi's "Trust parent folder"
    /// option: the parent is trusted and the child's own entry is cleared.
    @discardableResult
    func trustParentFolder(of cwd: String) throws -> Bool {
        let child = CanonicalPath.of(cwd)
        let parent = (child as NSString).deletingLastPathComponent
        guard parent != child, !parent.isEmpty else { return false }
        return try withTrustLock {
            var store = try readTrustStoreLocked()
            store[parent] = true
            store.removeValue(forKey: child)
            try write(store: store)
            return true
        }
    }

    /// Reads `trust.json` directly from disk while holding `trust.json.lock`.
    /// Missing file returns `[:]`; unreadable or malformed JSON fails closed so
    /// an update can never wipe existing project trust decisions.
    private func readTrustStoreLocked() throws -> [String: Bool] {
        let url = trustFileURL
        guard fileManager.fileExists(atPath: url.path) else {
            return [:]
        }
        let data = try Data(contentsOf: url)
        let json: JSONValue
        do {
            json = try JSONCoding.decode(data)
        } catch {
            throw NSError(
                domain: "PiCode.Trust",
                code: 1,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.string(
                        "Pi's trust store at \(url.path) contains invalid JSON and was not modified."
                    )
                ]
            )
        }
        guard let object = json.objectValue else {
            throw NSError(
                domain: "PiCode.Trust",
                code: 2,
                userInfo: [
                    NSLocalizedDescriptionKey: L10n.string(
                        "Pi's trust store at \(url.path) must be a JSON object."
                    )
                ]
            )
        }
        var result: [String: Bool] = [:]
        for (key, value) in object {
            if let decision = value.boolValue { result[key] = decision }
        }
        return result
    }

    private func write(store: [String: Bool]) throws {
        var object: [String: JSONValue] = [:]
        for (key, value) in store { object[key] = .bool(value) }
        // Written through the shared scanner so trust.json matches the rest of
        // PiCode's output (sorted keys, one trailing newline) without relying on
        // the recursive `Codable` conformance.
        var data = Data(JSONScanner.serialize(.object(object), pretty: true).utf8)
        data.append(0x0A)
        try FileManager.default.createDirectory(
            at: agentDirectory,
            withIntermediateDirectories: true
        )
        try data.write(to: trustFileURL, options: .atomic)
        Self.trustCache.withLock { $0 = TrustFileCache() }
    }

    // MARK: - Locking

    /// Matches `pi-rs`'s `ProjectTrustStore::with_lock`: holds an exclusive
    /// POSIX `flock()` on `<agent>/trust.json.lock` as a regular file and never
    /// unlinks it. Pre-Stage-1 Pie created `trust.json.lock` as a directory
    /// (`proper-lockfile` style), so empty legacy directories are removed via
    /// `rmdir` before opening the regular lock file. Non-empty directories fail
    /// loudly instead of deleting unknown files.
    private func withTrustLock<T>(_ body: () throws -> T) throws -> T {
        let lockURL = URL(fileURLWithPath: trustFileURL.path + ".lock")
        let lockPath = lockURL.path
        try FileManager.default.createDirectory(
            at: lockURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        try removeLegacyLockDirectoryIfEmpty(atPath: lockPath)

        let fd = Darwin.open(lockPath, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else {
            let code = errno
            let message = String(cString: strerror(code))
            throw NSError(
                domain: "PiCode.Trust",
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: L10n.string("Could not open Pi's trust lock file at \(lockPath): \(message)")]
            )
        }

        while piPosixFlock(fd, LOCK_EX) != 0 {
            let code = errno
            if code == EINTR { continue }
            _ = Darwin.close(fd)
            let message = String(cString: strerror(code))
            throw NSError(
                domain: "PiCode.Trust",
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: L10n.string("Could not lock Pi's trust store: \(message)")]
            )
        }

        defer {
            _ = piPosixFlock(fd, LOCK_UN)
            _ = Darwin.close(fd)
        }
        return try body()
    }

    private func removeLegacyLockDirectoryIfEmpty(atPath lockPath: String) throws {
        var info = stat()
        guard Darwin.lstat(lockPath, &info) == 0,
              (info.st_mode & S_IFMT) == S_IFDIR
        else { return }

        if Darwin.rmdir(lockPath) == 0 { return }
        let code = errno
        if code == ENOENT { return }
        if code == ENOTEMPTY || code == EEXIST {
            throw NSError(
                domain: "PiCode.Trust",
                code: Int(code),
                userInfo: [NSLocalizedDescriptionKey: L10n.string("The legacy trust lock directory at \(lockPath) is not empty. Move its contents before trying again.")]
            )
        }
        let message = String(cString: strerror(code))
        throw NSError(
            domain: "PiCode.Trust",
            code: Int(code),
            userInfo: [NSLocalizedDescriptionKey: L10n.string("Could not remove the legacy trust lock directory at \(lockPath): \(message)")]
        )
    }
}
