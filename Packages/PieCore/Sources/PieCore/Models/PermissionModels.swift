//
//  PermissionModels.swift
//  PiCode
//
//  Models for Stage 7 interactive tool permission modes, declarative rules,
//  and online tool approval requests over `pi --mode rpc`.
//

import Foundation

/// Interactive tool permission mode matching `pi_permissions::OwnerPermissionMode`.
public enum PiPermissionMode: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case plan = "plan"
    case `default` = "default"
    case acceptEdits = "accept-edits"
    case auto = "auto"
    case dontAsk = "dont-ask"
    case bypass = "bypass"

    public var id: String { rawValue }

    /// Parses canonical kebab-case as well as camelCase / snake_case aliases accepted by `pi-rs`.
    public init?(wireValue: String) {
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

    public var nextCycledMode: PiPermissionMode {
        let all = Self.allCases
        guard let index = all.firstIndex(of: self) else { return .default }
        return all[(index + 1) % all.count]
    }

    public var shortLabel: String {
        switch self {
        case .plan: return PieCoreL10n.string("Plan")
        case .default: return PieCoreL10n.string("Ask")
        case .acceptEdits: return PieCoreL10n.string("Accept Edits")
        case .auto: return PieCoreL10n.string("Auto")
        case .dontAsk: return PieCoreL10n.string("Don't Ask")
        case .bypass: return PieCoreL10n.string("Bypass")
        }
    }

    public var title: String {
        switch self {
        case .plan: return PieCoreL10n.string("Plan Mode")
        case .default: return PieCoreL10n.string("Default (Ask)")
        case .acceptEdits: return PieCoreL10n.string("Accept Edits")
        case .auto: return PieCoreL10n.string("Auto")
        case .dontAsk: return PieCoreL10n.string("Don't Ask")
        case .bypass: return PieCoreL10n.string("Bypass Permissions")
        }
    }

    public var summary: String {
        switch self {
        case .plan:
            return PieCoreL10n.string("Read-only analysis and planning. All file writes and mutating shell commands are blocked.")
        case .default:
            return PieCoreL10n.string("Allow read-only operations automatically and ask before file edits, shell writes, or external tools.")
        case .acceptEdits:
            return PieCoreL10n.string("Auto-approve local file edits while still asking before non-readonly shell or external calls.")
        case .auto:
            return PieCoreL10n.string("Auto-approve routine development work while enforcing declarative rules and high-risk guardrails.")
        case .dontAsk:
            return PieCoreL10n.string("Fail closed without prompting. Only read-only tools and explicit allow rules may execute.")
        case .bypass:
            return PieCoreL10n.string("Skip approval prompts for local work while still enforcing explicit deny rules.")
        }
    }

    public var systemImage: String {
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
public enum PiPermissionRuleBucket: String, CaseIterable, Identifiable, Codable, Hashable, Sendable {
    case deny
    case ask
    case allow

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .deny: return PieCoreL10n.string("Deny")
        case .ask: return PieCoreL10n.string("Ask")
        case .allow: return PieCoreL10n.string("Allow")
        }
    }

    public var detail: String {
        switch self {
        case .deny: return PieCoreL10n.string("Always block matching tool calls, even in Bypass mode.")
        case .ask: return PieCoreL10n.string("Always require explicit approval before executing matching tool calls.")
        case .allow: return PieCoreL10n.string("Automatically allow matching tool calls unless blocked by a deny rule.")
        }
    }
}

/// Snapshot of declarative permission rules (`deny > ask > allow`).
public struct PiPermissionRuleSet: Equatable, Codable, Hashable, Sendable {
    public var allow: [String] = []
    public var ask: [String] = []
    public var deny: [String] = []

    public init(allow: [String] = [], ask: [String] = [], deny: [String] = []) {
        self.allow = allow
        self.ask = ask
        self.deny = deny
    }

    public init(json: JSONValue?) {
        allow = json?.array("allow")?.compactMap(\.stringValue) ?? []
        ask = json?.array("ask")?.compactMap(\.stringValue) ?? []
        deny = json?.array("deny")?.compactMap(\.stringValue) ?? []
    }

    public func rules(in bucket: PiPermissionRuleBucket) -> [String] {
        switch bucket {
        case .allow: return allow
        case .ask: return ask
        case .deny: return deny
        }
    }

    @discardableResult
    public mutating func add(_ rule: String, to bucket: PiPermissionRuleBucket) -> Bool {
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
    public mutating func remove(_ rule: String, from bucket: PiPermissionRuleBucket) -> Bool {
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

    public var totalCount: Int {
        allow.count + ask.count + deny.count
    }

    public var isEmpty: Bool {
        totalCount == 0
    }
}

/// Risk tier attached to an interactive tool approval request.
public enum PiPermissionRisk: String, Equatable, Codable, Hashable, Sendable {
    case low
    case medium
    case high

    public init(wireValue: String?) {
        switch wireValue?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "high":
            self = .high
        case "low":
            self = .low
        default:
            self = .medium
        }
    }

    public var label: String {
        switch self {
        case .low: return PieCoreL10n.string("Low risk")
        case .medium: return PieCoreL10n.string("Review")
        case .high: return PieCoreL10n.string("High risk")
        }
    }
}

/// An inline, non-blocking tool approval prompt received from `pi --mode rpc`.
public struct PiPermissionApprovalRequest: Identifiable, Equatable, Sendable {
    public var id: String
    public var toolCallId: String
    public var toolName: String
    public var args: JSONValue
    public var summary: String
    public var risk: PiPermissionRisk
    public var mode: PiPermissionMode
    public var suggestedRule: String?
    public var isSubagent: Bool
    public var sourceSessionId: String?
    public var receivedAt: Date

    public init(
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

    public init?(json: JSONValue) {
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
    public var primaryDetail: String? {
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

    public var formattedArgumentsJSON: String? {
        guard !args.isNull else { return nil }
        let pretty = args.prettyDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !pretty.isEmpty, pretty != "{}", pretty != "null" else { return nil }
        return pretty
    }

    /// Structured, human-readable preview for shell commands and file edits so
    /// owners can approve/reject at a glance without inspecting raw JSON.
    public var inlinePreview: PiPermissionInlinePreview? {
        PiPermissionInlinePreview.make(toolName: toolName, args: args)
    }
}

/// One segment of a shell command preview annotated with risk highlighting.
public struct PiPermissionShellSegment: Equatable, Hashable, Sendable {
    public var text: String
    public var isRisky: Bool

    public init(text: String, isRisky: Bool) {
        self.text = text
        self.isRisky = isRisky
    }
}

/// One line in a compact inline file-diff preview inside `PermissionApprovalBanner`.
public struct PiPermissionDiffLine: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case context
        case removed
        case added
    }

    public var kind: Kind
    public var text: String

    public init(kind: Kind, text: String) {
        self.kind = kind
        self.text = text
    }
}

/// Human-friendly inline preview extracted from a tool approval request's arguments.
public enum PiPermissionInlinePreview: Equatable, Sendable {
    case shellCommand(command: String, segments: [PiPermissionShellSegment], hasRiskyMatch: Bool)
    case fileDiff(path: String, lines: [PiPermissionDiffLine], truncatedLineCount: Int)

    private static let maxPreviewDiffLines = 8

    public static func make(toolName: String, args: JSONValue) -> PiPermissionInlinePreview? {
        let normalized = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // 1. Shell / bash commands
        if normalized == "bash" || normalized == "shell" || normalized == "run_command"
            || normalized.hasSuffix("_bash") || normalized.hasSuffix("_shell") {
            if let raw = args.string("command") ?? args.string("cmd") {
                let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    let segments = highlightShellRiskSegments(in: trimmed)
                    let hasRisky = segments.contains(where: \.isRisky)
                    return .shellCommand(command: trimmed, segments: segments, hasRiskyMatch: hasRisky)
                }
            }
        }

        // 2. File edits (`edit`, `hashline_edit`, `write`)
        let path = args.string("path") ?? args.string("file_path") ?? args.string("filePath")
        if let path, !path.isEmpty {
            if let oldText = args.string("oldText") ?? args.string("old_string") ?? args.string("oldString"),
               let newText = args.string("newText") ?? args.string("new_string") ?? args.string("newString") {
                return makeTextReplacementPreview(path: path, oldText: oldText, newText: newText)
            }
            if let edits = args.array("edits"), !edits.isEmpty {
                return makeMultiEditPreview(path: path, edits: edits)
            }
            if normalized == "write" || normalized == "write_file" || normalized == "create_file",
               let content = args.string("content") {
                return makeWritePreview(path: path, content: content)
            }
        }

        return nil
    }

    /// Highlights high-risk shell subcommands/flags (force pushes, destructive `rm`,
    /// `git reset --hard`, `sudo`, piped remote execution, destructive SQL, etc.).
    public static func highlightShellRiskSegments(in command: String) -> [PiPermissionShellSegment] {
        guard !command.isEmpty else { return [] }
        let patterns: [String] = [
            #"\bsudo\b"#,
            #"\brm\s+-[A-Za-z]*[rf][A-Za-z]*(?:\s+-[A-Za-z]+)*"#,
            #"\bgit\s+push\b[^\n;&|]*(?:--force(?:-with-lease)?|\s-f\b)"#,
            #"\bgit\s+reset\s+--hard\b"#,
            #"\bgit\s+clean\s+-[A-Za-z]*f[A-Za-z]*"#,
            #"\bchmod\s+(?:-R\s+)?(?:777|a\+rwx)\b"#,
            #"\bdd\s+if="#,
            #"\bmkfs(?:\.[A-Za-z0-9]+)?\b"#,
            #"\b(?:curl|wget)\b[^\n|]*\|\s*(?:sh|bash|zsh)\b"#,
            #"(?:^|[;&|]\s*)(?:killall|pkill\s+-9|kill\s+-9)\b"#,
            #"\b(?:DROP\s+(?:TABLE|DATABASE)|TRUNCATE\s+TABLE|DELETE\s+FROM)\b"#
        ]

        let nsText = command as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var rawRanges: [NSRange] = []

        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
                continue
            }
            for match in regex.matches(in: command, options: [], range: fullRange) where match.range.length > 0 {
                rawRanges.append(match.range)
            }
        }

        guard !rawRanges.isEmpty else {
            return [PiPermissionShellSegment(text: command, isRisky: false)]
        }

        rawRanges.sort { lhs, rhs in
            if lhs.location != rhs.location { return lhs.location < rhs.location }
            return lhs.length > rhs.length
        }

        var merged: [NSRange] = []
        for range in rawRanges {
            if let last = merged.last, range.location <= NSMaxRange(last) {
                let end = max(NSMaxRange(last), NSMaxRange(range))
                merged[merged.count - 1] = NSRange(location: last.location, length: end - last.location)
            } else {
                merged.append(range)
            }
        }

        var segments: [PiPermissionShellSegment] = []
        var cursor = 0
        for range in merged {
            if range.location > cursor {
                let normal = nsText.substring(with: NSRange(location: cursor, length: range.location - cursor))
                if !normal.isEmpty {
                    segments.append(PiPermissionShellSegment(text: normal, isRisky: false))
                }
            }
            let risky = nsText.substring(with: range)
            if !risky.isEmpty {
                segments.append(PiPermissionShellSegment(text: risky, isRisky: true))
            }
            cursor = NSMaxRange(range)
        }
        if cursor < nsText.length {
            let tail = nsText.substring(from: cursor)
            if !tail.isEmpty {
                segments.append(PiPermissionShellSegment(text: tail, isRisky: false))
            }
        }
        return segments
    }

    private static func splitLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.components(separatedBy: "\n")
        if lines.last == "" && lines.count > 1 {
            lines.removeLast()
        }
        return lines
    }

    private static func makeTextReplacementPreview(
        path: String,
        oldText: String,
        newText: String
    ) -> PiPermissionInlinePreview {
        let oldLines = splitLines(oldText)
        let newLines = splitLines(newText)

        var commonPrefix = 0
        while commonPrefix < oldLines.count, commonPrefix < newLines.count,
              oldLines[commonPrefix] == newLines[commonPrefix] {
            commonPrefix += 1
        }
        var oldEnd = oldLines.count
        var newEnd = newLines.count
        while oldEnd > commonPrefix, newEnd > commonPrefix,
              oldLines[oldEnd - 1] == newLines[newEnd - 1] {
            oldEnd -= 1
            newEnd -= 1
        }

        var diffLines: [PiPermissionDiffLine] = []
        if commonPrefix > 0 {
            diffLines.append(.init(kind: .context, text: oldLines[commonPrefix - 1]))
        }
        for line in oldLines[commonPrefix..<oldEnd] {
            diffLines.append(.init(kind: .removed, text: line))
        }
        for line in newLines[commonPrefix..<newEnd] {
            diffLines.append(.init(kind: .added, text: line))
        }
        if oldEnd < oldLines.count {
            diffLines.append(.init(kind: .context, text: oldLines[oldEnd]))
        }

        return cappedDiffPreview(path: path, allLines: diffLines)
    }

    private static func makeMultiEditPreview(path: String, edits: [JSONValue]) -> PiPermissionInlinePreview? {
        var diffLines: [PiPermissionDiffLine] = []
        for edit in edits {
            if let oldText = edit.string("oldText") ?? edit.string("old_string"),
               let newText = edit.string("newText") ?? edit.string("new_string") {
                for line in splitLines(oldText) {
                    diffLines.append(.init(kind: .removed, text: line))
                }
                for line in splitLines(newText) {
                    diffLines.append(.init(kind: .added, text: line))
                }
            } else if let content = edit.string("content") ?? edit.string("newContent") ?? edit.string("text") {
                for line in splitLines(content) {
                    diffLines.append(.init(kind: .added, text: line))
                }
            } else if let lines = edit.array("lines") {
                for value in lines {
                    if let text = value.stringValue {
                        diffLines.append(.init(kind: .added, text: text))
                    }
                }
            }
        }
        guard !diffLines.isEmpty else { return nil }
        return cappedDiffPreview(path: path, allLines: diffLines)
    }

    private static func makeWritePreview(path: String, content: String) -> PiPermissionInlinePreview {
        let lines = splitLines(content).map { PiPermissionDiffLine(kind: .added, text: $0) }
        return cappedDiffPreview(path: path, allLines: lines)
    }

    private static func cappedDiffPreview(path: String, allLines: [PiPermissionDiffLine]) -> PiPermissionInlinePreview {
        if allLines.count <= maxPreviewDiffLines {
            return .fileDiff(path: path, lines: allLines, truncatedLineCount: 0)
        }
        let head = Array(allLines.prefix(maxPreviewDiffLines))
        return .fileDiff(path: path, lines: head, truncatedLineCount: allLines.count - head.count)
    }
}

/// 4-way owner decision returned to `pi --mode rpc` via `permission_response`.
public enum PiPermissionDecision: Equatable, Sendable {
    case allowOnce
    case allowSession
    case allowAlways(rule: String?)
    case reject(reason: String?)

    public func responseJSON(requestId: String) -> JSONValue {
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
