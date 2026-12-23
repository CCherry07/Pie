//
//  TranscriptRows.swift
//  PiCode
//
//  How the transcript is *laid out*: a turn's process (reasoning, tool calls,
//  codemode scripts, subagent activity) folds into a structured process group
//  with human-readable summaries, while the user's messages and Pi's replies
//  remain top-level prose rows.
//
//  Foundation-only on purpose: `Tools/SmokeTest/run-replay.sh` compiles this
//  file directly against every real session on disk without SwiftUI or AppKit.
//

import Foundation

/// The process families that fold into a turn's work group, and the words/icons
/// used to describe them.
public enum QuietFamily: String, CaseIterable, Sendable {
    case command
    case edit
    case read
    case search
    case script
    case web
    case todo
    case mcp
    case subagent
    case thinking

    /// The family an item belongs to, or `nil` for rows that stand alone.
    public static func of(_ item: TranscriptItem) -> QuietFamily? {
        switch item.kind {
        case .thinking:
            return .thinking
        case .toolCall:
            return of(toolName: item.toolName)
        case .subagentEvent:
            // Inside a child subagent's own read-only tab, `parent` messages are
            // steer prompts from the main session and stay unfolded as messages.
            return item.subagentId == "parent" ? nil : .subagent
        default:
            return nil
        }
    }

    public static func of(toolName: String?) -> QuietFamily? {
        let lower = (toolName ?? "").lowercased()
        if lower.isEmpty { return nil }
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp:") {
            return .mcp
        }
        if SubagentSessionParser.isSubagentToolName(lower) {
            return .subagent
        }
        if CodemodeNestedParser.isProgramTool(lower) {
            return .script
        }
        switch lower {
        case "bash", "powershell", "shell", "terminal":
            return .command
        case "edit", "hashline_edit", "multiedit", "write", "patch", "apply_patch":
            return .edit
        case "read":
            return .read
        case "grep", "glob", "find", "ls", "search", "ripgrep", "tool_search":
            return .search
        case "web_search", "websearch", "web_extract", "webfetch", "fetch":
            return .web
        case "todo", "todoread", "todowrite", "todo_write", "task_list":
            return .todo
        default:
            if lower.hasPrefix("browser_") {
                return .web
            }
            return nil
        }
    }

    public var systemImage: String {
        switch self {
        case .command: return "terminal"
        case .edit: return "edit-02"
        case .read: return "note-01"
        case .search: return "search-01"
        case .script: return "code"
        case .web: return "globe"
        case .todo: return "list-checks"
        case .mcp: return "puzzle"
        case .subagent: return "user-multiple"
        case .thinking: return "bulb"
        }
    }

    /// Fine-grained Hugeicons glyph name for an individual tool name.
    public static func stepIcon(forToolName rawName: String?) -> String {
        let lower = (rawName ?? "").lowercased()
        switch lower {
        case "ls", "find", "glob": return "folder-open"
        case "write": return "file-01"
        default:
            return of(toolName: rawName)?.systemImage ?? "wrench-01"
        }
    }

    public static func stepIcon(for item: TranscriptItem) -> String {
        if item.kind == .thinking { return QuietFamily.thinking.systemImage }
        if item.kind == .subagentEvent { return QuietFamily.subagent.systemImage }
        return stepIcon(forToolName: item.toolName)
    }

    /// Fine-grained human-readable verb/name for an individual tool call.
    public static func stepLabel(forToolName rawName: String?) -> String {
        guard let rawName, !rawName.isEmpty else { return PieCoreL10n.string("Action") }
        let lower = rawName.lowercased()
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp:") {
            return CodemodeNestedParser.formattedMCPToolName(rawName)
        }
        switch lower {
        case "bash", "powershell", "shell", "terminal":
            return PieCoreL10n.string("Ran command")
        case "write":
            return PieCoreL10n.string("Created file")
        case "edit", "hashline_edit", "multiedit", "patch", "apply_patch":
            return PieCoreL10n.string("Edited file")
        case "read":
            return PieCoreL10n.string("Read file")
        case "grep", "search", "ripgrep", "tool_search":
            return PieCoreL10n.string("Searched")
        case "find", "glob":
            return PieCoreL10n.string("Found files")
        case "ls":
            return PieCoreL10n.string("Listed directory")
        case "codemode", "fabric_exec", "eval", "run_js":
            return PieCoreL10n.string("Ran script")
        case "web_search", "websearch":
            return PieCoreL10n.string("Web search")
        case "web_extract", "webfetch", "fetch":
            return PieCoreL10n.string("Fetched page")
        case "todo", "todoread", "todowrite", "todo_write", "task_list":
            return PieCoreL10n.string("Updated tasks")
        case "spawn_agent":
            return PieCoreL10n.string("Spawned subagent")
        case "wait_agent":
            return PieCoreL10n.string("Waited for subagent")
        case "send_message":
            return PieCoreL10n.string("Messaged subagent")
        case "followup_task":
            return PieCoreL10n.string("Followed up subagent")
        case "pause_agent":
            return PieCoreL10n.string("Paused subagent")
        case "resume_agent":
            return PieCoreL10n.string("Resumed subagent")
        case "interrupt_agent":
            return PieCoreL10n.string("Interrupted subagent")
        case "list_agents":
            return PieCoreL10n.string("Listed subagents")
        default:
            if SubagentSessionParser.isSubagentToolName(lower) {
                return PieCoreL10n.string("Subagent")
            }
            if lower.hasPrefix("browser_") {
                return PieCoreL10n.string("Browser")
            }
            return rawName
        }
    }

    public static func stepLabel(for item: TranscriptItem) -> String {
        switch item.kind {
        case .thinking: return PieCoreL10n.string("Thinking")
        case .subagentEvent: return PieCoreL10n.string("Subagent")
        default: return stepLabel(forToolName: item.toolName)
        }
    }

    /// Singular title when a single call of this family is on its own.
    public var label: String {
        switch self {
        case .command: return PieCoreL10n.string("Ran command")
        case .edit: return PieCoreL10n.string("Edited file")
        case .read: return PieCoreL10n.string("Read file")
        case .search: return PieCoreL10n.string("Searched")
        case .script: return PieCoreL10n.string("Ran script")
        case .web: return PieCoreL10n.string("Web lookup")
        case .todo: return PieCoreL10n.string("Updated tasks")
        case .mcp: return PieCoreL10n.string("MCP tool")
        case .subagent: return PieCoreL10n.string("Subagent")
        case .thinking: return PieCoreL10n.string("Thought")
        }
    }

    /// Plural title when several calls of the same family are grouped.
    public var pluralLabel: String {
        switch self {
        case .command: return PieCoreL10n.string("Ran commands")
        case .edit: return PieCoreL10n.string("Edited files")
        case .read: return PieCoreL10n.string("Read files")
        case .search: return PieCoreL10n.string("Searched")
        case .script: return PieCoreL10n.string("Ran scripts")
        case .web: return PieCoreL10n.string("Web lookups")
        case .todo: return PieCoreL10n.string("Updated tasks")
        case .mcp: return PieCoreL10n.string("MCP tools")
        case .subagent: return PieCoreL10n.string("Subagent")
        case .thinking: return PieCoreL10n.string("Thought")
        }
    }

    /// Compact counted facet used on a finished turn's summary bar
    /// (e.g. `"3 reads"`, `"1 edit"`, `"2 commands"`).
    public func countedBadge(count: Int) -> String {
        switch self {
        case .thinking:
            return PieCoreL10n.string("Thought")
        case .read:
            return count == 1 ? PieCoreL10n.string("1 read") : PieCoreL10n.string("\(count) reads")
        case .edit:
            return count == 1 ? PieCoreL10n.string("1 edit") : PieCoreL10n.string("\(count) edits")
        case .command:
            return count == 1 ? PieCoreL10n.string("1 command") : PieCoreL10n.string("\(count) commands")
        case .search:
            return count == 1 ? PieCoreL10n.string("1 search") : PieCoreL10n.string("\(count) searches")
        case .script:
            return count == 1 ? PieCoreL10n.string("1 script") : PieCoreL10n.string("\(count) scripts")
        case .web:
            return count == 1 ? PieCoreL10n.string("1 web lookup") : PieCoreL10n.string("\(count) web lookups")
        case .todo:
            return PieCoreL10n.string("tasks")
        case .mcp:
            return count == 1 ? PieCoreL10n.string("1 MCP call") : PieCoreL10n.string("\(count) MCP calls")
        case .subagent:
            return count == 1 ? PieCoreL10n.string("1 subagent") : PieCoreL10n.string("\(count) subagents")
        }
    }
}

/// One row of the transcript. Everything is `.item` except the folded process runs.
public enum TranscriptRow: Identifiable, Equatable, Sendable {
    case item(TranscriptItem)
    case group([TranscriptItem], isLiveTurn: Bool = false, workedFor: TimeInterval? = nil)

    public var id: String {
        switch self {
        case .item(let item):
            return item.id
        // Keyed by the group's *first* item so appending another call to a live
        // run keeps row identity stable and preserves disclosure state.
        case .group(let items, _, _):
            return "group-\(items.first?.id ?? "empty")"
        }
    }

    public var items: [TranscriptItem] {
        switch self {
        case .item(let item): return [item]
        case .group(let items, _, _): return items
        }
    }

    public var isLiveTurn: Bool {
        switch self {
        case .item: return false
        case .group(_, let isLiveTurn, _): return isLiveTurn
        }
    }

    public var workedFor: TimeInterval? {
        switch self {
        case .item: return nil
        case .group(_, _, let workedFor): return workedFor
        }
    }

    /// True when every item in this row is a `.thinking` block (no tool calls).
    public var isThinkingOnly: Bool {
        guard case .group(let items, _, _) = self else { return false }
        return !items.isEmpty && items.allSatisfy { $0.kind == .thinking }
    }

    /// Non-empty thinking items in this row, in chronological order.
    public var thinkingItems: [TranscriptItem] {
        items.filter { $0.kind == .thinking && !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Non-thinking tool/subagent steps in this row (kept for compatibility with
    /// callers inspecting tool-only steps).
    public var visibleSteps: [TranscriptItem] {
        items.filter { $0.kind != .thinking }
    }

    /// Steps rendered inside the group, optionally including non-empty thinking blocks
    /// in their true chronological order.
    public func steps(includingThinking: Bool) -> [TranscriptItem] {
        if includingThinking {
            return items.filter {
                $0.kind != .thinking || !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
        }
        return visibleSteps
    }

    /// Walks the steps in this group and unpacks `codemode` nested calls so the
    /// headline reflects what the script *actually* did (reads, edits, searches)
    /// rather than opaque `"Actions"` or `"Ran scripts"`.
    private func effectiveFamilyCounts(includingThinking: Bool) -> (order: [QuietFamily], counts: [QuietFamily: Int]) {
        var order: [QuietFamily] = []
        var counts: [QuietFamily: Int] = [:]

        func record(_ family: QuietFamily) {
            if counts[family] == nil { order.append(family) }
            counts[family, default: 0] += 1
        }

        for item in steps(includingThinking: includingThinking) {
            if item.kind == .thinking {
                record(.thinking)
                continue
            }
            let nested = item.nestedCalls
            if !nested.isEmpty {
                var recordedNested = false
                for call in nested {
                    if let nestedFamily = QuietFamily.of(toolName: call.name) {
                        record(nestedFamily)
                        recordedNested = true
                    }
                }
                if !recordedNested {
                    record(.script)
                }
                continue
            }
            if let family = QuietFamily.of(item) {
                record(family)
            }
        }
        return (order, counts)
    }

    public var groupTitle: String {
        groupTitle(includingThinking: false)
    }

    public func groupTitle(includingThinking: Bool) -> String {
        let (order, counts) = effectiveFamilyCounts(includingThinking: includingThinking)
        guard let first = order.first else {
            // Fall back to the actual tool name when a single unknown custom tool ran.
            if visibleSteps.count == 1, let rawName = visibleSteps.first?.toolName, !rawName.isEmpty {
                return rawName
            }
            return PieCoreL10n.string("Actions")
        }
        if order.count == 1 {
            return counts[first] == 1 ? first.label : first.pluralLabel
        }
        // Keep summaries compact (at most 3 facets) instead of dumping a long
        // comma-separated list of every tool category in the run.
        let nonThinking = order.filter { $0 != .thinking }
        let displayOrder = nonThinking.isEmpty ? order : nonThinking
        var parts = displayOrder.prefix(3).map { family in
            family.countedBadge(count: counts[family] ?? 1)
        }
        let overflowCount = displayOrder.dropFirst(3).reduce(0) { $0 + (counts[$1] ?? 1) }
        if overflowCount > 0 {
            parts.append(PieCoreL10n.string("+\(overflowCount) more"))
        }
        return parts.joined(separator: " · ")
    }

    /// Compact summary shown beside `"Worked for X"` on a finished turn's folded
    /// header (e.g. `"Thought · 3 reads · 1 edit"`).
    public func activitySubtitle(includingThinking: Bool) -> String? {
        let (order, counts) = effectiveFamilyCounts(includingThinking: includingThinking)
        guard !order.isEmpty else { return nil }
        // A pure thinking run already says `"Thought"` / `"Thought for Xs"`.
        if order == [.thinking] { return nil }
        let parts = order.prefix(4).map { family in
            family.countedBadge(count: counts[family] ?? 1)
        }
        return parts.joined(separator: " · ")
    }

    /// Leading icon on the folded line: the first effective family in the run.
    public var groupSystemImage: String {
        groupSystemImage(includingThinking: false)
    }

    public func groupSystemImage(includingThinking: Bool) -> String {
        let (order, _) = effectiveFamilyCounts(includingThinking: includingThinking)
        if let firstNonThinking = order.first(where: { $0 != .thinking }) {
            return firstNonThinking.systemImage
        }
        if let first = order.first {
            return first.systemImage
        }
        if let firstStep = visibleSteps.first {
            return QuietFamily.stepIcon(for: firstStep)
        }
        return "wrench-01"
    }

    /// Whether the run is currently producing reasoning.
    public var streamingThinkingItem: TranscriptItem? {
        items.last { $0.kind == .thinking && $0.isStreaming }
    }

    /// Currently active (pending/running/streaming) non-thinking step, if any.
    public var activeToolStep: TranscriptItem? {
        visibleSteps.last { !$0.toolStatus.isTerminal || $0.isStreaming }
    }

    /// Total additions and deletions across all file edits in this group
    /// (including edits performed inside `codemode` scripts).
    public var aggregatedDiffStats: (additions: Int, deletions: Int)? {
        let allChanges = visibleSteps.flatMap(\.fileChanges).filter { $0.kind != .read }
        let merged = TranscriptItem.deduplicatedFileChanges(allChanges)
        let additions = merged.reduce(0) { $0 + ($1.additions ?? 0) }
        let deletions = merged.reduce(0) { $0 + ($1.deletions ?? 0) }
        guard additions > 0 || deletions > 0 else { return nil }
        return (additions, deletions)
    }

    /// Number of failed steps in this group (checking top-level tool calls and
    /// nested `codemode` failures).
    public var failedStepCount: Int {
        var count = 0
        for item in visibleSteps {
            if item.toolStatus == .failure {
                count += 1
            } else {
                count += item.nestedCalls.filter { $0.status == .error }.count
            }
        }
        return count
    }

    /// How long the folded work took, from the first step that started to the last
    /// that ended (falling back to summed authoritative `toolDurationMs`).
    public var workedDuration: TimeInterval? {
        let start = items.compactMap { $0.toolStartedAt ?? $0.timestamp }.min()
        let end = items.compactMap { $0.toolEndedAt ?? $0.timestamp ?? $0.toolStartedAt }.max()
        if let start, let end, end > start {
            return end.timeIntervalSince(start)
        }
        let summedMs = items.compactMap(\.toolDurationMs).reduce(0, +)
        return summedMs > 0 ? summedMs / 1000.0 : nil
    }

    public var isLive: Bool {
        items.contains { item in
            switch item.kind {
            case .thinking, .assistant: return item.isStreaming
            case .toolCall: return !item.toolStatus.isTerminal
            default: return item.isStreaming
            }
        }
    }

    public var headline: String {
        headline(includingThinking: false)
    }

    public func headline(includingThinking: Bool) -> String {
        if isThinkingOnly {
            if isLiveTurn {
                if let streaming = streamingThinkingItem,
                   let focus = ThinkingHeadlineExtractor.latestFocus(in: streaming.text) {
                    return focus
                }
                return PieCoreL10n.string("Thinking…")
            }
            if let focus = ThinkingHeadlineExtractor.settledFocus(in: thinkingItems) {
                return focus
            }
            if let duration = workedFor {
                return PieCoreL10n.string("Thought for \(PieCoreFormat.duration(duration))")
            }
            return PieCoreL10n.string("Thought")
        }
        return ProcessFocusNarrator.summarize(row: self, includingThinking: includingThinking).title
    }
}

public enum TranscriptRows {
    public static func group(_ items: [TranscriptItem], isWorking: Bool = false) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        var segment: [TranscriptItem] = []

        func flush(canBeLive: Bool) {
            guard !segment.isEmpty else { return }
            rows.append(contentsOf: turnRows(segment, canBeLive: canBeLive, isWorking: isWorking))
            segment = []
        }

        for item in items {
            if item.kind == .user {
                flush(canBeLive: false)
                rows.append(.item(item))
            } else {
                segment.append(item)
            }
        }
        flush(canBeLive: true)
        return rows
    }

    private static func turnRows(_ turn: [TranscriptItem], canBeLive: Bool, isWorking: Bool) -> [TranscriptRow] {
        guard !turn.isEmpty else { return [] }
        if canBeLive, isWorking || isLive(turn) { return foldableRows(turn, isLiveTurn: true) }
        return completedRows(turn)
    }

    private static func isLive(_ turn: [TranscriptItem]) -> Bool {
        turn.contains { item in
            switch item.kind {
            case .thinking, .assistant: return item.isStreaming
            case .toolCall: return !item.toolStatus.isTerminal
            default: return item.isStreaming
            }
        }
    }

    private static func completedRows(_ turn: [TranscriptItem]) -> [TranscriptRow] {
        var rows = foldableRows(turn)
        let targetIndex = rows.lastIndex(where: { row in
            guard case .group(let items, _, _) = row else { return false }
            return items.contains { $0.kind != .thinking }
        }) ?? rows.lastIndex(where: { row in
            if case .group = row { return true }
            return false
        })
        guard let index = targetIndex,
              case .group(let items, let isLiveTurn, _) = rows[index],
              let duration = TranscriptRow.group(turn).workedDuration
        else { return rows }
        rows[index] = .group(items, isLiveTurn: isLiveTurn, workedFor: duration)
        return rows
    }

    private static func foldableRows(
        _ items: [TranscriptItem],
        isLiveTurn: Bool = false,
        _ isFoldable: (TranscriptItem) -> Bool = { Self.isProcess($0) }
    ) -> [TranscriptRow] {
        var rows: [TranscriptRow] = []
        var run: [TranscriptItem] = []

        func flush(isTrailing: Bool) {
            guard !run.isEmpty else { return }
            // Only a group that still has an active/streaming step of its own OR
            // sits at the very end of an in-progress turn should render as live.
            // Earlier groups already followed by assistant prose or another row
            // are settled once their own steps reach terminal status.
            let groupIsLive = isLive(run) || (isLiveTurn && isTrailing)
            rows.append(.group(run, isLiveTurn: groupIsLive))
            run = []
        }

        for item in items {
            if isFoldable(item) {
                if let currentRun = run.last(where: { $0.runId != nil })?.runId,
                   let nextRun = item.runId,
                   currentRun != nextRun {
                    flush(isTrailing: false)
                }
                run.append(item)
            } else {
                flush(isTrailing: false)
                rows.append(.item(item))
            }
        }
        flush(isTrailing: true)
        return rows
    }

    /// What a turn folds into a process group: reasoning, tool calls, orphaned tool
    /// results, and background subagent callbacks in the parent session.
    public static func isProcess(_ item: TranscriptItem) -> Bool {
        switch item.kind {
        case .thinking, .toolCall, .toolResult: return true
        case .subagentEvent: return item.subagentId != "parent"
        default: return false
        }
    }
}

public extension TranscriptItem {
    /// Clean single-line teaser of a `.thinking` block, stripping common markdown
    /// decorators so collapsed rows read smoothly. Scans only enough characters
    /// to satisfy `limit` (O(limit) instead of O(text.count) on 50 KB thoughts).
    func thinkingPreview(limit: Int = 110, tail: Bool = false) -> String {
        guard limit > 0, !text.isEmpty else { return "" }
        // Tail previews only need the trailing window of the thought text.
        let source: Substring
        if tail, text.utf8.count > limit * 12 {
            let cut = text.utf8.index(text.utf8.endIndex, offsetBy: -(limit * 12))
            source = text[cut...]
        } else {
            source = text[...]
        }

        var output = ""
        output.reserveCapacity(min(limit + 16, 256))
        var charCount = 0
        var truncatedEarly = false
        let scanBudget = tail ? Int.max : (limit + 2)

        for rawLine in source.split(whereSeparator: \.isNewline) {
            var s = rawLine.drop(while: { $0 == " " || $0 == "\t" || $0 == "\r" })
            while let first = s.first, first == "#" || first == ">" || first == "-" || first == "*" {
                s = s.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
            }
            while let last = s.last, last == " " || last == "\t" || last == "\r" {
                s = s.dropLast()
            }
            guard !s.isEmpty else { continue }

            let cleaned = String(s)
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
                .replacingOccurrences(of: "`", with: "")
            guard !cleaned.isEmpty else { continue }

            if !output.isEmpty {
                output.append(" ")
                charCount += 1
            }
            output.append(cleaned)
            charCount += cleaned.count
            if charCount >= scanBudget {
                truncatedEarly = true
                break
            }
        }

        guard !output.isEmpty else { return "" }
        if !truncatedEarly && charCount <= limit { return output }
        if tail {
            return "…" + String(output.suffix(max(1, limit - 1)))
        }
        return String(output.prefix(max(1, limit - 1))) + "…"
    }

    /// The one line that identifies this call on a folded row.
    var foldedSummary: String {
        if kind == .thinking {
            return thinkingPreview(limit: 100)
        }
        if QuietFamily.of(self) == .subagent {
            return SubagentSessionParser.foldedStepSummary(for: self)
        }
        let lower = (toolName ?? "").lowercased()
        if CodemodeNestedParser.isProgramTool(lower) {
            return codemodeFoldedSummary
        }
        if let command = toolArguments?.string("command"), !command.isEmpty {
            return command.oneLinePreview(limit: 120)
        }
        if lower == "grep" || lower == "search" || lower == "ripgrep" || lower == "tool_search" {
            let pattern = toolArguments?.string("pattern") ?? toolArguments?.string("query") ?? ""
            let path = toolFileDisplayName
            if !pattern.isEmpty, let path, path != "." {
                return "\"\(pattern.oneLinePreview(limit: 60))\" in \(path)"
            }
            if !pattern.isEmpty { return "\"\(pattern.oneLinePreview(limit: 80))\"" }
        }
        if lower == "find" || lower == "glob" {
            let pattern = toolArguments?.string("pattern") ?? toolArguments?.string("glob") ?? ""
            let path = toolFileDisplayName
            if !pattern.isEmpty, let path, path != "." {
                return "\(pattern.oneLinePreview(limit: 60)) in \(path)"
            }
            if !pattern.isEmpty { return pattern.oneLinePreview(limit: 80) }
        }
        if lower == "ls" {
            if let path = toolFilePath, !path.isEmpty { return path.oneLinePreview(limit: 100) }
            return "."
        }
        if lower == "web_search" || lower == "websearch" {
            if let query = toolArguments?.string("query"), !query.isEmpty {
                return query.oneLinePreview(limit: 100)
            }
        }
        if lower == "web_extract" || lower == "webfetch" || lower == "fetch" {
            if let url = toolArguments?.string("url"), !url.isEmpty {
                return url.oneLinePreview(limit: 100)
            }
        }
        if lower.hasPrefix("mcp__") || lower.hasPrefix("mcp:") {
            for key in ["url", "path", "file_path", "query", "pattern", "command", "prompt", "selector"] {
                if let val = toolArguments?.string(key), !val.isEmpty {
                    return val.oneLinePreview(limit: 100)
                }
            }
        }
        for key in ["file_path", "path", "filePath"] {
            if let path = toolArguments?.string(key), !path.isEmpty {
                return path.oneLinePreview(limit: 120)
            }
        }
        return toolInputSummary
    }

    private var codemodeFoldedSummary: String {
        if let run = nestedRun, !run.isEmpty {
            let countLabel = run.totalCount == 1
                ? PieCoreL10n.string("1 call")
                : PieCoreL10n.string("\(run.totalCount) calls")
            var targets: [String] = []
            var seen = Set<String>()
            for call in run.calls {
                let piece: String
                if let file = call.fileDisplayName {
                    piece = file
                } else {
                    let target = call.targetSummary
                    piece = target.isEmpty ? call.name : target.oneLinePreview(limit: 42)
                }
                if !piece.isEmpty, seen.insert(piece).inserted {
                    targets.append(piece)
                    if targets.count == 3 { break }
                }
            }
            if !targets.isEmpty {
                return "\(countLabel) · \(targets.joined(separator: ", "))"
            }
            return countLabel
        }
        if let code = scriptCode {
            let inferred = CodemodeScriptSummary.infer(from: code)
            if !inferred.isEmpty { return inferred }
        }
        return PieCoreL10n.string("Script")
    }
}

public extension String {
    /// "run commands" → "Run commands". Only ever applied to the head of a list.
    var capitalizedFirst: String {
        guard let first = first else { return self }
        return String(first).uppercased() + String(dropFirst())
    }
}
