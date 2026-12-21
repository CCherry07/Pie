//
//  PermissionModels.swift
//  PiCode
//
//  Models for Stage 7 interactive tool permission modes, declarative rules,
//  and online tool approval requests over `pi --mode rpc`.
//

import Foundation

/// Interactive tool permission mode matching `pi_permissions::OwnerPermissionMode`.
enum PiPermissionMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case plan = "plan"
    case `default` = "default"
    case acceptEdits = "accept-edits"
    case auto = "auto"
    case dontAsk = "dont-ask"
    case bypass = "bypass"

    var id: String { rawValue }

    /// Parses canonical kebab-case as well as camelCase / snake_case aliases accepted by `pi-rs`.
    init?(wireValue: String) {
        let normalized = wireValue
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
        switch normalized {
        case "plan":
            self = .plan
        case "default":
            self = .default
        case "accept-edits", "accept_edits", "acceptedits":
            self = .acceptEdits
        case "auto":
            self = .auto
        case "dont-ask", "dont_ask", "dontask":
            self = .dontAsk
        case "bypass", "bypass-permissions", "bypass_permissions", "bypasspermissions":
            self = .bypass
        default:
            return nil
        }
    }

    var nextCycledMode: PiPermissionMode {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .default }
        return all[(index + 1) % all.count]
    }

    var shortLabel: String {
        switch self {
        case .plan: return L10n.string("Plan")
        case .default: return L10n.string("Ask")
        case .acceptEdits: return L10n.string("Accept Edits")
        case .auto: return L10n.string("Auto")
        case .dontAsk: return L10n.string("Don't Ask")
        case .bypass: return L10n.string("Bypass")
        }
    }

    var title: String {
        switch self {
        case .plan: return L10n.string("Plan Mode")
        case .default: return L10n.string("Default (Ask)")
        case .acceptEdits: return L10n.string("Accept Edits")
        case .auto: return L10n.string("Auto")
        case .dontAsk: return L10n.string("Don't Ask")
        case .bypass: return L10n.string("Bypass Permissions")
        }
    }

    var summary: String {
        switch self {
        case .plan:
            return L10n.string("Read-only analysis and planning. All file writes and mutating shell commands are blocked.")
        case .default:
            return L10n.string("Allow read-only operations automatically and ask before file edits, shell writes, or external tools.")
        case .acceptEdits:
            return L10n.string("Auto-approve local file edits while still asking before non-readonly shell or external calls.")
        case .auto:
            return L10n.string("Auto-approve routine development work while enforcing declarative rules and high-risk guardrails.")
        case .dontAsk:
            return L10n.string("Fail closed without prompting. Only read-only tools and explicit allow rules may execute.")
        case .bypass:
            return L10n.string("Skip approval prompts for local work while still enforcing explicit deny rules.")
        }
    }

    var systemImage: String {
        switch self {
        case .plan: return "list-checks"
        case .default: return "shield-01"
        case .acceptEdits: return "edit-02"
        case .auto: return "magic-wand-01"
        case .dontAsk: return "lock"
        case .bypass: return "lock-open"
        }
    }
}

/// Declarative rule bucket matching `pi-rs` `permissions.{allow,ask,deny}` precedence (`deny > ask > allow`).
enum PiPermissionRuleBucket: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case deny
    case ask
    case allow

    var id: String { rawValue }

    var title: String {
        switch self {
        case .deny: return L10n.string("Deny")
        case .ask: return L10n.string("Ask")
        case .allow: return L10n.string("Allow")
        }
    }

    var detail: String {
        switch self {
        case .deny: return L10n.string("Always block matching tool calls, even in Bypass mode.")
        case .ask: return L10n.string("Always require explicit approval before executing matching tool calls.")
        case .allow: return L10n.string("Automatically allow matching tool calls unless blocked by a deny rule.")
        }
    }
}

/// Snapshot of declarative permission rules (`deny > ask > allow`).
struct PiPermissionRuleSet: Equatable, Codable, Hashable, Sendable {
    var allow: [String] = []
    var ask: [String] = []
    var deny: [String] = []

    init(allow: [String] = [], ask: [String] = [], deny: [String] = []) {
        self.allow = allow
        self.ask = ask
        self.deny = deny
    }

    init(json: JSONValue?) {
        allow = json?.array("allow")?.compactMap(\.stringValue) ?? []
        ask = json?.array("ask")?.compactMap(\.stringValue) ?? []
        deny = json?.array("deny")?.compactMap(\.stringValue) ?? []
    }

    func rules(in bucket: PiPermissionRuleBucket) -> [String] {
        switch bucket {
        case .allow: return allow
        case .ask: return ask
        case .deny: return deny
        }
    }

    @discardableResult
    mutating func add(_ rule: String, to bucket: PiPermissionRuleBucket) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return false }
        switch bucket {
        case .allow:
            guard !allow.contains(trimmed) else { return false }
            allow.append(trimmed)
        case .ask:
            guard !ask.contains(trimmed) else { return false }
            ask.append(trimmed)
        case .deny:
            guard !deny.contains(trimmed) else { return false }
            deny.append(trimmed)
        }
        return true
    }

    @discardableResult
    mutating func remove(_ rule: String, from bucket: PiPermissionRuleBucket) -> Bool {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        switch bucket {
        case .allow:
            let before = allow.count
            allow.removeAll { $0 == trimmed }
            return allow.count != before
        case .ask:
            let before = ask.count
            ask.removeAll { $0 == trimmed }
            return ask.count != before
        case .deny:
            let before = deny.count
            deny.removeAll { $0 == trimmed }
            return deny.count != before
        }
    }

    var totalCount: Int {
        allow.count + ask.count + deny.count
    }

    var isEmpty: Bool {
        totalCount == 0
    }
}

/// Risk tier attached to an interactive tool approval request.
enum PiPermissionRisk: String, Equatable, Codable, Hashable, Sendable {
    case low
    case medium
    case high

    init(wireValue: String?) {
        switch wireValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "high":
            self = .high
        case "low":
            self = .low
        default:
            self = .medium
        }
    }

    var label: String {
        switch self {
        case .low: return L10n.string("Low risk")
        case .medium: return L10n.string("Review")
        case .high: return L10n.string("High risk")
        }
    }
}

/// An inline, non-blocking tool approval prompt received from `pi --mode rpc`.
struct PiPermissionApprovalRequest: Identifiable, Equatable, Sendable {
    var id: String
    var toolCallId: String
    var toolName: String
    var args: JSONValue
    var summary: String
    var risk: PiPermissionRisk
    var mode: PiPermissionMode
    var suggestedRule: String?
    var isSubagent: Bool
    var sourceSessionId: String?
    var receivedAt: Date

    init(
        id: String,
        toolCallId: String,
        toolName: String,
        args: JSONValue,
        summary: String,
        risk: PiPermissionRisk,
        mode: PiPermissionMode,
        suggestedRule: String? = nil,
        isSubagent: Bool = false,
        sourceSessionId: String? = nil,
        receivedAt: Date = Date()
    ) {
        self.id = id
        self.toolCallId = toolCallId
        self.toolName = toolName
        self.args = args
        self.summary = summary
        self.risk = risk
        self.mode = mode
        self.suggestedRule = suggestedRule
        self.isSubagent = isSubagent
        self.sourceSessionId = sourceSessionId
        self.receivedAt = receivedAt
    }

    init?(json: JSONValue) {
        guard let id = json.string("id"), !id.isEmpty else { return nil }
        self.id = id
        self.toolCallId = json.string("toolCallId") ?? ""
        self.toolName = json.string("toolName") ?? "tool"
        self.args = json["args"] ?? .null
        let rawSummary = json.string("summary")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.summary = rawSummary.isEmpty ? self.toolName : rawSummary
        self.risk = PiPermissionRisk(wireValue: json.string("risk"))
        self.mode = json.string("mode").flatMap(PiPermissionMode.init(wireValue:)) ?? .default
        let rule = json.string("suggestedRule")?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.suggestedRule = (rule?.isEmpty == false) ? rule : nil
        self.isSubagent = json.bool("isSubagent") ?? false
        let source = json.string("sourceSessionId")?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.sourceSessionId = (source?.isEmpty == false) ? source : nil
        self.receivedAt = Date()
    }

    /// Compact single-line target preview (command or file path) for quick inspection.
    var primaryDetail: String? {
        if let command = args.string("command") ?? args.string("cmd"), !command.isEmpty {
            return command.oneLinePreview(limit: 180)
        }
        if let path = args.string("path") ?? args.string("file_path") ?? args.string("filePath"), !path.isEmpty {
            return path
        }
        if let url = args.string("url"), !url.isEmpty {
            return url
        }
        return nil
    }

    var formattedArgumentsJSON: String? {
        guard !args.isNull else { return nil }
        let pretty = args.prettyDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pretty.isEmpty, pretty != "{}", pretty != "null" else { return nil }
        return pretty
    }
}

/// 4-way owner decision returned to `pi --mode rpc` via `permission_response`.
enum PiPermissionDecision: Equatable, Sendable {
    case allowOnce
    case allowSession
    case allowAlways(rule: String?)
    case reject(reason: String?)

    func responseJSON(requestId: String) -> JSONValue {
        var object: [String: JSONValue] = [
            "type": .string("permission_response"),
            "id": .string(requestId)
        ]
        switch self {
        case .allowOnce:
            object["decision"] = .string("allow_once")
        case .allowSession:
            object["decision"] = .string("allow_session")
        case .allowAlways(let rule):
            object["decision"] = .string("allow_always")
            if let rule = rule?.trimmingCharacters(in: .whitespacesAndNewlines), !rule.isEmpty {
                object["rule"] = .string(rule)
            }
        case .reject(let reason):
            object["decision"] = .string("reject")
            if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                object["reason"] = .string(reason)
            }
        }
        return .object(object)
    }
}
