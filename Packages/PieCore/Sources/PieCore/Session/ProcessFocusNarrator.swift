//
//  ProcessFocusNarrator.swift
//  PiCode
//
//  Synthesizes dynamic, context-aware focus headlines for folded process groups
//  and thinking blocks:
//   - While a turn is actively running, dynamically tracks the current live
//     phase — either the latest heading/clause from streaming reasoning or the
//     currently executing tool + its concrete target (file, command, query,
//     subagent) — paired with a live ticking elapsed timer and subtle shimmer.
//   - Once settled, replaces static verb enumerations ("Read files, ran commands,
//     edited files, subagent, searched, ran scripts") with a semantic focus
//     title (reasoning heading or target-aware concise summary) and duration.
//

import Foundation

// MARK: - Dynamic Process Focus Model

public struct ProcessFocusSummary: Equatable, Sendable {
    public var title: String
    public var subtitle: String?
    public var iconName: String
    public var isActive: Bool
    public var liveStartDate: Date?
    public var settledDuration: TimeInterval?

    public init(
        title: String,
        subtitle: String? = nil,
        iconName: String,
        isActive: Bool,
        liveStartDate: Date? = nil,
        settledDuration: TimeInterval? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.iconName = iconName
        self.isActive = isActive
        self.liveStartDate = liveStartDate
        self.settledDuration = settledDuration
    }
}

// MARK: - Thinking Heading Extractor

public enum ThinkingHeadlineExtractor {
    private static let genericHeadings: Set<String> = [
        "plan", "planning", "thinking", "thought", "thoughts", "summary",
        "analysis", "reasoning", "notes", "note", "approach", "steps", "step",
        "step 1", "step 2", "step 3", "overview", "context", "goal",
        "计划", "思考", "分析", "总结", "思路", "步骤", "概述"
    ]

    /// Extracts the most recent meaningful focus heading from a streaming
    /// thinking trace so the live header updates dynamically as reasoning moves
    /// through phases (e.g. `**Diagnosing Liquid Glass contrast bug**`).
    public static func latestFocus(in text: String, maxLength: Int = 78) -> String? {
        guard !text.isEmpty else { return nil }
        // Scan only the trailing 12 KB window on long streaming traces (O(1) bounded work).
        let window: Substring
        if text.utf8.count > 12_288 {
            let rawStart = text.utf8.index(text.utf8.endIndex, offsetBy: -12_288)
            if let nl = text[rawStart...].firstIndex(of: "\n") {
                window = text[text.index(after: nl)...]
            } else {
                window = text[rawStart...]
            }
        } else {
            window = text[...]
        }
        let lines = window.split(separator: "\n", omittingEmptySubsequences: false)

        // 1. Prefer the latest explicit heading (`**...**` standalone line or `## ...`).
        for rawLine in lines.reversed() {
            let lineStr = rawLine.last == "\r" ? String(rawLine.dropLast()) : String(rawLine)
            if let heading = parseExplicitHeading(from: lineStr),
               !isGenericHeading(heading) {
                return clamp(heading, maxLength: maxLength)
            }
        }

        // 2. Fallback: extract a concise intent clause from the opening or latest line.
        let stringLines = lines.map { $0.last == "\r" ? String($0.dropLast()) : String($0) }
        return fallbackIntentClause(from: stringLines, preferLatest: true, maxLength: maxLength)
    }

    /// Extracts the best semantic summary title for a completed group's thinking items.
    public static func settledFocus(in items: [TranscriptItem], maxLength: Int = 72) -> String? {
        let nonEmpty = items
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !nonEmpty.isEmpty else { return nil }

        // Prefer explicit headings from the group's thoughts (first substantive heading
        // usually names the overall goal; fall back to latest if earlier ones were generic).
        var explicitHeadings: [String] = []
        for text in nonEmpty {
            let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
            for rawLine in lines {
                if let heading = parseExplicitHeading(from: String(rawLine)),
                   !isGenericHeading(heading) {
                    explicitHeadings.append(heading)
                }
            }
        }
        if let preferred = explicitHeadings.first {
            return clamp(preferred, maxLength: maxLength)
        }

        // For thinking-only blocks without explicit headings, fall back to a clean first clause
        // only when it reads like natural prose (not code or raw tool logs).
        if let firstText = nonEmpty.first {
            let lines = firstText.replacingOccurrences(of: "\r\n", with: "\n")
                .split(separator: "\n", omittingEmptySubsequences: true)
                .map(String.init)
            return fallbackIntentClause(from: lines, preferLatest: false, maxLength: maxLength)
        }
        return nil
    }

    /// Parses either a markdown ATX heading (`## Inspecting diff scroll`) or a
    /// standalone bold phase line (`**Inspecting diff scroll**`).
    public static func parseExplicitHeading(from rawLine: String) -> String? {
        let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        // ATX markdown heading: `# Title`, `## Title`, `### Title`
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

        // Standalone bold phase line emitted by Claude / GPT / Gemini reasoning traces:
        // `**Diagnosing SettingsGlassSegmentedControl contrast bug**`
        if (trimmed.hasPrefix("**") && trimmed.hasSuffix("**") && trimmed.count > 6)
            || (trimmed.hasPrefix("__") && trimmed.hasSuffix("__") && trimmed.count > 6) {
            let inner = String(trimmed.dropFirst(2).dropLast(2))
            // Reject lines that have multiple separate bold spans like `**a** and **b**`.
            if !inner.contains("**") && !inner.contains("__") {
                let cleaned = cleanDecorators(inner)
                if cleaned.count >= 4 { return cleaned }
            }
        }

        return nil
    }

    private static func fallbackIntentClause(
        from lines: [String],
        preferLatest: Bool,
        maxLength: Int
    ) -> String? {
        let candidates = preferLatest ? Array(lines.reversed()) : lines
        var insideCodeFence = false

        for rawLine in candidates {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.hasPrefix("```") {
                insideCodeFence.toggle()
                continue
            }
            if insideCodeFence || trimmed.isEmpty { continue }
            if looksLikeRawCodeOrData(trimmed) { continue }

            let cleaned = cleanDecorators(trimmed)
            guard cleaned.count >= 6 else { continue }
            if isGenericHeading(cleaned) { continue }

            let clause = firstClause(of: cleaned, maxLength: maxLength)
            if clause.count >= 6 {
                return clause
            }
        }
        return nil
    }

    private static func cleanDecorators(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasPrefix("#") || s.hasPrefix(">") || s.hasPrefix("-") || s.hasPrefix("*") || s.hasPrefix("•") {
            s.removeFirst()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        s = s
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix(":") || s.hasSuffix("：") {
            s.removeLast()
            s = s.trimmingCharacters(in: .whitespaces)
        }
        return s
    }

    private static func isGenericHeading(_ text: String) -> Bool {
        let key = text.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: ".:：!！?？…"))
            .lowercased()
        return key.count < 4 || genericHeadings.contains(key)
    }

    private static func looksLikeRawCodeOrData(_ line: String) -> Bool {
        let prefixes = ["{", "}", "[", "]", "import ", "func ", "struct ", "class ", "let ", "var ", "const ", "return ", "if ", "for ", "while ", "//", "/*", "diff --", "@@ ", "+++", "---"]
        return prefixes.contains(where: { line.hasPrefix($0) })
    }

    private static func firstClause(of text: String, maxLength: Int) -> String {
        let terminators: Set<Character> = ["。", "！", "？", "；", ";", "\n"]
        var offset = 0
        var idx = text.startIndex
        while idx < text.endIndex {
            let ch = text[idx]
            if terminators.contains(ch), offset >= 8 {
                let slice = String(text[..<idx]).trimmingCharacters(in: .whitespaces)
                if !slice.isEmpty {
                    return clamp(slice, maxLength: maxLength)
                }
            }
            if ch == "." && offset >= 14 {
                let nextIdx = text.index(after: idx)
                let isSentenceEnd = nextIdx == text.endIndex || text[nextIdx].isWhitespace
                if isSentenceEnd {
                    let slice = String(text[..<idx]).trimmingCharacters(in: .whitespaces)
                    if !slice.isEmpty {
                        return clamp(slice, maxLength: maxLength)
                    }
                }
            }
            idx = text.index(after: idx)
            offset += 1
        }
        return clamp(text, maxLength: maxLength)
    }

    public static func clamp(_ text: String, maxLength: Int) -> String {
        guard text.count > maxLength else { return text }
        let prefix = String(text.prefix(max(1, maxLength - 1)))
        if let lastSpace = prefix.lastIndex(of: " "),
           prefix.distance(from: prefix.startIndex, to: lastSpace) >= maxLength / 2 {
            return String(prefix[..<lastSpace]).trimmingCharacters(in: .whitespaces) + "…"
        }
        return prefix.trimmingCharacters(in: .whitespaces) + "…"
    }
}

// MARK: - Process Focus Narrator

public enum ProcessFocusNarrator {
    /// Priority ranking when summarizing mixed multi-tool runs so high-signal
    /// outcomes (edits, subagents, commands) lead ahead of background reads.
    private static let familyImpactOrder: [QuietFamily] = [
        .edit, .subagent, .command, .mcp, .web, .search, .read, .script, .todo
    ]

    public static func summarize(
        row: TranscriptRow,
        includingThinking: Bool,
        subagentsByID: [String: SubagentSessionSummary] = [:]
    ) -> ProcessFocusSummary {
        let steps = row.steps(includingThinking: includingThinking)
        let isActive = row.isLiveTurn || row.isLive
        let liveStartDate = earliestTimestamp(in: row.items)
        let settledDuration: TimeInterval? = isActive ? nil : (row.workedFor ?? row.workedDuration)

        // 1. Live turn: always narrate the active step or latest streaming reasoning focus.
        if isActive {
            return liveSummary(
                row: row,
                steps: steps,
                includingThinking: includingThinking,
                liveStartDate: liveStartDate,
                subagentsByID: subagentsByID
            )
        }

        // 2. Single standalone step: keep direct verb + concrete target.
        if steps.count == 1, let only = steps.first, only.kind != .thinking, only.nestedCalls.isEmpty {
            let target = singleStepTarget(for: only, subagentsByID: subagentsByID)
            return ProcessFocusSummary(
                title: QuietFamily.stepLabel(for: only),
                subtitle: target.isEmpty ? nil : target,
                iconName: QuietFamily.stepIcon(for: only),
                isActive: false,
                liveStartDate: nil,
                settledDuration: settledDuration
            )
        }

        // 3. Settled multi-step (or codemode-with-nested-calls) group.
        return settledMultiStepSummary(
            row: row,
            includingThinking: includingThinking,
            settledDuration: settledDuration,
            subagentsByID: subagentsByID
        )
    }

    /// Formats a clean whole-second elapsed/settled duration (`8s`, `1m 24s`, `6m 27s`).
    public static func compactDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0s" }
        let total = max(1, Int(seconds.rounded(.down)))
        if total < 60 {
            return "\(total)s"
        }
        let minutes = total / 60
        let remainder = total % 60
        if remainder == 0 {
            return "\(minutes)m"
        }
        return "\(minutes)m \(remainder)s"
    }

    /// Localized natural elapsed duration for completed-turn CoT/work summaries
    /// (`"42s"` / `"42秒"`, `"7m 2s"` / `"7分钟 2秒"`, `"1h 5m"` / `"1小时 5分钟"`).
    public static func localizedElapsedDuration(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite, seconds >= 0 else { return PieCoreL10n.string("\(0)s") }
        let total = max(1, Int(seconds.rounded(.down)))
        if total < 60 {
            return PieCoreL10n.string("\(total)s")
        }
        if total < 3_600 {
            let minutes = total / 60
            let remainder = total % 60
            if remainder == 0 {
                return PieCoreL10n.string("\(minutes)m")
            }
            return PieCoreL10n.string("\(minutes)m \(remainder)s")
        }
        let hours = total / 3_600
        let minutes = (total % 3_600) / 60
        if minutes == 0 {
            return PieCoreL10n.string("\(hours)h")
        }
        return PieCoreL10n.string("\(hours)h \(minutes)m")
    }

    /// Compact Codex-style single-line narrative summary for a collapsed tool/thinking
    /// sub-group inside an expanded completed-turn timeline (e.g. `"Edited 3 files, ran 6 commands"` /
    /// `"编辑了 3 个文件，执行了 6 条命令"`).
    public static func compactSubGroupSummary(
        for row: TranscriptRow,
        includingThinking: Bool,
        subagentsByID: [String: SubagentSessionSummary] = [:]
    ) -> (title: String, icon: String) {
        if row.isThinkingOnly {
            let title = ThinkingHeadlineExtractor.settledFocus(in: row.thinkingItems)
                ?? PieCoreL10n.string("Thought")
            return (title, "bulb")
        }

        let facts = collectToolFacts(from: row.visibleSteps, subagentsByID: subagentsByID)
        let ordered = facts.appearanceOrder.filter { (facts.counts[$0] ?? 0) > 0 }
        guard !ordered.isEmpty else {
            let fallbackTitle = row.groupTitle(includingThinking: includingThinking)
            return (fallbackTitle, row.groupSystemImage(includingThinking: includingThinking))
        }

        let icon = ordered.first?.systemImage ?? row.groupSystemImage(includingThinking: includingThinking)
        var clauses: [String] = []
        for family in ordered {
            let count = facts.counts[family] ?? 0
            guard count > 0 else { continue }
            switch family {
            case .read:
                clauses.append(count == 1 ? PieCoreL10n.string("Read 1 file") : PieCoreL10n.string("Read \(count) files"))
            case .edit:
                clauses.append(count == 1 ? PieCoreL10n.string("Edited 1 file") : PieCoreL10n.string("Edited \(count) files"))
            case .search:
                if facts.hasListTools && !facts.hasPatternSearchTools {
                    clauses.append(PieCoreL10n.string("Listed files"))
                } else if facts.hasListTools && facts.hasPatternSearchTools {
                    clauses.append(PieCoreL10n.string("Listed files"))
                    let searchCount = facts.patternSearchCount
                    clauses.append(searchCount == 1 ? PieCoreL10n.string("Searched files") : PieCoreL10n.string("Searched \(searchCount) times"))
                } else {
                    clauses.append(count == 1 ? PieCoreL10n.string("Searched files") : PieCoreL10n.string("Searched \(count) times"))
                }
            case .command:
                clauses.append(count == 1 ? PieCoreL10n.string("Ran 1 command") : PieCoreL10n.string("Ran \(count) commands"))
            case .web:
                clauses.append(count == 1 ? PieCoreL10n.string("Searched the web") : PieCoreL10n.string("Ran \(count) web lookups"))
            case .subagent:
                if count == 1, let first = facts.subagentNames.first {
                    if let action = facts.singleSubagentLabel {
                        clauses.append("\(action) · \(first)")
                    } else {
                        clauses.append(PieCoreL10n.string("Subagent · \(first)"))
                    }
                } else if count == 1, let action = facts.singleSubagentLabel {
                    clauses.append(action)
                } else {
                    clauses.append(PieCoreL10n.string("Ran \(count) subagent actions"))
                }
            case .mcp:
                clauses.append(count == 1 ? PieCoreL10n.string("Called 1 MCP tool") : PieCoreL10n.string("Called \(count) MCP tools"))
            case .script:
                clauses.append(count == 1 ? PieCoreL10n.string("Ran 1 script") : PieCoreL10n.string("Ran \(count) scripts"))
            case .todo:
                clauses.append(PieCoreL10n.string("Updated tasks"))
            case .thinking:
                break
            }
        }

        guard !clauses.isEmpty else {
            return (row.groupTitle(includingThinking: includingThinking), icon)
        }
        return (joinNarrativeClauses(clauses), icon)
    }

    private static func joinNarrativeClauses(_ clauses: [String]) -> String {
        guard let first = clauses.first else { return "" }
        return clauses.dropFirst().reduce(first) { acc, next in
            let lowered = lowercasedLeadingASCIIWord(next)
            return PieCoreL10n.string("\(acc), \(lowered)")
        }
    }

    private static func lowercasedLeadingASCIIWord(_ text: String) -> String {
        guard let first = text.first, first.isASCII, first.isUppercase else { return text }
        let second = text.dropFirst().first
        // Preserve acronyms like "MCP" or "HTML".
        if let second, second.isASCII, second.isUppercase { return text }
        return first.lowercased() + text.dropFirst()
    }

    /// Quiet disclosure title for a completed turn whose CoT and intermediate work
    /// have folded above its final assistant reply (`"Worked for 7m 2s"` / `"用时 7分钟 2秒"`).
    public static func turnFoldSummaryTitle(
        isThinkingOnly: Bool,
        duration: TimeInterval?,
        actionCount: Int
    ) -> String {
        if let duration, duration.isFinite, duration >= 0.5 {
            let formatted = localizedElapsedDuration(duration)
            if isThinkingOnly {
                return PieCoreL10n.string("Thought for \(formatted)")
            }
            return PieCoreL10n.string("Worked for \(formatted)")
        }
        if isThinkingOnly {
            return PieCoreL10n.string("Thought")
        }
        if actionCount == 1 {
            return PieCoreL10n.string("Worked · 1 step")
        }
        if actionCount > 1 {
            return PieCoreL10n.string("Worked · \(actionCount) steps")
        }
        return PieCoreL10n.string("Thought & worked")
    }

    // MARK: - Live Narration

    private static func liveSummary(
        row: TranscriptRow,
        steps: [TranscriptItem],
        includingThinking: Bool,
        liveStartDate: Date?,
        subagentsByID: [String: SubagentSessionSummary]
    ) -> ProcessFocusSummary {
        // Priority 1: Actively executing tool step (including live nested codemode call).
        if let active = row.activeToolStep {
            let (title, icon) = liveToolPhrase(for: active, subagentsByID: subagentsByID)
            let completedCount = completedActionCount(in: row.visibleSteps, excludingId: active.id)
            let subtitle: String? = completedCount >= 2
                ? PieCoreL10n.string("\(completedCount) completed")
                : nil
            return ProcessFocusSummary(
                title: title,
                subtitle: subtitle,
                iconName: icon,
                isActive: true,
                liveStartDate: liveStartDate,
                settledDuration: nil
            )
        }

        // Priority 2: Actively streaming thinking — promote latest bold/markdown focus heading!
        if includingThinking, let thought = row.streamingThinkingItem {
            let focus = ThinkingHeadlineExtractor.latestFocus(in: thought.text)
                ?? PieCoreL10n.string("Thinking…")
            return ProcessFocusSummary(
                title: focus,
                subtitle: nil,
                iconName: "bulb",
                isActive: true,
                liveStartDate: liveStartDate,
                settledDuration: nil
            )
        }

        // Priority 3: Live turn momentarily between tool completion and next event.
        if includingThinking,
           let lastThought = row.thinkingItems.last,
           let focus = ThinkingHeadlineExtractor.latestFocus(in: lastThought.text) {
            return ProcessFocusSummary(
                title: focus,
                subtitle: conciseFacetSubtitle(for: row, maxFacets: 2),
                iconName: row.groupSystemImage(includingThinking: false),
                isActive: true,
                liveStartDate: liveStartDate,
                settledDuration: nil
            )
        }

        // All steps in the trailing live group have already finished while the
        // model prepares its next tool call or reply: never pretend a finished
        // command is still running — show a truthful in-progress state alongside
        // what has already completed.
        return ProcessFocusSummary(
            title: PieCoreL10n.string("Working…"),
            subtitle: conciseFacetSubtitle(for: row, maxFacets: 2),
            iconName: row.groupSystemImage(includingThinking: includingThinking),
            isActive: true,
            liveStartDate: liveStartDate,
            settledDuration: nil
        )
    }

    private static func liveToolPhrase(
        for item: TranscriptItem,
        subagentsByID: [String: SubagentSessionSummary]
    ) -> (title: String, icon: String) {
        let lower = (item.toolName ?? "").lowercased()

        // Unpack `codemode` / `fabric_exec` to narrate only an actively running inner call.
        if CodemodeNestedParser.isProgramTool(lower) {
            if let runningNested = item.nestedCalls.last(where: { $0.status == .running }) {
                return liveNestedCallPhrase(for: runningNested)
            }
            if let code = item.scriptCode {
                let inferred = CodemodeScriptSummary.infer(from: code)
                if !inferred.isEmpty {
                    return (PieCoreL10n.string("Running script · \(inferred)"), "code")
                }
            }
            return (PieCoreL10n.string("Running script…"), "code")
        }

        if QuietFamily.of(item) == .subagent {
            let summary = SubagentSessionParser.foldedStepSummary(for: item, subagentsByID: subagentsByID)
            return (liveSubagentPhrase(for: item, summary: summary), "user-multiple")
        }

        if let core = liveCommonToolPhrase(
            toolName: item.toolName ?? lower,
            fileDisplayName: item.toolFileDisplayName,
            filePath: item.toolFilePath,
            commandText: item.commandText,
            arguments: item.toolArguments,
            defaultIcon: QuietFamily.stepIcon(for: item)
        ) {
            return core
        }
        if let name = item.toolName, !name.isEmpty {
            return (PieCoreL10n.string("Running \(name)"), QuietFamily.stepIcon(for: item))
        }
        return (PieCoreL10n.string("Working…"), "wrench-01")
    }

    private static func liveSubagentPhrase(for item: TranscriptItem, summary: String) -> String {
        let hasSummary = !summary.isEmpty
        guard item.kind == .toolCall, let lower = item.toolName?.lowercased() else {
            return hasSummary ? PieCoreL10n.string("Subagent · \(summary)") : PieCoreL10n.string("Running subagent…")
        }
        switch lower {
        case "spawn_agent":
            return hasSummary ? PieCoreL10n.string("Spawning subagent · \(summary)") : PieCoreL10n.string("Spawning subagent…")
        case "wait_agent":
            return hasSummary ? PieCoreL10n.string("Waiting for subagent · \(summary)") : PieCoreL10n.string("Waiting for subagent…")
        case "send_message":
            return hasSummary ? PieCoreL10n.string("Messaging subagent · \(summary)") : PieCoreL10n.string("Messaging subagent…")
        case "followup_task":
            return hasSummary ? PieCoreL10n.string("Following up subagent · \(summary)") : PieCoreL10n.string("Following up subagent…")
        case "pause_agent":
            return hasSummary ? PieCoreL10n.string("Pausing subagent · \(summary)") : PieCoreL10n.string("Pausing subagent…")
        case "resume_agent":
            return hasSummary ? PieCoreL10n.string("Resuming subagent · \(summary)") : PieCoreL10n.string("Resuming subagent…")
        case "interrupt_agent":
            return hasSummary ? PieCoreL10n.string("Interrupting subagent · \(summary)") : PieCoreL10n.string("Interrupting subagent…")
        case "list_agents":
            return hasSummary ? PieCoreL10n.string("Listing subagents · \(summary)") : PieCoreL10n.string("Listing subagents…")
        default:
            return hasSummary ? PieCoreL10n.string("Subagent · \(summary)") : PieCoreL10n.string("Running subagent…")
        }
    }

    private static func liveNestedCallPhrase(for call: CodemodeNestedCall) -> (title: String, icon: String) {
        let icon = QuietFamily.stepIcon(forToolName: call.name)
        if let core = liveCommonToolPhrase(
            toolName: call.name,
            fileDisplayName: call.fileDisplayName,
            filePath: call.filePath,
            commandText: call.commandText,
            arguments: call.args,
            defaultIcon: icon
        ) {
            return core
        }
        let target = call.targetSummary
        if !target.isEmpty {
            return ("\(QuietFamily.stepLabel(forToolName: call.name)) · \(target.oneLinePreview(limit: 42))", icon)
        }
        return (PieCoreL10n.string("Running \(call.name)"), icon)
    }

    private static func liveCommonToolPhrase(
        toolName: String,
        fileDisplayName: String?,
        filePath: String?,
        commandText: String?,
        arguments: JSONValue?,
        defaultIcon: String
    ) -> (title: String, icon: String)? {
        let lower = toolName.lowercased()
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp:") {
            let name = CodemodeNestedParser.formattedMCPToolName(toolName)
            return (PieCoreL10n.string("Calling \(name)"), "puzzle")
        }
        switch lower {
        case "read":
            if let fileDisplayName { return (PieCoreL10n.string("Reading \(fileDisplayName)"), "note-01") }
            return (PieCoreL10n.string("Reading file…"), "note-01")
        case "write":
            if let fileDisplayName { return (PieCoreL10n.string("Creating \(fileDisplayName)"), "file-01") }
            return (PieCoreL10n.string("Creating file…"), "file-01")
        case "edit", "hashline_edit", "multiedit", "patch", "apply_patch":
            if let fileDisplayName { return (PieCoreL10n.string("Editing \(fileDisplayName)"), "edit-02") }
            return (PieCoreL10n.string("Editing file…"), "edit-02")
        case "bash", "powershell", "shell", "terminal":
            if let cmd = commandText?.oneLinePreview(limit: 52), !cmd.isEmpty {
                return (PieCoreL10n.string("Running \(cmd)"), "terminal")
            }
            return (PieCoreL10n.string("Running command…"), "terminal")
        case "grep", "search", "ripgrep", "tool_search":
            let pattern = arguments?.string("pattern") ?? arguments?.string("query") ?? ""
            if !pattern.isEmpty {
                return (PieCoreL10n.string("Searching \"\(pattern.oneLinePreview(limit: 42))\""), "search-01")
            }
            return (PieCoreL10n.string("Searching codebase…"), "search-01")
        case "find", "glob":
            let pattern = arguments?.string("pattern") ?? arguments?.string("glob") ?? ""
            if !pattern.isEmpty {
                return (PieCoreL10n.string("Finding \(pattern.oneLinePreview(limit: 42))"), "folder-open")
            }
            return (PieCoreL10n.string("Finding files…"), "folder-open")
        case "ls":
            if let filePath, !filePath.isEmpty {
                return (PieCoreL10n.string("Listing \(filePath.oneLinePreview(limit: 42))"), "folder-open")
            }
            return (PieCoreL10n.string("Listing directory…"), "folder-open")
        case "web_search", "websearch":
            if let query = arguments?.string("query"), !query.isEmpty {
                return (PieCoreL10n.string("Searching web · \(query.oneLinePreview(limit: 42))"), "globe")
            }
            return (PieCoreL10n.string("Searching web…"), "globe")
        case "web_extract", "webfetch", "fetch":
            if let url = arguments?.string("url"), !url.isEmpty {
                return (PieCoreL10n.string("Fetching \(url.oneLinePreview(limit: 46))"), "globe")
            }
            return (PieCoreL10n.string("Fetching page…"), "globe")
        case "todo", "todoread", "todowrite", "todo_write", "task_list":
            return (PieCoreL10n.string("Updating tasks…"), "list-checks")
        default:
            _ = defaultIcon
            return nil
        }
    }

    // MARK: - Settled Multi-Step Narration

    private static func settledMultiStepSummary(
        row: TranscriptRow,
        includingThinking: Bool,
        settledDuration: TimeInterval?,
        subagentsByID: [String: SubagentSessionSummary]
    ) -> ProcessFocusSummary {
        let facts = collectToolFacts(from: row.visibleSteps, subagentsByID: subagentsByID)
        let dominantIcon = dominantIconName(from: facts, fallback: row.groupSystemImage(includingThinking: includingThinking))

        // Priority 1: Semantic focus heading from the group's own thinking trace.
        if includingThinking,
           let thoughtHeading = ThinkingHeadlineExtractor.settledFocus(in: row.thinkingItems) {
            let subtitle = conciseFacetSubtitle(from: facts, maxFacets: 3)
            return ProcessFocusSummary(
                title: thoughtHeading,
                subtitle: subtitle,
                iconName: dominantIcon,
                isActive: false,
                liveStartDate: nil,
                settledDuration: settledDuration
            )
        }

        // Priority 2: Target-aware summary when the group centers on concrete files / commands / searches.
        let nonThinkingFamilies = facts.orderedFamilies
        if nonThinkingFamilies.count == 1, let sole = nonThinkingFamilies.first {
            let title = singleFamilyConcreteTitle(family: sole, facts: facts)
            return ProcessFocusSummary(
                title: title,
                subtitle: nil,
                iconName: sole.systemImage,
                isActive: false,
                liveStartDate: nil,
                settledDuration: settledDuration
            )
        }

        // Priority 3: Mixed multi-tool run — lead with highest-signal concrete outcome
        // (e.g. edited files, or concise top-3 counted facets), never a 6-verb laundry list.
        if !facts.editedFiles.isEmpty {
            let lead = concreteEditedFilesTitle(facts.editedFiles)
            let remainingSubtitle = conciseFacetSubtitle(from: facts, excluding: [.edit], maxFacets: 2)
            return ProcessFocusSummary(
                title: lead,
                subtitle: remainingSubtitle,
                iconName: "edit-02",
                isActive: false,
                liveStartDate: nil,
                settledDuration: settledDuration
            )
        }

        if let prioritized = prioritizedFacetsTitle(from: facts, maxFacets: 3) {
            return ProcessFocusSummary(
                title: prioritized.title,
                subtitle: prioritized.overflow,
                iconName: dominantIcon,
                isActive: false,
                liveStartDate: nil,
                settledDuration: settledDuration
            )
        }

        return ProcessFocusSummary(
            title: row.groupTitle(includingThinking: includingThinking),
            subtitle: nil,
            iconName: dominantIcon,
            isActive: false,
            liveStartDate: nil,
            settledDuration: settledDuration
        )
    }

    // MARK: - Fact Extraction Helpers

    private struct GroupToolFacts {
        var counts: [QuietFamily: Int] = [:]
        var appearanceOrder: [QuietFamily] = []
        var editedFiles: [String] = []
        var readFiles: [String] = []
        var commands: [String] = []
        var searchQueries: [String] = []
        var subagentNames: [String] = []
        var singleSubagentLabel: String? = nil
        var hasListTools: Bool = false
        var hasPatternSearchTools: Bool = false
        var patternSearchCount: Int = 0
        var totalToolCount: Int = 0

        var orderedFamilies: [QuietFamily] {
            var ranked: [QuietFamily] = []
            for family in ProcessFocusNarrator.familyImpactOrder where (counts[family] ?? 0) > 0 {
                ranked.append(family)
            }
            for family in appearanceOrder where (counts[family] ?? 0) > 0 && !ranked.contains(family) {
                ranked.append(family)
            }
            return ranked
        }

        mutating func recordFamily(_ family: QuietFamily) {
            guard family != .thinking else { return }
            if counts[family] == nil { appearanceOrder.append(family) }
            counts[family, default: 0] += 1
            totalToolCount += 1
        }

        static func appendUnique(_ value: String?, to list: inout [String]) {
            guard let raw = value?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return }
            if !list.contains(raw) {
                list.append(raw)
            }
        }
    }

    private static func collectToolFacts(
        from visibleSteps: [TranscriptItem],
        subagentsByID: [String: SubagentSessionSummary]
    ) -> GroupToolFacts {
        var facts = GroupToolFacts()

        func absorb(
            toolName: String?,
            fileName: String?,
            command: String?,
            query: String?,
            subagentLabel: String?,
            subagentActionLabel: String? = nil
        ) {
            guard let family = QuietFamily.of(toolName: toolName) else { return }
            facts.recordFamily(family)
            switch family {
            case .edit:
                GroupToolFacts.appendUnique(fileName, to: &facts.editedFiles)
            case .read:
                GroupToolFacts.appendUnique(fileName, to: &facts.readFiles)
            case .command:
                GroupToolFacts.appendUnique(command?.oneLinePreview(limit: 36), to: &facts.commands)
            case .search:
                let lowerTool = (toolName ?? "").lowercased()
                if lowerTool == "ls" || lowerTool == "find" || lowerTool == "glob" {
                    facts.hasListTools = true
                } else {
                    facts.hasPatternSearchTools = true
                    facts.patternSearchCount += 1
                }
                GroupToolFacts.appendUnique(query?.oneLinePreview(limit: 32), to: &facts.searchQueries)
            case .subagent:
                if facts.singleSubagentLabel == nil, let subagentActionLabel {
                    facts.singleSubagentLabel = subagentActionLabel
                }
                GroupToolFacts.appendUnique(subagentLabel?.oneLinePreview(limit: 28), to: &facts.subagentNames)
            default:
                break
            }
        }

        for item in visibleSteps {
            if !item.nestedCalls.isEmpty {
                var hadMapped = false
                for call in item.nestedCalls {
                    if QuietFamily.of(toolName: call.name) != nil {
                        hadMapped = true
                        let q = call.args?.string("pattern") ?? call.args?.string("query") ?? call.args?.string("glob")
                        let sub = call.args?.string("agent")
                            ?? call.args?.string("target")
                            ?? call.args?.array("targets")?.first?.stringValue.map { String($0.prefix(8)) }
                        absorb(
                            toolName: call.name,
                            fileName: call.fileDisplayName,
                            command: call.commandText,
                            query: q,
                            subagentLabel: sub,
                            subagentActionLabel: QuietFamily.of(toolName: call.name) == .subagent
                                ? QuietFamily.stepLabel(forToolName: call.name)
                                : nil
                        )
                    }
                }
                if !hadMapped {
                    facts.recordFamily(.script)
                }
                continue
            }

            if item.kind == .subagentEvent {
                facts.recordFamily(.subagent)
                let label = SubagentSessionParser.foldedStepSummary(for: item, subagentsByID: subagentsByID)
                GroupToolFacts.appendUnique(label, to: &facts.subagentNames)
                continue
            }

            let q = item.toolArguments?.string("pattern")
                ?? item.toolArguments?.string("query")
                ?? item.toolArguments?.string("glob")
            let isSubagent = QuietFamily.of(item) == .subagent
            let sub: String? = isSubagent
                ? SubagentSessionParser.foldedStepSummary(for: item, subagentsByID: subagentsByID)
                : nil
            absorb(
                toolName: item.toolName,
                fileName: item.toolFileDisplayName,
                command: item.commandText,
                query: q,
                subagentLabel: sub,
                subagentActionLabel: isSubagent ? QuietFamily.stepLabel(for: item) : nil
            )
        }

        return facts
    }

    private static func singleFamilyConcreteTitle(family: QuietFamily, facts: GroupToolFacts) -> String {
        let count = facts.counts[family] ?? 1
        switch family {
        case .edit:
            if !facts.editedFiles.isEmpty {
                return concreteEditedFilesTitle(facts.editedFiles)
            }
        case .read:
            if !facts.readFiles.isEmpty {
                return concreteReadFilesTitle(facts.readFiles)
            }
        case .command:
            if let first = facts.commands.first {
                if count == 1 {
                    return PieCoreL10n.string("Ran \(first)")
                }
                return PieCoreL10n.string("Ran \(first) & \(count - 1) more")
            }
        case .search:
            if let first = facts.searchQueries.first {
                if count == 1 {
                    return PieCoreL10n.string("Searched \"\(first)\"")
                }
                return PieCoreL10n.string("Searched \"\(first)\" & \(count - 1) more")
            }
        case .subagent:
            if count == 1 {
                if let first = facts.subagentNames.first {
                    if let action = facts.singleSubagentLabel {
                        return "\(action) · \(first)"
                    }
                    return PieCoreL10n.string("Subagent · \(first)")
                }
                if let action = facts.singleSubagentLabel {
                    return action
                }
            }
            return family.countedBadge(count: count)
        default:
            break
        }
        return count == 1 ? family.label : family.countedBadge(count: count)
    }

    private static func concreteEditedFilesTitle(_ files: [String]) -> String {
        if files.count == 1 {
            return PieCoreL10n.string("Edited \(files[0])")
        }
        if files.count == 2 {
            return PieCoreL10n.string("Edited \(files[0]), \(files[1])")
        }
        return PieCoreL10n.string("Edited \(files[0]) & \(files.count - 1) more")
    }

    private static func concreteReadFilesTitle(_ files: [String]) -> String {
        if files.count == 1 {
            return PieCoreL10n.string("Read \(files[0])")
        }
        if files.count == 2 {
            return PieCoreL10n.string("Read \(files[0]), \(files[1])")
        }
        return PieCoreL10n.string("Read \(files[0]) & \(files.count - 1) more")
    }

    private static func conciseFacetSubtitle(
        for row: TranscriptRow,
        maxFacets: Int
    ) -> String? {
        let facts = collectToolFacts(from: row.visibleSteps, subagentsByID: [:])
        return conciseFacetSubtitle(from: facts, maxFacets: maxFacets)
    }

    private static func conciseFacetSubtitle(
        from facts: GroupToolFacts,
        excluding: Set<QuietFamily> = [],
        maxFacets: Int
    ) -> String? {
        let remaining = facts.orderedFamilies.filter { !excluding.contains($0) }
        guard !remaining.isEmpty else { return nil }
        var parts = remaining.prefix(maxFacets).map { family in
            family.countedBadge(count: facts.counts[family] ?? 1)
        }
        let overflowCount = remaining.dropFirst(maxFacets).reduce(0) { $0 + (facts.counts[$1] ?? 1) }
        if overflowCount > 0 {
            parts.append(PieCoreL10n.string("+\(overflowCount) more"))
        }
        return parts.joined(separator: " · ")
    }

    private static func prioritizedFacetsTitle(
        from facts: GroupToolFacts,
        maxFacets: Int
    ) -> (title: String, overflow: String?)? {
        let ranked = facts.orderedFamilies
        guard !ranked.isEmpty else { return nil }
        let leadParts = ranked.prefix(maxFacets).map { family in
            family.countedBadge(count: facts.counts[family] ?? 1)
        }
        let overflowCount = ranked.dropFirst(maxFacets).reduce(0) { $0 + (facts.counts[$1] ?? 1) }
        let overflow: String? = overflowCount > 0 ? PieCoreL10n.string("+\(overflowCount) more") : nil
        return (leadParts.joined(separator: " · "), overflow)
    }

    private static func dominantIconName(from facts: GroupToolFacts, fallback: String) -> String {
        if let top = facts.orderedFamilies.first {
            return top.systemImage
        }
        return fallback
    }

    private static func singleStepTarget(
        for item: TranscriptItem,
        subagentsByID: [String: SubagentSessionSummary]
    ) -> String {
        if QuietFamily.of(item) == .subagent {
            return SubagentSessionParser.foldedStepSummary(for: item, subagentsByID: subagentsByID)
        }
        return item.foldedSummary
    }

    private static func completedActionCount(in visibleSteps: [TranscriptItem], excludingId: String) -> Int {
        var total = 0
        for step in visibleSteps where step.id != excludingId {
            if !step.nestedCalls.isEmpty {
                total += step.nestedCalls.filter { $0.status != .running }.count
            } else if step.toolStatus.isTerminal {
                total += 1
            }
        }
        return total
    }

    private static func earliestTimestamp(in items: [TranscriptItem]) -> Date? {
        items.compactMap { $0.toolStartedAt ?? $0.timestamp }.min()
    }
}
