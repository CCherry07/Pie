//
//  UsageBudgetService.swift
//  PiCode
//
//  File store for `~/.pi/agent/budget.json` (atomic 0600 writes, refuses to
//  clobber malformed JSON), read-only SQLite3 reader for `~/.pi/agent/budget.db`,
//  subscription provider detector (`auth.json` OAuth check), and `/budget sync`
//  invocation routed through `pi-rs`.
//

import Foundation
import SQLite3

// MARK: - Errors

enum UsageBudgetServiceError: LocalizedError, Equatable {
    case malformedConfig(String)
    case writeFailed(String)
    case syncFailed(String)
    case piUnavailable

    var errorDescription: String? {
        switch self {
        case .malformedConfig(let detail):
            return L10n.string("Cannot modify budget while budget.json has errors (\(detail)). Fix or replace the file first.")
        case .writeFailed(let detail):
            return L10n.string("Failed to save budget.json: \(detail)")
        case .syncFailed(let detail):
            return detail
        case .piUnavailable:
            return L10n.string("Pi is not available to run `/budget sync`. Open a session or verify your Pi installation.")
        }
    }
}

// MARK: - Config Store (`budget.json`)

struct UsageBudgetConfigStore: Sendable {
    let url: URL

    init(url: URL = PiPaths.budgetConfigFile) {
        self.url = url
    }

    func loadState() -> UsageBudgetConfigState {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            return .absent
        }
        do {
            let data = try Data(contentsOf: url)
            let config = try UsageBudgetConfig.fromJSONData(data)
            return .valid(config)
        } catch {
            return .malformed(error.localizedDescription)
        }
    }

    @discardableResult
    func update(_ mutate: (inout UsageBudgetConfig) throws -> Void) throws -> UsageBudgetConfig {
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        return try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Budget") {
            let state = loadState()
            if case .malformed(let detail) = state {
                throw UsageBudgetServiceError.malformedConfig(detail)
            }
            var next = state.config ?? UsageBudgetConfig()
            try mutate(&next)
            try next.validate()
            try writeAtomically(next)
            return next
        }
    }

    /// Explicitly replaces a malformed or existing `budget.json` after user confirmation.
    @discardableResult
    func replaceConfig(_ config: UsageBudgetConfig) throws -> UsageBudgetConfig {
        try config.validate()
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        return try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Budget") {
            try writeAtomically(config)
            return config
        }
    }

    private func writeAtomically(_ config: UsageBudgetConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(config)
        data.append(0x0A) // trailing newline

        let fm = FileManager.default
        let parent = url.deletingLastPathComponent()
        do {
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            let tmpURL = url.appendingPathExtension("tmp.\(ProcessInfo.processInfo.processIdentifier).\(UUID().uuidString)")
            defer { try? fm.removeItem(at: tmpURL) }

            let created = fm.createFile(
                atPath: tmpURL.path,
                contents: data,
                attributes: [.posixPermissions: NSNumber(value: 0o600)]
            )
            guard created else {
                throw UsageBudgetServiceError.writeFailed("Could not create temporary file.")
            }
            try fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: tmpURL.path)

            if fm.fileExists(atPath: url.path) {
                _ = try fm.replaceItemAt(url, withItemAt: tmpURL)
            } else {
                try fm.moveItem(at: tmpURL, to: url)
            }
            try? fm.setAttributes([.posixPermissions: NSNumber(value: 0o600)], ofItemAtPath: url.path)
        } catch let error as UsageBudgetServiceError {
            throw error
        } catch {
            throw UsageBudgetServiceError.writeFailed(error.localizedDescription)
        }
    }
}

// MARK: - Read-only SQLite Ledger Reader (`budget.db`)

struct UsageBudgetLedgerData: Equatable, Sendable {
    var events: [UsageBudgetSpendEvent] = []
    var calibrations: [UsageBudgetCalibrationEntry] = []
    var alertLatches: [UsageBudgetAlertLatch] = []
}

struct UsageBudgetLedgerReader: Sendable {
    let url: URL

    init(url: URL = PiPaths.budgetDatabaseFile) {
        self.url = url
    }

    /// Reads `budget.db` strictly read-only. Never creates or modifies the file.
    /// Returns an empty dataset if `budget.db` has not been created yet.
    /// When `sinceMs` is provided, pushes `WHERE timestamp_ms >= ?` to SQLite so
    /// time-windowed queries avoid scanning historical rows outside the range.
    func readAll(sinceMs: Int64? = nil) throws -> UsageBudgetLedgerData {
        guard FileManager.default.fileExists(atPath: url.path) else {
            return UsageBudgetLedgerData()
        }

        var db: OpaquePointer?
        let openStatus = sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY | SQLITE_OPEN_NOMUTEX, nil)
        guard openStatus == SQLITE_OK, let handle = db else {
            let msg = db.flatMap { sqlite3_errmsg($0).map(String.init(cString:)) } ?? "SQLite open failed (\(openStatus))"
            if let db { sqlite3_close(db) }
            throw NSError(
                domain: "UsageBudgetLedgerReader",
                code: Int(openStatus),
                userInfo: [NSLocalizedDescriptionKey: msg]
            )
        }
        defer { sqlite3_close(handle) }
        sqlite3_busy_timeout(handle, 3_000)

        // Read all three ledger tables inside a single read snapshot so
        // concurrent WAL writes from `pi-rs` cannot yield torn cross-table reads.
        let inTransaction = sqlite3_exec(handle, "BEGIN DEFERRED;", nil, nil, nil) == SQLITE_OK
        defer {
            if inTransaction {
                sqlite3_exec(handle, "COMMIT;", nil, nil, nil)
            }
        }

        let events = try readEvents(from: handle, sinceMs: sinceMs)
        let calibrations = try readCalibrations(from: handle)
        let latches = try readAlertLatches(from: handle)
        return UsageBudgetLedgerData(events: events, calibrations: calibrations, alertLatches: latches)
    }

    private func readEvents(from db: OpaquePointer, sinceMs: Int64?) throws -> [UsageBudgetSpendEvent] {
        guard tableExists("spend_events", in: db) else { return [] }
        let sql: String
        if sinceMs != nil {
            sql = """
            SELECT timestamp_ms, provider_id, model_id, is_subscription, session_id, run_id,
                   origin, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens,
                   cost_usd, cost_from_provider
            FROM spend_events
            WHERE timestamp_ms >= ?
            ORDER BY timestamp_ms ASC;
            """
        } else {
            sql = """
            SELECT timestamp_ms, provider_id, model_id, is_subscription, session_id, run_id,
                   origin, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens,
                   cost_usd, cost_from_provider
            FROM spend_events
            ORDER BY timestamp_ms ASC;
            """
        }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw sqliteError(from: db, fallback: "Failed to query spend_events.")
        }
        defer { sqlite3_finalize(statement) }
        if let sinceMs {
            sqlite3_bind_int64(statement, 1, sinceMs)
        }

        var rows: [UsageBudgetSpendEvent] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw sqliteError(from: db, fallback: "Failed while reading spend_events.")
            }
            rows.append(UsageBudgetSpendEvent(
                timestampMs: sqlite3_column_int64(statement, 0),
                providerId: columnString(statement, 1) ?? "",
                modelId: columnString(statement, 2) ?? "",
                isSubscription: sqlite3_column_int(statement, 3) != 0,
                sessionId: columnString(statement, 4),
                runId: columnString(statement, 5),
                origin: columnString(statement, 6) ?? "user",
                inputTokens: sqlite3_column_int64(statement, 7),
                outputTokens: sqlite3_column_int64(statement, 8),
                cacheReadTokens: sqlite3_column_int64(statement, 9),
                cacheWriteTokens: sqlite3_column_int64(statement, 10),
                costUsd: sqlite3_column_double(statement, 11),
                costFromProvider: sqlite3_column_int(statement, 12) != 0
            ))
        }
        return rows
    }

    private func readCalibrations(from db: OpaquePointer) throws -> [UsageBudgetCalibrationEntry] {
        guard tableExists("calibrations", in: db) else { return [] }
        let sql = """
        SELECT id, timestamp_ms, scope_key, cycle_start_ms, delta_usd, note
        FROM calibrations
        ORDER BY timestamp_ms DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw sqliteError(from: db, fallback: "Failed to query calibrations.")
        }
        defer { sqlite3_finalize(statement) }

        var rows: [UsageBudgetCalibrationEntry] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw sqliteError(from: db, fallback: "Failed while reading calibrations.")
            }
            rows.append(UsageBudgetCalibrationEntry(
                id: sqlite3_column_int64(statement, 0),
                timestampMs: sqlite3_column_int64(statement, 1),
                scopeKey: columnString(statement, 2) ?? "global",
                cycleStartMs: sqlite3_column_int64(statement, 3),
                deltaUsd: sqlite3_column_double(statement, 4),
                note: columnString(statement, 5)
            ))
        }
        return rows
    }

    private func readAlertLatches(from db: OpaquePointer) throws -> [UsageBudgetAlertLatch] {
        guard tableExists("alert_latches", in: db) else { return [] }
        let sql = """
        SELECT scope_key, cycle_start_ms, alert_kind, fired_at_ms, limit_usd
        FROM alert_latches
        ORDER BY fired_at_ms DESC;
        """
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            throw sqliteError(from: db, fallback: "Failed to query alert_latches.")
        }
        defer { sqlite3_finalize(statement) }

        var rows: [UsageBudgetAlertLatch] = []
        while true {
            let step = sqlite3_step(statement)
            if step == SQLITE_DONE { break }
            guard step == SQLITE_ROW else {
                throw sqliteError(from: db, fallback: "Failed while reading alert_latches.")
            }
            rows.append(UsageBudgetAlertLatch(
                scopeKey: columnString(statement, 0) ?? "global",
                cycleStartMs: sqlite3_column_int64(statement, 1),
                alertKind: columnString(statement, 2) ?? "",
                firedAtMs: sqlite3_column_int64(statement, 3),
                limitUsd: sqlite3_column_double(statement, 4)
            ))
        }
        return rows
    }

    private func tableExists(_ table: String, in db: OpaquePointer) -> Bool {
        let sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name=? LIMIT 1;"
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let statement = stmt else {
            return false
        }
        defer { sqlite3_finalize(statement) }
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        sqlite3_bind_text(statement, 1, table, -1, transient)
        return sqlite3_step(statement) == SQLITE_ROW
    }

    private func columnString(_ stmt: OpaquePointer, _ index: Int32) -> String? {
        guard let ptr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: ptr)
    }

    private func sqliteError(from db: OpaquePointer, fallback: String) -> NSError {
        let message = sqlite3_errmsg(db).map(String.init(cString:)) ?? fallback
        return NSError(
            domain: "UsageBudgetLedgerReader",
            code: Int(sqlite3_errcode(db)),
            userInfo: [NSLocalizedDescriptionKey: message]
        )
    }
}

// MARK: - Subscription Provider Detector (mirrors `subscription.rs`)

enum UsageBudgetSubscriptionDetector {
    static let staticProviders: Set<String> = [
        "github-copilot",
        "openai-codex",
        "kimi-coding",
        "anthropic-oauth"
    ]

    static func oauthProviders(authFileURL: URL = PiPaths.authFile) -> Set<String> {
        guard let data = try? Data(contentsOf: authFileURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return []
        }
        var result: Set<String> = []
        for (provider, rawEntry) in json {
            guard let entry = rawEntry as? [String: Any],
                  let type = entry["type"] as? String,
                  type == "oauth",
                  let access = entry["access"] as? String,
                  !access.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                continue
            }
            result.insert(provider)
        }
        return result
    }

    static func isSubscription(providerId: String, authFileURL: URL = PiPaths.authFile) -> Bool {
        if staticProviders.contains(providerId) { return true }
        return oauthProviders(authFileURL: authFileURL).contains(providerId)
    }
}

// MARK: - `/budget sync` Executor (Decision 3B: route through `pi-rs`)

enum UsageBudgetSyncService {
    static func formatSyncCommand(actualUsd: Double, providerId: String?) -> String {
        let formatted = String(format: "%.2f", max(0, actualUsd))
        if let providerId, !providerId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return "/budget sync \(formatted) --provider \(providerId.trimmingCharacters(in: .whitespacesAndNewlines))"
        }
        return "/budget sync \(formatted)"
    }

    /// Runs `/budget sync` using the active connected Pi session if present;
    /// otherwise spawns a short-lived ephemeral `pi --mode rpc --no-session`
    /// process so calibration always goes through `pi-rs`'s `sync_cycle_spend`.
    @MainActor
    static func syncViaPi(
        actualUsd: Double,
        providerId: String?,
        activeController: PiSessionController?,
        installation: PiInstallation?
    ) async throws -> String {
        guard actualUsd.isFinite, actualUsd >= 0 else {
            throw UsageBudgetServiceError.syncFailed(L10n.string("Actual spend must be a non-negative dollar amount."))
        }
        let command = formatSyncCommand(actualUsd: actualUsd, providerId: providerId)

        if let controller = activeController,
           controller.harness.id == .pi,
           controller.connection.isConnected {
            return try await controller.executeSilentSlashCommand(command)
        }

        guard let installation else {
            throw UsageBudgetServiceError.piUnavailable
        }
        return try await runOneShotRPC(command: command, installation: installation)
    }

    private static func runOneShotRPC(
        command: String,
        installation: PiInstallation
    ) async throws -> String {
        let env = HarnessDiscoveryService.launchEnvironment(
            executable: installation.executableURL,
            shellPath: installation.shellPath
        )
        let client = PiRPCClient(
            executableURL: installation.executableURL,
            workingDirectory: PiPaths.agentDirectory,
            arguments: ["--mode", "rpc", "--no-session"],
            environment: env
        )

        final class NoticeBox: @unchecked Sendable {
            private let lock = NSLock()
            var lastMessage: String?
            var lastLevel: String?
            func record(level: String?, message: String) {
                lock.lock()
                lastLevel = level
                lastMessage = message
                lock.unlock()
            }
            func snapshot() -> (level: String?, message: String?) {
                lock.lock()
                defer { lock.unlock() }
                return (lastLevel, lastMessage)
            }
        }

        let noticeBox = NoticeBox()
        client.onEvent = { event, _ in
            guard case .extensionUIRequest(let request) = event else { return }
            if request.method == .notify {
                let message = request.message ?? request.text ?? ""
                if !message.isEmpty {
                    noticeBox.record(level: request.notifyType, message: message)
                }
            }
        }

        try client.start()
        defer { client.stop() }

        let response = try await client.send(
            .prompt(message: command, images: [], behavior: nil),
            timeout: 20
        )
        // Allow any trailing extension_ui_request notify frame queued just before response to flush.
        try? await Task.sleep(for: .milliseconds(80))

        let notice = noticeBox.snapshot()
        if !response.success {
            throw UsageBudgetServiceError.syncFailed(response.error ?? notice.message ?? L10n.string("Sync failed."))
        }
        if notice.level == "error", let message = notice.message {
            throw UsageBudgetServiceError.syncFailed(message)
        }
        return notice.message ?? L10n.string("Cycle spend synced via Pi.")
    }
}
