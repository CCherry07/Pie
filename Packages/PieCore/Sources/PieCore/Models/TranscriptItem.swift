//
//  TranscriptItem.swift
//  PiCode
//
//  Presentation model for one row in the transcript. Built from Pi messages and
//  live events; never persisted and never treated as authoritative state.
//

import Foundation
import os

public enum ToolStatus: Equatable, Sendable {
    case pending
    case running
    case success
    case failure
    case cancelled

    public var label: String {
        switch self {
        case .pending: return PieCoreL10n.string("Queued")
        case .running: return PieCoreL10n.string("Running")
        case .success: return PieCoreL10n.string("Done")
        case .failure: return PieCoreL10n.string("Failed")
        case .cancelled: return PieCoreL10n.string("Cancelled")
        }
    }

    public var isTerminal: Bool {
        switch self {
        case .success, .failure, .cancelled: return true
        default: return false
        }
    }
}

/// Pi records two kinds of summary, and they are different facts: a *compaction*
/// folded the earlier context away to make room, while a *branch summary*
/// describes the path that was left behind when the user switched branches.
///
/// Both are one quiet line in the transcript — the summary text is a compression
/// nobody reads as prose — so the row still has to know which one it is to name it
/// correctly. Carrying the distinction rather than the finished label keeps the
/// wording (and the glyph, which matches the session tree's for the same entry) in
/// one place, next to the model it describes.
public enum SummaryKind: String, Equatable, Sendable {
    case compaction
    case branch

    public var label: String {
        switch self {
        case .compaction: return PieCoreL10n.string("Compact context")
        case .branch: return PieCoreL10n.string("Branch summary")
        }
    }

    public var systemImage: String {
        switch self {
        case .compaction: return "shrink"
        case .branch: return "git-branch"
        }
    }
}

/// A file touched by an agent turn, derived from tool inputs/outputs.
public struct FileChange: Identifiable, Equatable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case created
        case modified
        case deleted
        case read

        public var label: String {
            switch self {
            case .created: return PieCoreL10n.string("created")
            case .modified: return PieCoreL10n.string("modified")
            case .deleted: return PieCoreL10n.string("deleted")
            case .read: return PieCoreL10n.string("read")
            }
        }

        public var systemImage: String {
            switch self {
            case .created: return "add-circle"
            case .modified: return "edit"
            case .deleted: return "minus-cirlce"
            case .read: return "view"
            }
        }

        /// The matching working-tree status, used when the change is not in
        /// `git status` (for example a file Pi created and then removed).
        public var gitStatus: GitFileChange.Status {
            switch self {
            case .created: return .added
            case .modified: return .modified
            case .deleted: return .deleted
            case .read: return .modified
            }
        }
    }

    public var id: String { path + kind.rawValue }
    public var path: String
    public var kind: Kind
    public var additions: Int?
    public var deletions: Int?

    public init(
        path: String,
        kind: Kind,
        additions: Int? = nil,
        deletions: Int? = nil
    ) {
        self.path = path
        self.kind = kind
        self.additions = additions
        self.deletions = deletions
    }

    /// Shared file-change extractor for top-level tool calls and nested codemode calls.
    public static func fromToolCall(
        toolName: String,
        path: String?,
        arguments: JSONValue?,
        diffText: String?,
        zeroCountsAsNil: Bool = false
    ) -> FileChange? {
        guard let path else { return nil }
        switch toolName.lowercased() {
        case "write":
            let diffCounts = diffText.flatMap(CodemodeNestedParser.diffLineCounts)
            let content = arguments?.string("content") ?? ""
            let additions = diffCounts?.additions ?? (content.isEmpty ? nil : TranscriptItem.lineCount(content))
            return FileChange(path: path, kind: .created, additions: additions, deletions: diffCounts?.deletions)
        case "edit", "hashline_edit", "multiedit", "patch", "apply_patch":
            if let diffCounts = diffText.flatMap(CodemodeNestedParser.diffLineCounts) {
                return FileChange(
                    path: path,
                    kind: .modified,
                    additions: diffCounts.additions,
                    deletions: diffCounts.deletions
                )
            }
            var additions = 0
            var deletions = 0
            let blocks = arguments?.array("edits") ?? []
            if blocks.isEmpty {
                if let new = arguments?.string("new_string") ?? arguments?.string("newText") {
                    additions += TranscriptItem.lineCount(new)
                }
                if let old = arguments?.string("old_string") ?? arguments?.string("oldText") {
                    deletions += TranscriptItem.lineCount(old)
                }
            } else {
                for block in blocks {
                    if let new = block.string("new_string") ?? block.string("newText") {
                        additions += TranscriptItem.lineCount(new)
                    }
                    if let old = block.string("old_string") ?? block.string("oldText") {
                        deletions += TranscriptItem.lineCount(old)
                    }
                }
            }
            return FileChange(
                path: path,
                kind: .modified,
                additions: zeroCountsAsNil ? (additions > 0 ? additions : nil) : additions,
                deletions: zeroCountsAsNil ? (deletions > 0 ? deletions : nil) : deletions
            )
        case "read":
            return FileChange(path: path, kind: .read, additions: nil, deletions: nil)
        default:
            return nil
        }
    }
}

/// Thread-safe, value-copy-invalidated cache slot for expensive derived tool
/// fields (`nestedRun`, `fileChanges`). Excluded from `Equatable` so compiler-
/// synthesized `TranscriptItem` equality stays exact across all real fields.
public struct TranscriptItemDerivedCacheSlot: Equatable, @unchecked Sendable {
    private struct State {
        public var nestedRunLoaded = false
        public var nestedRun: CodemodeNestedRun?
        public var fileChanges: [FileChange]?
    }

    private let lock = OSAllocatedUnfairLock(initialState: State())

    public static func == (lhs: Self, rhs: Self) -> Bool { true }

    public func nestedRun(compute: () -> CodemodeNestedRun?) -> CodemodeNestedRun? {
        if let cached = lock.withLock({ state -> CodemodeNestedRun?? in
            state.nestedRunLoaded ? .some(state.nestedRun) : nil
        }) {
            return cached
        }
        let value = compute()
        lock.withLock { state in
            state.nestedRunLoaded = true
            state.nestedRun = value
        }
        return value
    }

    public func fileChanges(compute: () -> [FileChange]) -> [FileChange] {
        if let cached = lock.withLock({ $0.fileChanges }) {
            return cached
        }
        let value = compute()
        lock.withLock { $0.fileChanges = value }
        return value
    }
}

public struct TranscriptItem: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case user
        case assistant
        case thinking
        case toolCall
        case toolResult
        case system
        case subagentEvent
        case error
        case compaction
        case retry
        case turnDuration

        public var isMessage: Bool {
            switch self {
            case .user, .assistant: return true
            default: return false
            }
        }
    }

    public var id: String
    public var kind: Kind {
        didSet { if oldValue != kind { _derivedCache = TranscriptItemDerivedCacheSlot() } }
    }
    public var text: String = ""
    public var isStreaming: Bool = false
    public var timestamp: Date?
    /// Durable Pi entry id when the item maps to a session entry.
    public var entryId: String?
    /// Durable `pi-rs` run id (`OperationStarted.id`) that produced this item, when available.
    public var runId: String?

    // Assistant metadata
    public var modelName: String?
    public var provider: String?
    public var usage: PiUsage?
    public var stopReason: String?
    public var errorMessage: String?
    /// Optional Responses API text phase (`commentary` vs `final_answer`).
    public var messagePhase: AssistantMessagePhase?
    /// True when the source assistant `PiMessage` also emitted tool calls (making
    /// prose in that message pre-tool commentary regardless of provider stopReason).
    public var hasSiblingToolCall: Bool = false

    // Media & tool metadata
    public var images: [PiContentBlock] = []
    public var toolCallId: String?
    public var toolName: String? {
        didSet { if oldValue != toolName { _derivedCache = TranscriptItemDerivedCacheSlot() } }
    }
    public var toolArguments: JSONValue? {
        didSet { if oldValue != toolArguments { _derivedCache = TranscriptItemDerivedCacheSlot() } }
    }
    public var toolOutput: String?
    public var toolResultContent: [PiContentBlock] = []
    public var toolStatus: ToolStatus = .pending
    public var toolStartedAt: Date?
    public var toolEndedAt: Date?
    public var toolDurationMs: Double?
    public var toolDetails: JSONValue? {
        didSet { if oldValue != toolDetails { _derivedCache = TranscriptItemDerivedCacheSlot() } }
    }
    public var fullOutputPath: String?

    // System & subagent row metadata
    public var badge: String?
    public var subagentId: String?
    public var subagentProfile: String?
    public var subagentEventKind: SubagentEventKind?
    public var subagentOutcome: String?
    /// Set on `.compaction` items: which of Pi's two summaries this row is.
    public var summaryKind: SummaryKind?
    /// Set on `.compaction` items when Pi reported how many tokens were compacted.
    public var summaryTokensBefore: Int?
    /// Set on user items so the transcript can offer fork-from-here.
    public var forkEntryId: String?
    /// Internal cache for expensive derived tool fields; invalidated on mutation.
    public var _derivedCache = TranscriptItemDerivedCacheSlot()

    public init(
        id: String,
        kind: Kind,
        text: String = "",
        isStreaming: Bool = false,
        timestamp: Date? = nil,
        entryId: String? = nil,
        runId: String? = nil,
        modelName: String? = nil,
        provider: String? = nil,
        usage: PiUsage? = nil,
        stopReason: String? = nil,
        errorMessage: String? = nil,
        messagePhase: AssistantMessagePhase? = nil,
        hasSiblingToolCall: Bool = false,
        images: [PiContentBlock] = [],
        toolCallId: String? = nil,
        toolName: String? = nil,
        toolArguments: JSONValue? = nil,
        toolOutput: String? = nil,
        toolResultContent: [PiContentBlock] = [],
        toolStatus: ToolStatus = .pending,
        toolStartedAt: Date? = nil,
        toolEndedAt: Date? = nil,
        toolDurationMs: Double? = nil,
        toolDetails: JSONValue? = nil,
        fullOutputPath: String? = nil,
        badge: String? = nil,
        subagentId: String? = nil,
        subagentProfile: String? = nil,
        subagentEventKind: SubagentEventKind? = nil,
        subagentOutcome: String? = nil,
        summaryKind: SummaryKind? = nil,
        summaryTokensBefore: Int? = nil,
        forkEntryId: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.text = text
        self.isStreaming = isStreaming
        self.timestamp = timestamp
        self.entryId = entryId
        self.runId = runId
        self.modelName = modelName
        self.provider = provider
        self.usage = usage
        self.stopReason = stopReason
        self.errorMessage = errorMessage
        self.messagePhase = messagePhase
        self.hasSiblingToolCall = hasSiblingToolCall
        self.images = images
        self.toolCallId = toolCallId
        self.toolName = toolName
        self.toolArguments = toolArguments
        self.toolOutput = toolOutput
        self.toolResultContent = toolResultContent
        self.toolStatus = toolStatus
        self.toolStartedAt = toolStartedAt
        self.toolEndedAt = toolEndedAt
        self.toolDurationMs = toolDurationMs
        self.toolDetails = toolDetails
        self.fullOutputPath = fullOutputPath
        self.badge = badge
        self.subagentId = subagentId
        self.subagentProfile = subagentProfile
        self.subagentEventKind = subagentEventKind
        self.subagentOutcome = subagentOutcome
        self.summaryKind = summaryKind
        self.summaryTokensBefore = summaryTokensBefore
        self.forkEntryId = forkEntryId
    }

    public var isError: Bool {
        kind == .error || (kind == .toolCall && toolStatus == .failure)
    }

    public var duration: TimeInterval? {
        if let toolDurationMs, toolDurationMs.isFinite, toolDurationMs >= 0 {
            return toolDurationMs / 1000.0
        }
        guard let toolStartedAt else { return nil }
        return (toolEndedAt ?? Date()).timeIntervalSince(toolStartedAt)
    }

    /// Parsed nested calls for program tools such as `codemode` / `fabric_exec`
    /// (cached per item state so streaming flushes parse once instead of 6–7×).
    public var nestedRun: CodemodeNestedRun? {
        guard kind == .toolCall, CodemodeNestedParser.isProgramTool(toolName) else { return nil }
        return _derivedCache.nestedRun {
            CodemodeNestedParser.parse(details: toolDetails)
        }
    }

    public var nestedCalls: [CodemodeNestedCall] {
        nestedRun?.calls ?? []
    }

    /// JS/program source passed to `codemode` / `fabric_exec`, if any.
    public var scriptCode: String? {
        guard let code = toolArguments?.string("code"), !code.isEmpty else { return nil }
        return code
    }

    /// Parsed skill invocation envelope on a user message (`/skill:name …` or
    /// `<skill name="…" …>…</skill>`), separating the skill badge from the user's
    /// own prompt text.
    public struct SkillInvocation: Equatable, Sendable {
        public var name: String
        public var skillBody: String?
        public var userText: String

        public init(
            name: String,
            skillBody: String? = nil,
            userText: String
        ) {
            self.name = name
            self.skillBody = skillBody
            self.userText = userText
        }
    }

    public var skillInvocation: SkillInvocation? {
        guard kind == .user else { return nil }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("<skill ") || trimmed.hasPrefix("<skill>"),
           let closeTagRange = trimmed.range(of: "</skill>") {
            let headerEnd = trimmed.firstIndex(of: ">") ?? trimmed.startIndex
            let header = String(trimmed[trimmed.startIndex..<headerEnd])
            var name = "skill"
            if let nameRange = header.range(of: "name=\""),
               let quoteEnd = header[nameRange.upperBound...].firstIndex(of: "\"") {
                let parsed = String(header[nameRange.upperBound..<quoteEnd])
                if !parsed.isEmpty { name = parsed }
            }
            let bodyStart = headerEnd < trimmed.endIndex ? trimmed.index(after: headerEnd) : headerEnd
            let body = String(trimmed[bodyStart..<closeTagRange.lowerBound])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            let trailing = String(trimmed[closeTagRange.upperBound...])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return SkillInvocation(name: name, skillBody: body.isEmpty ? nil : body, userText: trailing)
        }
        if trimmed.hasPrefix("/skill:") {
            let afterPrefix = trimmed.dropFirst("/skill:".count)
            let nameEnd = afterPrefix.firstIndex(where: { $0.isWhitespace }) ?? afterPrefix.endIndex
            let name = String(afterPrefix[..<nameEnd])
            if !name.isEmpty {
                let rest = String(afterPrefix[nameEnd...]).trimmingCharacters(in: .whitespacesAndNewlines)
                return SkillInvocation(name: name, skillBody: nil, userText: rest)
            }
        }
        return nil
    }

    /// One-line summary of a tool invocation, e.g. `bash(command: ls -la)`.
    public var toolInputSummary: String {
        guard let toolArguments else { return "" }
        if case .object(let dictionary) = toolArguments {
            // Prefer the single most descriptive argument.
            for key in ["command", "file_path", "path", "pattern", "url", "query", "prompt"] {
                if let value = dictionary[key]?.stringValue, !value.isEmpty {
                    return "\(key): \(value.oneLinePreview(limit: 160))"
                }
            }
            if let first = dictionary.keys.sorted().first, let value = dictionary[first] {
                return "\(first): \(value.compactDescription.oneLinePreview(limit: 160))"
            }
        }
        return toolArguments.compactDescription.oneLinePreview(limit: 160)
    }

    /// File changes implied by this item, when it is a write/edit/read tool call
    /// or a `codemode` script that invoked file tools internally (cached per item state).
    public var fileChanges: [FileChange] {
        guard kind == .toolCall, let toolName else { return [] }
        return _derivedCache.fileChanges {
            let lower = toolName.lowercased()

            if CodemodeNestedParser.isProgramTool(lower) {
                let script = scriptCode
                let changes: [FileChange] = nestedCalls.compactMap { call in
                    guard var change = call.fileChange else { return nil }
                    if change.kind == .created,
                       let script,
                       let written = CodemodeScriptSummary.extractWrittenContent(forPath: change.path, from: script),
                       !written.isEmpty {
                        change.additions = max(change.additions ?? 0, Self.lineCount(written))
                    }
                    return change
                }
                return Self.deduplicatedFileChanges(changes)
            }

            guard let toolArguments else { return [] }
            let path = toolArguments.string("file_path")
                ?? toolArguments.string("path")
                ?? toolArguments.string("filePath")
            let diffText = toolDetails?.string("diff") ?? toolDetails?.string("patch")
            guard let change = FileChange.fromToolCall(
                toolName: lower,
                path: path,
                arguments: toolArguments,
                diffText: diffText,
                zeroCountsAsNil: false
            ) else {
                return []
            }
            return [change]
        }
    }

    /// Merges file changes by path, keeping mutations ahead of reads and summing
    /// line counts when the same path was edited multiple times.
    public static func deduplicatedFileChanges(_ changes: [FileChange]) -> [FileChange] {
        var order: [String: Int] = [:]
        var result: [FileChange] = []
        for change in changes {
            if let index = order[change.path] {
                var existing = result[index]
                if existing.kind == .read && change.kind != .read {
                    existing.kind = change.kind
                }
                if let add = change.additions {
                    existing.additions = (existing.additions ?? 0) + add
                }
                if let del = change.deletions {
                    existing.deletions = (existing.deletions ?? 0) + del
                }
                result[index] = existing
            } else {
                order[change.path] = result.count
                result.append(change)
            }
        }
        return result
    }

    /// Lines in `text`, counted the way `split(separator: "\n",
    /// omittingEmptySubsequences: false).count` does, without building a
    /// substring per line. `fileChanges` runs over every call in the session
    /// on each message boundary, and a written file can be thousands of lines.
    public static func lineCount(_ text: String) -> Int {
        text.utf8.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
    }

    /// The path argument of a file tool, under any of the keys Pi sends. `edit`,
    /// `read` and `write` all name the file here; the argument is relative when Pi
    /// ran in the project, and absolute when it did not.
    public var toolFilePath: String? {
        for key in ["file_path", "path", "filePath"] {
            if let path = toolArguments?.string(key), !path.isEmpty { return path }
        }
        return nil
    }

    /// The bare name of the file a read or edit touched. The folded row shows this
    /// rather than the path it was given: the path is long, it is in the item's
    /// arguments, and the change chips elsewhere in the transcript already carry it
    /// in full. A row that named the directory twice would say less, not more.
    public var toolFileDisplayName: String? {
        guard let path = toolFilePath else { return nil }
        return (path as NSString).lastPathComponent
    }

    /// The command a `bash` call ran, verbatim. The row and the terminal block are
    /// the only places it is shown, so it is kept as Pi wrote it.
    public var commandText: String? {
        guard let command = toolArguments?.string("command"), !command.isEmpty else { return nil }
        return command
    }

    /// The two halves of every change an edit call made. Pi's `edit` sends an
    /// `edits` array of `{oldText, newText}`; an older shape sent one pair at the
    /// top level, and a `write` sends the whole file as `content`. All three arrive
    /// here in one shape so the diff renderer has only one to draw.
    public var editBlocks: [(old: String, new: String)] {
        guard kind == .toolCall else { return [] }
        let blocks = toolArguments?.array("edits") ?? []
        if !blocks.isEmpty {
            return blocks.map { block in
                (
                    old: block.string("oldText") ?? block.string("old_string") ?? "",
                    new: block.string("newText") ?? block.string("new_string") ?? ""
                )
            }
        }
        let old = toolArguments?.string("oldText") ?? toolArguments?.string("old_string") ?? ""
        let new = toolArguments?.string("newText") ?? toolArguments?.string("new_string")
            ?? toolArguments?.string("content")
            ?? ""
        return (old.isEmpty && new.isEmpty) ? [] : [(old: old, new: new)]
    }
}

/// Pending steering and follow-up messages reported by `queue_update`.
public struct QueueSnapshot: Equatable, Sendable {
    public var steering: [QueuedMessage] = []
    public var followUp: [QueuedMessage] = []

    public init(steering: [QueuedMessage] = [], followUp: [QueuedMessage] = []) {
        self.steering = steering
        self.followUp = followUp
    }

    public struct QueuedMessage: Identifiable, Equatable, Sendable {
        public var id = UUID()
        public var text: String

        public init(id: UUID = UUID(), text: String) {
            self.id = id
            self.text = text
        }
    }

    public var isEmpty: Bool { steering.isEmpty && followUp.isEmpty }
    public var count: Int { steering.count + followUp.count }

    public mutating func update(steering texts: [String], followUp followUpTexts: [String]) {
        steering = Self.merge(existing: steering, incoming: texts)
        followUp = Self.merge(existing: followUp, incoming: followUpTexts)
    }

    /// Pi reports queue text only, so retain existing ids for identical text to
    /// keep SwiftUI from re-animating rows that did not change.
    private static func merge(existing: [QueuedMessage], incoming: [String]) -> [QueuedMessage] {
        var pool = existing
        var result: [QueuedMessage] = []
        for text in incoming {
            if let index = pool.firstIndex(where: { $0.text == text }) {
                result.append(pool.remove(at: index))
            } else {
                result.append(QueuedMessage(text: text))
            }
        }
        return result
    }
}
