//
//  ConversationTurnModel.swift
//  PiCode
//
//  First-class Turn-centric immutable projection model for the conversation
//  transcript.
//
//  Instead of re-scanning flat `TranscriptItem` / `TranscriptRow` arrays on every
//  streaming flush to infer `endsTurn`, `workedFor`, `modifiedFiles`, and footer
//  telemetry, each user prompt + agent response cycle is modeled directly as a
//  `ConversationTurn`. Completed turns are immutable and cached across streaming
//  deltas so live token flushes only recompute the single active tail turn.
//

import Foundation

/// One chronological presentation block inside a `ConversationTurn`.
public enum TurnSegment: Identifiable, Equatable, Sendable {
    /// Folded process run (thinking, tool calls, nested codemode steps, subagent callbacks).
    case activityGroup(TranscriptRow)
    /// Assistant prose / images rendered in the open transcript column.
    case assistantProse(TranscriptItem)
    /// System, error, compaction, retry, turn-duration, or standalone orphan notice.
    case notice(TranscriptItem)

    public var id: String {
        switch self {
        case .activityGroup(let row): return row.id
        case .assistantProse(let item), .notice(let item): return item.id
        }
    }

    public var row: TranscriptRow {
        switch self {
        case .activityGroup(let row): return row
        case .assistantProse(let item), .notice(let item): return .item(item)
        }
    }

    public var isThinkingOnly: Bool {
        guard case .activityGroup(let row) = self else { return false }
        return row.isThinkingOnly
    }
}

/// Turn-level completion summary computed once per turn (eliminates reverse-scanning
/// flat row arrays to reconstruct modified files, duration, usage, or prompt text).
public struct TurnSummary: Equatable, Sendable {
    public var responseText: String
    public var entryID: String?
    public var hoverID: String
    public var timestamp: Date?
    public var modelName: String?
    public var usage: PiUsage?
    public var duration: TimeInterval?
    public var modifiedFiles: [FileChange]
    public var turnPrompt: String?

    public init(
        responseText: String,
        entryID: String? = nil,
        hoverID: String,
        timestamp: Date? = nil,
        modelName: String? = nil,
        usage: PiUsage? = nil,
        duration: TimeInterval? = nil,
        modifiedFiles: [FileChange] = [],
        turnPrompt: String? = nil
    ) {
        self.responseText = responseText
        self.entryID = entryID
        self.hoverID = hoverID
        self.timestamp = timestamp
        self.modelName = modelName
        self.usage = usage
        self.duration = duration
        self.modifiedFiles = modifiedFiles
        self.turnPrompt = turnPrompt
    }

    public func asResponseMetadata(endsTurn: Bool, isLastTurn: Bool) -> TranscriptResponseMetadata {
        TranscriptResponseMetadata(
            text: endsTurn ? responseText : "",
            entryID: entryID,
            hoverID: hoverID,
            timestamp: timestamp,
            endsTurn: endsTurn,
            isLastTurn: isLastTurn,
            modelName: endsTurn ? modelName : nil,
            usage: endsTurn ? usage : nil,
            turnDuration: endsTurn ? duration : nil,
            modifiedFiles: endsTurn ? modifiedFiles : [],
            turnPrompt: endsTurn ? turnPrompt : nil
        )
    }
}

/// One complete (or currently streaming) conversation turn: optional user prompt,
/// chronological response segments, and precomputed turn-level telemetry.
public struct ConversationTurn: Identifiable, Equatable, Sendable {
    public var id: String
    public var prompt: TranscriptItem?
    public var segments: [TurnSegment]
    public var isLive: Bool
    public var isLastTurn: Bool
    public var summary: TurnSummary?

    public init(
        id: String,
        prompt: TranscriptItem? = nil,
        segments: [TurnSegment] = [],
        isLive: Bool = false,
        isLastTurn: Bool = false,
        summary: TurnSummary? = nil
    ) {
        self.id = id
        self.prompt = prompt
        self.segments = segments
        self.isLive = isLive
        self.isLastTurn = isLastTurn
        self.summary = summary
    }

    /// Segments visible under the user's current `thinkingDisplayMode`.
    public func visibleSegments(hidingThinking: Bool) -> [TurnSegment] {
        guard hidingThinking else { return segments }
        return segments.filter { !$0.isThinkingOnly }
    }

    /// Fine-grained, independently recyclable render entries for AppKit
    /// `NSTableView` (Route B). Splitting each turn into segment-level entries
    /// ensures streaming deltas only invalidate the single active tail cell
    /// rather than re-laying out all earlier tool groups and prose in the turn.
    public func renderEntries() -> [TranscriptRenderEntry] {
        var entries: [TranscriptRenderEntry] = []
        entries.reserveCapacity((prompt == nil ? 0 : 1) + segments.count + (summary == nil ? 0 : 1))
        if let prompt {
            entries.append(.userPrompt(turnID: id, item: prompt))
        }
        for segment in segments {
            switch segment {
            case .activityGroup(let row):
                entries.append(.activityGroup(turnID: id, row: row))
            case .assistantProse(let item):
                entries.append(.assistantProse(turnID: id, item: item))
            case .notice(let item):
                entries.append(.notice(turnID: id, item: item))
            }
        }
        if let summary {
            entries.append(
                .turnFooter(
                    turnID: id,
                    response: summary.asResponseMetadata(endsTurn: true, isLastTurn: isLastTurn),
                    isLastTurn: isLastTurn,
                    hasPrecedingSegments: !segments.isEmpty
                )
            )
        }
        return entries
    }
}

/// One independently recyclable transcript row projected from a `ConversationTurn`.
public enum TranscriptRenderEntry: Identifiable, Equatable, Sendable {
    case userPrompt(turnID: String, item: TranscriptItem)
    case activityGroup(turnID: String, row: TranscriptRow)
    case assistantProse(turnID: String, item: TranscriptItem)
    case notice(turnID: String, item: TranscriptItem)
    case turnFooter(
        turnID: String,
        response: TranscriptResponseMetadata,
        isLastTurn: Bool,
        hasPrecedingSegments: Bool
    )

    public var id: String {
        switch self {
        case .userPrompt(_, let item): return item.id
        case .activityGroup(_, let row): return row.id
        case .assistantProse(_, let item): return item.id
        case .notice(_, let item): return item.id
        case .turnFooter(let turnID, _, _, _): return "turn-footer-\(turnID)"
        }
    }

    public var turnID: String {
        switch self {
        case .userPrompt(let turnID, _),
             .activityGroup(let turnID, _),
             .assistantProse(let turnID, _),
             .notice(let turnID, _),
             .turnFooter(let turnID, _, _, _):
            return turnID
        }
    }

    public var isThinkingOnly: Bool {
        guard case .activityGroup(_, let row) = self else { return false }
        return row.isThinkingOnly
    }

    public var isStreamingTail: Bool {
        switch self {
        case .userPrompt(_, let item), .assistantProse(_, let item), .notice(_, let item):
            return item.isStreaming
        case .activityGroup(_, let row):
            return row.isLiveTurn || row.isLive
        case .turnFooter:
            return false
        }
    }
}

/// Pure, Foundation-only builder turning flat `[TranscriptItem]` into immutable
/// `[ConversationTurn]` snapshots.
public enum ConversationTurnBuilder {
    public static func buildTurns(from items: [TranscriptItem], isWorking: Bool = false) -> [ConversationTurn] {
        guard !items.isEmpty else { return [] }

        var rawTurns: [(prompt: TranscriptItem?, body: [TranscriptItem])] = []
        var currentPrompt: TranscriptItem?
        var currentBody: [TranscriptItem] = []

        func flush() {
            guard currentPrompt != nil || !currentBody.isEmpty else { return }
            rawTurns.append((prompt: currentPrompt, body: currentBody))
            currentPrompt = nil
            currentBody = []
        }

        for item in items {
            if item.kind == .user {
                flush()
                currentPrompt = item
            } else {
                currentBody.append(item)
            }
        }
        flush()

        let lastIndex = rawTurns.count - 1
        return rawTurns.enumerated().map { index, raw in
            buildTurn(
                prompt: raw.prompt,
                bodyItems: raw.body,
                isLastTurn: index == lastIndex,
                isWorking: isWorking && index == lastIndex
            )
        }
    }

    public static func buildTurn(
        prompt: TranscriptItem?,
        bodyItems: [TranscriptItem],
        isLastTurn: Bool,
        isWorking: Bool
    ) -> ConversationTurn {
        let turnID = prompt?.id ?? bodyItems.first?.id ?? "turn-empty"
        let hasStreamingBody = bodyItems.contains { item in
            switch item.kind {
            case .thinking, .assistant: return item.isStreaming
            case .toolCall: return !item.toolStatus.isTerminal
            default: return item.isStreaming
            }
        }
        let isLive = isLastTurn && (isWorking || hasStreamingBody)

        // Fold consecutive process items into `.activityGroup` rows.
        let bodyRows = TranscriptRows.group(bodyItems, isWorking: isLive)
        let segments: [TurnSegment] = bodyRows.map { row in
            switch row {
            case .group:
                return .activityGroup(row)
            case .item(let item):
                if item.kind == .assistant {
                    return .assistantProse(item)
                }
                return .notice(item)
            }
        }

        let summary = buildSummary(
            prompt: prompt,
            bodyItems: bodyItems,
            bodyRows: bodyRows
        )

        return ConversationTurn(
            id: turnID,
            prompt: prompt,
            segments: segments,
            isLive: isLive,
            isLastTurn: isLastTurn,
            summary: summary
        )
    }

    /// Single source of truth for whether the transcript needs a bottom
    /// "Thinking…" indicator while waiting for the next token or tool event.
    public static func showsThinkingIndicator(
        turns: [ConversationTurn],
        hidingThinking: Bool,
        hasPendingWork: Bool,
        hasStatusBlocker: Bool
    ) -> Bool {
        guard !hasStatusBlocker, let lastTurn = turns.last else { return false }
        let awaitingFirstEvent = lastTurn.prompt?.isStreaming == true && lastTurn.segments.isEmpty
        guard hasPendingWork || awaitingFirstEvent else { return false }

        let visibleSegments = lastTurn.visibleSegments(hidingThinking: hidingThinking)
        guard let lastSegment = visibleSegments.last else {
            return true
        }

        switch lastSegment {
        case .activityGroup(let row):
            guard row.isLiveTurn else { return true }
            if !hidingThinking, row.streamingThinkingItem != nil {
                return false
            }
            return row.items.contains { $0.toolStatus == .failure || $0.toolStatus == .cancelled }
        case .assistantProse(let item):
            return !item.isStreaming
        case .notice(let item):
            switch item.kind {
            case .thinking: return hidingThinking || !item.isStreaming
            case .toolCall: return item.toolStatus.isTerminal
            default: return true
            }
        }
    }

    // MARK: - Turn Summary

    private static func buildSummary(
        prompt: TranscriptItem?,
        bodyItems: [TranscriptItem],
        bodyRows: [TranscriptRow]
    ) -> TurnSummary? {
        var assistantTexts: [String] = []
        var lastAssistant: TranscriptItem?
        for item in bodyItems where item.kind == .assistant {
            if !item.text.isEmpty {
                assistantTexts.append(item.text)
            }
            lastAssistant = item
        }
        guard let lastAssistant else { return nil }

        let modifiedFiles = TranscriptItem.deduplicatedFileChanges(
            bodyItems.flatMap(\.fileChanges).filter { $0.kind != .read }
        )
        let turnWorkedFor = bodyRows.last(where: { $0.workedFor != nil })?.workedFor
        let duration = turnWorkedFor ?? TranscriptRow.group(bodyItems).workedDuration
        let modelName = bodyItems.last(where: { $0.kind == .assistant && ($0.modelName?.isEmpty == false) })?.modelName
            ?? lastAssistant.modelName

        return TurnSummary(
            responseText: assistantTexts.joined(separator: "\n\n"),
            entryID: lastAssistant.forkEntryId,
            hoverID: lastAssistant.forkEntryId ?? lastAssistant.id,
            timestamp: lastAssistant.timestamp,
            modelName: modelName,
            usage: aggregateUsage(in: bodyItems),
            duration: duration,
            modifiedFiles: modifiedFiles,
            turnPrompt: prompt.flatMap(cleanUserPromptPreview(for:))
        )
    }

    private static func aggregateUsage(in items: [TranscriptItem]) -> PiUsage? {
        var seenMessagePrefixes = Set<String>()
        var total = PiUsage.zero
        var found = false
        for item in items where item.kind == .assistant {
            guard let usage = item.usage, !usage.isEmpty else { continue }
            let key: String
            if let range = item.id.range(of: "-assistant-") {
                key = String(item.id[..<range.lowerBound])
            } else {
                key = item.id
            }
            guard seenMessagePrefixes.insert(key).inserted else { continue }
            found = true
            total.input += usage.input
            total.output += usage.output
            total.cacheRead += usage.cacheRead
            total.cacheWrite += usage.cacheWrite
            total.totalTokens += usage.totalTokens
            total.cost += usage.cost
        }
        return found ? total : nil
    }

    private static func cleanUserPromptPreview(for item: TranscriptItem) -> String? {
        PromptContextCodec.cleanPromptSummary(from: item.text, limit: 140)
    }
}
