//
//  SessionTurnDiffModels.swift
//  PiCode
//
//  Pure Foundation models and builder for per-turn and multi-turn diff
//  inspection in Review's `Session` tab. Supports:
//  - Selecting all turns, the latest N turns with changes, or arbitrary
//    multi-selected turns via checkboxes.
//  - Detecting contiguous checkpoint-backed turn ranges so Git repositories can
//    compute exact net-change diffs (`beforeRef` .. `afterRef`), with seamless
//    fallback to scoped `SessionWriteDiffBuilder` tool patches.
//

import Foundation

/// Summary of one conversation turn for per-turn / multi-turn diff selection.
public struct SessionTurnDiffSnapshot: Identifiable, Equatable, Sendable {
    public var id: String
    /// 1-based chronological turn number across the session (`#1`, `#2`, ...).
    public var turnNumber: Int
    /// 0-based turn index aligned with `TurnCheckpointRecord.turnIndex`.
    public var turnIndex: Int
    public var forkEntryId: String?
    public var promptPreview: String
    public var timestamp: Date?
    /// Deduplicated non-read file writes/edits recorded in this turn, sorted by path.
    public var fileChanges: [GitFileChange]
    public var additions: Int
    public var deletions: Int
    /// Matched hidden Git-ref checkpoint for this turn, if available.
    public var checkpoint: TurnCheckpointRecord?

    public init(
        id: String,
        turnNumber: Int,
        turnIndex: Int,
        forkEntryId: String? = nil,
        promptPreview: String,
        timestamp: Date? = nil,
        fileChanges: [GitFileChange],
        additions: Int,
        deletions: Int,
        checkpoint: TurnCheckpointRecord? = nil
    ) {
        self.id = id
        self.turnNumber = turnNumber
        self.turnIndex = turnIndex
        self.forkEntryId = forkEntryId
        self.promptPreview = promptPreview
        self.timestamp = timestamp
        self.fileChanges = fileChanges
        self.additions = additions
        self.deletions = deletions
        self.checkpoint = checkpoint
    }

    public var hasCheckpointDiff: Bool {
        guard let checkpoint else { return false }
        return checkpoint.afterRef != nil && checkpoint.hasWorkspaceDiff
    }

    public var hasWorkspaceChanges: Bool {
        !fileChanges.isEmpty || hasCheckpointDiff
    }
}

/// Active turn filter inside Review's `Session` tab.
public enum SessionTurnSelection: Equatable, Hashable, Sendable {
    /// Show every turn in the session (default).
    case all
    /// Dynamically follow the latest N turns that modified workspace files.
    case last(Int)
    /// Explicit multi-select of one or more specific turn IDs.
    case custom(Set<String>)
}

/// Resolved turn scope ready for Review diff rendering.
public struct ResolvedSessionTurnScope: Equatable, Sendable {
    public struct RefRange: Equatable, Hashable, Sendable {
        public var fromRef: String
        public var toRef: String

        public init(fromRef: String, toRef: String) {
            self.fromRef = fromRef
            self.toRef = toRef
        }
    }

    /// Chronologically ordered selected turns.
    public var selectedTurns: [SessionTurnDiffSnapshot]
    /// Selected turn IDs for O(1) membership checks.
    public var selectedTurnIDs: Set<String>
    /// Non-nil when selected turns form a contiguous change range whose endpoints
    /// have valid Git checkpoint refs (`beforeRef` -> `afterRef`).
    public var checkpointRefRange: RefRange?

    public init(
        selectedTurns: [SessionTurnDiffSnapshot],
        selectedTurnIDs: Set<String>,
        checkpointRefRange: RefRange? = nil
    ) {
        self.selectedTurns = selectedTurns
        self.selectedTurnIDs = selectedTurnIDs
        self.checkpointRefRange = checkpointRefRange
    }
}

public nonisolated enum SessionTurnDiffBuilder {
    /// Partitions durable transcript items into per-turn snapshots and item slices
    /// using the exact same turn boundary rule as `ConversationTurnBuilder`.
    public static func buildSnapshots(
        from allItems: [TranscriptItem],
        checkpoints: [TurnCheckpointRecord],
        gitChanges: [GitFileChange]
    ) -> (snapshots: [SessionTurnDiffSnapshot], itemsByTurnID: [String: [TranscriptItem]]) {
        guard !allItems.isEmpty else { return ([], [:]) }

        var rawTurns: [(prompt: TranscriptItem?, body: [TranscriptItem])] = []
        var currentPrompt: TranscriptItem?
        var currentBody: [TranscriptItem] = []

        func flush() {
            guard currentPrompt != nil || !currentBody.isEmpty else { return }
            rawTurns.append((prompt: currentPrompt, body: currentBody))
            currentPrompt = nil
            currentBody = []
        }

        for item in allItems {
            if item.kind == .user {
                flush()
                currentPrompt = item
            } else {
                currentBody.append(item)
            }
        }
        flush()

        let gitByPath = Dictionary(
            gitChanges.map { ($0.path, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        var claimedCheckpointIDs: Set<String> = []
        var matchedCheckpoints: [Int: TurnCheckpointRecord] = [:]

        // Pass 1: exact `forkEntryId` matches.
        for (index, raw) in rawTurns.enumerated() {
            guard let entryID = raw.prompt?.forkEntryId, !entryID.isEmpty else { continue }
            if let match = checkpoints.last(where: {
                $0.forkEntryId == entryID && !claimedCheckpointIDs.contains($0.id)
            }) {
                matchedCheckpoints[index] = match
                claimedCheckpointIDs.insert(match.id)
            }
        }

        // Pass 2: fallback `turnIndex` matches for live/unforked records.
        for (index, _) in rawTurns.enumerated() where matchedCheckpoints[index] == nil {
            if let match = checkpoints.last(where: {
                $0.turnIndex == index && !claimedCheckpointIDs.contains($0.id)
            }) {
                matchedCheckpoints[index] = match
                claimedCheckpointIDs.insert(match.id)
            }
        }

        var snapshots: [SessionTurnDiffSnapshot] = []
        snapshots.reserveCapacity(rawTurns.count)
        var itemsByTurnID: [String: [TranscriptItem]] = [:]
        itemsByTurnID.reserveCapacity(rawTurns.count)

        for (index, raw) in rawTurns.enumerated() {
            let turnID = raw.prompt?.id ?? raw.body.first?.id ?? "turn-\(index + 1)"
            let promptPreview = raw.prompt.flatMap {
                PromptContextCodec.cleanPromptSummary(from: $0.text, limit: 120)
            } ?? ""
            let timestamp = raw.body.last(where: { $0.timestamp != nil })?.timestamp ?? raw.prompt?.timestamp

            let rawWrites = raw.body.flatMap(\.fileChanges).filter { $0.kind != .read }
            let dedupedWrites = TranscriptItem.deduplicatedFileChanges(rawWrites)
            var fileChanges: [GitFileChange] = []
            fileChanges.reserveCapacity(dedupedWrites.count)
            var totalAdd = 0
            var totalDel = 0

            for write in dedupedWrites {
                let additions = write.additions
                let deletions = write.deletions
                totalAdd += additions ?? 0
                totalDel += deletions ?? 0
                if let match = gitByPath[write.path] {
                    fileChanges.append(GitFileChange(
                        path: write.path,
                        oldPath: match.oldPath,
                        status: write.kind == .created ? .added : match.status,
                        isStaged: match.isStaged,
                        hasStagedChanges: match.hasStagedChanges,
                        hasUnstagedChanges: match.hasUnstagedChanges,
                        additions: additions ?? match.additions,
                        deletions: deletions ?? match.deletions
                    ))
                } else {
                    fileChanges.append(GitFileChange(
                        path: write.path,
                        oldPath: nil,
                        status: write.kind.gitStatus,
                        isStaged: false,
                        hasStagedChanges: false,
                        hasUnstagedChanges: true,
                        additions: additions,
                        deletions: deletions
                    ))
                }
            }
            fileChanges.sort { $0.path < $1.path }

            let snapshot = SessionTurnDiffSnapshot(
                id: turnID,
                turnNumber: index + 1,
                turnIndex: index,
                forkEntryId: raw.prompt?.forkEntryId,
                promptPreview: promptPreview,
                timestamp: timestamp,
                fileChanges: fileChanges,
                additions: totalAdd,
                deletions: totalDel,
                checkpoint: matchedCheckpoints[index]
            )
            snapshots.append(snapshot)
            itemsByTurnID[turnID] = raw.body
        }

        return (snapshots, itemsByTurnID)
    }

    /// Resolves `selection` against `allTurns` and determines whether a contiguous
    /// Git checkpoint range (`beforeRef` -> `afterRef`) can be used for net diffing.
    public static func resolveScope(
        selection: SessionTurnSelection,
        allTurns: [SessionTurnDiffSnapshot],
        isGitRepository: Bool
    ) -> ResolvedSessionTurnScope {
        guard !allTurns.isEmpty else {
            return ResolvedSessionTurnScope(selectedTurns: [], selectedTurnIDs: [], checkpointRefRange: nil)
        }

        let changedTurns = allTurns.filter(\.hasWorkspaceChanges)
        let selectedTurns: [SessionTurnDiffSnapshot]

        switch selection {
        case .all:
            selectedTurns = allTurns
        case .last(let count):
            let clamped = max(1, count)
            let pool = changedTurns.isEmpty ? allTurns : changedTurns
            selectedTurns = Array(pool.suffix(clamped))
        case .custom(let ids):
            let matched = allTurns.filter { ids.contains($0.id) }
            selectedTurns = matched.isEmpty ? allTurns : matched
        }

        let selectedIDs = Set(selectedTurns.map(\.id))
        let refRange = resolveCheckpointRange(
            selectedTurns: selectedTurns,
            selectedIDs: selectedIDs,
            allTurns: allTurns,
            isGitRepository: isGitRepository
        )

        return ResolvedSessionTurnScope(
            selectedTurns: selectedTurns,
            selectedTurnIDs: selectedIDs,
            checkpointRefRange: refRange
        )
    }

    private static func resolveCheckpointRange(
        selectedTurns: [SessionTurnDiffSnapshot],
        selectedIDs: Set<String>,
        allTurns: [SessionTurnDiffSnapshot],
        isGitRepository: Bool
    ) -> ResolvedSessionTurnScope.RefRange? {
        guard isGitRepository else { return nil }
        let effective = selectedTurns.filter(\.hasWorkspaceChanges)
        guard let first = effective.first,
              let last = effective.last,
              let fromRef = first.checkpoint?.beforeRef, !fromRef.isEmpty,
              let toRef = last.checkpoint?.afterRef, !toRef.isEmpty else {
            return nil
        }

        // Contiguity: no unselected turn strictly between `first` and `last` may have workspace changes.
        for turn in allTurns where turn.turnIndex > first.turnIndex && turn.turnIndex < last.turnIndex {
            if !selectedIDs.contains(turn.id) && turn.hasWorkspaceChanges {
                return nil
            }
        }
        return ResolvedSessionTurnScope.RefRange(fromRef: fromRef, toRef: toRef)
    }

    /// Merges tool-recorded file changes across the selected turns, preserving the
    /// latest status per path and summing line counts across turns.
    public static func mergedFileChanges(
        for turns: [SessionTurnDiffSnapshot]
    ) -> [GitFileChange] {
        var byPath: [String: GitFileChange] = [:]
        for turn in turns {
            for change in turn.fileChanges {
                if var existing = byPath[change.path] {
                    let add: Int? = (existing.additions != nil || change.additions != nil)
                        ? (existing.additions ?? 0) + (change.additions ?? 0)
                        : nil
                    let del: Int? = (existing.deletions != nil || change.deletions != nil)
                        ? (existing.deletions ?? 0) + (change.deletions ?? 0)
                        : nil
                    existing.status = (existing.status == .added && change.status != .deleted) ? .added : change.status
                    existing.additions = add
                    existing.deletions = del
                    byPath[change.path] = existing
                } else {
                    byPath[change.path] = change
                }
            }
        }
        return byPath.values.sorted { $0.path < $1.path }
    }

    /// Filters turn snapshots by multi-token query across turn number (`#3`),
    /// prompt text, and modified file paths.
    public static func filterTurns(
        _ turns: [SessionTurnDiffSnapshot],
        query: String,
        includeUnchanged: Bool
    ) -> [SessionTurnDiffSnapshot] {
        let base = includeUnchanged ? turns : turns.filter(\.hasWorkspaceChanges)
        let tokens = query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
        guard !tokens.isEmpty else { return base }

        return base.filter { turn in
            let numberTag = "#\(turn.turnNumber)"
            let promptLower = turn.promptPreview.lowercased()
            return tokens.allSatisfy { token in
                numberTag.contains(token)
                    || String(turn.turnNumber) == token
                    || promptLower.contains(token)
                    || turn.fileChanges.contains(where: { $0.path.lowercased().contains(token) })
            }
        }
    }

    /// Concise toolbar label summarizing the active turn selection.
    public static func selectionSummaryLabel(
        selection: SessionTurnSelection,
        resolved: ResolvedSessionTurnScope,
        allTurns: [SessionTurnDiffSnapshot]
    ) -> String {
        let changedCount = allTurns.filter(\.hasWorkspaceChanges).count
        let displayTotal = changedCount > 0 ? changedCount : allTurns.count
        switch selection {
        case .all:
            return displayTotal > 0
                ? PieCoreL10n.string("All turns (\(displayTotal))")
                : PieCoreL10n.string("All turns")
        case .last(let n):
            return n == 1
                ? PieCoreL10n.string("Last turn")
                : PieCoreL10n.string("Last \(n) turns")
        case .custom:
            let effective = resolved.selectedTurns.filter(\.hasWorkspaceChanges)
            let shown = effective.isEmpty ? resolved.selectedTurns : effective
            guard let first = shown.first, let last = shown.last else {
                return PieCoreL10n.string("All turns")
            }
            if shown.count == 1 {
                return PieCoreL10n.string("Turn #\(first.turnNumber)")
            }
            let isNumberContiguous = shown.count == (last.turnNumber - first.turnNumber + 1)
            if isNumberContiguous || resolved.checkpointRefRange != nil {
                return PieCoreL10n.string("Turns #\(first.turnNumber)–#\(last.turnNumber)")
            }
            return PieCoreL10n.string("\(shown.count) turns")
        }
    }
}
