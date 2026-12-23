//
//  RemoteTranscriptTurns.swift
//  PieCore
//
//  Turn-centric process grouping, whole-turn pre-answer folding, inline `<think>`
//  extraction, and dynamic focus headline synthesis for remote transcripts —
//  matching desktop Pie's `ConversationTurnModel`, `TranscriptRows`,
//  `TranscriptWebPayload.extractFoldedTurnWorks`, and `ProcessFocusNarrator`.
//

import Foundation

/// Controls how model thinking traces appear in remote conversation views
/// (parity with desktop `PreferencesStore.ThinkingDisplayMode`).
public enum RemoteThinkingDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Hide pure-thinking process blocks (tool-call groups remain folded).
    case hidden
    /// Fold each completed turn's pre-answer reasoning, tools, and mid-turn
    /// commentary into a single compact summary row above the final reply (default).
    case summary
    /// Keep process groups containing thinking traces expanded by default.
    case expanded

    public var id: String { rawValue }
}

/// Visual header presentation matching desktop `WebActivityGroupPayload.headerStyle`.
public enum RemoteProcessHeaderStyle: String, Equatable, Sendable {
    /// Compact inline tool/thinking activity header (live turns, single non-thinking
    /// tool call, or `expanded` mode).
    case activityGroup
    /// Minimalist whole-turn summary row (`Thought for Xs ›`, `Worked for Xs ›`,
    /// `Worked · N steps ›`) folding everything before a completed turn's final reply.
    case turnSummary
}

/// High-level family classification for a tool call inside a folded process group.
public enum RemoteToolFamily: String, CaseIterable, Equatable, Hashable, Sendable {
    case read
    case search
    case edit
    case command
    case script
    case web
    case todo
    case mcp
    case subagent
    case other

    public static func classify(toolName: String) -> RemoteToolFamily {
        let lower = toolName.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lower.isEmpty { return .other }
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp:") {
            return .mcp
        }
        if lower.contains("agent") || lower == "spawn_agent" || lower == "wait_agent" || lower == "send_message" || lower == "followup_task" {
            return .subagent
        }
        if lower == "codemode" || lower == "fabric_exec" || lower == "eval" || lower == "run_js" {
            return .script
        }
        switch lower {
        case "read":
            return .read
        case "grep", "glob", "find", "ls", "search", "ripgrep", "tool_search":
            return .search
        case "edit", "hashline_edit", "multiedit", "write", "patch", "apply_patch":
            return .edit
        case "bash", "powershell", "shell", "terminal":
            return .command
        case "web_search", "websearch", "web_extract", "webfetch", "fetch":
            return .web
        case "todo", "todoread", "todowrite", "todo_write", "task_list":
            return .todo
        default:
            if lower.hasPrefix("browser_") {
                return .web
            }
            return .other
        }
    }
}

/// Extracts inline `<think>...</think>` / `<thinking>...</thinking>` blocks
/// emitted inside plain assistant text streams (e.g., DeepSeek / Qwen / custom
/// gateways), including streaming unclosed `<think>` blocks, while leaving
/// fenced code blocks untouched.
public enum RemoteThinkingExtractor {
    public struct Extraction: Equatable, Sendable {
        public var thinking: String
        public var visibleText: String
        public var hasUnclosedThinking: Bool
    }

    public static func extract(from rawText: String) -> Extraction {
        guard !rawText.isEmpty else {
            return Extraction(thinking: "", visibleText: "", hasUnclosedThinking: false)
        }
        guard rawText.range(of: "<think", options: .caseInsensitive) != nil else {
            return Extraction(thinking: "", visibleText: rawText, hasUnclosedThinking: false)
        }

        var thinkingChunks: [String] = []
        var visibleOut = ""
        var currentThink = ""
        var insideThink = false
        var activeCloseTag = "</think>"
        var insideFence = false
        var fenceMarker = ""

        let lines = rawText.split(separator: "\n", omittingEmptySubsequences: false)
        for (lineIndex, rawLine) in lines.enumerated() {
            let line = String(rawLine)
            let isLastLine = lineIndex == lines.count - 1
            let suffix = isLastLine ? "" : "\n"
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if !insideThink {
                if !insideFence {
                    if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                        let ch = trimmed.first!
                        let count = trimmed.prefix(while: { $0 == ch }).count
                        if count >= 3 {
                            insideFence = true
                            fenceMarker = String(repeating: ch, count: count)
                            visibleOut += line + suffix
                            continue
                        }
                    }
                } else {
                    if trimmed.hasPrefix(fenceMarker),
                       trimmed.dropFirst(fenceMarker.count).trimmingCharacters(in: .whitespaces).isEmpty {
                        insideFence = false
                        fenceMarker = ""
                    }
                    visibleOut += line + suffix
                    continue
                }
            }

            var cursor = line.startIndex
            while cursor < line.endIndex {
                if !insideThink {
                    if let (openRange, closeTag) = findNextOpenTag(in: line, from: cursor) {
                        visibleOut += String(line[cursor..<openRange.lowerBound])
                        insideThink = true
                        activeCloseTag = closeTag
                        cursor = openRange.upperBound
                    } else {
                        visibleOut += String(line[cursor...])
                        cursor = line.endIndex
                    }
                } else {
                    if let closeRange = line.range(of: activeCloseTag, options: .caseInsensitive, range: cursor..<line.endIndex) {
                        currentThink += String(line[cursor..<closeRange.lowerBound])
                        let trimmedThink = currentThink.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmedThink.isEmpty {
                            thinkingChunks.append(trimmedThink)
                        }
                        currentThink = ""
                        insideThink = false
                        cursor = closeRange.upperBound
                    } else {
                        currentThink += String(line[cursor...])
                        cursor = line.endIndex
                    }
                }
            }

            if !isLastLine {
                if insideThink {
                    currentThink += "\n"
                } else {
                    visibleOut += "\n"
                }
            }
        }

        var hasUnclosed = false
        if insideThink {
            hasUnclosed = true
            let trimmedThink = currentThink.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedThink.isEmpty {
                thinkingChunks.append(trimmedThink)
            }
        }

        let cleanVisible = visibleOut.trimmingCharacters(in: .whitespacesAndNewlines)
        return Extraction(
            thinking: thinkingChunks.joined(separator: "\n\n"),
            visibleText: cleanVisible,
            hasUnclosedThinking: hasUnclosed
        )
    }

    private static func findNextOpenTag(in line: String, from start: String.Index) -> (Range<String.Index>, String)? {
        let candidates: [(open: String, close: String)] = [
            ("<think>", "</think>"),
            ("<thinking>", "</thinking>"),
        ]
        var best: (Range<String.Index>, String)?
        for item in candidates {
            if let range = line.range(of: item.open, options: .caseInsensitive, range: start..<line.endIndex) {
                if best == nil || range.lowerBound < best!.0.lowerBound {
                    best = (range, item.close)
                }
            }
        }
        return best
    }
}

/// Extracts concise, context-aware focus headlines from reasoning traces
/// (parity with desktop `ThinkingHeadlineExtractor`).
public enum RemoteThinkingHeadlineExtractor {
    private static let genericHeadings: Set<String> = [
        "plan", "planning", "thinking", "thought", "thoughts", "summary",
        "analysis", "reasoning", "notes", "note", "approach", "steps", "step",
        "step 1", "step 2", "step 3", "overview", "context", "goal",
        "计划", "思考", "分析", "总结", "思路", "步骤", "概述",
    ]

    public static func latestFocus(in text: String, maxLength: Int = 64) -> String? {
        guard !text.isEmpty else { return nil }
        let window: Substring
        if text.utf8.count > 8_192 {
            let start = text.utf8.index(text.utf8.endIndex, offsetBy: -8_192)
            if let nl = text[start...].firstIndex(of: "\n") {
                window = text[text.index(after: nl)...]
            } else {
                window = text[start...]
            }
        } else {
            window = text[...]
        }
        let lines = window.split(separator: "\n", omittingEmptySubsequences: false).map {
            $0.last == "\r" ? String($0.dropLast()) : String($0)
        }

        for line in lines.reversed() {
            if let heading = parseExplicitHeading(from: line), !isGenericHeading(heading) {
                return clamp(heading, maxLength: maxLength)
            }
        }
        return fallbackClause(from: lines, preferLatest: true, maxLength: maxLength)
    }

    public static func settledFocus(in thinkingTexts: [String], maxLength: Int = 64) -> String? {
        let nonEmpty = thinkingTexts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        for text in nonEmpty {
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
            for raw in lines {
                if let heading = parseExplicitHeading(from: String(raw)), !isGenericHeading(heading) {
                    return clamp(heading, maxLength: maxLength)
                }
            }
        }

        if let first = nonEmpty.first {
            let lines = first.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
            return fallbackClause(from: lines, preferLatest: false, maxLength: maxLength)
        }
        return nil
    }

    public static func parseExplicitHeading(from rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        if trimmed.hasPrefix("#") {
            var rest = Substring(trimmed)
            var hashes = 0
            while rest.first == "#" {
                hashes += 1
                rest = rest.dropFirst()
            }
            if hashes <= 4, rest.first == " " || rest.first == "\t" {
                let cleaned = cleanDecorators(String(rest))
                if cleaned.count >= 4 { return cleaned }
            }
        }

        if (trimmed.hasPrefix("**") && trimmed.hasSuffix("**") && trimmed.count > 6)
            || (trimmed.hasPrefix("__") && trimmed.hasSuffix("__") && trimmed.count > 6) {
            let inner = String(trimmed.dropFirst(2).dropLast(2))
            if !inner.contains("**") && !inner.contains("__") {
                let cleaned = cleanDecorators(inner)
                if cleaned.count >= 4 { return cleaned }
            }
        }

        return nil
    }

    private static func fallbackClause(from lines: [String], preferLatest: Bool, maxLength: Int) -> String? {
        let candidates = preferLatest ? Array(lines.reversed()) : lines
        var insideFence = false
        for raw in candidates {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") {
                insideFence.toggle()
                continue
            }
            if insideFence || trimmed.isEmpty { continue }
            if trimmed.hasPrefix("{") || trimmed.hasPrefix("[") || trimmed.hasPrefix("<") { continue }
            let cleaned = cleanDecorators(trimmed)
            guard cleaned.count >= 4 else { continue }
            if isGenericHeading(cleaned) { continue }
            return clamp(cleaned, maxLength: maxLength)
        }
        return nil
    }

    private static func cleanDecorators(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("- ") || s.hasPrefix("* ") || s.hasPrefix("• ") {
            s = String(s.dropFirst(2)).trimmingCharacters(in: .whitespaces)
        }
        s = s.replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ":-–—：")))
        return s
    }

    private static func isGenericHeading(_ heading: String) -> Bool {
        genericHeadings.contains(heading.lowercased())
    }

    private static func clamp(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let idx = text.index(text.startIndex, offsetBy: max(1, maxLength - 1))
        return String(text[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
    }
}

/// One chronological step inside a folded `RemoteProcessGroup`.
public enum RemoteProcessStep: Identifiable, Equatable, Sendable {
    case thinking(id: String, text: String, isStreaming: Bool)
    case toolCall(RemoteToolCallRecord)
    /// Mid-turn assistant narration emitted before subsequent tool calls
    /// (folded chronologically inside a settled turn's `.turnSummary` group).
    case commentary(id: String, text: String)

    public var id: String {
        switch self {
        case .thinking(let id, _, _): return id
        case .toolCall(let call): return "tool-\(call.id)"
        case .commentary(let id, _): return "note-\(id)"
        }
    }

    public var isThinking: Bool {
        if case .thinking = self { return true }
        return false
    }
}

/// A contiguous run of reasoning traces, tool calls, and (when turn-folded)
/// mid-turn commentary collapsed cleanly above the assistant's reply.
public struct RemoteProcessGroup: Identifiable, Equatable, Sendable {
    public var id: String
    public var steps: [RemoteProcessStep]
    public var isLive: Bool
    public var headerStyle: RemoteProcessHeaderStyle
    public var startedAt: Date?
    public var durationSeconds: TimeInterval?

    public init(
        id: String,
        steps: [RemoteProcessStep],
        isLive: Bool,
        headerStyle: RemoteProcessHeaderStyle = .activityGroup,
        startedAt: Date? = nil,
        durationSeconds: TimeInterval? = nil
    ) {
        self.id = id
        self.steps = steps
        self.isLive = isLive
        self.headerStyle = headerStyle
        self.startedAt = startedAt
        self.durationSeconds = durationSeconds
    }

    public var isThinkingOnly: Bool {
        !steps.isEmpty && steps.allSatisfy(\.isThinking)
    }

    public var hasThinking: Bool {
        steps.contains(where: \.isThinking)
    }

    /// Count of non-thinking actions (tool calls + mid-turn commentary notes),
    /// matching desktop `buildFoldedTurnWorkRow`'s `actionCount`.
    public var actionCount: Int {
        steps.reduce(0) { acc, step in
            switch step {
            case .thinking: return acc
            case .toolCall, .commentary: return acc + 1
            }
        }
    }

    public var thinkingTexts: [String] {
        steps.compactMap { step in
            if case .thinking(_, let text, _) = step, !text.isEmpty {
                return text
            }
            return nil
        }
    }

    public var toolCalls: [RemoteToolCallRecord] {
        steps.compactMap { step in
            if case .toolCall(let call) = step {
                return call
            }
            return nil
        }
    }

    public var singleDirectToolCall: RemoteToolCallRecord? {
        guard headerStyle == .activityGroup,
              steps.count == 1,
              case .toolCall(let call) = steps[0] else {
            return nil
        }
        return call
    }

    public var singleDirectThinkingText: String? {
        guard steps.count == 1,
              case .thinking(_, let text, _) = steps[0] else {
            return nil
        }
        return text
    }

    public var runningToolCall: RemoteToolCallRecord? {
        toolCalls.last(where: { $0.status == .running })
    }

    public var failedToolCount: Int {
        toolCalls.filter { $0.status == .failed }.count
    }

    public var toolFamilyCounts: [(family: RemoteToolFamily, count: Int)] {
        var counts: [RemoteToolFamily: Int] = [:]
        var order: [RemoteToolFamily] = []
        for call in toolCalls {
            let fam = RemoteToolFamily.classify(toolName: call.name)
            if counts[fam] == nil {
                order.append(fam)
            }
            counts[fam, default: 0] += 1
        }
        return order.map { ($0, counts[$0] ?? 0) }
    }

    /// Context-aware focus headline extracted from the group's reasoning traces.
    public var focusHeadline: String? {
        if isLive, let latest = thinkingTexts.last {
            return RemoteThinkingHeadlineExtractor.latestFocus(in: latest)
        }
        return RemoteThinkingHeadlineExtractor.settledFocus(in: thinkingTexts)
    }

    /// Compact trailing excerpt for live streaming thinking previews.
    public var liveThinkingPreview: String? {
        guard let latest = thinkingTexts.last?.trimmingCharacters(in: .whitespacesAndNewlines),
              !latest.isEmpty else {
            return nil
        }
        let lines = latest
            .replacingOccurrences(of: "\r\n", with: "\n")
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return nil }
        return lines.suffix(3).joined(separator: "\n")
    }
}

/// One top-level presentation block in a remote conversation transcript.
public enum RemoteTranscriptSegment: Identifiable, Equatable, Sendable {
    case userMessage(RemoteTranscriptMessage)
    case systemNotice(RemoteTranscriptMessage)
    case processGroup(RemoteProcessGroup)
    case assistantProse(id: String, text: String, isStreaming: Bool, isError: Bool)

    public var id: String {
        switch self {
        case .userMessage(let msg): return "user-\(msg.id)"
        case .systemNotice(let msg): return "sys-\(msg.id)"
        case .processGroup(let group): return group.id
        case .assistantProse(let id, _, _, _): return "prose-\(id)"
        }
    }
}

/// Pure projection turning flat `[RemoteTranscriptMessage]` into Turn-folded
/// `[RemoteTranscriptSegment]` arrays matching desktop Pie's folding rules:
/// 1. Preserves true chronological order within each assistant message:
///    `thinking` → `visible text` → `tool calls`.
/// 2. Merges consecutive `thinking` + `toolCall` steps into compact `.activityGroup` runs.
/// 3. In `.summary` mode, once a turn settles with a final visible reply (and no errors),
///    folds ALL pre-answer work (reasoning, tool calls, and mid-turn commentary) into a
///    single minimalist `.turnSummary` row right above the final reply.
public enum RemoteTranscriptTurnBuilder {
    public static func buildSegments(
        from messages: [RemoteTranscriptMessage],
        isSessionStreaming: Bool,
        thinkingDisplayMode: RemoteThinkingDisplayMode = .summary
    ) -> [RemoteTranscriptSegment] {
        guard !messages.isEmpty else { return [] }

        // Partition into user-prompt turns (mirroring `ConversationTurnBuilder.buildTurns`).
        struct RawTurn {
            var prompt: RemoteTranscriptMessage?
            var body: [RemoteTranscriptMessage]
        }

        var rawTurns: [RawTurn] = []
        var currentPrompt: RemoteTranscriptMessage?
        var currentBody: [RemoteTranscriptMessage] = []

        func flushTurn() {
            guard currentPrompt != nil || !currentBody.isEmpty else { return }
            rawTurns.append(RawTurn(prompt: currentPrompt, body: currentBody))
            currentPrompt = nil
            currentBody = []
        }

        for msg in messages {
            if msg.role == .user {
                flushTurn()
                currentPrompt = msg
            } else {
                currentBody.append(msg)
            }
        }
        flushTurn()

        var out: [RemoteTranscriptSegment] = []
        let lastTurnIndex = rawTurns.count - 1

        for (turnIndex, turn) in rawTurns.enumerated() {
            if let prompt = turn.prompt {
                out.append(.userMessage(prompt))
            }
            let isLastTurn = turnIndex == lastTurnIndex
            let turnHasStreaming = turn.body.contains { msg in
                msg.isStreaming || msg.toolCalls.contains(where: { $0.status == .running })
            }
            let isTurnLive = isLastTurn && (isSessionStreaming || turnHasStreaming)

            let turnSegments = buildTurnSegments(
                turnID: turn.prompt?.id ?? turn.body.first?.id ?? "turn-\(turnIndex)",
                prompt: turn.prompt,
                body: turn.body,
                isTurnLive: isTurnLive,
                thinkingDisplayMode: thinkingDisplayMode
            )
            out.append(contentsOf: turnSegments)
        }

        return out
    }

    private struct TimedSegment {
        var segment: RemoteTranscriptSegment
        var startedAt: Date?
        var completedAt: Date?
    }

    private static func buildTurnSegments(
        turnID: String,
        prompt: RemoteTranscriptMessage?,
        body: [RemoteTranscriptMessage],
        isTurnLive: Bool,
        thinkingDisplayMode: RemoteThinkingDisplayMode
    ) -> [RemoteTranscriptSegment] {
        guard !body.isEmpty else { return [] }

        var timedSegments: [TimedSegment] = []

        var pendingGroupID: String?
        var pendingSteps: [RemoteProcessStep] = []
        var pendingStartedAt: Date?
        var pendingCompletedAt: Date?
        var pendingHasRunningStep = false

        func flushPendingGroup(isLiveTail: Bool) {
            guard !pendingSteps.isEmpty else {
                pendingGroupID = nil
                pendingStartedAt = nil
                pendingCompletedAt = nil
                pendingHasRunningStep = false
                return
            }

            let filteredSteps: [RemoteProcessStep]
            if thinkingDisplayMode == .hidden {
                filteredSteps = pendingSteps.filter { !$0.isThinking }
            } else {
                filteredSteps = pendingSteps
            }

            if !filteredSteps.isEmpty {
                let groupID = pendingGroupID ?? "proc-\(filteredSteps[0].id)"
                let live = isLiveTail && (isTurnLive || pendingHasRunningStep)
                let duration = computeDuration(
                    steps: filteredSteps,
                    startedAt: pendingStartedAt,
                    completedAt: pendingCompletedAt,
                    isLive: live
                )
                timedSegments.append(
                    TimedSegment(
                        segment: .processGroup(
                            RemoteProcessGroup(
                                id: groupID,
                                steps: filteredSteps,
                                isLive: live,
                                headerStyle: .activityGroup,
                                startedAt: pendingStartedAt,
                                durationSeconds: duration
                            )
                        ),
                        startedAt: pendingStartedAt,
                        completedAt: pendingCompletedAt
                    )
                )
            }

            pendingGroupID = nil
            pendingSteps.removeAll(keepingCapacity: true)
            pendingStartedAt = nil
            pendingCompletedAt = nil
            pendingHasRunningStep = false
        }

        func recordTiming(started: Date, completed: Date?) {
            if pendingStartedAt == nil {
                pendingStartedAt = started
            }
            if let completed {
                pendingCompletedAt = pendingCompletedAt.map { max($0, completed) } ?? completed
            }
        }

        for (index, message) in body.enumerated() {
            let isLastInTurn = index == body.count - 1

            switch message.role {
            case .system:
                flushPendingGroup(isLiveTail: false)
                timedSegments.append(
                    TimedSegment(
                        segment: .systemNotice(message),
                        startedAt: message.timestamp,
                        completedAt: message.completedAt
                    )
                )

            case .user:
                flushPendingGroup(isLiveTail: false)
                timedSegments.append(
                    TimedSegment(
                        segment: .userMessage(message),
                        startedAt: message.timestamp,
                        completedAt: message.completedAt
                    )
                )

            case .assistant:
                let extracted = RemoteThinkingExtractor.extract(from: message.text)
                let combinedThinking: String = {
                    let a = message.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
                    let b = extracted.thinking.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !a.isEmpty && !b.isEmpty { return "\(a)\n\n\(b)" }
                    return a.isEmpty ? b : a
                }()
                let visibleText = extracted.visibleText
                let hasVisibleText = !visibleText.isEmpty

                // Chronological order inside an assistant message:
                // 1. Thinking (always precedes prose & tool calls)
                if !combinedThinking.isEmpty {
                    if pendingGroupID == nil {
                        pendingGroupID = "proc-\(message.id)"
                    }
                    let thinkingStreaming = message.isStreaming && (!hasVisibleText || extracted.hasUnclosedThinking)
                    pendingSteps.append(
                        .thinking(
                            id: "think-\(message.id)",
                            text: combinedThinking,
                            isStreaming: thinkingStreaming
                        )
                    )
                    recordTiming(started: message.timestamp, completed: message.completedAt)
                    if thinkingStreaming {
                        pendingHasRunningStep = true
                    }
                }

                // 2. Visible text / error prose (emitted BEFORE this message's tool calls
                //    so commentary like "Running pre-commit hook..." stays in true order!)
                if hasVisibleText || message.isError {
                    flushPendingGroup(isLiveTail: false)
                    timedSegments.append(
                        TimedSegment(
                            segment: .assistantProse(
                                id: message.id,
                                text: visibleText,
                                isStreaming: message.isStreaming,
                                isError: message.isError
                            ),
                            startedAt: message.timestamp,
                            completedAt: message.completedAt
                        )
                    )
                }

                // 3. Tool calls emitted after thinking (and after any pre-tool commentary)
                if !message.toolCalls.isEmpty {
                    if pendingGroupID == nil {
                        pendingGroupID = "proc-\(message.id)-tools"
                    }
                    for call in message.toolCalls {
                        pendingSteps.append(.toolCall(call))
                        if call.status == .running {
                            pendingHasRunningStep = true
                        }
                    }
                    recordTiming(started: message.timestamp, completed: message.completedAt)
                } else if !hasVisibleText && !message.isError && combinedThinking.isEmpty && isLastInTurn && message.isStreaming {
                    flushPendingGroup(isLiveTail: true)
                    timedSegments.append(
                        TimedSegment(
                            segment: .assistantProse(
                                id: message.id,
                                text: "",
                                isStreaming: true,
                                isError: false
                            ),
                            startedAt: message.timestamp,
                            completedAt: nil
                        )
                    )
                }
            }
        }

        flushPendingGroup(isLiveTail: true)

        // Whole-turn pre-answer fold (desktop parity with `extractFoldedTurnWorks`):
        // In `.summary` mode, once a turn has settled with a final visible reply (no trailing
        // process activity and no errors), fold all preceding reasoning, tools, and mid-turn
        // commentary into a single minimalist `.turnSummary` row above the final answer.
        guard thinkingDisplayMode == .summary, !isTurnLive, timedSegments.count >= 2 else {
            return timedSegments.map(\.segment)
        }

        return foldCompletedTurn(
            turnID: turnID,
            prompt: prompt,
            timedSegments: timedSegments
        )
    }

    private static func foldCompletedTurn(
        turnID: String,
        prompt: RemoteTranscriptMessage?,
        timedSegments: [TimedSegment]
    ) -> [RemoteTranscriptSegment] {
        // Locate the trailing visible, non-error final reply with no subsequent process group.
        guard let anchorIndex = timedSegments.lastIndex(where: { item in
            if case .assistantProse(_, let text, let isStreaming, let isError) = item.segment {
                return !isStreaming && !isError && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
            return false
        }), anchorIndex > 0 else {
            return timedSegments.map(\.segment)
        }

        let hasTrailingProcess = timedSegments[(anchorIndex + 1)...].contains { item in
            if case .processGroup = item.segment { return true }
            return false
        }
        guard !hasTrailingProcess else {
            return timedSegments.map(\.segment)
        }

        // Walk backward from the final answer collecting foldable pre-answer work,
        // stopping before system notices or error messages.
        var foldStart = anchorIndex
        while foldStart > 0 {
            let candidate = timedSegments[foldStart - 1].segment
            switch candidate {
            case .processGroup(let group):
                if group.isLive { break }
                foldStart -= 1
                continue
            case .assistantProse(_, _, let isStreaming, let isError):
                if isStreaming || isError { break }
                foldStart -= 1
                continue
            case .systemNotice, .userMessage:
                break
            }
            break
        }

        let slice = timedSegments[foldStart..<anchorIndex]
        guard !slice.isEmpty else {
            return timedSegments.map(\.segment)
        }

        var mergedSteps: [RemoteProcessStep] = []
        var hasProcessGroup = false
        var hasThinking = false
        var meaningfulSegments = 0
        var timestamps: [Date] = []

        for item in slice {
            if let s = item.startedAt { timestamps.append(s) }
            if let e = item.completedAt { timestamps.append(e) }
            switch item.segment {
            case .processGroup(let group):
                hasProcessGroup = true
                meaningfulSegments += 1
                if group.hasThinking { hasThinking = true }
                mergedSteps.append(contentsOf: group.steps)
            case .assistantProse(let id, let text, _, _):
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    meaningfulSegments += 1
                    mergedSteps.append(.commentary(id: id, text: trimmed))
                }
            case .systemNotice, .userMessage:
                break
            }
        }

        // Match desktop `extractFoldedTurnWorks`:
        // Keep a single non-thinking tool call as its direct 1-line `.activityGroup` row;
        // fold into `.turnSummary` whenever there is thinking OR multi-step work (>= 2 segments or >= 2 steps).
        guard hasProcessGroup, !mergedSteps.isEmpty,
              hasThinking || meaningfulSegments >= 2 || mergedSteps.count >= 2 else {
            return timedSegments.map(\.segment)
        }

        if let anchorEnd = timedSegments[anchorIndex].completedAt ?? timedSegments[anchorIndex].startedAt {
            timestamps.append(anchorEnd)
        }
        var duration: TimeInterval?
        if let minT = timestamps.min(), let maxT = timestamps.max(), maxT.timeIntervalSince(minT) >= 0.5 {
            duration = maxT.timeIntervalSince(minT)
        } else if let promptTime = prompt?.timestamp,
                  let endTime = timedSegments[anchorIndex].completedAt ?? timedSegments[anchorIndex].startedAt ?? timestamps.max() {
            let delta = endTime.timeIntervalSince(promptTime)
            if delta >= 0.5 && delta < 86_400 {
                duration = delta
            }
        }
        if duration == nil {
            let summedToolMs = mergedSteps.reduce(0.0) { acc, step in
                if case .toolCall(let call) = step, let ms = call.durationMs, ms > 0 {
                    return acc + ms
                }
                return acc
            }
            if summedToolMs >= 500 {
                duration = summedToolMs / 1000.0
            }
        }

        let folded = RemoteProcessGroup(
            id: "turn-work-\(turnID)",
            steps: mergedSteps,
            isLive: false,
            headerStyle: .turnSummary,
            startedAt: timestamps.min(),
            durationSeconds: duration
        )

        var result: [RemoteTranscriptSegment] = []
        result.append(contentsOf: timedSegments[..<foldStart].map(\.segment))
        result.append(.processGroup(folded))
        result.append(contentsOf: timedSegments[anchorIndex...].map(\.segment))
        return result
    }

    private static func computeDuration(
        steps: [RemoteProcessStep],
        startedAt: Date?,
        completedAt: Date?,
        isLive: Bool
    ) -> TimeInterval? {
        guard !isLive else { return nil }
        if let start = startedAt, let end = completedAt {
            let delta = end.timeIntervalSince(start)
            if delta >= 0.5 {
                return delta
            }
        }
        let totalToolMs = steps.reduce(0.0) { acc, step in
            if case .toolCall(let call) = step, let ms = call.durationMs, ms > 0 {
                return acc + ms
            }
            return acc
        }
        if totalToolMs >= 500 {
            return totalToolMs / 1000.0
        }
        return nil
    }
}
