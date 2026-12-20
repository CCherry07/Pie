//
//  UsageBudgetTests.swift
//  PiCodeTests
//
//  Unit tests for UsageBudgetModels, cycle resolution, atomic budget.json store,
//  read-only SQLite3 ledger reader, subscription detection, snapshot aggregation,
//  and SettingsTab/PaletteCommand wiring.
//

import Foundation
import SQLite3
import XCTest
@testable import Pie

final class UsageBudgetTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-budget-tests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func ms(_ rfc3339: String) -> Int64 {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let date = fmt.date(from: rfc3339) ?? ISO8601DateFormatter().date(from: rfc3339)!
        return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
    }

    // MARK: - Config Schema & Store

    func testConfigRoundTripOmitsFalseTrackUsageAndValidates() throws {
        let legacyData = Data("{}".utf8)
        let legacy = try UsageBudgetConfig.fromJSONData(legacyData)
        XCTAssertFalse(legacy.enabled)
        XCTAssertFalse(legacy.trackUsage)
        XCTAssertEqual(legacy.warnAt, 0.8)
        XCTAssertEqual(legacy.unpricedModels, .warn)

        let encodedLegacy = String(data: try JSONEncoder().encode(legacy), encoding: .utf8)!
        XCTAssertFalse(encodedLegacy.contains("trackUsage"))

        let monitorJSON = Data(#"{"enabled":false,"trackUsage":true,"warnAt":0.75}"#.utf8)
        let monitor = try UsageBudgetConfig.fromJSONData(monitorJSON)
        XCTAssertFalse(monitor.enabled)
        XCTAssertTrue(monitor.trackUsage)
        XCTAssertTrue(monitor.isTrackingActive)
        XCTAssertFalse(monitor.isGateActive)

        let encodedMonitor = String(data: try JSONEncoder().encode(monitor), encoding: .utf8)!
        XCTAssertTrue(encodedMonitor.contains("trackUsage"))

        let badWarn = Data(#"{"warnAt":1.2}"#.utf8)
        XCTAssertThrowsError(try UsageBudgetConfig.fromJSONData(badWarn))

        let badWindow = Data(#"{"global":{"start":"2026-12-01","end":"2026-12-31","limitUsd":100,"window":{"length":"0d","limitUsd":20}}}"#.utf8)
        XCTAssertThrowsError(try UsageBudgetConfig.fromJSONData(badWindow))
    }

    func testConfigStoreRefusesToOverwriteMalformedJSONAndSets0600() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("budget.json")
        let store = UsageBudgetConfigStore(url: file)

        XCTAssertEqual(store.loadState(), .absent)

        let malformed = #"{"enabled":true,"global":{"start":"2026-12-01""#
        try malformed.write(to: file, atomically: true, encoding: .utf8)
        if case .malformed = store.loadState() {
            // expected
        } else {
            XCTFail("Expected malformed state")
        }

        XCTAssertThrowsError(try store.update { $0.enabled = false })
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8), malformed)

        try store.replaceConfig(UsageBudgetConfig(enabled: false, trackUsage: true))
        XCTAssertEqual(store.loadState(), .valid(UsageBudgetConfig(enabled: false, trackUsage: true)))

        let attrs = try FileManager.default.attributesOfItem(atPath: file.path)
        let posix = (attrs[.posixPermissions] as? NSNumber)?.intValue ?? 0
        XCTAssertEqual(posix & 0o777, 0o600)
    }

    // MARK: - Cycle Resolution

    func testDateOnlyDoubleInclusiveAndSlidingWindowClamp() throws {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let rule = UsageBudgetRule(
            start: "2026-12-01",
            end: "2026-12-31",
            autoRenew: true,
            limitUsd: 200,
            window: UsageBudgetWindowRule(length: UsageBudgetWindowDuration(amount: 7, unit: .days), limitUsd: 30)
        )

        let early = try UsageBudgetCycleResolver.resolve(
            rule: rule,
            timeZone: tz,
            nowMs: ms("2026-12-03T12:00:00+08:00")
        )
        guard case .active(let earlyCycle) = early else {
            return XCTFail("Expected active cycle")
        }
        XCTAssertEqual(earlyCycle.startLabel, "2026-12-01")
        XCTAssertEqual(earlyCycle.endLabel, "2026-12-31")
        XCTAssertEqual(earlyCycle.startMs, ms("2026-12-01T00:00:00+08:00"))
        XCTAssertEqual(earlyCycle.endExclusiveMs, ms("2027-01-01T00:00:00+08:00"))
        // Clamped to cycle start so prior cycle never bleeds.
        XCTAssertEqual(earlyCycle.windowBounds?.startMs, ms("2026-12-01T00:00:00+08:00"))

        let mid = try UsageBudgetCycleResolver.resolve(
            rule: rule,
            timeZone: tz,
            nowMs: ms("2026-12-15T12:00:00+08:00")
        )
        guard case .active(let midCycle) = mid else {
            return XCTFail("Expected active cycle")
        }
        XCTAssertEqual(midCycle.windowBounds?.startMs, ms("2026-12-08T12:00:00+08:00"))
    }

    func testCalendarMonthRolloverAndOneShotExpiration() throws {
        let tz = TimeZone(identifier: "Asia/Shanghai")!
        let monthly = UsageBudgetRule(start: "2027-01-01", end: "2027-01-31", autoRenew: true, limitUsd: 200)

        let feb = try UsageBudgetCycleResolver.resolve(rule: monthly, timeZone: tz, nowMs: ms("2027-02-15T10:00:00+08:00"))
        guard case .active(let febCycle) = feb else { return XCTFail("Expected active feb") }
        XCTAssertEqual(febCycle.startLabel, "2027-02-01")
        XCTAssertEqual(febCycle.endLabel, "2027-02-28")

        let leap = try UsageBudgetCycleResolver.resolve(rule: monthly, timeZone: tz, nowMs: ms("2028-02-29T12:00:00+08:00"))
        guard case .active(let leapCycle) = leap else { return XCTFail("Expected active leap feb") }
        XCTAssertEqual(leapCycle.startLabel, "2028-02-01")
        XCTAssertEqual(leapCycle.endLabel, "2028-02-29")

        let oneShot = UsageBudgetRule(start: "2026-12-01", end: "2026-12-31", autoRenew: false, limitUsd: 100)
        if case .scheduled = try UsageBudgetCycleResolver.resolve(rule: oneShot, timeZone: tz, nowMs: ms("2026-11-30T23:59:59+08:00")) {
            // ok
        } else {
            XCTFail("Expected scheduled")
        }
        if case .expired = try UsageBudgetCycleResolver.resolve(rule: oneShot, timeZone: tz, nowMs: ms("2027-01-01T00:00:00+08:00")) {
            // ok
        } else {
            XCTFail("Expected expired")
        }
    }

    // MARK: - Read-only Ledger Reader

    func testLedgerReaderMissingDBDoesNotCreateFileAndReadsRows() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let dbURL = dir.appendingPathComponent("budget.db")
        let reader = UsageBudgetLedgerReader(url: dbURL)

        let empty = try reader.readAll()
        XCTAssertTrue(empty.events.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dbURL.path))

        var db: OpaquePointer?
        XCTAssertEqual(sqlite3_open(dbURL.path, &db), SQLITE_OK)
        let setupSQL = """
        CREATE TABLE spend_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            provider_id TEXT NOT NULL,
            model_id TEXT NOT NULL,
            is_subscription INTEGER NOT NULL DEFAULT 0,
            session_id TEXT,
            run_id TEXT,
            origin TEXT NOT NULL,
            input_tokens INTEGER NOT NULL,
            output_tokens INTEGER NOT NULL,
            cache_read_tokens INTEGER NOT NULL,
            cache_write_tokens INTEGER NOT NULL,
            cost_usd REAL NOT NULL,
            cost_from_provider INTEGER NOT NULL
        );
        INSERT INTO spend_events (timestamp_ms, provider_id, model_id, is_subscription, session_id, run_id, origin, input_tokens, output_tokens, cache_read_tokens, cache_write_tokens, cost_usd, cost_from_provider)
        VALUES (1797000000000, 'anthropic', 'claude-sonnet-4', 0, 's1', 'r1', 'user', 1000, 500, 3000, 0, 1.25, 0);
        CREATE TABLE calibrations (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            timestamp_ms INTEGER NOT NULL,
            scope_key TEXT NOT NULL,
            cycle_start_ms INTEGER NOT NULL,
            delta_usd REAL NOT NULL,
            note TEXT
        );
        INSERT INTO calibrations (timestamp_ms, scope_key, cycle_start_ms, delta_usd, note)
        VALUES (1797000005000, 'global', 1796054400000, 2.5, 'manual /budget sync');
        CREATE TABLE alert_latches (
            scope_key TEXT NOT NULL,
            cycle_start_ms INTEGER NOT NULL,
            alert_kind TEXT NOT NULL,
            fired_at_ms INTEGER NOT NULL,
            limit_usd REAL NOT NULL,
            PRIMARY KEY (scope_key, cycle_start_ms, alert_kind)
        );
        """
        XCTAssertEqual(sqlite3_exec(db, setupSQL, nil, nil, nil), SQLITE_OK)
        sqlite3_close(db)

        let data = try reader.readAll()
        XCTAssertEqual(data.events.count, 1)
        XCTAssertEqual(data.events[0].providerId, "anthropic")
        XCTAssertEqual(data.events[0].costUsd, 1.25)
        XCTAssertEqual(data.events[0].totalInputTokens, 4000)
        XCTAssertEqual(data.calibrations.count, 1)
        XCTAssertEqual(data.calibrations[0].deltaUsd, 2.5)
    }

    // MARK: - Snapshot Aggregation & Sync Formatting

    func testSnapshotSeparatesSubscriptionDetectsUnpricedAndComputesCacheHit() {
        let now = ms("2026-12-15T12:00:00+08:00")
        let cycleStart = ms("2026-12-01T00:00:00+08:00")
        let config = UsageBudgetConfig(
            enabled: true,
            trackUsage: true,
            warnAt: 0.8,
            timezone: "Asia/Shanghai",
            global: UsageBudgetRule(
                start: "2026-12-01",
                end: "2026-12-31",
                autoRenew: true,
                limitUsd: 100,
                window: UsageBudgetWindowRule(length: UsageBudgetWindowDuration(amount: 7, unit: .days), limitUsd: 25)
            )
        )
        let events = [
            UsageBudgetSpendEvent(
                timestampMs: ms("2026-12-14T10:00:00+08:00"),
                providerId: "anthropic",
                modelId: "claude-sonnet-4",
                isSubscription: false,
                sessionId: "s1",
                runId: "r1",
                origin: "user",
                inputTokens: 1_000,
                outputTokens: 500,
                cacheReadTokens: 3_000,
                cacheWriteTokens: 0,
                costUsd: 10.0,
                costFromProvider: false
            ),
            UsageBudgetSpendEvent(
                timestampMs: ms("2026-12-05T10:00:00+08:00"),
                providerId: "custom-gw",
                modelId: "unpriced-model",
                isSubscription: false,
                sessionId: "s2",
                runId: "r2",
                origin: "subagent",
                inputTokens: 2_000,
                outputTokens: 300,
                cacheReadTokens: 0,
                cacheWriteTokens: 0,
                costUsd: 0.0,
                costFromProvider: false
            ),
            UsageBudgetSpendEvent(
                timestampMs: ms("2026-12-14T11:00:00+08:00"),
                providerId: "github-copilot",
                modelId: "gpt-4.1",
                isSubscription: true,
                sessionId: "s3",
                runId: "r3",
                origin: "user",
                inputTokens: 5_000,
                outputTokens: 1_000,
                cacheReadTokens: 0,
                cacheWriteTokens: 0,
                costUsd: 0.0,
                costFromProvider: false
            )
        ]
        let calibrations = [
            UsageBudgetCalibrationEntry(
                id: 1,
                timestampMs: ms("2026-12-14T12:00:00+08:00"),
                scopeKey: "global",
                cycleStartMs: cycleStart,
                deltaUsd: 5.0,
                note: "invoice"
            )
        ]

        let snapshot = UsageBudgetSnapshot.build(
            config: config,
            events: events,
            calibrations: calibrations,
            alertLatches: [],
            range: .currentCycle,
            nowMs: now
        )

        XCTAssertEqual(snapshot.meteredCostUsd, 10.0, accuracy: 1e-6)
        XCTAssertEqual(snapshot.meteredCalls, 2)
        XCTAssertEqual(snapshot.subscriptionCalls, 1)
        XCTAssertEqual(snapshot.subscriptionTokens.totalTokens, 6_000)
        XCTAssertEqual(snapshot.unpricedModels, ["custom-gw/unpriced-model"])

        // Global evaluated rule includes calibration (+5.0) => 15.0 cycle, 10.0 window.
        let global = snapshot.evaluatedRules.first!
        XCTAssertEqual(global.cycleSpend, 15.0, accuracy: 1e-6)
        XCTAssertEqual(global.windowSpend ?? 0, 10.0, accuracy: 1e-6)
        XCTAssertEqual(global.effectiveRemaining, 15.0, accuracy: 1e-6)
        XCTAssertTrue(global.isCappedByWindow)
        XCTAssertEqual(global.tokens.cacheHitPercent, 50) // 3000 / (1000+3000+2000)
    }

    func testSubscriptionDetectorAndSyncCommandAndNavigation() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let authURL = dir.appendingPathComponent("auth.json")
        try #"{"anthropic":{"type":"oauth","access":"tok"}}"#.write(to: authURL, atomically: true, encoding: .utf8)

        XCTAssertTrue(UsageBudgetSubscriptionDetector.isSubscription(providerId: "github-copilot", authFileURL: authURL))
        XCTAssertTrue(UsageBudgetSubscriptionDetector.isSubscription(providerId: "anthropic", authFileURL: authURL))
        XCTAssertFalse(UsageBudgetSubscriptionDetector.isSubscription(providerId: "openai", authFileURL: authURL))

        XCTAssertEqual(UsageBudgetSyncService.formatSyncCommand(actualUsd: 85.5, providerId: nil), "/budget sync 85.50")
        XCTAssertEqual(UsageBudgetSyncService.formatSyncCommand(actualUsd: 12, providerId: "anthropic"), "/budget sync 12.00 --provider anthropic")

        XCTAssertEqual(SettingsTab.usageBudget.group, .integrations)
        XCTAssertTrue(PaletteCommand.usageBudgetSettings.matches(query: "budget"))
        XCTAssertFalse(PaletteCommand.usageBudgetSettings.requiresSession)
    }
}
