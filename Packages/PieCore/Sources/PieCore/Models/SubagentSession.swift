//
//  SubagentSession.swift
//  PiCode
//
//  Models and parsers for `pi-rs` background subagent sessions (`pi.subagents.agent`
//  checkpoints, `agent_message` / `agent_settled` custom entries, and isolated child
//  JSONL transcripts) so subagent work renders cleanly in the main timeline and opens
//  as a read-only Sidecar-style right-Inspector tab.
//

import Foundation

/// Lifecycle state of a background subagent spawned by the parent session.
public enum SubagentLifecycleState: String, Equatable, Hashable, Sendable {
    case starting
    case queued
    case running
    case suspending
    case suspended
    case completed
    case failed
    case interrupted
    case timedOut

    public init(rawState: String?, outcome: String? = nil) {
        if let outcome = outcome?.lowercased() {
            switch outcome {
            case "succeeded", "completed":
                self = .completed
                return
            case "suspended", "paused":
                self = .suspended
                return
            case "failed", "error":
                self = .failed
                return
            case "interrupted", "cancelled", "canceled":
                self = .interrupted
                return
            case "timed_out", "timedout", "timeout":
                self = .timedOut
                return
            default:
                break
            }
        }
        switch (rawState ?? "").lowercased() {
        case "starting":
            self = .starting
        case "queued":
            self = .queued
        case "running", "working":
            self = .running
        case "suspending":
            self = .suspending
        case "suspended", "paused":
            self = .suspended
        case "idle", "completed", "succeeded", "done":
            self = .completed
        case "failed", "error":
            self = .failed
        case "interrupted", "cancelled", "canceled":
            self = .interrupted
        case "timed_out", "timedout", "timeout":
            self = .timedOut
        default:
            self = .completed
        }
    }

    public var isLive: Bool {
        self == .starting || self == .queued || self == .running || self == .suspending
    }

    public var isPaused: Bool {
        self == .suspended
    }

    public var canPause: Bool {
        self == .starting || self == .queued || self == .running
    }

    public var isFailure: Bool {
        self == .failed || self == .interrupted || self == .timedOut
    }

    public var label: String {
        switch self {
        case .starting: return PieCoreL10n.string("Starting")
        case .queued: return PieCoreL10n.string("Queued")
        case .running: return PieCoreL10n.string("Running")
        case .suspending: return PieCoreL10n.string("Pausing")
        case .suspended: return PieCoreL10n.string("Paused")
        case .completed: return PieCoreL10n.string("Completed")
        case .failed: return PieCoreL10n.string("Failed")
        case .interrupted: return PieCoreL10n.string("Interrupted")
        case .timedOut: return PieCoreL10n.string("Timed out")
        }
    }
}

/// Kind of subagent custom message emitted into the parent transcript.
public enum SubagentEventKind: String, Equatable, Hashable, Sendable {
    case message
    case settled
}

/// Metadata summary for one subagent owned by a parent session.
public struct SubagentSessionSummary: Identifiable, Equatable, Hashable, Sendable {
    public let id: String
    public var profileName: String
    public var task: String?
    public var childSessionId: String?
    public var childPath: String?
    public var state: SubagentLifecycleState
    public var outcome: String?
    public var lastReportSummary: String?
    public var totalTokens: Int?
    public var cost: Double?
    public var createdAt: Date?
    public var updatedAt: Date?

    public init(
        id: String,
        profileName: String,
        task: String? = nil,
        childSessionId: String? = nil,
        childPath: String? = nil,
        state: SubagentLifecycleState,
        outcome: String? = nil,
        lastReportSummary: String? = nil,
        totalTokens: Int? = nil,
        cost: Double? = nil,
        createdAt: Date? = nil,
        updatedAt: Date? = nil
    ) {
        self.id = id
        self.profileName = profileName
        self.task = task
        self.childSessionId = childSessionId
        self.childPath = childPath
        self.state = state
        self.outcome = outcome
        self.lastReportSummary = lastReportSummary
        self.totalTokens = totalTokens
        self.cost = cost
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }

    public var displayTitle: String {
        let trimmed = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? PieCoreL10n.string("Subagent") : trimmed
    }

    public var isLive: Bool { state.isLive }
}

/// Parsed structure of an `agent_message` or `agent_settled` custom transcript entry.
public struct SubagentCustomMessagePayload: Equatable, Sendable {
    public let eventKind: SubagentEventKind
    public let agentId: String?
    public let profileName: String?
    public let outcome: String?
    public let body: String

    public init(
        eventKind: SubagentEventKind,
        agentId: String?,
        profileName: String?,
        outcome: String?,
        body: String
    ) {
        self.eventKind = eventKind
        self.agentId = agentId
        self.profileName = profileName
        self.outcome = outcome
        self.body = body
    }
}

/// Pure parsers extracting subagent metadata, custom-message payloads, and child
/// JSONL paths from Pi session entries and transcript items.
public enum SubagentSessionParser {
    public static let checkpointCustomType = "pi.subagents.agent"

    /// Tool names belonging to `pi-rs` subagent orchestration.
    public static let subagentToolNames: Set<String> = [
        "spawn_agent",
        "wait_agent",
        "send_message",
        "followup_task",
        "pause_agent",
        "resume_agent",
        "interrupt_agent",
        "list_agents"
    ]

    public static func isSubagentToolName(_ name: String?) -> Bool {
        guard let name else { return false }
        return subagentToolNames.contains(name.lowercased())
    }

    /// Recognizes `agent_message` and `agent_settled` custom entries and strips the
    /// raw UUID/outcome preamble so the UI renders clean headers and Markdown bodies.
    public static func parseCustomMessage(
        customType: String?,
        text: String,
        details: JSONValue?
    ) -> SubagentCustomMessagePayload? {
        guard let customType else { return nil }
        switch customType {
        case "agent_message":
            var agentId = details?.string("agentId") ?? details?.string("from")
            var body = details?.string("message") ?? text
            if let parsed = stripAgentMessagePreamble(from: text) {
                if agentId == nil || agentId?.isEmpty == true {
                    agentId = parsed.agentId
                }
                if details?.string("message") == nil {
                    body = parsed.body
                }
            }
            let profile = details?.string("agent")
            return SubagentCustomMessagePayload(
                eventKind: .message,
                agentId: agentId,
                profileName: profile,
                outcome: nil,
                body: body.trimmingCharacters(in: .whitespacesAndNewlines)
            )

        case "agent_settled":
            let report = details?.object("report")
            var agentId = details?.string("agentId")
            var profile = details?.string("agent")
            var outcome = report?.string("outcome") ?? details?.string("outcome")
            var body = report?.string("summary") ?? text

            if let parsed = stripAgentSettledPreamble(from: text) {
                if agentId == nil || agentId?.isEmpty == true { agentId = parsed.agentId }
                if profile == nil || profile?.isEmpty == true { profile = parsed.profile }
                if outcome == nil || outcome?.isEmpty == true { outcome = parsed.outcome }
                if report?.string("summary") == nil {
                    body = parsed.body
                }
            }
            return SubagentCustomMessagePayload(
                eventKind: .settled,
                agentId: agentId,
                profileName: profile,
                outcome: outcome,
                body: body.trimmingCharacters(in: .whitespacesAndNewlines)
            )

        default:
            return nil
        }
    }

    private static func normalizedChildAgentID(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed != "parent" else { return nil }
        return trimmed
    }

    /// Extracts ordered target IDs from `wait_agent` arguments (`targets`, or legacy `ids`).
    public static func waitTargetIDs(for item: TranscriptItem) -> [String] {
        let rawList = item.toolArguments?.array("targets")
            ?? item.toolArguments?.array("ids")
            ?? []
        return rawList.compactMap { entry -> String? in
            guard let raw = entry.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !raw.isEmpty else { return nil }
            return raw
        }
    }

    /// Extracts an associated child subagent ID from a subagent orchestration tool call
    /// (`spawn_agent`, `wait_agent`, `send_message`, `followup_task`, `pause_agent`,
    /// `resume_agent`, `interrupt_agent`) or a non-parent `.subagentEvent` callback row.
    public static func agentID(forToolItem item: TranscriptItem) -> String? {
        if item.kind == .subagentEvent {
            return normalizedChildAgentID(item.subagentId)
        }
        guard item.kind == .toolCall, let name = item.toolName?.lowercased() else { return nil }
        switch name {
        case "spawn_agent":
            return normalizedChildAgentID(
                item.toolDetails?.string("agentId")
                    ?? item.toolDetails?.string("id")
            )
        case "send_message", "followup_task", "pause_agent", "resume_agent", "interrupt_agent":
            return normalizedChildAgentID(
                item.toolDetails?.object("agent")?.string("id")
                    ?? item.toolDetails?.string("target")
                    ?? item.toolDetails?.string("agentId")
                    ?? item.toolArguments?.string("target")
                    ?? item.toolArguments?.string("agentId")
                    ?? item.toolArguments?.string("agent_id")
                    ?? item.toolArguments?.string("id")
            )
        case "wait_agent":
            let targets = waitTargetIDs(for: item)
            if targets.count == 1 {
                return normalizedChildAgentID(targets[0])
            }
            if targets.isEmpty, let agents = item.toolDetails?.array("agents"), agents.count == 1 {
                return normalizedChildAgentID(
                    agents[0].string("id") ?? agents[0].string("agentId")
                )
            }
            return nil
        default:
            return nil
        }
    }

    /// Returns the terminal lifecycle state for a `.settled` subagent event row,
    /// or `nil` for message events and tool calls.
    public static func settledLifecycle(
        for item: TranscriptItem,
        subagentsByID: [String: SubagentSessionSummary] = [:]
    ) -> SubagentLifecycleState? {
        guard item.kind == .subagentEvent, item.subagentEventKind == .settled else { return nil }
        let summary = item.subagentId.flatMap { subagentsByID[$0] }
        return SubagentLifecycleState(
            rawState: nil,
            outcome: item.subagentOutcome ?? summary?.outcome ?? "succeeded"
        )
    }

    private static func resolvedProfileName(
        forAgentID id: String?,
        subagentsByID: [String: SubagentSessionSummary],
        fallbackProfile: String? = nil
    ) -> String? {
        if let id, let summary = subagentsByID[id] {
            let trimmed = summary.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        if let fallback = fallbackProfile?.trimmingCharacters(in: .whitespacesAndNewlines),
           !fallback.isEmpty {
            return fallback
        }
        return nil
    }

    private static func targetDisplayLabel(
        for rawID: String,
        subagentsByID: [String: SubagentSessionSummary],
        detailProfilesByID: [String: String] = [:]
    ) -> String {
        if rawID == "parent" {
            return PieCoreL10n.string("Main session")
        }
        if let profile = resolvedProfileName(
            forAgentID: rawID,
            subagentsByID: subagentsByID,
            fallbackProfile: detailProfilesByID[rawID]
        ) {
            return profile
        }
        return String(rawID.prefix(8))
    }

    /// Compact single-line summary for a folded subagent step (either an
    /// orchestration tool call or a `.subagentEvent` callback).
    public static func foldedStepSummary(
        for item: TranscriptItem,
        subagentsByID: [String: SubagentSessionSummary] = [:]
    ) -> String {
        if item.kind == .subagentEvent {
            let summary = item.subagentId.flatMap { subagentsByID[$0] }
            let trimmedProfile = item.subagentProfile?.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = (trimmedProfile?.isEmpty == false ? trimmedProfile : nil)
                ?? summary?.displayTitle
            let status: String
            if let lifecycle = settledLifecycle(for: item, subagentsByID: subagentsByID) {
                status = lifecycle.label
            } else {
                status = PieCoreL10n.string("Message")
            }
            let preview = SidecarPillSnapshot.sanitizePreview(item.text, maxLength: 90)
            let parts = [profile, status, preview]
                .compactMap { $0 }
                .filter { !$0.isEmpty }
            return parts.isEmpty ? status : parts.joined(separator: " · ")
        }

        let lower = (item.toolName ?? "").lowercased()
        let resolvedID = agentID(forToolItem: item)
        let summary = resolvedID.flatMap { subagentsByID[$0] }
        let argProfile = item.toolDetails?.object("agent")?.string("agent")
            ?? item.toolDetails?.string("agent")
            ?? item.toolArguments?.string("agent")
            ?? item.toolArguments?.string("profile")
        let profile = resolvedProfileName(
            forAgentID: resolvedID,
            subagentsByID: subagentsByID,
            fallbackProfile: argProfile
        )

        var parts: [String] = []
        switch lower {
        case "spawn_agent":
            if let profile { parts.append(profile) }
            let task = summary?.task
                ?? item.toolArguments?.string("task")
                ?? item.toolArguments?.string("prompt")
            if let preview = SidecarPillSnapshot.sanitizePreview(task, maxLength: 80), !preview.isEmpty {
                parts.append(preview)
            }
        case "send_message", "followup_task":
            let rawTarget = item.toolArguments?.string("target")
                ?? item.toolDetails?.string("target")
                ?? resolvedID
            if let rawTarget = rawTarget?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTarget.isEmpty {
                parts.append(targetDisplayLabel(for: rawTarget, subagentsByID: subagentsByID))
            } else if let profile {
                parts.append(profile)
            }
            let body = item.toolArguments?.string("message")
                ?? item.toolArguments?.string("task")
                ?? item.toolArguments?.string("prompt")
            if let preview = SidecarPillSnapshot.sanitizePreview(body, maxLength: 80), !preview.isEmpty {
                parts.append(preview)
            }
        case "wait_agent":
            var detailProfilesByID: [String: String] = [:]
            let detailAgents = item.toolDetails?.array("agents") ?? []
            for entry in detailAgents {
                if let id = entry.string("id") ?? entry.string("agentId"),
                   let name = entry.string("agent")?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !id.isEmpty, !name.isEmpty {
                    detailProfilesByID[id] = name
                }
            }
            let targets = waitTargetIDs(for: item)
            if !targets.isEmpty {
                let names = targets.map {
                    targetDisplayLabel(
                        for: $0,
                        subagentsByID: subagentsByID,
                        detailProfilesByID: detailProfilesByID
                    )
                }
                var label = names.joined(separator: ", ")
                if targets.count > 1,
                   let mode = (item.toolDetails?.string("mode") ?? item.toolArguments?.string("mode"))?.lowercased(),
                   mode == "any" || mode == "all" {
                    label += " (\(mode))"
                }
                parts.append(label)
            } else if !detailAgents.isEmpty {
                let names = detailAgents.compactMap { entry -> String? in
                    if let name = entry.string("agent")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                        return name
                    }
                    if let id = entry.string("id") ?? entry.string("agentId"), !id.isEmpty {
                        return targetDisplayLabel(for: id, subagentsByID: subagentsByID)
                    }
                    return nil
                }
                if !names.isEmpty {
                    parts.append(names.joined(separator: ", "))
                }
            }
            return parts.joined(separator: " · ")
        case "pause_agent":
            if let profile {
                parts.append(profile)
            } else if let resolvedID {
                parts.append(String(resolvedID.prefix(8)))
            }
            if let preview = SidecarPillSnapshot.sanitizePreview(item.toolArguments?.string("reason"), maxLength: 80),
               !preview.isEmpty {
                parts.append(preview)
            }
            return parts.joined(separator: " · ")
        case "resume_agent":
            if let profile {
                parts.append(profile)
            } else if let resolvedID {
                parts.append(String(resolvedID.prefix(8)))
            }
            if let preview = SidecarPillSnapshot.sanitizePreview(item.toolArguments?.string("task"), maxLength: 80),
               !preview.isEmpty {
                parts.append(preview)
            }
            return parts.joined(separator: " · ")
        case "interrupt_agent":
            if let profile {
                parts.append(profile)
            } else if let resolvedID {
                parts.append(String(resolvedID.prefix(8)))
            }
            return parts.joined(separator: " · ")
        case "list_agents":
            guard let agents = item.toolDetails?.array("agents"), !agents.isEmpty else {
                return ""
            }
            if agents.count > 3 {
                return PieCoreL10n.string("\(agents.count) subagents")
            }
            let names = agents.compactMap { entry -> String? in
                if let name = entry.string("agent")?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
                    return name
                }
                if let id = entry.string("id") ?? entry.string("agentId"), !id.isEmpty {
                    return targetDisplayLabel(for: id, subagentsByID: subagentsByID)
                }
                return nil
            }
            return names.joined(separator: ", ")
        default:
            break
        }

        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        let fallback = item.toolInputSummary
        return fallback.isEmpty ? (item.toolName ?? PieCoreL10n.string("Subagent")) : fallback
    }

    /// Builds the authoritative per-agent summary table from parent session `entries`
    /// (`pi.subagents.agent` init/update checkpoints) plus fallback enrichment from
    /// tool calls and subagent custom events already in memory.
    public static func extractSessions(
        from entries: [PiSessionEntry],
        parentSessionFile: String?,
        fallbackItems: [TranscriptItem] = []
    ) -> [String: SubagentSessionSummary] {
        var result: [String: SubagentSessionSummary] = [:]

        for entry in entries where entry.type == "custom" && entry.customType == checkpointCustomType {
            guard let data = entry.raw.object("data"),
                  let agentId = data.string("agentId"),
                  !agentId.isEmpty else { continue }

            let kind = data.string("kind") ?? ""
            if kind == "init", let agent = data.object("agent") {
                let profileName = agent.object("profile")?.string("name")
                    ?? agent.string("agent")
                    ?? ""
                let report = agent.object("lastReport")
                let outcome = report?.string("outcome")
                let childSessionId = agent.string("childSessionId")
                let childPath = resolvedChildPath(
                    explicit: agent.string("childPath"),
                    childSessionId: childSessionId,
                    parentSessionFile: parentSessionFile
                )
                let usage = report?.object("usage") ?? agent.object("usage")
                let summary = SubagentSessionSummary(
                    id: agentId,
                    profileName: profileName,
                    task: agent.string("task"),
                    childSessionId: childSessionId,
                    childPath: childPath,
                    state: SubagentLifecycleState(rawState: agent.string("state"), outcome: outcome),
                    outcome: outcome,
                    lastReportSummary: report?.string("summary"),
                    totalTokens: usage?.int("totalTokens"),
                    cost: usage?.object("cost")?.double("total"),
                    createdAt: decodeMillis(agent.double("createdAt")) ?? entry.timestamp,
                    updatedAt: decodeMillis(agent.double("updatedAt")) ?? entry.timestamp
                )
                result[agentId] = summary
            } else if kind == "update", let patch = data.object("patch") {
                var current = result[agentId] ?? SubagentSessionSummary(
                    id: agentId,
                    profileName: "",
                    task: nil,
                    childSessionId: nil,
                    childPath: nil,
                    state: .running,
                    outcome: nil,
                    lastReportSummary: nil,
                    totalTokens: nil,
                    cost: nil,
                    createdAt: entry.timestamp,
                    updatedAt: entry.timestamp
                )
                if let task = patch.string("task"), !task.isEmpty {
                    current.task = task
                }
                if let childSessionId = patch.string("childSessionId"), !childSessionId.isEmpty {
                    current.childSessionId = childSessionId
                }
                if let resolved = resolvedChildPath(
                    explicit: patch.string("childPath"),
                    childSessionId: current.childSessionId,
                    parentSessionFile: parentSessionFile
                ) {
                    current.childPath = resolved
                }
                let report = patch.object("lastReport")
                if let outcome = report?.string("outcome") {
                    current.outcome = outcome
                }
                if let reportSummary = report?.string("summary"), !reportSummary.isEmpty {
                    current.lastReportSummary = reportSummary
                }
                if let rawState = patch.string("state") {
                    current.state = SubagentLifecycleState(rawState: rawState, outcome: current.outcome)
                } else if let outcome = current.outcome {
                    current.state = SubagentLifecycleState(rawState: nil, outcome: outcome)
                }
                let usage = report?.object("usage") ?? patch.object("usage")
                if let totalTokens = usage?.int("totalTokens"), totalTokens > 0 {
                    current.totalTokens = totalTokens
                }
                if let totalCost = usage?.object("cost")?.double("total"), totalCost > 0 {
                    current.cost = totalCost
                }
                if let updatedAt = decodeMillis(patch.double("updatedAt")) ?? entry.timestamp {
                    current.updatedAt = updatedAt
                }
                result[agentId] = current
            }
        }

        // Enrich from transcript items (covers live turns before entries refresh).
        func absorbAgentSnapshot(_ agentObj: JSONValue, from item: TranscriptItem) {
            guard let id = normalizedChildAgentID(agentObj.string("id") ?? agentObj.string("agentId")) else { return }
            let report = agentObj.object("lastReport")
            let outcome = report?.string("outcome")
            var current = result[id] ?? SubagentSessionSummary(
                id: id,
                profileName: agentObj.string("agent") ?? "",
                task: nil,
                childSessionId: agentObj.string("childSessionId"),
                childPath: nil,
                state: SubagentLifecycleState(rawState: agentObj.string("state"), outcome: outcome),
                outcome: outcome,
                lastReportSummary: report?.string("summary"),
                totalTokens: nil,
                cost: nil,
                createdAt: item.timestamp,
                updatedAt: item.timestamp
            )
            if current.profileName.isEmpty, let name = agentObj.string("agent") {
                current.profileName = name
            }
            if current.childSessionId == nil {
                current.childSessionId = agentObj.string("childSessionId")
            }
            if current.childPath == nil {
                current.childPath = resolvedChildPath(
                    explicit: agentObj.string("childPath"),
                    childSessionId: current.childSessionId,
                    parentSessionFile: parentSessionFile
                )
            }
            if let outcome, current.outcome == nil {
                current.outcome = outcome
            }
            if let summaryText = report?.string("summary"), !summaryText.isEmpty, current.lastReportSummary == nil {
                current.lastReportSummary = summaryText
            }
            result[id] = current
        }

        for item in fallbackItems {
            if item.kind == .toolCall, let name = item.toolName?.lowercased() {
                if name == "spawn_agent", let id = agentID(forToolItem: item) {
                    let childSessionId = item.toolDetails?.string("childSessionId")
                        ?? item.toolDetails?.string("sessionId")
                    var current = result[id] ?? SubagentSessionSummary(
                        id: id,
                        profileName: item.toolDetails?.string("agent") ?? item.toolArguments?.string("agent") ?? "",
                        task: item.toolArguments?.string("task"),
                        childSessionId: childSessionId,
                        childPath: nil,
                        state: SubagentLifecycleState(rawState: item.toolDetails?.string("state") ?? "running"),
                        outcome: nil,
                        lastReportSummary: nil,
                        totalTokens: nil,
                        cost: nil,
                        createdAt: item.toolStartedAt ?? item.timestamp,
                        updatedAt: item.toolEndedAt ?? item.timestamp
                    )
                    if current.profileName.isEmpty {
                        current.profileName = item.toolDetails?.string("agent") ?? item.toolArguments?.string("agent") ?? ""
                    }
                    if current.task == nil {
                        current.task = item.toolArguments?.string("task")
                    }
                    if current.childSessionId == nil {
                        current.childSessionId = childSessionId
                    }
                    if current.childPath == nil {
                        current.childPath = resolvedChildPath(
                            explicit: item.toolDetails?.string("childPath"),
                            childSessionId: current.childSessionId,
                            parentSessionFile: parentSessionFile
                        )
                    }
                    result[id] = current
                } else if (name == "wait_agent" || name == "list_agents"),
                          let agents = item.toolDetails?.array("agents") {
                    for agentObj in agents {
                        absorbAgentSnapshot(agentObj, from: item)
                    }
                } else if (name == "pause_agent" || name == "resume_agent" || name == "interrupt_agent"),
                          let agentObj = item.toolDetails?.object("agent") {
                    absorbAgentSnapshot(agentObj, from: item)
                }
            } else if item.kind == .subagentEvent, let id = item.subagentId, !id.isEmpty, id != "parent" {
                var current = result[id] ?? SubagentSessionSummary(
                    id: id,
                    profileName: item.subagentProfile ?? "",
                    task: nil,
                    childSessionId: nil,
                    childPath: nil,
                    state: item.subagentEventKind == .settled
                        ? SubagentLifecycleState(rawState: nil, outcome: item.subagentOutcome ?? "succeeded")
                        : .running,
                    outcome: item.subagentOutcome,
                    lastReportSummary: item.subagentEventKind == .settled ? item.text : nil,
                    totalTokens: nil,
                    cost: nil,
                    createdAt: item.timestamp,
                    updatedAt: item.timestamp
                )
                if current.profileName.isEmpty, let profile = item.subagentProfile, !profile.isEmpty {
                    current.profileName = profile
                }
                if item.subagentEventKind == .settled {
                    if let outcome = item.subagentOutcome {
                        current.outcome = outcome
                        current.state = SubagentLifecycleState(rawState: nil, outcome: outcome)
                    } else if current.state.isLive {
                        current.state = .completed
                    }
                    if current.lastReportSummary == nil && !item.text.isEmpty {
                        current.lastReportSummary = item.text
                    }
                }
                result[id] = current
            }
        }

        return result
    }

    public static func resolvedChildPath(
        explicit: String?,
        childSessionId: String?,
        parentSessionFile: String?
    ) -> String? {
        if let explicit = explicit?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        guard let childSessionId = childSessionId?.trimmingCharacters(in: .whitespacesAndNewlines),
              !childSessionId.isEmpty,
              let parentSessionFile = parentSessionFile?.trimmingCharacters(in: .whitespacesAndNewlines),
              !parentSessionFile.isEmpty else {
            return nil
        }
        let stem = (parentSessionFile as NSString).deletingPathExtension
        return "\(stem)/isolated/\(childSessionId).jsonl"
    }

    // MARK: - Preamble Stripping Helpers

    private static func stripAgentMessagePreamble(from text: String) -> (agentId: String?, body: String)? {
        let prefix = "Message from agent "
        guard text.hasPrefix(prefix) else { return nil }
        let remainder = text.dropFirst(prefix.count)
        guard let colonIdx = remainder.firstIndex(of: ":") else { return nil }
        let agentId = String(remainder[..<colonIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
        let body = String(remainder[remainder.index(after: colonIdx)...])
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (agentId.isEmpty ? nil : agentId, body)
    }

    private static func stripAgentSettledPreamble(from text: String) -> (agentId: String?, profile: String?, outcome: String?, body: String)? {
        let prefix = "Agent "
        guard text.hasPrefix(prefix) else { return nil }
        let firstLineEnd = text.firstIndex(of: "\n") ?? text.endIndex
        let header = String(text[..<firstLineEnd])
        guard let finishedRange = header.range(of: " finished with outcome ") else { return nil }

        let identityPart = String(header[header.index(header.startIndex, offsetBy: prefix.count)..<finishedRange.lowerBound])
            .trimmingCharacters(in: .whitespaces)
        var agentId: String? = identityPart
        var profile: String?
        if let openParen = identityPart.lastIndex(of: "("),
           identityPart.hasSuffix(")"),
           openParen < identityPart.index(before: identityPart.endIndex) {
            agentId = String(identityPart[..<openParen]).trimmingCharacters(in: .whitespaces)
            profile = String(identityPart[identityPart.index(after: openParen)..<identityPart.index(before: identityPart.endIndex)])
                .trimmingCharacters(in: .whitespaces)
        }

        let outcomePart = String(header[finishedRange.upperBound...])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
        let body = firstLineEnd < text.endIndex
            ? String(text[text.index(after: firstLineEnd)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            : ""
        return (
            agentId?.isEmpty == false ? agentId : nil,
            profile?.isEmpty == false ? profile : nil,
            outcomePart.isEmpty ? nil : outcomePart,
            body
        )
    }

    private static func decodeMillis(_ millis: Double?) -> Date? {
        guard let millis, millis > 0 else { return nil }
        return Date(timeIntervalSince1970: millis / 1000.0)
    }
}
