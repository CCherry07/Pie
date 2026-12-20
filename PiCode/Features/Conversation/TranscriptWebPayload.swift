//
//  TranscriptWebPayload.swift
//  PiCode
//
//  Codable Swift → WebView DTOs, localized UI string table, payload projection
//  from `TranscriptStore`, and O(1) incremental diff engine so streaming token
//  flushes push only the single mutated tail row over the WKWebView bridge.
//

import Foundation

// MARK: - Theme & Localized Strings

struct TranscriptWebStrings: Equatable, Codable, Sendable {
    var copy: String
    var copied: String
    var copyMessage: String
    var copyResponse: String
    var editMessage: String
    var askSidecar: String
    var branchFromResponse: String
    var quoteInMain: String
    var sendToMain: String
    var annotate: String
    var review: String
    var showMore: String
    var showLess: String
    var cancel: String
    var send: String
    var sending: String
    var thinking: String
    var loadingEarlier: String
    var failed: String
    var cancelled: String
    var piReportedError: String
    var mainSession: String
    var contextCompacted: String
    var reviewToolDiffHelp: String
    var openSubagentHelp: String
    var openInspectorHelp: String
    var modifiedFilesFormat: String // e.g. "Modified %d files" / "修改了 %d 个文件"
    var modifiedFileSingular: String
    var moreCallsFormat: String
    var failedCountFormat: String
    var editFailedFallback: String

    @MainActor
    static func current() -> TranscriptWebStrings {
        TranscriptWebStrings(
            copy: L10n.string("Copy"),
            copied: L10n.string("Copied"),
            copyMessage: L10n.string("Copy this message"),
            copyResponse: L10n.string("Copy Response"),
            editMessage: L10n.string("Edit and branch from this message"),
            askSidecar: L10n.string("Ask Sidecar about this response"),
            branchFromResponse: L10n.string("Branch from this response"),
            quoteInMain: L10n.string("Quote in Main Chat"),
            sendToMain: L10n.string("Send to Main Chat"),
            annotate: L10n.string("Annotate"),
            review: L10n.string("Review"),
            showMore: L10n.string("Show full message"),
            showLess: L10n.string("Show less"),
            cancel: L10n.string("Cancel"),
            send: L10n.string("Send"),
            sending: L10n.string("Sending…"),
            thinking: L10n.string("Thinking…"),
            loadingEarlier: L10n.string("Loading earlier messages…"),
            failed: L10n.string("Failed"),
            cancelled: L10n.string("Cancelled"),
            piReportedError: L10n.string("Pi reported an error"),
            mainSession: L10n.string("Main session"),
            contextCompacted: L10n.string("Context compacted"),
            reviewToolDiffHelp: L10n.string("Review this tool's diff"),
            openSubagentHelp: L10n.string("Open read-only subagent session in right tab"),
            openInspectorHelp: L10n.string("Show this in the inspector"),
            modifiedFilesFormat: L10n.string("Modified %d files"),
            modifiedFileSingular: L10n.string("Modified 1 file"),
            moreCallsFormat: L10n.string("… %d more calls"),
            failedCountFormat: L10n.string("%d failed"),
            editFailedFallback: L10n.string("The edit was not sent. Your text has been kept.")
        )
    }
}

struct WebSyntaxPalette: Equatable, Codable, Sendable {
    var kw: String
    var str: String
    var num: String
    var com: String
    var type: String
    var fn: String
    var prop: String

    init(variant: SyntaxPaletteVariant) {
        self.kw = SyntaxPaletteVariant.hex(variant.keyword)
        self.str = SyntaxPaletteVariant.hex(variant.string)
        self.num = SyntaxPaletteVariant.hex(variant.number)
        self.com = SyntaxPaletteVariant.hex(variant.comment)
        self.type = SyntaxPaletteVariant.hex(variant.type)
        self.fn = SyntaxPaletteVariant.hex(variant.function)
        self.prop = SyntaxPaletteVariant.hex(variant.attribute)
    }
}

struct TranscriptWebTheme: Equatable, Codable, Sendable {
    var isDark: Bool
    var baseFontSize: Double
    var codeFontFamily: String?
    var rowSpacing: Double
    var horizontalPadding: Double
    var bottomInset: Double
    var maxContentWidth: Double
    var thinkingDisplayMode: String // "hidden" | "summary" | "expanded"
    var showTurnMetadata: Bool
    var isSidecar: Bool
    var isReadOnly: Bool
    var reduceMotion: Bool
    var syntax: WebSyntaxPalette
    var strings: TranscriptWebStrings
}

// MARK: - Zero-Copy Local Image Asset Store (`pie-asset://img/<key>`)

/// Stores decoded transcript image payloads in memory so `evaluateJavaScript`
/// passes a 35-byte `pie-asset://img/...` URL instead of multi-MB base64 strings.
final class TranscriptImageAssetStore: @unchecked Sendable {
    static let shared = TranscriptImageAssetStore()

    private final class Entry: NSObject {
        let mimeType: String
        let base64: String
        private var cachedData: Data?

        init(mimeType: String, base64: String) {
            self.mimeType = mimeType
            self.base64 = base64
        }

        func resolvedData() -> Data? {
            if let cachedData { return cachedData }
            let decoded = Data(base64Encoded: base64, options: .ignoreUnknownCharacters)
            cachedData = decoded
            return decoded
        }
    }

    private let cache: NSCache<NSString, Entry> = {
        let c = NSCache<NSString, Entry>()
        c.totalCostLimit = 64 * 1024 * 1024 // 64 MB bounded image asset cache
        return c
    }()

    func register(id: String, mimeType: String, base64Data: String) -> String {
        let key = id as NSString
        if cache.object(forKey: key) == nil {
            let entry = Entry(mimeType: mimeType, base64: base64Data)
            cache.setObject(entry, forKey: key, cost: max(1024, base64Data.utf8.count))
        }
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return "pie-asset://img/\(encoded)"
    }

    func asset(for id: String) -> (mimeType: String, data: Data)? {
        guard let entry = cache.object(forKey: id as NSString),
              let data = entry.resolvedData() else { return nil }
        return (entry.mimeType, data)
    }
}

// MARK: - Row Payloads

struct WebImageItem: Equatable, Codable, Sendable {
    var url: String
}

struct WebMarkdownBlock: Equatable, Codable, Sendable {
    var id: Int
    var markdown: String
    var isStreaming: Bool
}

struct WebFileChange: Equatable, Codable, Sendable {
    var path: String
    var displayName: String
    var kind: String // "created" | "modified" | "deleted" | "read"
    var additions: Int?
    var deletions: Int?
}

struct WebNestedCall: Equatable, Codable, Sendable {
    var id: String
    var parentItemId: String
    var name: String
    var icon: String
    var fileExt: String?
    var label: String
    var target: String
    var status: String // "running" | "ok" | "error" | "cancelled"
    var additions: Int?
    var deletions: Int?
    var durationText: String?
    var opensToolDiff: Bool
    var filePath: String?
}

struct WebActivityStep: Equatable, Codable, Sendable {
    var id: String
    var kind: String // "thinking" | "codemode" | "tool"
    var icon: String
    var fileExt: String?
    var label: String
    var summary: String?
    var status: String // "pending" | "running" | "success" | "failure" | "cancelled"
    var durationText: String?
    var additions: Int?
    var deletions: Int?
    var isStreaming: Bool
    var thinkingBlocks: [WebMarkdownBlock]
    var images: [WebImageItem]
    var subagentId: String?
    var opensToolDiff: Bool
    var filePath: String?
    var nestedCalls: [WebNestedCall]
    var nestedOmitted: Int
}

struct WebSingleStepAction: Equatable, Codable, Sendable {
    var itemId: String
    var subagentId: String?
    var opensToolDiff: Bool
    var filePath: String?
}

struct WebUserPromptPayload: Equatable, Codable, Sendable {
    var itemId: String
    var text: String
    var previewText: String?
    var skillName: String?
    var timestampText: String?
    var forkEntryId: String?
    var images: [WebImageItem]
}

struct WebActivityGroupPayload: Equatable, Codable, Sendable {
    var groupId: String
    var title: String
    var subtitle: String?
    var icon: String
    var isActive: Bool
    var isThinkingOnly: Bool
    var liveStartMs: Double?
    var settledDurationText: String?
    var liveThinkingPreviewBlocks: [WebMarkdownBlock]
    var additions: Int?
    var deletions: Int?
    var failedCount: Int
    var defaultExpanded: Bool
    var singleAction: WebSingleStepAction?
    var steps: [WebActivityStep]
}

struct WebAssistantProsePayload: Equatable, Codable, Sendable {
    var itemId: String
    var blocks: [WebMarkdownBlock]
    var isStreaming: Bool
    var images: [WebImageItem]
}

struct WebNoticePayload: Equatable, Codable, Sendable {
    var itemId: String
    var noticeKind: String // "system" | "error" | "compaction" | "retry" | "turnDuration" | "subagentParent"
    var title: String?
    var text: String
    var blocks: [WebMarkdownBlock]
    var stopReason: String?
    var isStreaming: Bool
}

struct WebTurnFooterPayload: Equatable, Codable, Sendable {
    var turnId: String
    var responseText: String
    var entryId: String?
    var hoverId: String
    var timestampText: String?
    var metadataWhisper: String?
    var modifiedFiles: [WebFileChange]
    var totalAdditions: Int
    var totalDeletions: Int
    var turnPrompt: String?
    var modifiedFilesLabel: String?
}

struct WebStatusFooterPayload: Equatable, Codable, Sendable {
    var isCompacting: Bool
    var compactingLabel: String?
    var retryText: String?
    var summarizationNote: String?
}

struct TranscriptWebRow: Identifiable, Equatable, Codable, Sendable {
    var id: String
    var kind: String
    var scrollTargets: [String]
    var bottomGap: Double
    var userPrompt: WebUserPromptPayload?
    var activityGroup: WebActivityGroupPayload?
    var assistantProse: WebAssistantProsePayload?
    var notice: WebNoticePayload?
    var turnFooter: WebTurnFooterPayload?
    var statusFooter: WebStatusFooterPayload?
    var thinkingStartedMs: Double?
    var loadingLabel: String?
}

// MARK: - Incremental Patch Protocol

struct TranscriptWebUpdatedRow: Equatable, Codable, Sendable {
    var index: Int
    var row: TranscriptWebRow
}

struct TranscriptWebPatch: Equatable, Codable, Sendable {
    /// "full" | "prepend" | "delta"
    var op: String
    var rows: [TranscriptWebRow]?
    var removeLeadingCount: Int?
    var commonPrefix: Int?
    var removeMidCount: Int?
    var insertMidRows: [TranscriptWebRow]?
    var updatedRows: [TranscriptWebUpdatedRow]?
    var pinToBottom: Bool?
    var resetExpansion: Bool?
}

enum TranscriptWebDiffEngine {
    static func diff(
        old: [TranscriptWebRow],
        new: [TranscriptWebRow],
        forceFull: Bool = false,
        pinToBottom: Bool? = nil,
        resetExpansion: Bool = false
    ) -> TranscriptWebPatch? {
        if !forceFull, old == new {
            return nil
        }
        if forceFull || old.isEmpty || new.isEmpty {
            return TranscriptWebPatch(
                op: "full",
                rows: new,
                pinToBottom: pinToBottom,
                resetExpansion: resetExpansion
            )
        }

        // Fast Path 1: Exact same row IDs — emit ONLY changed rows (O(1) during streaming!).
        if old.count == new.count, sameIDs(old, new) {
            var updates: [TranscriptWebUpdatedRow] = []
            for idx in 0..<new.count where old[idx] != new[idx] {
                updates.append(TranscriptWebUpdatedRow(index: idx, row: new[idx]))
            }
            guard !updates.isEmpty else { return nil }
            return TranscriptWebPatch(
                op: "delta",
                commonPrefix: new.count,
                removeMidCount: 0,
                insertMidRows: [],
                updatedRows: updates,
                pinToBottom: pinToBottom
            )
        }

        // Fast Path 2: Pure prepend at the top (loading earlier history).
        if let prepend = detectPrepend(old: old, new: new) {
            return TranscriptWebPatch(
                op: "prepend",
                rows: prepend.insertedRows,
                removeLeadingCount: prepend.removeLeadingCount,
                pinToBottom: false
            )
        }

        // Fast Path 3: Common prefix + suffix structural delta (new tool group, prose, footer).
        let prefix = commonPrefixLen(old, new)
        let suffix = commonSuffixLen(old, new, excludingPrefix: prefix)
        let oldMidEnd = old.count - suffix
        let newMidEnd = new.count - suffix

        if prefix > 0 || suffix > 0 {
            var updates: [TranscriptWebUpdatedRow] = []
            for idx in 0..<prefix where old[idx] != new[idx] {
                updates.append(TranscriptWebUpdatedRow(index: idx, row: new[idx]))
            }
            for offset in 0..<suffix {
                let oldIdx = old.count - suffix + offset
                let newIdx = new.count - suffix + offset
                if old[oldIdx] != new[newIdx] {
                    updates.append(TranscriptWebUpdatedRow(index: newIdx, row: new[newIdx]))
                }
            }
            let removeCount = max(0, oldMidEnd - prefix)
            let insertRows = prefix < newMidEnd ? Array(new[prefix..<newMidEnd]) : []
            return TranscriptWebPatch(
                op: "delta",
                commonPrefix: prefix,
                removeMidCount: removeCount,
                insertMidRows: insertRows,
                updatedRows: updates,
                pinToBottom: pinToBottom
            )
        }

        return TranscriptWebPatch(
            op: "full",
            rows: new,
            pinToBottom: pinToBottom,
            resetExpansion: resetExpansion
        )
    }

    private static func sameIDs(_ lhs: [TranscriptWebRow], _ rhs: [TranscriptWebRow]) -> Bool {
        for i in lhs.indices where lhs[i].id != rhs[i].id { return false }
        return true
    }

    private static func commonPrefixLen(_ lhs: [TranscriptWebRow], _ rhs: [TranscriptWebRow]) -> Int {
        let limit = min(lhs.count, rhs.count)
        var i = 0
        while i < limit && lhs[i].id == rhs[i].id { i += 1 }
        return i
    }

    private static func commonSuffixLen(
        _ lhs: [TranscriptWebRow],
        _ rhs: [TranscriptWebRow],
        excludingPrefix prefix: Int
    ) -> Int {
        let limit = min(lhs.count - prefix, rhs.count - prefix)
        var count = 0
        while count < limit && lhs[lhs.count - 1 - count].id == rhs[rhs.count - 1 - count].id {
            count += 1
        }
        return count
    }

    private struct PrependResult {
        var removeLeadingCount: Int
        var insertedRows: [TranscriptWebRow]
    }

    private static func detectPrepend(old: [TranscriptWebRow], new: [TranscriptWebRow]) -> PrependResult? {
        guard let oldFirstContent = old.firstIndex(where: { $0.kind != "loadingHeader" }) else { return nil }
        let suffixLen = old.count - oldFirstContent
        guard suffixLen > 0, new.count > suffixLen else { return nil }
        let newSuffixStart = new.count - suffixLen
        guard newSuffixStart > oldFirstContent else { return nil }

        for offset in 0..<suffixLen {
            if old[oldFirstContent + offset].id != new[newSuffixStart + offset].id {
                return nil
            }
        }
        return PrependResult(
            removeLeadingCount: oldFirstContent,
            insertedRows: Array(new[0..<newSuffixStart])
        )
    }
}

// MARK: - Payload Builder

@MainActor
final class TranscriptWebRowCache {
    private struct CachedEntry {
        var source: TranscriptRenderEntry
        var thinkingMode: PreferencesStore.ThinkingDisplayMode
        var showTurnMetadata: Bool
        var bottomGap: Double
        var subagentCount: Int
        var gitChangesCount: Int
        var row: TranscriptWebRow?
    }

    private var entries: [String: CachedEntry] = [:]

    func row(
        for entry: TranscriptRenderEntry,
        thinkingMode: PreferencesStore.ThinkingDisplayMode,
        showTurnMetadata: Bool,
        bottomGap: Double,
        subagents: [String: SubagentSessionSummary],
        gitChangesCount: Int = 0,
        build: () -> TranscriptWebRow?
    ) -> TranscriptWebRow? {
        // Never cache live streaming/running entries that mutate every tick.
        if !entry.isStreamingTail,
           let cached = entries[entry.id],
           cached.thinkingMode == thinkingMode,
           cached.showTurnMetadata == showTurnMetadata,
           abs(cached.bottomGap - bottomGap) < 0.1,
           cached.subagentCount == subagents.count,
           cached.gitChangesCount == gitChangesCount,
           cached.source == entry {
            return cached.row
        }
        let built = build()
        if !entry.isStreamingTail {
            if entries.count > 400 {
                entries.removeAll(keepingCapacity: true)
            }
            entries[entry.id] = CachedEntry(
                source: entry,
                thinkingMode: thinkingMode,
                showTurnMetadata: showTurnMetadata,
                bottomGap: bottomGap,
                subagentCount: subagents.count,
                gitChangesCount: gitChangesCount,
                row: built
            )
        }
        return built
    }

    func clear() {
        entries.removeAll(keepingCapacity: true)
    }
}

@MainActor
enum TranscriptWebPayloadBuilder {
    static func buildTheme(
        isDark: Bool,
        horizontalPadding: CGFloat,
        bottomInset: CGFloat,
        reduceMotion: Bool,
        preferences: PreferencesStore,
        controller: PiSessionController
    ) -> TranscriptWebTheme {
        let modeString: String
        switch preferences.thinkingDisplayMode {
        case .hidden: modeString = "hidden"
        case .summary: modeString = "summary"
        case .expanded: modeString = "expanded"
        }
        let paletteVariant = SyntaxPaletteSpec.spec(forID: preferences.syntaxPalette.rawValue).variant(isDark: isDark)
        return TranscriptWebTheme(
            isDark: isDark,
            baseFontSize: Double(Typography.baseSize),
            codeFontFamily: Typography.codeFontFamilyName,
            rowSpacing: Double(preferences.transcriptDensity.rowSpacing),
            horizontalPadding: Double(horizontalPadding),
            bottomInset: Double(bottomInset),
            maxContentWidth: Double(ConversationLayout.maxContentWidth),
            thinkingDisplayMode: modeString,
            showTurnMetadata: preferences.showTurnMetadata,
            isSidecar: controller.isSidecar,
            isReadOnly: controller.isReadOnlySubagent,
            reduceMotion: reduceMotion,
            syntax: WebSyntaxPalette(variant: paletteVariant),
            strings: TranscriptWebStrings.current()
        )
    }

    static func buildRows(
        controller: PiSessionController,
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode,
        showTurnMetadata: Bool,
        rowSpacing: CGFloat,
        thinkingIndicatorStartedAt: Date?,
        showsThinking: Bool? = nil,
        rowCache: TranscriptWebRowCache? = nil
    ) -> [TranscriptWebRow] {
        let hidingThinking = thinkingDisplayMode == .hidden
        let isBusy = controller.runtime.isBusy
        let subagents = controller.subagentsByID
        let gitChanges = controller.git.changes
        let projectPath = controller.projectPath
        let spacing = Double(rowSpacing)

        var rows: [TranscriptWebRow] = []

        if controller.isLoadingTranscriptHistory {
            rows.append(
                TranscriptWebRow(
                    id: "__loading_header",
                    kind: "loadingHeader",
                    scrollTargets: [],
                    bottomGap: spacing,
                    loadingLabel: L10n.string("Loading earlier messages…")
                )
            )
        }

        let rawEntries = controller.renderEntries
        var visibleEntries: [TranscriptRenderEntry] = []
        visibleEntries.reserveCapacity(rawEntries.count)
        for entry in rawEntries {
            if hidingThinking && entry.isThinkingOnly { continue }
            if case .turnFooter(_, let response, let isLastTurn, _) = entry {
                if isLastTurn && isBusy { continue }
                let hasFileStrip = showTurnMetadata && !response.modifiedFiles.isEmpty
                let hasFooter = !response.text.isEmpty
                if !hasFileStrip && !hasFooter { continue }
            }
            visibleEntries.append(entry)
        }

        for idx in visibleEntries.indices {
            let entry = visibleEntries[idx]
            let nextEntry = idx + 1 < visibleEntries.count ? visibleEntries[idx + 1] : nil
            let gap: Double
            if case .turnFooter(_, _, _, let hasPreceding) = nextEntry, hasPreceding {
                gap = 6
            } else {
                gap = spacing
            }

            let builtRow: TranscriptWebRow?
            let buildBlock: () -> TranscriptWebRow? = {
                switch entry {
                case .userPrompt(let turnID, let item):
                    return buildUserPromptRow(turnID: turnID, item: item, bottomGap: gap)
                case .activityGroup(let turnID, let row):
                    return buildActivityGroupRow(
                        turnID: turnID,
                        row: row,
                        thinkingDisplayMode: thinkingDisplayMode,
                        subagents: subagents,
                        bottomGap: gap
                    )
                case .assistantProse(let turnID, let item):
                    return buildAssistantProseRow(turnID: turnID, item: item, bottomGap: gap)
                case .notice(let turnID, let item):
                    return buildNoticeRow(turnID: turnID, item: item, bottomGap: gap)
                case .turnFooter(let turnID, let response, _, _):
                    return buildTurnFooterRow(
                        turnID: turnID,
                        response: response,
                        showTurnMetadata: showTurnMetadata,
                        gitChanges: gitChanges,
                        projectPath: projectPath,
                        bottomGap: gap
                    )
                }
            }
            if let rowCache {
                builtRow = rowCache.row(
                    for: entry,
                    thinkingMode: thinkingDisplayMode,
                    showTurnMetadata: showTurnMetadata,
                    bottomGap: gap,
                    subagents: subagents,
                    gitChangesCount: gitChanges.count,
                    build: buildBlock
                )
            } else {
                builtRow = buildBlock()
            }
            if let builtRow {
                rows.append(builtRow)
            }
        }

        let hasStatusBlocker = controller.isCompacting
            || controller.retryDescription != nil
            || controller.summarizationNote != nil

        let resolvedShowsThinking = showsThinking ?? ConversationTurnBuilder.showsThinkingIndicator(
            turns: controller.turns,
            hidingThinking: hidingThinking,
            hasPendingWork: controller.hasPendingWork,
            hasStatusBlocker: hasStatusBlocker
        )
        if resolvedShowsThinking {
            let startDate = thinkingIndicatorStartedAt ?? controller.currentTurnStartedAt ?? Date()
            rows.append(
                TranscriptWebRow(
                    id: "__thinking_indicator",
                    kind: "thinkingIndicator",
                    scrollTargets: [],
                    bottomGap: spacing,
                    thinkingStartedMs: startDate.timeIntervalSince1970 * 1000
                )
            )
        }

        if hasStatusBlocker {
            rows.append(
                TranscriptWebRow(
                    id: "__status_footer",
                    kind: "statusFooter",
                    scrollTargets: [],
                    bottomGap: spacing,
                    statusFooter: WebStatusFooterPayload(
                        isCompacting: controller.isCompacting,
                        compactingLabel: controller.isCompacting ? L10n.string("Compacting conversation context…") : nil,
                        retryText: controller.retryDescription.map { L10n.string("Retrying: \($0)") },
                        summarizationNote: controller.summarizationNote
                    )
                )
            )
        }

        return rows
    }

    // MARK: - Per-Row Builders

    private static func buildUserPromptRow(
        turnID: String,
        item: TranscriptItem,
        bottomGap: Double
    ) -> TranscriptWebRow {
        let skill = item.skillInvocation
        let displayBody = skill?.userText ?? item.text
        let preview = TranscriptStyle.collapsedPreview(of: displayBody)
        var targets = [item.id, turnID]
        if let forkId = item.forkEntryId { targets.append(forkId) }

        return TranscriptWebRow(
            id: item.id,
            kind: "userPrompt",
            scrollTargets: targets,
            bottomGap: bottomGap,
            userPrompt: WebUserPromptPayload(
                itemId: item.id,
                text: displayBody,
                previewText: preview,
                skillName: skill?.name,
                timestampText: item.timestamp.map { Format.timestamp($0) },
                forkEntryId: item.forkEntryId,
                images: serializeImages(item.images, ownerID: item.id)
            )
        )
    }

    private static func buildActivityGroupRow(
        turnID: String,
        row: TranscriptRow,
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode,
        subagents: [String: SubagentSessionSummary],
        bottomGap: Double
    ) -> TranscriptWebRow? {
        let includesThinking = thinkingDisplayMode != .hidden
        let steps = row.steps(includingThinking: includesThinking)
        guard !steps.isEmpty else { return nil }

        let focus = ProcessFocusNarrator.summarize(
            row: row,
            includingThinking: includesThinking,
            subagentsByID: subagents
        )

        let singleAction: WebSingleStepAction?
        if !row.isThinkingOnly, steps.count == 1, let only = steps.first,
           only.kind != .thinking, only.nestedCalls.isEmpty {
            let subID = SubagentSessionParser.agentID(forToolItem: only)
            let opensToolDiff = subID == nil && SessionWriteDiffBuilder.isFileWriteTool(only.toolName)
            singleAction = WebSingleStepAction(
                itemId: only.id,
                subagentId: subID,
                opensToolDiff: opensToolDiff,
                filePath: openableFilePath(for: only, opensToolDiff: opensToolDiff)
            )
        } else {
            singleAction = nil
        }

        var liveThinkingPreviewBlocks: [WebMarkdownBlock] = []
        if includesThinking,
           thinkingDisplayMode == .summary,
           row.isLiveTurn,
           row.activeToolStep == nil,
           let streamingThought = row.streamingThinkingItem {
            let trimmed = streamingThought.text.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanedHeading = focus.title.trimmingCharacters(in: CharacterSet(charactersIn: "… "))
            if trimmed.count > cleanedHeading.count + 24 {
                liveThinkingPreviewBlocks = makeMarkdownBlocks(streamingThought.text, isStreaming: true)
            }
        }

        let diffStats = row.aggregatedDiffStats
        let settledDurationText: String?
        if !focus.isActive, let dur = focus.settledDuration, dur >= 0.8 {
            settledDurationText = ProcessFocusNarrator.compactDuration(dur)
        } else {
            settledDurationText = nil
        }

        let serializedSteps: [WebActivityStep] = steps.map { item in
            serializeActivityStep(item, subagents: subagents)
        }

        var targets = [row.id, turnID]
        for item in row.items {
            targets.append(item.id)
        }

        let defaultExpanded = thinkingDisplayMode == .expanded && !row.thinkingItems.isEmpty

        return TranscriptWebRow(
            id: row.id,
            kind: "activityGroup",
            scrollTargets: targets,
            bottomGap: bottomGap,
            activityGroup: WebActivityGroupPayload(
                groupId: row.id,
                title: focus.title,
                subtitle: focus.subtitle,
                icon: focus.iconName,
                isActive: focus.isActive,
                isThinkingOnly: row.isThinkingOnly,
                liveStartMs: focus.isActive ? (focus.liveStartDate ?? Date()).timeIntervalSince1970 * 1000 : nil,
                settledDurationText: settledDurationText,
                liveThinkingPreviewBlocks: liveThinkingPreviewBlocks,
                additions: diffStats?.additions,
                deletions: diffStats?.deletions,
                failedCount: row.failedStepCount,
                defaultExpanded: defaultExpanded,
                singleAction: singleAction,
                steps: serializedSteps
            )
        )
    }

    private static func serializeActivityStep(
        _ item: TranscriptItem,
        subagents: [String: SubagentSessionSummary]
    ) -> WebActivityStep {
        if item.kind == .thinking {
            let preview = item.thinkingPreview(limit: 110)
            return WebActivityStep(
                id: item.id,
                kind: "thinking",
                icon: "bulb",
                fileExt: nil,
                label: L10n.string("Thinking"),
                summary: preview.isEmpty ? nil : preview,
                status: item.isStreaming ? "running" : "success",
                durationText: nil,
                additions: nil,
                deletions: nil,
                isStreaming: item.isStreaming,
                thinkingBlocks: makeMarkdownBlocks(item.text, isStreaming: item.isStreaming),
                images: [],
                subagentId: nil,
                opensToolDiff: false,
                filePath: nil,
                nestedCalls: [],
                nestedOmitted: 0
            )
        }

        let family = QuietFamily.of(item)
        let subID = SubagentSessionParser.agentID(forToolItem: item)
        let lifecycle = SubagentSessionParser.settledLifecycle(for: item, subagentsByID: subagents)

        let statusString: String
        if item.toolStatus == .failure || lifecycle == .failed || lifecycle == .timedOut {
            statusString = "failure"
        } else if item.toolStatus == .cancelled || lifecycle == .interrupted {
            statusString = "cancelled"
        } else if item.toolStatus == .running || item.isStreaming {
            statusString = "running"
        } else if item.toolStatus == .pending {
            statusString = "pending"
        } else {
            statusString = "success"
        }

        let summary: String?
        switch family {
        case .read, .edit:
            summary = item.toolFileDisplayName
        case .subagent:
            let s = SubagentSessionParser.foldedStepSummary(for: item, subagentsByID: subagents)
            summary = s.isEmpty ? nil : s
        default:
            let s = item.foldedSummary
            summary = s.isEmpty ? nil : s
        }

        let changes = item.fileChanges.filter { $0.kind != .read }
        let additions = changes.compactMap(\.additions).reduce(0, +)
        let deletions = changes.compactMap(\.deletions).reduce(0, +)
        let hasDiff = additions > 0 || deletions > 0

        let durationText: String?
        if let dur = item.duration, item.toolStatus.isTerminal, dur >= 0.05 {
            durationText = Format.duration(dur)
        } else {
            durationText = nil
        }

        let isCodemode = CodemodeNestedParser.isProgramTool(item.toolName) && !item.nestedCalls.isEmpty
        let nestedCalls: [WebNestedCall]
        let nestedOmitted: Int
        if isCodemode, let run = item.nestedRun {
            nestedCalls = run.calls.map { call in
                let change = call.fileChange
                let callAdds = (change?.additions ?? 0) > 0 ? change?.additions : nil
                let callDels = (change?.deletions ?? 0) > 0 ? change?.deletions : nil
                let callDur: String? = (call.durationMs ?? 0) >= 10 ? Format.duration((call.durationMs ?? 0) / 1000.0) : nil
                let ext = call.filePath.map { ($0 as NSString).pathExtension.lowercased() }
                let callOpensToolDiff = SessionWriteDiffBuilder.isFileWriteTool(call.name)
                let callOpenablePath = (callOpensToolDiff && change?.kind != .deleted) ? call.filePath : nil
                return WebNestedCall(
                    id: call.id,
                    parentItemId: item.id,
                    name: call.name,
                    icon: QuietFamily.stepIcon(forToolName: call.name),
                    fileExt: (ext?.isEmpty == false) ? ext : nil,
                    label: QuietFamily.stepLabel(forToolName: call.name),
                    target: call.targetSummary,
                    status: call.status.rawValue,
                    additions: callAdds,
                    deletions: callDels,
                    durationText: callDur,
                    opensToolDiff: callOpensToolDiff,
                    filePath: callOpenablePath
                )
            }
            nestedOmitted = run.omitted
        } else {
            nestedCalls = []
            nestedOmitted = 0
        }

        let fileExt: String?
        if let path = item.toolFilePath, family == .read || family == .edit {
            let ext = (path as NSString).pathExtension.lowercased()
            fileExt = ext.isEmpty ? nil : ext
        } else {
            fileExt = nil
        }

        let stepOpensToolDiff = subID == nil && !isCodemode && SessionWriteDiffBuilder.isFileWriteTool(item.toolName)

        return WebActivityStep(
            id: item.id,
            kind: isCodemode ? "codemode" : "tool",
            icon: QuietFamily.stepIcon(for: item),
            fileExt: fileExt,
            label: QuietFamily.stepLabel(for: item),
            summary: summary,
            status: statusString,
            durationText: durationText,
            additions: hasDiff ? additions : nil,
            deletions: hasDiff ? deletions : nil,
            isStreaming: item.isStreaming,
            thinkingBlocks: [],
            images: serializeImages(item.images, ownerID: item.id),
            subagentId: subID,
            opensToolDiff: stepOpensToolDiff,
            filePath: openableFilePath(for: item, opensToolDiff: stepOpensToolDiff),
            nestedCalls: nestedCalls,
            nestedOmitted: nestedOmitted
        )
    }

    private static func openableFilePath(for item: TranscriptItem, opensToolDiff: Bool) -> String? {
        guard opensToolDiff, let path = item.toolFilePath, !path.isEmpty else { return nil }
        let nonReadChanges = item.fileChanges.filter { $0.kind != .read }
        if !nonReadChanges.isEmpty && nonReadChanges.allSatisfy({ $0.kind == .deleted }) {
            return nil
        }
        return path
    }

    private static func buildAssistantProseRow(
        turnID: String,
        item: TranscriptItem,
        bottomGap: Double
    ) -> TranscriptWebRow {
        var targets = [item.id, turnID]
        if let forkId = item.forkEntryId { targets.append(forkId) }
        return TranscriptWebRow(
            id: item.id,
            kind: "assistantProse",
            scrollTargets: targets,
            bottomGap: bottomGap,
            assistantProse: WebAssistantProsePayload(
                itemId: item.id,
                blocks: makeMarkdownBlocks(item.text, isStreaming: item.isStreaming),
                isStreaming: item.isStreaming,
                images: serializeImages(item.images, ownerID: item.id)
            )
        )
    }

    private static func buildNoticeRow(
        turnID: String,
        item: TranscriptItem,
        bottomGap: Double
    ) -> TranscriptWebRow {
        let noticeKind: String
        var title: String? = nil
        var text = item.text
        var blocks: [WebMarkdownBlock] = []

        switch item.kind {
        case .error:
            noticeKind = "error"
            title = L10n.string("Pi reported an error")
            text = item.errorMessage ?? item.text
        case .compaction:
            noticeKind = "compaction"
            let summaryKind = item.summaryKind ?? .compaction
            if let tokens = item.summaryTokensBefore, tokens > 0 {
                title = "\(summaryKind.label) · \(Format.tokens(tokens)) tokens"
            } else {
                title = summaryKind.label
            }
            blocks = makeMarkdownBlocks(item.text, isStreaming: false)
        case .retry:
            noticeKind = "retry"
        case .turnDuration:
            noticeKind = "turnDuration"
        case .subagentEvent where item.subagentId == "parent":
            noticeKind = "subagentParent"
            title = L10n.string("Main session")
            blocks = makeMarkdownBlocks(item.text, isStreaming: false)
        default:
            noticeKind = "system"
            blocks = makeMarkdownBlocks(item.text, isStreaming: false)
        }

        return TranscriptWebRow(
            id: item.id,
            kind: "notice",
            scrollTargets: [item.id, turnID],
            bottomGap: bottomGap,
            notice: WebNoticePayload(
                itemId: item.id,
                noticeKind: noticeKind,
                title: title,
                text: text,
                blocks: blocks,
                stopReason: item.stopReason,
                isStreaming: item.isStreaming
            )
        )
    }

    private static func buildTurnFooterRow(
        turnID: String,
        response: TranscriptResponseMetadata,
        showTurnMetadata: Bool,
        gitChanges: [GitFileChange],
        projectPath: String,
        bottomGap: Double
    ) -> TranscriptWebRow {
        var whisperParts: [String] = []
        if showTurnMetadata {
            if let model = response.modelName, !model.isEmpty {
                whisperParts.append(model)
            }
            if let duration = response.turnDuration, duration >= 0.2 {
                whisperParts.append(Format.duration(duration))
            }
            if let usage = response.usage, !usage.isEmpty {
                if usage.totalTokens > 0 {
                    whisperParts.append("\(Format.tokens(usage.totalTokens)) tok")
                }
                if usage.cost > 0 {
                    whisperParts.append(Format.cost(usage.cost))
                }
            }
        }

        let files: [WebFileChange] = showTurnMetadata ? response.modifiedFiles.map { rawChange in
            var change = rawChange
            if (change.additions ?? 0) == 0 && (change.deletions ?? 0) == 0 && !gitChanges.isEmpty {
                let targetCanonical = CanonicalPath.of(
                    change.path.isAbsolutePath
                        ? change.path
                        : (projectPath as NSString).appendingPathComponent(change.path)
                )
                if let match = gitChanges.first(where: { candidate in
                    let abs = candidate.path.isAbsolutePath
                        ? candidate.path
                        : (projectPath as NSString).appendingPathComponent(candidate.path)
                    return candidate.path == change.path || CanonicalPath.of(abs) == targetCanonical
                }) {
                    if let add = match.additions, add > 0 { change.additions = add }
                    if let del = match.deletions, del > 0 { change.deletions = del }
                }
            }
            let kindStr: String
            switch change.kind {
            case .created: kindStr = "created"
            case .modified: kindStr = "modified"
            case .deleted: kindStr = "deleted"
            case .read: kindStr = "read"
            }
            return WebFileChange(
                path: change.path,
                displayName: (change.path as NSString).lastPathComponent,
                kind: kindStr,
                additions: change.additions,
                deletions: change.deletions
            )
        } : []

        let totalAdditions = files.compactMap(\.additions).reduce(0, +)
        let totalDeletions = files.compactMap(\.deletions).reduce(0, +)
        let modifiedLabel: String?
        if files.isEmpty {
            modifiedLabel = nil
        } else if files.count == 1 {
            modifiedLabel = L10n.string("Modified 1 file")
        } else {
            modifiedLabel = L10n.string("Modified \(files.count) files")
        }

        var targets = [turnID]
        if let hover = response.hoverID { targets.append(hover) }
        if let entry = response.entryID { targets.append(entry) }

        return TranscriptWebRow(
            id: "turn-footer-\(turnID)",
            kind: "turnFooter",
            scrollTargets: targets,
            bottomGap: bottomGap,
            turnFooter: WebTurnFooterPayload(
                turnId: turnID,
                responseText: response.text,
                entryId: response.entryID,
                hoverId: response.hoverID ?? turnID,
                timestampText: response.timestamp.map { Format.timestamp($0) },
                metadataWhisper: whisperParts.isEmpty ? nil : whisperParts.joined(separator: " · "),
                modifiedFiles: files,
                totalAdditions: totalAdditions,
                totalDeletions: totalDeletions,
                turnPrompt: response.turnPrompt,
                modifiedFilesLabel: modifiedLabel
            )
        )
    }

    private static func makeMarkdownBlocks(_ text: String, isStreaming: Bool) -> [WebMarkdownBlock] {
        let split = MarkdownBlockSplitter.split(text, isStreaming: isStreaming)
        var blocks: [WebMarkdownBlock] = []
        blocks.reserveCapacity(split.settled.count + (split.streamingTail == nil ? 0 : 1))
        for b in split.settled {
            blocks.append(
                WebMarkdownBlock(
                    id: b.id,
                    markdown: MarkdownBlockSplitter.cachedPreprocess(b.text),
                    isStreaming: false
                )
            )
        }
        if let tail = split.streamingTail {
            blocks.append(
                WebMarkdownBlock(
                    id: tail.id,
                    markdown: MarkdownFileLinkPreprocessor.preprocess(tail.text),
                    isStreaming: true
                )
            )
        }
        return blocks
    }

    private static func serializeImages(_ blocks: [PiContentBlock], ownerID: String) -> [WebImageItem] {
        var items: [WebImageItem] = []
        for (idx, block) in blocks.enumerated() {
            guard let data = block.imageData, !data.isEmpty else { continue }
            let mime = block.imageMimeType ?? "image/png"
            let key = "\(ownerID)-\(idx)-\(data.utf8.count)"
            let url = TranscriptImageAssetStore.shared.register(id: key, mimeType: mime, base64Data: data)
            items.append(WebImageItem(url: url))
        }
        return items
    }
}
