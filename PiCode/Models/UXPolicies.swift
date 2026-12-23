//
//  UXPolicies.swift
//  PiCode
//
//  Zero-dependency pure policies powering:
//   - Composer tray priority collapse when urgent approval/trust prompts appear
//   - Plan Mode → Execute Plan transition eligibility
//   - Sidebar Active/Attention inbox ordering and next-attention jump selection
//

import Foundation

// MARK: - Composer Tray Priority Collapse

/// Determines how secondary composer tray sections (pending review annotations,
/// queued follow-ups, Plan Execute CTA) behave while an urgent interactive prompt
/// (permission approval or project trust gate) occupies the tray.
struct ComposerTrayCollapsePolicy: Equatable, Sendable {
    var hasUrgentPrompt: Bool
    var pendingAnnotationCount: Int
    var queuedMessageCount: Int
    var showsPlanExecute: Bool
    var userExpandedSecondary: Bool

    var hasSecondaryContent: Bool {
        pendingAnnotationCount > 0 || queuedMessageCount > 0 || showsPlanExecute
    }

    /// True when secondary tray sections should fold into a compact one-line summary
    /// capsule so the urgent prompt and transcript remain readable.
    var shouldCollapseSecondary: Bool {
        hasUrgentPrompt && hasSecondaryContent && !userExpandedSecondary
    }

    var collapsedSummaryParts: [String] {
        var parts: [String] = []
        if pendingAnnotationCount > 0 {
            parts.append(
                pendingAnnotationCount == 1
                    ? L10n.string("1 annotation")
                    : L10n.string("\(pendingAnnotationCount) annotations")
            )
        }
        if queuedMessageCount > 0 {
            parts.append(
                queuedMessageCount == 1
                    ? L10n.string("1 queued")
                    : L10n.string("\(queuedMessageCount) queued")
            )
        }
        if showsPlanExecute {
            parts.append(L10n.string("Plan ready"))
        }
        return parts
    }
}

// MARK: - Plan Mode → Execute Transition

enum PlanExecutePolicy {
    /// Standard instruction sent when the user approves executing the plan produced
    /// in read-only Plan mode.
    static let defaultExecutionPrompt = "Proceed with implementing the plan above."

    /// Returns true when a completed turn in Plan mode should surface the one-click
    /// "Execute Plan" confirmation bar.
    static func shouldOfferExecutionAfterTurn(
        isSidecar: Bool,
        isReadOnlySubagent: Bool,
        supportsPermissions: Bool,
        permissionMode: PiPermissionMode,
        willRetry: Bool,
        endedWithAssistantMessage: Bool
    ) -> Bool {
        guard !isSidecar, !isReadOnlySubagent else { return false }
        guard supportsPermissions, permissionMode == .plan else { return false }
        guard !willRetry, endedWithAssistantMessage else { return false }
        return true
    }

    /// Whether the Plan Execute bar should currently remain visible in the tray.
    static func shouldDisplayBanner(
        hasCompletedPlanTurn: Bool,
        isMainRole: Bool,
        supportsPermissions: Bool,
        permissionMode: PiPermissionMode,
        hasPendingWork: Bool,
        hasPendingPermissionRequest: Bool
    ) -> Bool {
        hasCompletedPlanTurn
            && isMainRole
            && supportsPermissions
            && permissionMode == .plan
            && !hasPendingWork
            && !hasPendingPermissionRequest
    }
}

// MARK: - Active Session Ordering & Next-Attention Jump

struct AttentionCandidate: Identifiable, Equatable, Sendable {
    var id: String { controllerKey }
    var controllerKey: String
    var attention: SessionAttention
    var isRunning: Bool
    var updatedAt: Date

    /// Priority rank used for both the Sidebar `Active` group and `Jump to Next Attention`.
    /// `.needsInput` (4) > `isRunning` (3) > `.failed` (2) > `.unreadDone` (1) > idle (0).
    var urgencyRank: Int {
        if attention == .needsInput { return 4 }
        if isRunning { return 3 }
        if attention == .failed { return 2 }
        if attention == .unreadDone { return 1 }
        return 0
    }

    var isActive: Bool {
        urgencyRank > 0
    }
}

enum AttentionNavigationResolver {
    /// Sorts active sessions by urgency (`needsInput > running > failed > unreadDone`),
    /// breaking ties by most recent activity descending, then controllerKey ascending.
    static func prioritizedActive(_ candidates: [AttentionCandidate]) -> [AttentionCandidate] {
        candidates
            .filter(\.isActive)
            .sorted { lhs, rhs in
                if lhs.urgencyRank != rhs.urgencyRank {
                    return lhs.urgencyRank > rhs.urgencyRank
                }
                if lhs.updatedAt != rhs.updatedAt {
                    return lhs.updatedAt > rhs.updatedAt
                }
                return lhs.controllerKey < rhs.controllerKey
            }
    }

    /// Selects the next session key to jump to when the user triggers
    /// "Jump to Next Attention Session" (`⌥⌘J`). Prefers items strictly needing
    /// attention (`attention != .none`) before falling back to running sessions,
    /// cycling past `currentSessionKey` so repeated presses visit every item.
    static func nextTargetKey(
        from candidates: [AttentionCandidate],
        currentSessionKey: String?
    ) -> String? {
        let attentionOnly = candidates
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

        let pool = attentionOnly.isEmpty ? prioritizedActive(candidates) : attentionOnly
        guard !pool.isEmpty else { return nil }

        if let currentSessionKey,
           let idx = pool.firstIndex(where: { $0.controllerKey == currentSessionKey }) {
            let nextIdx = (idx + 1) % pool.count
            return pool[nextIdx].controllerKey
        }
        return pool.first?.controllerKey
    }
}
