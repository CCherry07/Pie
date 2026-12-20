//
//  SessionCatalogDatabase.swift
//  PiCode
//
//  A rebuildable, non-authoritative cache of the session list. Pi pushes the
//  metadata into the database after every index refresh and reads it back at
//  launch, so the sidebar can draw the last known chats before the filesystem
//  scan finishes.
//
//  The database is only a cache: the native session files remain the source of
//  truth. A refresh replaces its contents wholesale, so it can never disagree
//  with disk about which sessions exist.
//

import Foundation
import SQLite3

/// SQLite-backed metadata cache. All access is serialized on a private queue, so
/// the type is safe to use from any thread.
final class SessionCatalogDatabase: @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.picode.session-catalog", qos: .userInitiated)
    private let url: URL
    private var database: OpaquePointer?

    init(url: URL? = nil) {
        self.url = url ?? Self.defaultURL()
        queue.sync { open() }
    }

    deinit {
        if let database { sqlite3_close(database) }
    }

    static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("PiCode", isDirectory: true)
            .appendingPathComponent("sessions.db")
    }

    // MARK: - Public API

    /// The last persisted project/session list, or an empty array when nothing
    /// has been cached yet. Cheap enough to call synchronously at launch.
    func loadProjects() -> [ProjectGroup] {
        queue.sync { loadLocked() }
    }

    /// Cached `SessionRef` entries keyed by `file_path` (carrying persisted
    /// `updatedAt` mtime and `fileSize`) for incremental disk indexing.
    func loadCachedRefsByPath() async -> [String: SessionRef] {
        await withCheckedContinuation { continuation in
            queue.async { [weak self] in
                continuation.resume(returning: self?.loadCachedRefsLocked() ?? [:])
            }
        }
    }

    /// Replaces the cache with `projects`. Best effort: a failure leaves the
    /// previous contents in place and the app keeps working from disk.
    func save(projects: [ProjectGroup]) {
        let snapshot = projects
        queue.async { [weak self] in self?.saveLocked(snapshot) }
    }

    /// Waits for any queued catalog writes to finish (used on app termination).
    func flush() {
        queue.sync {}
    }

    // MARK: - Connection

    private static let schemaVersion: Int32 = 3

    private func open(allowRebuildOnCorruption: Bool = true) {
        try? FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        var handle: OpaquePointer?
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX
        guard sqlite3_open_v2(url.path, &handle, flags, nil) == SQLITE_OK else {
            sqlite3_close(handle)
            if allowRebuildOnCorruption {
                removeCorruptedDatabaseFiles()
                open(allowRebuildOnCorruption: false)
            }
            return
        }
        database = handle
        sqlite3_busy_timeout(handle, 5_000)

        let walResult = sqlite3_exec(handle, "PRAGMA journal_mode=WAL;", nil, nil, nil)
        if allowRebuildOnCorruption && (walResult == SQLITE_CORRUPT || walResult == SQLITE_NOTADB || !quickCheckOK()) {
            sqlite3_close(handle)
            database = nil
            removeCorruptedDatabaseFiles()
            open(allowRebuildOnCorruption: false)
            return
        }

        execute("PRAGMA synchronous=NORMAL;")
        migrateIfNeeded()
        execute(Self.schema)
    }

    private func quickCheckOK() -> Bool {
        guard let database else { return false }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA quick_check(1);", -1, &statement, nil) == SQLITE_OK else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_step(statement) == SQLITE_ROW,
              let result = text(statement, 0) else { return false }
        return result.lowercased() == "ok"
    }

    private func removeCorruptedDatabaseFiles() {
        let fm = FileManager.default
        try? fm.removeItem(at: url)
        try? fm.removeItem(atPath: url.path + "-wal")
        try? fm.removeItem(atPath: url.path + "-shm")
    }

    private func migrateIfNeeded() {
        let currentVersion = queryUserVersion()
        let sessionsExists = tableExists("sessions")
        let hasFormatColumn = sessionsExists && tableHasColumn("format_version", in: "sessions")
        let hasFileSizeColumn = sessionsExists && tableHasColumn("file_size", in: "sessions")
        guard currentVersion < Self.schemaVersion
            || (sessionsExists && (!hasFormatColumn || !hasFileSizeColumn)) else { return }

        var migrated = true
        if sessionsExists {
            if hasFormatColumn && !hasFileSizeColumn {
                // Lightweight v2 -> v3 migration: add `file_size` without rewriting the table.
                migrated = executeOK("ALTER TABLE sessions ADD COLUMN file_size INTEGER NOT NULL DEFAULT 0;")
            } else {
                migrated = rebuildSessionsTable()
            }
        }
        if migrated {
            execute("PRAGMA user_version = \(Self.schemaVersion);")
        }
    }

    @discardableResult
    private func rebuildSessionsTable() -> Bool {
        let requiredLegacyColumns: Set<String> = [
            "id", "session_id", "file_path", "name", "cwd", "created_at", "updated_at",
            "message_count", "first_user_message", "parent_session", "harness_id", "is_pinned"
        ]
        let existingColumns = tableColumns("sessions")
        if requiredLegacyColumns.isSubset(of: existingColumns) {
            let formatExpr = existingColumns.contains("format_version")
                ? "COALESCE(NULLIF(format_version, ''), 'unknown')"
                : "'unknown'"
            let rebuildSQL = """
                BEGIN IMMEDIATE;
                ALTER TABLE sessions RENAME TO sessions_legacy;
                \(Self.sessionsTableSQL)
                INSERT INTO sessions
                (id, session_id, file_path, name, cwd, created_at, updated_at, message_count,
                 first_user_message, parent_session, harness_id, is_pinned, format_version)
                SELECT id, session_id, file_path, name, cwd, created_at, updated_at, message_count,
                       first_user_message, parent_session, COALESCE(NULLIF(harness_id, ''), 'pi'),
                       is_pinned, \(formatExpr)
                FROM sessions_legacy;
                DROP TABLE sessions_legacy;
                COMMIT;
                """
            if executeOK(rebuildSQL) {
                return true
            }
            execute("ROLLBACK;")
        }
        let droppedLegacy = executeOK("DROP TABLE IF EXISTS sessions_legacy;")
        let droppedSessions = executeOK("DROP TABLE IF EXISTS sessions;")
        let droppedProjects = executeOK("DROP TABLE IF EXISTS projects;")
        return droppedLegacy && droppedSessions && droppedProjects
    }

    private func execute(_ sql: String) {
        guard let database else { return }
        sqlite3_exec(database, sql, nil, nil, nil)
    }

    private func executeOK(_ sql: String) -> Bool {
        guard let database else { return false }
        return sqlite3_exec(database, sql, nil, nil, nil) == SQLITE_OK
    }

    private func queryUserVersion() -> Int32 {
        guard let database else { return 0 }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA user_version;", -1, &statement, nil) == SQLITE_OK else {
            return 0
        }
        defer { sqlite3_finalize(statement) }
        return sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int(statement, 0) : 0
    }

    private func tableExists(_ name: String) -> Bool {
        guard let database else { return false }
        let sql = "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }
        bind(statement, 1, name)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func tableHasColumn(_ column: String, in table: String) -> Bool {
        tableColumns(table).contains(column)
    }

    private func tableColumns(_ table: String) -> Set<String> {
        guard let database else { return [] }
        var columns = Set<String>()
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, "PRAGMA table_info(\(table));", -1, &statement, nil) == SQLITE_OK else {
            return []
        }
        defer { sqlite3_finalize(statement) }
        while sqlite3_step(statement) == SQLITE_ROW {
            if let name = text(statement, 1) {
                columns.insert(name)
            }
        }
        return columns
    }

    // MARK: - Loading

    private func loadRefsLocked() -> [SessionRef] {
        guard let database else { return [] }
        var refs: [SessionRef] = []
        let sql = """
            SELECT id, session_id, file_path, name, cwd, created_at, updated_at,
                   message_count, first_user_message, parent_session, harness_id, is_pinned,
                   format_version, file_size
            FROM sessions;
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }

        let available = HarnessDescriptor.all.map(\.id)
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = text(statement, 0), let cwd = text(statement, 4) else { continue }
            let resolvedHarness: HarnessID
            if let rawHarnessID = text(statement, 10), !rawHarnessID.isEmpty {
                let candidate = HarnessID(rawValue: rawHarnessID)
                guard available.contains(candidate) || AgentRuntimeFactory.hasAdapter(for: candidate) else {
                    continue
                }
                resolvedHarness = candidate
            } else {
                resolvedHarness = .pi
            }
            let formatVersion = text(statement, 12).flatMap(SessionFormatVersion.init(rawValue:)) ?? .unknown
            refs.append(SessionRef(
                id: id,
                sessionId: text(statement, 1),
                filePath: text(statement, 2),
                name: text(statement, 3),
                cwd: cwd,
                createdAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 5)),
                updatedAt: Date(timeIntervalSince1970: sqlite3_column_double(statement, 6)),
                messageCount: Int(sqlite3_column_int64(statement, 7)),
                firstUserMessage: text(statement, 8),
                parentSession: text(statement, 9),
                isPinned: sqlite3_column_int(statement, 11) != 0,
                harnessID: resolvedHarness,
                formatVersion: formatVersion,
                fileSize: sqlite3_column_int64(statement, 13)
            ))
        }
        return refs
    }

    private func loadCachedRefsLocked() -> [String: SessionRef] {
        let refs = loadRefsLocked()
        var byPath: [String: SessionRef] = [:]
        byPath.reserveCapacity(refs.count)
        for ref in refs {
            if let filePath = ref.filePath, !filePath.isEmpty, ref.fileSize > 0 {
                byPath[filePath] = ref
            }
        }
        return byPath
    }

    private func loadLocked() -> [ProjectGroup] {
        let refs = loadRefsLocked()
        var byPath: [String: [SessionRef]] = [:]
        var canonicalCache: [String: String] = [:]
        for ref in refs {
            let canonical: String
            if let hit = canonicalCache[ref.cwd] {
                canonical = hit
            } else {
                let resolved = CanonicalPath.of(ref.cwd)
                canonicalCache[ref.cwd] = resolved
                canonical = resolved
            }
            byPath[canonical, default: []].append(ref)
        }
        var groups = byPath.map { path, sessions in
            ProjectGroup(
                id: path,
                path: path,
                name: URL(fileURLWithPath: path).lastPathComponent,
                sessions: sessions.sorted { $0.updatedAt > $1.updatedAt }
            )
        }
        overlayProjects(into: &groups)
        return groups
    }

    /// Projects the user added that have no session files yet live only in the
    /// projects table, and a cached project's display name may have been renamed.
    private func overlayProjects(into groups: inout [ProjectGroup]) {
        guard let database else { return }
        var indexByPath = Dictionary(uniqueKeysWithValues: groups.enumerated().map { ($0.element.path, $0.offset) })
        let sql = "SELECT path, name, working_directory, is_pinned FROM projects;"
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }

        while sqlite3_step(statement) == SQLITE_ROW {
            guard let path = text(statement, 0) else { continue }
            let name = text(statement, 1)
            let workingDirectory = text(statement, 2)
            let isPinned = sqlite3_column_int(statement, 3) != 0
            if let index = indexByPath[path] {
                if let name, !name.isEmpty { groups[index].name = name }
                groups[index].workingDirectory = workingDirectory
                groups[index].isPinned = isPinned
            } else {
                groups.append(ProjectGroup(
                    id: path,
                    path: path,
                    name: name ?? URL(fileURLWithPath: path).lastPathComponent,
                    sessions: [],
                    isPinned: isPinned,
                    workingDirectory: workingDirectory
                ))
                indexByPath[path] = groups.count - 1
            }
        }
    }

    // MARK: - Saving

    private func saveLocked(_ projects: [ProjectGroup]) {
        guard database != nil else { return }
        guard executeOK("BEGIN IMMEDIATE;") else { return }
        guard executeOK("DELETE FROM sessions;"),
              executeOK("DELETE FROM projects;"),
              insertSessions(projects),
              insertProjects(projects) else {
            execute("ROLLBACK;")
            return
        }
        if !executeOK("COMMIT;") {
            execute("ROLLBACK;")
        }
    }

    private func insertSessions(_ projects: [ProjectGroup]) -> Bool {
        let sql = """
            INSERT OR REPLACE INTO sessions
            (id, session_id, file_path, name, cwd, created_at, updated_at, message_count,
             first_user_message, parent_session, harness_id, is_pinned, format_version, file_size)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }

        for project in projects {
            for session in project.sessions {
                sqlite3_reset(statement)
                sqlite3_clear_bindings(statement)
                bind(statement, 1, session.id)
                bind(statement, 2, session.sessionId)
                bind(statement, 3, session.filePath)
                bind(statement, 4, session.name)
                bind(statement, 5, session.cwd)
                bind(statement, 6, session.createdAt.timeIntervalSince1970)
                bind(statement, 7, session.updatedAt.timeIntervalSince1970)
                bind(statement, 8, session.messageCount)
                bind(statement, 9, session.firstUserMessage)
                bind(statement, 10, session.parentSession)
                bind(statement, 11, session.harnessID.rawValue)
                bind(statement, 12, session.isPinned ? 1 : 0)
                bind(statement, 13, session.formatVersion.rawValue)
                sqlite3_bind_int64(statement, 14, session.fileSize)
                guard sqlite3_step(statement) == SQLITE_DONE else { return false }
            }
        }
        return true
    }

    private func insertProjects(_ projects: [ProjectGroup]) -> Bool {
        let sql = """
            INSERT OR REPLACE INTO projects (path, name, working_directory, is_pinned, updated_at)
            VALUES (?, ?, ?, ?, ?);
            """
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &statement, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(statement) }

        for project in projects {
            sqlite3_reset(statement)
            sqlite3_clear_bindings(statement)
            bind(statement, 1, project.path)
            bind(statement, 2, project.name)
            bind(statement, 3, project.workingDirectory)
            bind(statement, 4, project.isPinned ? 1 : 0)
            bind(statement, 5, project.mostRecentActivity.timeIntervalSince1970)
            guard sqlite3_step(statement) == SQLITE_DONE else { return false }
        }
        return true
    }

    // MARK: - Column binding helpers

    private func text(_ statement: OpaquePointer?, _ index: Int32) -> String? {
        guard let pointer = sqlite3_column_text(statement, index) else { return nil }
        return String(cString: pointer)
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let value {
            sqlite3_bind_text(statement, index, value, -1, Self.transient)
        } else {
            sqlite3_bind_null(statement, index)
        }
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: Double) {
        sqlite3_bind_double(statement, index, value)
    }

    private func bind(_ statement: OpaquePointer?, _ index: Int32, _ value: Int) {
        sqlite3_bind_int64(statement, index, Int64(value))
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private static let sessionsTableSQL = """
        CREATE TABLE IF NOT EXISTS sessions (
            id TEXT PRIMARY KEY,
            session_id TEXT,
            file_path TEXT,
            name TEXT,
            cwd TEXT NOT NULL,
            created_at REAL NOT NULL,
            updated_at REAL NOT NULL,
            message_count INTEGER NOT NULL,
            first_user_message TEXT,
            parent_session TEXT,
            harness_id TEXT NOT NULL,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            format_version TEXT NOT NULL DEFAULT 'unknown',
            file_size INTEGER NOT NULL DEFAULT 0
        );
        """

    private static let schema = """
        \(sessionsTableSQL)
        CREATE INDEX IF NOT EXISTS idx_sessions_updated ON sessions(updated_at DESC);
        CREATE INDEX IF NOT EXISTS idx_sessions_file_path ON sessions(file_path);
        CREATE TABLE IF NOT EXISTS projects (
            path TEXT PRIMARY KEY,
            name TEXT,
            working_directory TEXT,
            is_pinned INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL
        );
        """
}
