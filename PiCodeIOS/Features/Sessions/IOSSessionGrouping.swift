//
//  IOSSessionGrouping.swift
//  PiCodeIOS
//
//  Pure session classification used by the iOS Sessions list:
//  actionable execution status, project/workspace, or recency.
//

import Foundation
import PieCore

enum IOSSessionGroupingMode: String, CaseIterable, Identifiable, Sendable {
    case status
    case project
    case date

    var id: String { rawValue }

    var title: String {
        switch self {
        case .status: return IOSL10n.string("Status")
        case .project: return IOSL10n.string("Project")
        case .date: return IOSL10n.string("Date")
        }
    }

    var systemImage: String {
        switch self {
        case .status: return "exclamationmark.shield"
        case .project: return "folder"
        case .date: return "calendar"
        }
    }
}

struct IOSSessionGroup: Identifiable, Equatable, Sendable {
    var id: String
    var title: String
    var systemImage: String?
    var sessions: [RemoteUnifiedSessionSummary]
}

enum IOSSessionGrouper {
    static func groups(
        _ sessions: [RemoteUnifiedSessionSummary],
        by mode: IOSSessionGroupingMode,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [IOSSessionGroup] {
        let sorted = sessions.sorted { $0.updatedAtMs > $1.updatedAtMs }
        switch mode {
        case .status:
            return statusGroups(sorted, now: now, calendar: calendar)
        case .project:
            return projectGroups(sorted)
        case .date:
            return dateGroups(sorted, now: now, calendar: calendar)
        }
    }

    // MARK: - Status

    private static func statusGroups(
        _ sessions: [RemoteUnifiedSessionSummary],
        now: Date,
        calendar: Calendar
    ) -> [IOSSessionGroup] {
        var buckets: [(id: String, title: String, icon: String, matches: (RemoteUnifiedSessionSummary) -> Bool)] = [
            ("approval", IOSL10n.string("Needs Approval"), "exclamationmark.shield.fill", { $0.pendingApprovals > 0 }),
            ("running", IOSL10n.string("Running"), "bolt.fill", { $0.isRunning }),
        ]

        let startOfToday = calendar.startOfDay(for: now)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let weekStart = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        let todayMs = Int64(startOfToday.timeIntervalSince1970 * 1000)
        let yesterdayMs = Int64(startOfYesterday.timeIntervalSince1970 * 1000)
        let weekMs = Int64(weekStart.timeIntervalSince1970 * 1000)

        buckets.append(("today", IOSL10n.string("Today"), "sun.max", { $0.updatedAtMs >= todayMs }))
        buckets.append(("yesterday", IOSL10n.string("Yesterday"), "moon", { $0.updatedAtMs >= yesterdayMs }))
        buckets.append(("week", IOSL10n.string("Previous 7 Days"), "calendar", { $0.updatedAtMs >= weekMs }))

        var remaining = sessions
        var result: [IOSSessionGroup] = []

        for bucket in buckets {
            let matched = remaining.filter(bucket.matches)
            guard !matched.isEmpty else { continue }
            let ids = Set(matched.map(\.id))
            remaining.removeAll { ids.contains($0.id) }
            result.append(IOSSessionGroup(
                id: bucket.id,
                title: bucket.title,
                systemImage: bucket.icon,
                sessions: matched
            ))
        }

        if !remaining.isEmpty {
            result.append(IOSSessionGroup(
                id: "older",
                title: IOSL10n.string("Older"),
                systemImage: "clock",
                sessions: remaining
            ))
        }
        return result
    }

    // MARK: - Project

    private static func projectGroups(_ sessions: [RemoteUnifiedSessionSummary]) -> [IOSSessionGroup] {
        var order: [String] = []
        var grouped: [String: [RemoteUnifiedSessionSummary]] = [:]
        var titles: [String: String] = [:]

        for session in sessions {
            let path = session.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = session.workspacePreset?.isEmpty == false
                ? "workspace:\(session.workspacePreset!)"
                : "path:\(path)"
            if grouped[key] == nil {
                order.append(key)
                titles[key] = projectTitle(for: session)
            }
            grouped[key, default: []].append(session)
        }

        return order.compactMap { key in
            guard let items = grouped[key] else { return nil }
            return IOSSessionGroup(
                id: key,
                title: titles[key] ?? IOSL10n.string("Project"),
                systemImage: "folder",
                sessions: items
            )
        }
    }

    private static func projectTitle(for session: RemoteUnifiedSessionSummary) -> String {
        if let preset = session.workspacePreset, !preset.isEmpty {
            return preset
        }
        let name = URL(fileURLWithPath: session.cwd).lastPathComponent
        return name.isEmpty || name == "/" ? session.cwd : name
    }

    // MARK: - Date

    private static func dateGroups(
        _ sessions: [RemoteUnifiedSessionSummary],
        now: Date,
        calendar: Calendar
    ) -> [IOSSessionGroup] {
        let startOfToday = calendar.startOfDay(for: now)
        let startOfYesterday = calendar.date(byAdding: .day, value: -1, to: startOfToday) ?? startOfToday
        let weekStart = calendar.date(byAdding: .day, value: -7, to: startOfToday) ?? startOfToday
        let todayMs = Int64(startOfToday.timeIntervalSince1970 * 1000)
        let yesterdayMs = Int64(startOfYesterday.timeIntervalSince1970 * 1000)
        let weekMs = Int64(weekStart.timeIntervalSince1970 * 1000)

        let buckets: [(id: String, title: String, icon: String, minMs: Int64)] = [
            ("today", IOSL10n.string("Today"), "sun.max", todayMs),
            ("yesterday", IOSL10n.string("Yesterday"), "moon", yesterdayMs),
            ("week", IOSL10n.string("Previous 7 Days"), "calendar", weekMs),
        ]

        var remaining = sessions
        var result: [IOSSessionGroup] = []
        for bucket in buckets {
            let matched = remaining.filter { $0.updatedAtMs >= bucket.minMs }
            guard !matched.isEmpty else { continue }
            let ids = Set(matched.map(\.id))
            remaining.removeAll { ids.contains($0.id) }
            result.append(IOSSessionGroup(
                id: bucket.id,
                title: bucket.title,
                systemImage: bucket.icon,
                sessions: matched
            ))
        }
        if !remaining.isEmpty {
            result.append(IOSSessionGroup(
                id: "older",
                title: IOSL10n.string("Older"),
                systemImage: "clock",
                sessions: remaining
            ))
        }
        return result
    }
}
