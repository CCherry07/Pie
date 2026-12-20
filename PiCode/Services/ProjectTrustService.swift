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

struct ProjectTrustService {
    private struct TrustFileCache: Sendable {
        var path: String = ""
        var mtimeSec: Int = 0
        var mtimeNsec: Int = 0
        var size: Int64 = -1
        var inode: UInt64 = 0
        var store: [String: Bool] = [:]
    }

    private static let trustCache = Mutex<TrustFileCache>(TrustFileCache())
    private let fileManager = FileManager.default

    /// Resource names under `.pi` that Pi gates behind trust.
    static let trustRequiringResources = [
        "settings.json",
        "extensions",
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

        var current = CanonicalPath.of(cwd)
        let configDirectory = URL(fileURLWithPath: current).appendingPathComponent(".pi")
        for resource in Self.trustRequiringResources where fileManager.fileExists(
            atPath: configDirectory.appendingPathComponent(resource).path
        ) {
            return true
        }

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
        let trustPath = PiPaths.trustFile.path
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

        guard let data = try? Data(contentsOf: PiPaths.trustFile),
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
    func defaultProjectTrust() -> String {
        guard let data = try? Data(contentsOf: PiPaths.settingsFile),
              let json = try? JSONCoding.decode(data) else { return "ask" }
        return json.string("defaultProjectTrust") ?? "ask"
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

    /// Arguments that pin Pi's trust behavior for one RPC run so the session
    /// always matches the trust state shown in the UI.
    func launchArguments(cwd: String) -> [String] {
        effectiveTrust(cwd: cwd) ? ["--approve"] : ["--no-approve"]
    }

    // MARK: - Writing

    /// Persists a decision using Pi's store. `nil` clears the entry so the
    /// ancestor/default rules apply again.
    @discardableResult
    func setDecision(cwd: String, decision: Bool?) throws -> Bool {
        let path = CanonicalPath.of(cwd)
        return try withTrustLock {
            var store = trustStore()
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
            var store = trustStore()
            store[parent] = true
            store.removeValue(forKey: child)
            try write(store: store)
            return true
        }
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
            at: PiPaths.agentDirectory,
            withIntermediateDirectories: true
        )
        try data.write(to: PiPaths.trustFile, options: .atomic)
    }

    // MARK: - Locking

    /// Calls libc `flock(2)` directly because `Darwin.flock` resolves to the
    /// `struct flock` type in Swift on macOS.
    @_silgen_name("flock")
    private static func posixFlock(_ fd: Int32, _ operation: Int32) -> Int32

    /// Matches `pi-rs`'s `ProjectTrustStore::with_lock`: holds an exclusive
    /// POSIX `flock()` on `<agent>/trust.json.lock` as a regular file and never
    /// unlinks it. Pre-Stage-1 Pie created `trust.json.lock` as a directory
    /// (`proper-lockfile` style), so empty legacy directories are removed via
    /// `rmdir` before opening the regular lock file. Non-empty directories fail
    /// loudly instead of deleting unknown files.
    private func withTrustLock<T>(_ body: () throws -> T) throws -> T {
        let lockURL = URL(fileURLWithPath: PiPaths.trustFile.path + ".lock")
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

        while Self.posixFlock(fd, LOCK_EX) != 0 {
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
            _ = Self.posixFlock(fd, LOCK_UN)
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
