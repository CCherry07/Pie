//
//  UsageBudgetModels.swift
//  PiCode
//
//  Pure, zero-UI-dependency models and cycle math mirroring `pi-plugin-budget`
//  (`budget.json` config, `budget.db` ledger projections, and token/cost rollups).
//

import Foundation

// MARK: - Config Schema (mirrors `pi-plugin-budget/src/config.rs`)

enum UsageBudgetUnpricedPolicy: String, CaseIterable, Codable, Identifiable, Equatable, Sendable {
    case warn
    case ignore
    case block

    var id: String { rawValue }
}

struct UsageBudgetWindowDuration: Equatable, Hashable, Codable, Sendable, CustomStringConvertible {
    enum Unit: String, Equatable, Hashable, Sendable {
        case hours = "h"
        case days = "d"

        var milliseconds: Int64 {
            switch self {
            case .hours: return 3_600_000
            case .days: return 86_400_000
            }
        }
    }

    var amount: Int
    var unit: Unit

    var description: String { "\(amount)\(unit.rawValue)" }

    var milliseconds: Int64 {
        Int64(amount) * unit.milliseconds
    }

    init?(parsing raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 2, let suffix = trimmed.last else { return nil }
        let unit: Unit
        switch suffix {
        case "h", "H": unit = .hours
        case "d", "D": unit = .days
        default: return nil
        }
        let digits = String(trimmed.dropLast())
        guard let amount = Int(digits), amount > 0 else { return nil }
        let (product, overflow) = Int64(amount).multipliedReportingOverflow(by: unit.milliseconds)
        guard !overflow, product > 0 else { return nil }
        self.amount = amount
        self.unit = unit
    }

    init(amount: Int, unit: Unit) {
        self.amount = max(1, amount)
        self.unit = unit
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        guard let parsed = Self(parsing: raw) else {
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "Invalid window duration '\(raw)'; expected '<N>h' or '<N>d'."
            )
        }
        self = parsed
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(description)
    }
}

struct UsageBudgetWindowRule: Equatable, Codable, Sendable {
    var length: UsageBudgetWindowDuration
    var limitUsd: Double

    enum CodingKeys: String, CodingKey {
        case length
        case limitUsd
    }
}

struct UsageBudgetRule: Equatable, Codable, Sendable {
    var start: String
    var end: String
    var autoRenew: Bool
    var limitUsd: Double
    var window: UsageBudgetWindowRule?

    enum CodingKeys: String, CodingKey {
        case start
        case end
        case autoRenew
        case limitUsd
        case window
    }

    init(
        start: String,
        end: String,
        autoRenew: Bool = true,
        limitUsd: Double,
        window: UsageBudgetWindowRule? = nil
    ) {
        self.start = start
        self.end = end
        self.autoRenew = autoRenew
        self.limitUsd = limitUsd
        self.window = window
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        start = try container.decode(String.self, forKey: .start)
        end = try container.decode(String.self, forKey: .end)
        autoRenew = try container.decodeIfPresent(Bool.self, forKey: .autoRenew) ?? true
        limitUsd = try container.decode(Double.self, forKey: .limitUsd)
        window = try container.decodeIfPresent(UsageBudgetWindowRule.self, forKey: .window)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(start, forKey: .start)
        try container.encode(end, forKey: .end)
        try container.encode(autoRenew, forKey: .autoRenew)
        try container.encode(limitUsd, forKey: .limitUsd)
        try container.encodeIfPresent(window, forKey: .window)
    }
}

struct UsageBudgetConfig: Equatable, Codable, Sendable {
    static let defaultWarnAt: Double = 0.8

    var enabled: Bool
    var trackUsage: Bool
    var warnAt: Double
    var timezone: String?
    var unpricedModels: UsageBudgetUnpricedPolicy
    var global: UsageBudgetRule?
    var providers: [String: UsageBudgetRule]

    var hasRules: Bool {
        global != nil || !providers.isEmpty
    }

    var isGateActive: Bool {
        enabled && hasRules
    }

    var isTrackingActive: Bool {
        trackUsage || isGateActive
    }

    enum CodingKeys: String, CodingKey {
        case enabled
        case trackUsage
        case warnAt
        case timezone
        case unpricedModels
        case global
        case providers
    }

    init(
        enabled: Bool = false,
        trackUsage: Bool = false,
        warnAt: Double = Self.defaultWarnAt,
        timezone: String? = nil,
        unpricedModels: UsageBudgetUnpricedPolicy = .warn,
        global: UsageBudgetRule? = nil,
        providers: [String: UsageBudgetRule] = [:]
    ) {
        self.enabled = enabled
        self.trackUsage = trackUsage
        self.warnAt = warnAt
        self.timezone = timezone
        self.unpricedModels = unpricedModels
        self.global = global
        self.providers = providers
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let decodedGlobal = try container.decodeIfPresent(UsageBudgetRule.self, forKey: .global)
        let decodedProviders = try container.decodeIfPresent([String: UsageBudgetRule].self, forKey: .providers) ?? [:]
        let hasRules = decodedGlobal != nil || !decodedProviders.isEmpty

        enabled = try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? hasRules
        trackUsage = try container.decodeIfPresent(Bool.self, forKey: .trackUsage) ?? false
        warnAt = try container.decodeIfPresent(Double.self, forKey: .warnAt) ?? Self.defaultWarnAt
        timezone = try container.decodeIfPresent(String.self, forKey: .timezone)
        unpricedModels = try container.decodeIfPresent(UsageBudgetUnpricedPolicy.self, forKey: .unpricedModels) ?? .warn
        global = decodedGlobal
        providers = decodedProviders
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        if trackUsage {
            try container.encode(true, forKey: .trackUsage)
        }
        try container.encode(warnAt, forKey: .warnAt)
        try container.encodeIfPresent(timezone, forKey: .timezone)
        try container.encode(unpricedModels, forKey: .unpricedModels)
        try container.encodeIfPresent(global, forKey: .global)
        if !providers.isEmpty {
            try container.encode(providers, forKey: .providers)
        }
    }

    static func fromJSONData(_ data: Data) throws -> UsageBudgetConfig {
        let config = try JSONDecoder().decode(UsageBudgetConfig.self, from: data)
        try config.validate()
        return config
    }

    func validate(nowMs: Int64 = 0) throws {
        guard warnAt.isFinite, warnAt > 0.0, warnAt <= 1.0 else {
            throw UsageBudgetValidationError.invalidWarnAt(warnAt)
        }
        let tz = try UsageBudgetCycleResolver.resolveTimeZone(timezone)
        if let global {
            try Self.validate(rule: global, scope: "global", timeZone: tz, nowMs: nowMs)
        }
        for (providerID, rule) in providers {
            if providerID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw UsageBudgetValidationError.emptyProviderKey
            }
            try Self.validate(rule: rule, scope: "providers.\(providerID)", timeZone: tz, nowMs: nowMs)
        }
    }

    private static func validate(
        rule: UsageBudgetRule,
        scope: String,
        timeZone: TimeZone,
        nowMs: Int64
    ) throws {
        guard rule.limitUsd.isFinite, rule.limitUsd >= 0 else {
            throw UsageBudgetValidationError.invalidLimit(scope: scope, value: rule.limitUsd)
        }
        if let window = rule.window {
            guard window.limitUsd.isFinite, window.limitUsd >= 0 else {
                throw UsageBudgetValidationError.invalidLimit(scope: "\(scope).window", value: window.limitUsd)
            }
            guard window.length.milliseconds > 0 else {
                throw UsageBudgetValidationError.invalidWindowLength(scope: scope)
            }
        }
        _ = try UsageBudgetCycleResolver.resolve(rule: rule, timeZone: timeZone, nowMs: nowMs)
    }
}

enum UsageBudgetValidationError: LocalizedError, Equatable {
    case invalidWarnAt(Double)
    case invalidTimezone(String)
    case emptyProviderKey
    case invalidLimit(scope: String, value: Double)
    case invalidWindowLength(scope: String)
    case invalidRuleDates(String)

    var errorDescription: String? {
        switch self {
        case .invalidWarnAt(let value):
            return "Warning threshold must be between 1% and 100% (got \(Int((value * 100).rounded()))%)."
        case .invalidTimezone(let raw):
            return "Unknown timezone '\(raw)'."
        case .emptyProviderKey:
            return "Provider ID cannot be empty."
        case .invalidLimit(let scope, let value):
            return "Budget limit for \(scope) must be a non-negative number (got \(value))."
        case .invalidWindowLength(let scope):
            return "Sliding window duration for \(scope) must be positive."
        case .invalidRuleDates(let detail):
            return detail
        }
    }
}

enum UsageBudgetConfigState: Equatable, Sendable {
    case absent
    case valid(UsageBudgetConfig)
    case malformed(String)

    var config: UsageBudgetConfig? {
        if case .valid(let cfg) = self { return cfg }
        return nil
    }
}

// MARK: - Cycle Resolution (mirrors `pi-plugin-budget/src/window.rs`)

struct UsageBudgetActiveCycle: Equatable, Sendable {
    var startMs: Int64
    var endExclusiveMs: Int64
    var startLabel: String
    var endLabel: String
    var windowBounds: (startMs: Int64, endMs: Int64)?

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.startMs == rhs.startMs &&
            lhs.endExclusiveMs == rhs.endExclusiveMs &&
            lhs.startLabel == rhs.startLabel &&
            lhs.endLabel == rhs.endLabel &&
            lhs.windowBounds?.startMs == rhs.windowBounds?.startMs &&
            lhs.windowBounds?.endMs == rhs.windowBounds?.endMs
    }

    func daysLeft(from nowMs: Int64) -> Int {
        let remainingMs = max(0, endExclusiveMs - nowMs)
        return Int((remainingMs + 86_399_999) / 86_400_000)
    }
}

enum UsageBudgetResolvedCycle: Equatable, Sendable {
    case scheduled(startsAtMs: Int64, startLabel: String)
    case active(UsageBudgetActiveCycle)
    case expired(startsAtMs: Int64, endedLabel: String)
}

enum UsageBudgetCycleResolver {
    static func resolveTimeZone(_ identifier: String?) throws -> TimeZone {
        guard let raw = identifier else { return .current }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw UsageBudgetValidationError.invalidTimezone(raw)
        }
        guard let zone = TimeZone(identifier: trimmed) else {
            throw UsageBudgetValidationError.invalidTimezone(trimmed)
        }
        return zone
    }

    static func currentCalendarMonthBounds(timeZone: TimeZone = .current, now: Date = Date()) -> (start: String, end: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let comps = calendar.dateComponents([.year, .month], from: now)
        let start = calendar.date(from: comps) ?? now
        let range = calendar.range(of: .day, in: .month, for: start) ?? (1..<32)
        let lastDay = max(1, range.count)
        let end = calendar.date(bySetting: .day, value: lastDay, of: start) ?? start
        return (formatDate(start, in: calendar), formatDate(end, in: calendar))
    }

    static func resolve(
        rule: UsageBudgetRule,
        timeZone: TimeZone,
        nowMs: Int64
    ) throws -> UsageBudgetResolvedCycle {
        let startDate = parseDateOnly(rule.start)
        let endDate = parseDateOnly(rule.end)

        switch (startDate, endDate) {
        case (let s?, let e?):
            return try resolveDateOnlyCycle(
                startComponents: s,
                endComponents: e,
                autoRenew: rule.autoRenew,
                window: rule.window,
                timeZone: timeZone,
                nowMs: nowMs
            )
        case (nil, nil):
            return try resolveTimestampCycle(
                rawStart: rule.start,
                rawEnd: rule.end,
                autoRenew: rule.autoRenew,
                window: rule.window,
                nowMs: nowMs
            )
        default:
            throw UsageBudgetValidationError.invalidRuleDates(
                "Start ('\(rule.start)') and end ('\(rule.end)') must both be YYYY-MM-DD dates or RFC3339 timestamps."
            )
        }
    }

    private static func parseDateOnly(_ raw: String) -> DateComponents? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 10 else { return nil }
        let parts = trimmed.split(separator: "-")
        guard parts.count == 3,
              parts[0].count == 4, parts[1].count == 2, parts[2].count == 2,
              let year = Int(parts[0]),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else {
            return nil
        }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        var comps = DateComponents()
        comps.year = year
        comps.month = month
        comps.day = day
        guard let date = calendar.date(from: comps) else { return nil }
        let verified = calendar.dateComponents([.year, .month, .day], from: date)
        guard verified.year == year, verified.month == month, verified.day == day else { return nil }
        return comps
    }

    private static func resolveDateOnlyCycle(
        startComponents: DateComponents,
        endComponents: DateComponents,
        autoRenew: Bool,
        window: UsageBudgetWindowRule?,
        timeZone: TimeZone,
        nowMs: Int64
    ) throws -> UsageBudgetResolvedCycle {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone

        var utcCal = Calendar(identifier: .gregorian)
        utcCal.timeZone = TimeZone(secondsFromGMT: 0)!

        guard let startUTC = utcCal.date(from: startComponents),
              let endUTC = utcCal.date(from: endComponents),
              startUTC <= endUTC,
              let endPlusOneUTC = utcCal.date(byAdding: .day, value: 1, to: endUTC) else {
            throw UsageBudgetValidationError.invalidRuleDates("Start date must not be after end date.")
        }

        let endPlusOneComps = utcCal.dateComponents([.year, .month, .day], from: endPlusOneUTC)
        let initialStartMs = try localMidnightMs(components: startComponents, calendar: calendar)
        let initialEndExclMs = try localMidnightMs(components: endPlusOneComps, calendar: calendar)
        guard initialStartMs < initialEndExclMs else {
            throw UsageBudgetValidationError.invalidRuleDates("Start date must precede end date.")
        }

        let startLabel = formatDateComponents(startComponents)
        let endLabel = formatDateComponents(endComponents)

        if nowMs < initialStartMs {
            return .scheduled(startsAtMs: initialStartMs, startLabel: startLabel)
        }

        if !autoRenew {
            if nowMs >= initialEndExclMs {
                return .expired(startsAtMs: initialStartMs, endedLabel: endLabel)
            }
            return .active(buildActiveCycle(
                startMs: initialStartMs,
                endExclusiveMs: initialEndExclMs,
                startLabel: startLabel,
                endLabel: endLabel,
                window: window,
                nowMs: nowMs
            ))
        }

        let isCalendarMonth = utcCal.date(byAdding: .month, value: 1, to: startUTC) == endPlusOneUTC
        let nowDate = Date(timeIntervalSince1970: Double(nowMs) / 1000.0)
        let nowComps = calendar.dateComponents([.year, .month, .day], from: nowDate)
        guard let nowUTC = utcCal.date(from: nowComps) else {
            throw UsageBudgetValidationError.invalidRuleDates("Could not resolve current local date.")
        }

        let cycleStartUTC: Date
        let cycleEndExclUTC: Date
        let cycleStartMs: Int64
        let cycleEndExclMs: Int64

        if isCalendarMonth {
            let approxMonths = ((nowComps.year ?? 0) - (startComponents.year ?? 0)) * 12
                + ((nowComps.month ?? 0) - (startComponents.month ?? 0))
            var k = max(0, approxMonths)
            while true {
                guard let sUTC = utcCal.date(byAdding: .month, value: k, to: startUTC),
                      let eUTC = utcCal.date(byAdding: .month, value: k + 1, to: startUTC) else {
                    throw UsageBudgetValidationError.invalidRuleDates("Calendar month rollover overflow.")
                }
                let sMs = try localMidnightMs(components: utcCal.dateComponents([.year, .month, .day], from: sUTC), calendar: calendar)
                let eMs = try localMidnightMs(components: utcCal.dateComponents([.year, .month, .day], from: eUTC), calendar: calendar)
                if nowMs < sMs && k > 0 { k -= 1; continue }
                if nowMs >= eMs { k += 1; continue }
                cycleStartUTC = sUTC
                cycleEndExclUTC = eUTC
                cycleStartMs = sMs
                cycleEndExclMs = eMs
                break
            }
        } else {
            let spanDays = max(1, utcCal.dateComponents([.day], from: startUTC, to: endPlusOneUTC).day ?? 1)
            let elapsedDays = max(0, utcCal.dateComponents([.day], from: startUTC, to: nowUTC).day ?? 0)
            var k = elapsedDays / spanDays
            while true {
                guard let sUTC = utcCal.date(byAdding: .day, value: k * spanDays, to: startUTC),
                      let eUTC = utcCal.date(byAdding: .day, value: (k + 1) * spanDays, to: startUTC) else {
                    throw UsageBudgetValidationError.invalidRuleDates("Day span rollover overflow.")
                }
                let sMs = try localMidnightMs(components: utcCal.dateComponents([.year, .month, .day], from: sUTC), calendar: calendar)
                let eMs = try localMidnightMs(components: utcCal.dateComponents([.year, .month, .day], from: eUTC), calendar: calendar)
                if nowMs < sMs && k > 0 { k -= 1; continue }
                if nowMs >= eMs { k += 1; continue }
                cycleStartUTC = sUTC
                cycleEndExclUTC = eUTC
                cycleStartMs = sMs
                cycleEndExclMs = eMs
                break
            }
        }

        let inclusiveEndUTC = utcCal.date(byAdding: .day, value: -1, to: cycleEndExclUTC) ?? cycleStartUTC
        return .active(buildActiveCycle(
            startMs: cycleStartMs,
            endExclusiveMs: cycleEndExclMs,
            startLabel: formatDateComponents(utcCal.dateComponents([.year, .month, .day], from: cycleStartUTC)),
            endLabel: formatDateComponents(utcCal.dateComponents([.year, .month, .day], from: inclusiveEndUTC)),
            window: window,
            nowMs: nowMs
        ))
    }

    private static func resolveTimestampCycle(
        rawStart: String,
        rawEnd: String,
        autoRenew: Bool,
        window: UsageBudgetWindowRule?,
        nowMs: Int64
    ) throws -> UsageBudgetResolvedCycle {
        let trimmedStart = rawStart.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedEnd = rawEnd.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let startDate = parseRFC3339(trimmedStart) else {
            throw UsageBudgetValidationError.invalidRuleDates("Invalid start timestamp '\(rawStart)'.")
        }
        guard let endDate = parseRFC3339(trimmedEnd) else {
            throw UsageBudgetValidationError.invalidRuleDates("Invalid end timestamp '\(rawEnd)'.")
        }
        let startMs = Int64((startDate.timeIntervalSince1970 * 1000.0).rounded())
        let endExclMs = Int64((endDate.timeIntervalSince1970 * 1000.0).rounded())
        guard startMs < endExclMs else {
            throw UsageBudgetValidationError.invalidRuleDates("Start timestamp must precede end timestamp.")
        }
        if nowMs < startMs {
            return .scheduled(startsAtMs: startMs, startLabel: trimmedStart)
        }
        if !autoRenew {
            if nowMs >= endExclMs {
                return .expired(startsAtMs: startMs, endedLabel: trimmedEnd)
            }
            return .active(buildActiveCycle(
                startMs: startMs,
                endExclusiveMs: endExclMs,
                startLabel: trimmedStart,
                endLabel: trimmedEnd,
                window: window,
                nowMs: nowMs
            ))
        }
        let spanMs = endExclMs - startMs
        let k = (nowMs - startMs) / spanMs
        let cycleStartMs = startMs + k * spanMs
        let cycleEndExclMs = cycleStartMs + spanMs
        let fmt = ISO8601DateFormatter()
        return .active(buildActiveCycle(
            startMs: cycleStartMs,
            endExclusiveMs: cycleEndExclMs,
            startLabel: fmt.string(from: Date(timeIntervalSince1970: Double(cycleStartMs) / 1000.0)),
            endLabel: fmt.string(from: Date(timeIntervalSince1970: Double(cycleEndExclMs) / 1000.0)),
            window: window,
            nowMs: nowMs
        ))
    }

    private static func buildActiveCycle(
        startMs: Int64,
        endExclusiveMs: Int64,
        startLabel: String,
        endLabel: String,
        window: UsageBudgetWindowRule?,
        nowMs: Int64
    ) -> UsageBudgetActiveCycle {
        let bounds: (Int64, Int64)? = window.map { win in
            let wEnd = min(nowMs, endExclusiveMs)
            let wStart = max(startMs, wEnd - win.length.milliseconds)
            return (wStart, wEnd)
        }
        return UsageBudgetActiveCycle(
            startMs: startMs,
            endExclusiveMs: endExclusiveMs,
            startLabel: startLabel,
            endLabel: endLabel,
            windowBounds: bounds
        )
    }

    private static func localMidnightMs(components: DateComponents, calendar: Calendar) throws -> Int64 {
        var comps = DateComponents()
        comps.year = components.year
        comps.month = components.month
        comps.day = components.day
        comps.hour = 0
        comps.minute = 0
        comps.second = 0
        if let date = calendar.date(from: comps) {
            return Int64((date.timeIntervalSince1970 * 1000.0).rounded())
        }
        throw UsageBudgetValidationError.invalidRuleDates(
            "Could not resolve start of day for \(formatDateComponents(components))."
        )
    }

    private static func formatDateComponents(_ comps: DateComponents) -> String {
        String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
    }

    private static func formatDate(_ date: Date, in calendar: Calendar) -> String {
        formatDateComponents(calendar.dateComponents([.year, .month, .day], from: date))
    }

    private static func parseRFC3339(_ raw: String) -> Date? {
        let withFrac = ISO8601DateFormatter()
        withFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = withFrac.date(from: raw) { return d }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: raw)
    }
}

// MARK: - Ledger Rows & Aggregations

struct UsageBudgetSpendEvent: Equatable, Sendable {
    var timestampMs: Int64
    var providerId: String
    var modelId: String
    var isSubscription: Bool
    var sessionId: String?
    var runId: String?
    var origin: String
    var inputTokens: Int64
    var outputTokens: Int64
    var cacheReadTokens: Int64
    var cacheWriteTokens: Int64
    var costUsd: Double
    var costFromProvider: Bool

    var totalInputTokens: Int64 {
        max(0, inputTokens) + max(0, cacheReadTokens) + max(0, cacheWriteTokens)
    }

    var totalTokens: Int64 {
        totalInputTokens + max(0, outputTokens)
    }

    var isUnpriced: Bool {
        !isSubscription && totalTokens > 0 && costUsd == 0 && !costFromProvider
    }
}

struct UsageBudgetCalibrationEntry: Identifiable, Equatable, Sendable {
    var id: Int64
    var timestampMs: Int64
    var scopeKey: String
    var cycleStartMs: Int64
    var deltaUsd: Double
    var note: String?
}

struct UsageBudgetAlertLatch: Identifiable, Equatable, Sendable {
    var id: String { "\(scopeKey)-\(cycleStartMs)-\(alertKind)" }
    var scopeKey: String
    var cycleStartMs: Int64
    var alertKind: String
    var firedAtMs: Int64
    var limitUsd: Double
}

struct UsageBudgetTokenSummary: Equatable, Sendable {
    static let zero = UsageBudgetTokenSummary()

    var uncachedInput: Int64 = 0
    var output: Int64 = 0
    var cacheRead: Int64 = 0
    var cacheWrite: Int64 = 0

    var totalInput: Int64 { uncachedInput + cacheRead + cacheWrite }
    var totalTokens: Int64 { totalInput + output }

    var cacheHitPercent: Int? {
        guard totalInput > 0, cacheRead > 0 else { return nil }
        let ratio = Double(cacheRead) / Double(totalInput) * 100.0
        return min(max(Int(ratio.rounded()), 0), 100)
    }

    mutating func add(_ event: UsageBudgetSpendEvent) {
        uncachedInput += max(0, event.inputTokens)
        output += max(0, event.outputTokens)
        cacheRead += max(0, event.cacheReadTokens)
        cacheWrite += max(0, event.cacheWriteTokens)
    }
}

enum UsageBudgetRange: String, CaseIterable, Identifiable, Equatable, Sendable {
    case currentCycle
    case last7Days
    case last30Days
    case allTime

    var id: String { rawValue }
}

enum UsageBudgetMetricMode: String, CaseIterable, Identifiable, Equatable, Sendable {
    case cost
    case tokens

    var id: String { rawValue }
}

enum UsageBudgetBreakdownDimension: String, CaseIterable, Identifiable, Equatable, Sendable {
    case provider
    case model
    case origin
    case daily

    var id: String { rawValue }
}

struct UsageBudgetBreakdownRow: Identifiable, Equatable, Sendable {
    var id: String
    var label: String
    var subtitle: String?
    var calls: Int
    var tokens: UsageBudgetTokenSummary
    var costUsd: Double
    var isSubscription: Bool
    var isUnpriced: Bool
    var originKey: String?
}

struct UsageBudgetDailyPoint: Identifiable, Equatable, Sendable {
    var id: String
    var date: Date
    var label: String
    var costUsd: Double
    var totalTokens: Int64
    var calls: Int
}

struct UsageBudgetEvaluatedRule: Identifiable, Equatable, Sendable {
    var id: String { scopeKey }
    var scopeKey: String
    var providerId: String?
    var label: String
    var rule: UsageBudgetRule
    var resolvedCycle: UsageBudgetResolvedCycle
    var cycleSpend: Double
    var calibrationDelta: Double
    var windowSpend: Double?
    var tokens: UsageBudgetTokenSummary
    var calls: Int

    var cycleRemaining: Double {
        max(0, rule.limitUsd - cycleSpend)
    }

    var windowRemaining: Double? {
        guard let window = rule.window, let wSpend = windowSpend else { return nil }
        return max(0, window.limitUsd - wSpend)
    }

    var effectiveRemaining: Double {
        guard let wRem = windowRemaining else { return cycleRemaining }
        return min(cycleRemaining, wRem)
    }

    var isCappedByWindow: Bool {
        guard let wRem = windowRemaining else { return false }
        return wRem < cycleRemaining
    }

    var cycleUtilization: Double {
        guard rule.limitUsd > 0 else { return 1.0 }
        return max(0, cycleSpend / rule.limitUsd)
    }

    var windowUtilization: Double? {
        guard let window = rule.window, let wSpend = windowSpend else { return nil }
        guard window.limitUsd > 0 else { return 1.0 }
        return max(0, wSpend / window.limitUsd)
    }

    var maxUtilization: Double {
        max(cycleUtilization, windowUtilization ?? 0)
    }
}

struct UsageBudgetSnapshot: Equatable, Sendable {
    var range: UsageBudgetRange
    var rangeStartLabel: String?
    var rangeEndLabel: String?

    var meteredCostUsd: Double
    var meteredTokens: UsageBudgetTokenSummary
    var meteredCalls: Int

    var subscriptionCostUsd: Double
    var subscriptionTokens: UsageBudgetTokenSummary
    var subscriptionCalls: Int

    var evaluatedRules: [UsageBudgetEvaluatedRule]
    var byProvider: [UsageBudgetBreakdownRow]
    var byModel: [UsageBudgetBreakdownRow]
    var byOrigin: [UsageBudgetBreakdownRow]
    var dailyTrend: [UsageBudgetDailyPoint]

    var unpricedModels: [String]
    var calibrations: [UsageBudgetCalibrationEntry]
    var alertLatches: [UsageBudgetAlertLatch]
    var knownProviders: [String]

    var hasAnyActivity: Bool {
        meteredCalls > 0 || subscriptionCalls > 0 || meteredCostUsd > 0 || !calibrations.isEmpty
    }

    static func empty(range: UsageBudgetRange) -> UsageBudgetSnapshot {
        UsageBudgetSnapshot(
            range: range,
            rangeStartLabel: nil,
            rangeEndLabel: nil,
            meteredCostUsd: 0,
            meteredTokens: .zero,
            meteredCalls: 0,
            subscriptionCostUsd: 0,
            subscriptionTokens: .zero,
            subscriptionCalls: 0,
            evaluatedRules: [],
            byProvider: [],
            byModel: [],
            byOrigin: [],
            dailyTrend: [],
            unpricedModels: [],
            calibrations: [],
            alertLatches: [],
            knownProviders: []
        )
    }

    static func build(
        config: UsageBudgetConfig?,
        events: [UsageBudgetSpendEvent],
        calibrations: [UsageBudgetCalibrationEntry],
        alertLatches: [UsageBudgetAlertLatch],
        range: UsageBudgetRange,
        nowMs: Int64
    ) -> UsageBudgetSnapshot {
        let tz = (try? UsageBudgetCycleResolver.resolveTimeZone(config?.timezone)) ?? .current

        // Evaluate configured rules against their own active cycle windows.
        var evaluatedRules: [UsageBudgetEvaluatedRule] = []
        var firstActiveBounds: (startMs: Int64, endExclMs: Int64, startLabel: String, endLabel: String)?

        if let config {
            if let globalRule = config.global {
                let eval = evaluateRule(
                    scopeKey: "global",
                    providerId: nil,
                    label: "Global (Paid APIs)",
                    rule: globalRule,
                    events: events,
                    calibrations: calibrations,
                    timeZone: tz,
                    nowMs: nowMs
                )
                evaluatedRules.append(eval)
                if case .active(let cycle) = eval.resolvedCycle {
                    firstActiveBounds = (cycle.startMs, cycle.endExclusiveMs, cycle.startLabel, cycle.endLabel)
                }
            }
            for providerID in config.providers.keys.sorted() {
                guard let rule = config.providers[providerID] else { continue }
                let eval = evaluateRule(
                    scopeKey: "provider:\(providerID)",
                    providerId: providerID,
                    label: providerID,
                    rule: rule,
                    events: events,
                    calibrations: calibrations,
                    timeZone: tz,
                    nowMs: nowMs
                )
                evaluatedRules.append(eval)
                if firstActiveBounds == nil, case .active(let cycle) = eval.resolvedCycle {
                    firstActiveBounds = (cycle.startMs, cycle.endExclusiveMs, cycle.startLabel, cycle.endLabel)
                }
            }
        }

        // Determine display range bounds.
        let (rangeStartMs, rangeEndExclMs, startLabel, endLabel): (Int64?, Int64?, String?, String?) = {
            switch range {
            case .currentCycle:
                if let active = firstActiveBounds {
                    return (active.startMs, active.endExclMs, active.startLabel, active.endLabel)
                }
                let month = UsageBudgetCycleResolver.currentCalendarMonthBounds(
                    timeZone: tz,
                    now: Date(timeIntervalSince1970: Double(nowMs) / 1000.0)
                )
                let fallbackRule = UsageBudgetRule(start: month.start, end: month.end, autoRenew: false, limitUsd: 0)
                if let resolved = try? UsageBudgetCycleResolver.resolve(rule: fallbackRule, timeZone: tz, nowMs: nowMs),
                   case .active(let c) = resolved {
                    return (c.startMs, c.endExclusiveMs, c.startLabel, c.endLabel)
                }
                return (nil, nil, month.start, month.end)
            case .last7Days:
                return (nowMs - 7 * 86_400_000, nowMs + 1, "7d", "Now")
            case .last30Days:
                return (nowMs - 30 * 86_400_000, nowMs + 1, "30d", "Now")
            case .allTime:
                return (nil, nil, nil, nil)
            }
        }()

        let filteredEvents = events.filter { ev in
            if let s = rangeStartMs, ev.timestampMs < s { return false }
            if let e = rangeEndExclMs, ev.timestampMs >= e { return false }
            return true
        }

        var meteredCost = 0.0
        var meteredTokens = UsageBudgetTokenSummary.zero
        var meteredCalls = 0
        var subCost = 0.0
        var subTokens = UsageBudgetTokenSummary.zero
        var subCalls = 0

        struct Bucket {
            var calls = 0
            var tokens = UsageBudgetTokenSummary.zero
            var costUsd = 0.0
            var isSubscription = false
            var isUnpriced = false
            var subtitle: String?
            var originKey: String?
        }

        var providerMap: [String: Bucket] = [:]
        var modelMap: [String: Bucket] = [:]
        var originMap: [String: Bucket] = [:]
        var dailyMap: [String: (date: Date, costUsd: Double, totalTokens: Int64, calls: Int)] = [:]
        var unpricedSet: Set<String> = []
        var allProvidersSet: Set<String> = []

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = tz
        let dayLabelFmt = DateFormatter()
        dayLabelFmt.calendar = calendar
        dayLabelFmt.timeZone = tz
        dayLabelFmt.dateFormat = "MM/dd"

        for ev in filteredEvents {
            allProvidersSet.insert(ev.providerId)
            if ev.isSubscription {
                subCost += ev.costUsd
                subTokens.add(ev)
                subCalls += 1
            } else {
                meteredCost += ev.costUsd
                meteredTokens.add(ev)
                meteredCalls += 1
            }

            if ev.isUnpriced {
                unpricedSet.insert("\(ev.providerId)/\(ev.modelId)")
            }

            // Provider bucket (split by subscription flag so Paid vs Sub stay clear).
            let pKey = "\(ev.providerId)|\(ev.isSubscription ? "sub" : "paid")"
            var pBucket = providerMap[pKey] ?? Bucket(isSubscription: ev.isSubscription)
            pBucket.calls += 1
            pBucket.tokens.add(ev)
            pBucket.costUsd += ev.costUsd
            if ev.isUnpriced { pBucket.isUnpriced = true }
            providerMap[pKey] = pBucket

            // Model bucket.
            let mKey = "\(ev.providerId)/\(ev.modelId)|\(ev.isSubscription ? "sub" : "paid")"
            var mBucket = modelMap[mKey] ?? Bucket(isSubscription: ev.isSubscription, subtitle: ev.providerId)
            mBucket.calls += 1
            mBucket.tokens.add(ev)
            mBucket.costUsd += ev.costUsd
            if ev.isUnpriced { mBucket.isUnpriced = true }
            modelMap[mKey] = mBucket

            // Origin bucket.
            let oKey = ev.origin.isEmpty ? "user" : ev.origin
            var oBucket = originMap[oKey] ?? Bucket(originKey: oKey)
            oBucket.calls += 1
            oBucket.tokens.add(ev)
            oBucket.costUsd += ev.costUsd
            originMap[oKey] = oBucket

            // Daily bucket.
            let date = Date(timeIntervalSince1970: Double(ev.timestampMs) / 1000.0)
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            let dayID = String(format: "%04d-%02d-%02d", comps.year ?? 0, comps.month ?? 0, comps.day ?? 0)
            let bucketDate = calendar.date(from: comps) ?? date
            var dBucket = dailyMap[dayID] ?? (date: bucketDate, costUsd: 0, totalTokens: 0, calls: 0)
            if !ev.isSubscription {
                dBucket.costUsd += ev.costUsd
            }
            dBucket.totalTokens += ev.totalTokens
            dBucket.calls += 1
            dailyMap[dayID] = dBucket
        }

        for ev in events where !ev.providerId.isEmpty {
            allProvidersSet.insert(ev.providerId)
        }

        let byProvider = providerMap.map { key, b in
            let providerID = String(key.split(separator: "|", maxSplits: 1).first ?? "")
            return UsageBudgetBreakdownRow(
                id: key,
                label: providerID,
                subtitle: nil,
                calls: b.calls,
                tokens: b.tokens,
                costUsd: b.costUsd,
                isSubscription: b.isSubscription,
                isUnpriced: b.isUnpriced,
                originKey: nil
            )
        }.sorted { lhs, rhs in
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            return lhs.tokens.totalTokens > rhs.tokens.totalTokens
        }

        let byModel = modelMap.map { key, b in
            let qualified = String(key.split(separator: "|", maxSplits: 1).first ?? "")
            let modelName = qualified.split(separator: "/", maxSplits: 1).last.map(String.init) ?? qualified
            return UsageBudgetBreakdownRow(
                id: key,
                label: modelName,
                subtitle: b.subtitle,
                calls: b.calls,
                tokens: b.tokens,
                costUsd: b.costUsd,
                isSubscription: b.isSubscription,
                isUnpriced: b.isUnpriced,
                originKey: nil
            )
        }.sorted { lhs, rhs in
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            return lhs.tokens.totalTokens > rhs.tokens.totalTokens
        }

        let byOrigin = originMap.map { key, b in
            UsageBudgetBreakdownRow(
                id: key,
                label: UsageBudgetFormatting.originDisplayName(key),
                subtitle: nil,
                calls: b.calls,
                tokens: b.tokens,
                costUsd: b.costUsd,
                isSubscription: false,
                isUnpriced: false,
                originKey: key
            )
        }.sorted { lhs, rhs in
            if lhs.costUsd != rhs.costUsd { return lhs.costUsd > rhs.costUsd }
            return lhs.tokens.totalTokens > rhs.tokens.totalTokens
        }

        let dailyTrend = dailyMap.keys.sorted().compactMap { key -> UsageBudgetDailyPoint? in
            guard let b = dailyMap[key] else { return nil }
            return UsageBudgetDailyPoint(
                id: key,
                date: b.date,
                label: dayLabelFmt.string(from: b.date),
                costUsd: b.costUsd,
                totalTokens: b.totalTokens,
                calls: b.calls
            )
        }

        return UsageBudgetSnapshot(
            range: range,
            rangeStartLabel: startLabel,
            rangeEndLabel: endLabel,
            meteredCostUsd: meteredCost,
            meteredTokens: meteredTokens,
            meteredCalls: meteredCalls,
            subscriptionCostUsd: subCost,
            subscriptionTokens: subTokens,
            subscriptionCalls: subCalls,
            evaluatedRules: evaluatedRules,
            byProvider: byProvider,
            byModel: byModel,
            byOrigin: byOrigin,
            dailyTrend: dailyTrend,
            unpricedModels: unpricedSet.sorted(),
            calibrations: calibrations.sorted { $0.timestampMs > $1.timestampMs },
            alertLatches: alertLatches.sorted { $0.firedAtMs > $1.firedAtMs },
            knownProviders: allProvidersSet.sorted()
        )
    }

    private static func evaluateRule(
        scopeKey: String,
        providerId: String?,
        label: String,
        rule: UsageBudgetRule,
        events: [UsageBudgetSpendEvent],
        calibrations: [UsageBudgetCalibrationEntry],
        timeZone: TimeZone,
        nowMs: Int64
    ) -> UsageBudgetEvaluatedRule {
        let resolved: UsageBudgetResolvedCycle
        do {
            resolved = try UsageBudgetCycleResolver.resolve(rule: rule, timeZone: timeZone, nowMs: nowMs)
        } catch {
            return UsageBudgetEvaluatedRule(
                scopeKey: scopeKey,
                providerId: providerId,
                label: label,
                rule: rule,
                resolvedCycle: .expired(startsAtMs: 0, endedLabel: rule.end),
                cycleSpend: 0,
                calibrationDelta: 0,
                windowSpend: nil,
                tokens: .zero,
                calls: 0
            )
        }

        guard case .active(let cycle) = resolved else {
            return UsageBudgetEvaluatedRule(
                scopeKey: scopeKey,
                providerId: providerId,
                label: label,
                rule: rule,
                resolvedCycle: resolved,
                cycleSpend: 0,
                calibrationDelta: 0,
                windowSpend: nil,
                tokens: .zero,
                calls: 0
            )
        }

        var rawCycle = 0.0
        var windowRaw = 0.0
        var tokens = UsageBudgetTokenSummary.zero
        var calls = 0

        for ev in events where ev.timestampMs >= cycle.startMs && ev.timestampMs < cycle.endExclusiveMs {
            let matches: Bool = {
                if let providerId { return ev.providerId == providerId }
                return !ev.isSubscription
            }()
            guard matches else { continue }
            rawCycle += ev.costUsd
            tokens.add(ev)
            calls += 1
            if let wb = cycle.windowBounds {
                let wEndExcl = min(wb.endMs + 1, cycle.endExclusiveMs)
                if ev.timestampMs >= wb.startMs && ev.timestampMs < wEndExcl {
                    windowRaw += ev.costUsd
                }
            }
        }

        let calDelta = calibrations
            .filter { $0.scopeKey == scopeKey && $0.cycleStartMs == cycle.startMs }
            .reduce(0.0) { $0 + $1.deltaUsd }

        let cycleSpend = max(0, rawCycle + calDelta)
        let windowSpend = cycle.windowBounds != nil ? max(0, windowRaw) : nil

        return UsageBudgetEvaluatedRule(
            scopeKey: scopeKey,
            providerId: providerId,
            label: label,
            rule: rule,
            resolvedCycle: resolved,
            cycleSpend: cycleSpend,
            calibrationDelta: calDelta,
            windowSpend: windowSpend,
            tokens: tokens,
            calls: calls
        )
    }
}

// MARK: - Formatting Helpers

enum UsageBudgetFormatting {
    static func formatUSD(_ value: Double) -> String {
        guard value.isFinite else { return "$0.00" }
        let clamped = max(0, value)
        if clamped > 0 && clamped < 0.01 {
            return String(format: "$%.4f", clamped)
        }
        return String(format: "$%.2f", clamped)
    }

    static func formatSignedUSD(_ value: Double) -> String {
        guard value.isFinite else { return "$0.00" }
        let prefix = value >= 0 ? "+" : "-"
        return "\(prefix)\(formatUSD(abs(value)))"
    }

    static func formatCompactTokens(_ count: Int64) -> String {
        let clamped = max(0, count)
        if clamped < 1_000 {
            return "\(clamped)"
        }
        if clamped < 10_000 {
            return String(format: "%.1fk", Double(clamped) / 1_000)
                .replacingOccurrences(of: ".0k", with: "k")
        }
        if clamped < 999_500 {
            return "\(Int((Double(clamped) / 1_000).rounded()))k"
        }
        if clamped < 999_500_000 {
            return String(format: "%.1fM", Double(clamped) / 1_000_000)
        }
        return String(format: "%.2fB", Double(clamped) / 1_000_000_000)
    }

    static func originDisplayName(_ origin: String) -> String {
        switch origin {
        case "user": return L10n.string("Main chat")
        case "subagent": return L10n.string("Subagents")
        case "compaction": return L10n.string("Compaction")
        case "branch_summary": return L10n.string("Branch summary")
        case "dream": return L10n.string("Memory dreaming")
        default: return origin
        }
    }

    static func originSymbolName(_ origin: String) -> String {
        switch origin {
        case "user": return "bubble.left.fill"
        case "subagent": return "point.3.connected.trianglepath.dotted"
        case "compaction": return "arrow.down.right.and.arrow.up.left"
        case "branch_summary": return "arrow.triangle.branch"
        case "dream": return "sparkles"
        default: return "cpu"
        }
    }
}
