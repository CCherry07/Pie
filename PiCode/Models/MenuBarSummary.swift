//
//  MenuBarSummary.swift
//  PiCode
//
//  Zero-dependency projection of active and recent sessions for the native
//  macOS 27 MenuBarExtra popover and menu bar status label.
//

import Foundation

/// Compact pending permission preview surfaced inline inside `MenuBarExtra`.
struct MenuBarPermissionPreview: Equatable, Sendable {
    var requestID: String
    var toolName: String
    var summary: String
    var risk: PiPermissionRisk
}

/// One row displayed in the MenuBarExtra popover.
struct MenuBarSessionItem: Identifiable, Equatable, Sendable {
    var id: String { controllerKey }

    var controllerKey: String
    var title: String
    var projectName: String
    var attention: SessionAttention
    var isRunning: Bool
    var isPaused: Bool = false
    var updatedAt: Date
    var isEphemeral: Bool
    var pendingPermission: MenuBarPermissionPreview? = nil
}

/// Categorized snapshot for MenuBarExtra: Needs Attention, Running, and Recent.
struct MenuBarSummary: Equatable, Sendable {
    var attentionItems: [MenuBarSessionItem]
    var runningItems: [MenuBarSessionItem]
    var recentItems: [MenuBarSessionItem]

    var attentionCount: Int { attentionItems.count }
    var runningCount: Int { runningItems.count }
    var hasAttention: Bool { !attentionItems.isEmpty }
    var hasRunning: Bool { !runningItems.isEmpty }
    var isEmpty: Bool {
        attentionItems.isEmpty && runningItems.isEmpty && recentItems.isEmpty
    }

    /// Compact menu bar badge text shown beside the monochrome status symbol.
    /// Only surfaces attention counts so idle/routine background runs stay quiet.
    var badgeText: String? {
        attentionCount > 0 ? "\(attentionCount)" : nil
    }

    /// Builds a deduplicated, prioritized menu bar summary:
    /// 1. Deduplicates by `controllerKey`, preferring higher urgency (`attention`),
    ///    then live running state, then latest `updatedAt`.
    /// 2. Keeps ALL `attention != .none` items ordered by `.needsInput > .failed > .unreadDone`,
    ///    then `updatedAt` descending.
    /// 3. Keeps ALL remaining `isRunning` items ordered by `updatedAt` descending.
    /// 4. Fills `recentItems` with the remaining slots up to `maxTotalItems`.
    static func build(
        from items: [MenuBarSessionItem],
        maxTotalItems: Int = 6
    ) -> MenuBarSummary {
        var mergedByKey: [String: MenuBarSessionItem] = [:]
        mergedByKey.reserveCapacity(items.count)

        for candidate in items {
            if let existing = mergedByKey[candidate.controllerKey] {
                mergedByKey[candidate.controllerKey] = merge(existing, candidate)
            } else {
                mergedByKey[candidate.controllerKey] = candidate
            }
        }

        let unique = Array(mergedByKey.values)

        let attentionItems = unique
            .filter { $0.attention != .none }
            .sorted { lhs, rhs in
                if lhs.attention != rhs.attention {
                    return lhs.attention > rhs.attention
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.controllerKey < rhs.controllerKey
            }

        let runningItems = unique
            .filter { $0.attention == .none && $0.isRunning }
            .sorted { lhs, rhs in
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.controllerKey < rhs.controllerKey
            }

        let remainingSlots = max(0, maxTotalItems - attentionItems.count - runningItems.count)
        let recentItems: [MenuBarSessionItem]
        if remainingSlots > 0 {
            recentItems = Array(
                unique
                    .filter { $0.attention == .none && !$0.isRunning }
                    .sorted { lhs, rhs in
                        if lhs.updatedAt != rhs.updatedAt {
                            return lhs.updatedAt > rhs.updatedAt
                        }
                        return lhs.controllerKey < rhs.controllerKey
                    }
                    .prefix(remainingSlots)
            )
        } else {
            recentItems = []
        }

        return MenuBarSummary(
            attentionItems: attentionItems,
            runningItems: runningItems,
            recentItems: recentItems
        )
    }

    private static func merge(
        _ lhs: MenuBarSessionItem,
        _ rhs: MenuBarSessionItem
    ) -> MenuBarSessionItem {
        let primary: MenuBarSessionItem
        let secondary: MenuBarSessionItem
        if rhs.attention != lhs.attention {
            primary = rhs.attention > lhs.attention ? rhs : lhs
            secondary = rhs.attention > lhs.attention ? lhs : rhs
        } else if rhs.isRunning != lhs.isRunning {
            primary = rhs.isRunning ? rhs : lhs
            secondary = rhs.isRunning ? lhs : rhs
        } else if rhs.updatedAt != lhs.updatedAt {
            primary = rhs.updatedAt > lhs.updatedAt ? rhs : lhs
            secondary = rhs.updatedAt > lhs.updatedAt ? lhs : rhs
        } else {
            primary = lhs
            secondary = rhs
        }

        return MenuBarSessionItem(
            controllerKey: primary.controllerKey,
            title: primary.title.isEmpty ? secondary.title : primary.title,
            projectName: primary.projectName.isEmpty ? secondary.projectName : primary.projectName,
            attention: max(lhs.attention, rhs.attention),
            isRunning: lhs.isRunning || rhs.isRunning,
            isPaused: lhs.isPaused || rhs.isPaused,
            updatedAt: max(lhs.updatedAt, rhs.updatedAt),
            isEphemeral: lhs.isEphemeral && rhs.isEphemeral,
            pendingPermission: primary.pendingPermission ?? secondary.pendingPermission
        )
    }
}
