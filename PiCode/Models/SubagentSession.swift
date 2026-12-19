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
enum SubagentLifecycleState: String, Equatable, Hashable, Sendable {
    case starting
    case queued
    case running
    case completed
    case failed
    case interrupted
    case timedOut

    init(rawState: String?, outcome: String? = nil) {
        if let outcome = outcome?.lowercased() {
            switch outcome {
            case "succeeded", "completed":
                self = .completed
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
        case "running", "working", "suspended":
            self = .running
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

    var isLive: Bool {
        self == .starting || self == .queued || self == .running
    }

    var isFailure: Bool {
        self == .failed || self == .interrupted || self == .timedOut
    }

    var label: String {
        switch self {
        case .starting: return L10n.string("Starting")
        case .queued: return L10n.string("Queued")
        case .running: return L10n.string("Running")
        case .completed: return L10n.string("Completed")
        case .failed: return L10n.string("Failed")
        case .interrupted: return L10n.string("Interrupted")
        case .timedOut: return L10n.string("Timed out")
        }
    }
}

/// Kind of subagent custom message emitted into the parent transcript.
enum SubagentEventKind: String, Equatable, Hashable, Sendable {
    case message
    case settled
}

/// Metadata summary for one subagent owned by a parent session.
struct SubagentSessionSummary: Identifiable, Equatable, Hashable, Sendable {
    let id: String
    var profileName: String
    var task: String?
    var childSessionId: String?
    var childPath: String?
    var state: SubagentLifecycleState
    var outcome: String?
    var lastReportSummary: String?
    var totalTokens: Int?
    var cost: Double?
    var createdAt: Date?
    var updatedAt: Date?

    var displayTitle: String {
        let trimmed = profileName.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? L10n.string("Subagent") : trimmed
    }

    var isLive: Bool { state.isLive }
}

/// Parsed structure of an `agent_message` or `agent_settled` custom transcript entry.
struct SubagentCustomMessagePayload: Equatable, Sendable {
    let eventKind: SubagentEventKind
    let agentId: String?
    let profileName: String?
    let outcome: String?
    let body: String
}

/// Pure parsers extracting subagent metadata, custom-message payloads, and child
/// JSONL paths from Pi session entries and transcript items.
enum SubagentSessionParser {
    static let checkpointCustomType = "pi.subagents.agent"

    /// Tool names belonging to `pi-rs` subagent orchestration.
    static let subagentToolNames: Set<String> = [
        "spawn_agent", "wait_agent", "send_message", "followup_task", "interrupt_agent"
    ]

    static func isSubagentToolName(_ name: String?) -> Bool {
        guard let name else { return false }
        return subagentToolNames.contains(name.lowercased())
    }

    /// Recognizes `agent_message` and `agent_settled` custom entries and strips the
    /// raw UUID/outcome preamble so the UI renders clean headers and Markdown bodies.
    static func parseCustomMessage(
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

    /// Extracts an associated subagent ID from a subagent orchestration tool call
    /// (`spawn_agent`, `wait_agent`, `send_message`, `followup_task`, `interrupt_agent`)
    /// or a non-parent `.subagentEvent` callback row.
    static func agentID(forToolItem item: TranscriptItem) -> String? {
        if item.kind == .subagentEvent {
            guard let id = item.subagentId, !id.isEmpty, id != "parent" else { return nil }
            return id
        }
        guard item.kind == .toolCall, let name = item.toolName?.lowercased() else { return nil }
        switch name {
        case "spawn_agent":
            return item.toolDetails?.string("agentId")
                ?? item.toolDetails?.string("id")
        case "send_message", "followup_task", "interrupt_agent":
            return item.toolDetails?.string("target")
                ?? item.toolDetails?.string("agentId")
                ?? item.toolArguments?.string("target")
                ?? item.toolArguments?.string("agentId")
                ?? item.toolArguments?.string("agent_id")
                ?? item.toolArguments?.string("id")
        case "wait_agent":
            if let agents = item.toolDetails?.array("agents"), agents.count == 1 {
                return agents[0].string("id") ?? agents[0].string("agentId")
            }
            if let ids = item.toolArguments?.array("ids"), ids.count == 1 {
                return ids[0].stringValue
            }
            return nil
        default:
            return nil
        }
    }

    /// Returns the terminal lifecycle state for a `.settled` subagent event row,
    /// or `nil` for message events and tool calls.
    static func settledLifecycle(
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

    /// Compact single-line summary for a folded subagent step (either an
    /// orchestration tool call or a `.subagentEvent` callback). Always non-empty
    /// so folded tool headers and expanded step lists stay descriptive.
    static func foldedStepSummary(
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
                status = L10n.string("Message")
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
        let argProfile = item.toolArguments?.string("agent") ?? item.toolArguments?.string("profile")
        let profile = summary?.displayTitle
            ?? (argProfile?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? argProfile : nil)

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
            if let profile { parts.append(profile) }
            let body = item.toolArguments?.string("message")
                ?? item.toolArguments?.string("task")
                ?? item.toolArguments?.string("prompt")
            if let preview = SidecarPillSnapshot.sanitizePreview(body, maxLength: 80), !preview.isEmpty {
                parts.append(preview)
            }
        case "wait_agent":
            if let profile {
                parts.append(profile)
            } else if let agents = item.toolDetails?.array("agents"), !agents.isEmpty {
                let names = agents.compactMap { entry -> String? in
                    if let name = entry.string("agent"), !name.isEmpty { return name }
                    if let id = entry.string("id") ?? entry.string("agentId"),
                       let hit = subagentsByID[id] {
                        return hit.displayTitle
                    }
                    return nil
                }
                if !names.isEmpty {
                    parts.append(names.joined(separator: ", "))
                }
            } else if let ids = item.toolArguments?.array("ids"), !ids.isEmpty {
                let names = ids.compactMap { entry -> String? in
                    guard let id = entry.stringValue, !id.isEmpty else { return nil }
                    return subagentsByID[id]?.displayTitle ?? String(id.prefix(8))
                }
                if !names.isEmpty {
                    parts.append(names.joined(separator: ", "))
                }
            }
        case "interrupt_agent":
            if let profile { parts.append(profile) }
            parts.append(L10n.string("Interrupted"))
        default:
            break
        }

        if !parts.isEmpty {
            return parts.joined(separator: " · ")
        }
        let fallback = item.toolInputSummary
        return fallback.isEmpty ? (item.toolName ?? L10n.string("Subagent")) : fallback
    }

    /// Builds the authoritative per-agent summary table from parent session `entries`
    /// (`pi.subagents.agent` init/update checkpoints) plus fallback enrichment from
    /// tool calls and subagent custom events already in memory.
    static func extractSessions(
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
        for item in fallbackItems {
            if item.kind == .toolCall, let name = item.toolName?.lowercased() {
                if name == "spawn_agent", let id = agentID(forToolItem: item) {
                    var current = result[id] ?? SubagentSessionSummary(
                        id: id,
                        profileName: item.toolDetails?.string("agent") ?? item.toolArguments?.string("agent") ?? "",
                        task: item.toolArguments?.string("task"),
                        childSessionId: item.toolDetails?.string("childSessionId"),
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
                    if current.childPath == nil {
                        current.childPath = resolvedChildPath(
                            explicit: item.toolDetails?.string("childPath"),
                            childSessionId: current.childSessionId,
                            parentSessionFile: parentSessionFile
                        )
                    }
                    result[id] = current
                } else if name == "wait_agent", let agents = item.toolDetails?.array("agents") {
                    for agentObj in agents {
                        guard let id = agentObj.string("id") ?? agentObj.string("agentId"), !id.isEmpty else { continue }
                        var current = result[id] ?? SubagentSessionSummary(
                            id: id,
                            profileName: agentObj.string("agent") ?? "",
                            task: nil,
                            childSessionId: agentObj.string("childSessionId"),
                            childPath: nil,
                            state: SubagentLifecycleState(rawState: agentObj.string("state")),
                            outcome: nil,
                            lastReportSummary: nil,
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
                        result[id] = current
                    }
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

    static func resolvedChildPath(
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
