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
    var resendMessage: String
    var previousBranch: String
    var nextBranch: String
    var restoreFiles: String
    var askSidecar: String
    var branchFromResponse: String
    var quoteInMain: String
    var sendToMain: String
    var annotate: String
    var review: String
    var showMore: String
    var showLess: String
    var showContext: String
    var hideContext: String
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
    var script: String
    var output: String
    var console: String
    var scriptError: String
    var runningScript: String
    var showAllCallsFormat: String
    var showFewer: String
    var truncatedOutput: String
    var openFileHelp: String
    var details: String
    var diffLabel: String
    var argumentsLabel: String
    var visualPreview: String
    var visualCode: String
    var visualReload: String
    var visualExpand: String
    var visualCollapse: String
    var visualStreaming: String
    var visualSandboxBadge: String
    var visualOpenInInspector: String
    var visualSaveFile: String
    var logFile: String
    var stillRunning: String

    @MainActor
    private static var cachedLocaleID: String?
    @MainActor
    private static var cachedValue: TranscriptWebStrings?

    @MainActor
    static func current() -> TranscriptWebStrings {
        let localeID = AppLocalization.effectiveLocale.identifier
        if cachedLocaleID == localeID, let cachedValue {
            return cachedValue
        }
        let built = TranscriptWebStrings(
            copy: L10n.string("Copy"),
            copied: L10n.string("Copied"),
            copyMessage: L10n.string("Copy this message"),
            copyResponse: L10n.string("Copy Response"),
            editMessage: L10n.string("Edit and resend"),
            resendMessage: L10n.string("Resend this message"),
            previousBranch: L10n.string("Previous branch"),
            nextBranch: L10n.string("Next branch"),
            restoreFiles: L10n.string("Restore files to before this turn"),
            askSidecar: L10n.string("Ask Sidecar about this response"),
            branchFromResponse: L10n.string("Branch from this response"),
            quoteInMain: L10n.string("Quote in Main Chat"),
            sendToMain: L10n.string("Send to Main Chat"),
            annotate: L10n.string("Annotate"),
            review: L10n.string("Review"),
            showMore: L10n.string("Show full message"),
            showLess: L10n.string("Show less"),
            showContext: L10n.string("Show"),
            hideContext: L10n.string("Show less"),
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
            editFailedFallback: L10n.string("The edit was not sent. Your text has been kept."),
            script: L10n.string("Script"),
            output: L10n.string("Output"),
            console: L10n.string("Console"),
            scriptError: L10n.string("Script error"),
            runningScript: L10n.string("Running script"),
            showAllCallsFormat: L10n.string("Show all %d calls"),
            showFewer: L10n.string("Show fewer"),
            truncatedOutput: L10n.string("Output truncated"),
            openFileHelp: L10n.string("Open file"),
            details: L10n.string("Details"),
            diffLabel: L10n.string("Diff"),
            argumentsLabel: L10n.string("Arguments"),
            visualPreview: L10n.string("Preview"),
            visualCode: L10n.string("Code"),
            visualReload: L10n.string("Reload preview"),
            visualExpand: L10n.string("Expand preview"),
            visualCollapse: L10n.string("Reset height"),
            visualStreaming: L10n.string("Generating visual preview…"),
            visualSandboxBadge: L10n.string("Sandboxed"),
            visualOpenInInspector: L10n.string("Open in right panel"),
            visualSaveFile: L10n.string("Save as file…"),
            logFile: L10n.string("Log file"),
            stillRunning: L10n.string("Still running")
        )
        cachedLocaleID = localeID
        cachedValue = built
        return built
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

    init(syntax: ThemeSyntaxColors) {
        self.kw = syntax.keyword.hexString
        self.str = syntax.string.hexString
        self.num = syntax.number.hexString
        self.com = syntax.comment.hexString
        self.type = syntax.type.hexString
        self.fn = syntax.function.hexString
        self.prop = syntax.attribute.hexString
    }
}

struct WebThemeColors: Equatable, Codable, Sendable {
    var bg: String
    var fg: String
    var fg2: String
    var fg3: String
    var surface: String
    var elevated: String
    var bubble: String
    var border: String
    var borderSubtle: String
    var hoverBg: String
    var codeBg: String
    var codeHeaderBg: String
    var inlineCodeBg: String
    var accent: String
    var accentFg: String
    var accentSoft: String
    var selectionBg: String
    var mdHeading: String
    var mdLink: String
    var mdLinkSoft: String
    var mdCodeFg: String
    var mdQuote: String
    var mdQuoteBorder: String
    var mdHr: String
    var mdListBullet: String
    var ctxPillBg: String
    var ctxPillHover: String
    var ctxQuoteFg: String
    var ctxDetailBg: String
    var added: String
    var addedBg: String
    var removed: String
    var removedBg: String
    var tooltipBg: String
    var tooltipFg: String
    var tooltipBorder: String
    var shimmerHi: String
    var shimmerLo: String

    init(palette: ResolvedThemePalette) {
        self.bg = palette.background.hexString
        self.fg = palette.isDark
            ? palette.foreground.cssRGBA(alpha: 0.92)
            : palette.foreground.hexString
        self.fg2 = palette.secondaryForegroundCSS
        self.fg3 = palette.tertiaryForegroundCSS
        self.surface = palette.elevated.hexString
        self.elevated = palette.composerFill.hexString
        self.bubble = palette.userBubbleCSS
        self.border = palette.borderCSS
        self.borderSubtle = palette.borderSubtleCSS
        self.hoverBg = palette.hoverBgCSS
        self.codeBg = palette.codeBg.hexString
        self.codeHeaderBg = palette.codeHeaderBgCSS
        self.inlineCodeBg = palette.inlineCodeBgCSS
        self.accent = palette.accent.hexString
        self.accentFg = palette.accentForeground.hexString
        self.accentSoft = palette.accentSoftCSS
        self.selectionBg = palette.selectionCSS
        self.mdHeading = palette.markdown.heading.hexString
        self.mdLink = palette.markdown.link.hexString
        self.mdLinkSoft = palette.mdLinkSoftCSS
        self.mdCodeFg = palette.markdown.inlineCode.hexString
        self.mdQuote = palette.markdown.quote.hexString
        self.mdQuoteBorder = palette.markdown.quoteBorder.hexString
        self.mdHr = palette.markdown.hr.hexString
        self.mdListBullet = palette.markdown.listBullet.hexString
        self.ctxPillBg = (palette.isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: palette.isDark ? 0.095 : 0.052)
        self.ctxPillHover = (palette.isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: palette.isDark ? 0.145 : 0.088)
        self.ctxQuoteFg = palette.quoteTint.hexString
        self.ctxDetailBg = palette.isDark
            ? ThemeColor.black.cssRGBA(alpha: 0.24)
            : palette.background.cssRGBA(alpha: 0.72)
        self.added = palette.diffAdded.hexString
        self.addedBg = palette.diffAddedBgCSS
        self.removed = palette.diffRemoved.hexString
        self.removedBg = palette.diffRemovedBgCSS
        self.tooltipBg = palette.tooltipBg.hexString
        self.tooltipFg = palette.foreground.cssRGBA(alpha: palette.isDark ? 0.94 : 0.88)
        self.tooltipBorder = (palette.isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: palette.isDark ? 0.14 : 0.10)
        self.shimmerHi = palette.foreground.cssRGBA(alpha: palette.isDark ? 0.92 : 0.88)
        self.shimmerLo = palette.foreground.cssRGBA(alpha: palette.isDark ? 0.44 : 0.42)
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
    var locale: String? = nil
    var colors: WebThemeColors
    var syntax: WebSyntaxPalette
    var strings: TranscriptWebStrings
}

// MARK: - Zero-Copy Local Image Asset Store (`pie-asset://img/<key>`)

/// Stores decoded transcript image payloads in a deterministic bounded LRU
/// store so `evaluateJavaScript` passes a short `pie-asset://img/...` URL
/// instead of multi-MB base64 strings without risking opaque `NSCache`
/// evictions under macOS memory pressure.
final class TranscriptImageAssetStore: @unchecked Sendable {
    static let shared = TranscriptImageAssetStore()

    private final class Entry {
        let mimeType: String
        private let lock = NSLock()
        private var base64: String?
        private var cachedData: Data?
        private var didDecode = false

        init(mimeType: String, base64: String) {
            self.mimeType = mimeType
            self.base64 = base64
        }

        func resolvedData() -> Data? {
            lock.lock()
            if didDecode {
                let data = cachedData
                lock.unlock()
                return data
            }
            let raw = base64
            lock.unlock()

            let decoded = raw.flatMap(Self.decodeBase64Payload)
            lock.lock()
            if !didDecode {
                cachedData = decoded
                didDecode = true
                // Release the raw base64 string once decoded so each image isn't held twice in RAM.
                base64 = nil
            }
            let result = cachedData
            lock.unlock()
            return result
        }

        private static func decodeBase64Payload(_ raw: String) -> Data? {
            guard !raw.isEmpty else { return nil }
            if raw.hasPrefix("data:"), let comma = raw.firstIndex(of: ",") {
                let slice = String(raw[raw.index(after: comma)...])
                return Data(base64Encoded: slice, options: .ignoreUnknownCharacters)
            }
            return Data(base64Encoded: raw, options: .ignoreUnknownCharacters)
        }
    }

    private struct StoredEntry {
        var entry: Entry
        var cost: Int
        var lastUsedTick: UInt64
    }

    private let lock = NSLock()
    private let maxTotalBytes: Int
    private let maxEntryCount: Int
    private var entries: [String: StoredEntry] = [:]
    private var totalBytes: Int = 0
    private var accessTick: UInt64 = 0

    init(maxTotalBytes: Int = 96 * 1024 * 1024, maxEntryCount: Int = 256) {
        self.maxTotalBytes = max(1024, maxTotalBytes)
        self.maxEntryCount = max(1, maxEntryCount)
    }

    static func assetURL(for id: String) -> String {
        let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id
        return "pie-asset://img/\(encoded)"
    }

    @discardableResult
    func register(id: String, mimeType: String, base64Data: String) -> String {
        let normalizedMime = Self.normalizeMimeType(mimeType)
        let estimatedCost = max(1024, base64Data.utf8.count)
        lock.lock()
        accessTick &+= 1
        let tick = accessTick
        if var existing = entries[id] {
            existing.lastUsedTick = tick
            entries[id] = existing
        } else {
            let entry = Entry(mimeType: normalizedMime, base64: base64Data)
            entries[id] = StoredEntry(entry: entry, cost: estimatedCost, lastUsedTick: tick)
            totalBytes += estimatedCost
            evictIfNeededLocked(preserving: id)
        }
        lock.unlock()
        return Self.assetURL(for: id)
    }

    func asset(for id: String) -> (mimeType: String, data: Data)? {
        lock.lock()
        guard var stored = entries[id] else {
            lock.unlock()
            return nil
        }
        accessTick &+= 1
        stored.lastUsedTick = accessTick
        entries[id] = stored
        let entry = stored.entry
        lock.unlock()

        guard let data = entry.resolvedData() else { return nil }

        // Tighten tracked byte cost once base64 has been released into decoded bytes.
        let decodedCost = max(1024, data.count)
        lock.lock()
        if var current = entries[id], current.entry === entry, current.cost != decodedCost {
            totalBytes = max(0, totalBytes - current.cost) + decodedCost
            current.cost = decodedCost
            entries[id] = current
            evictIfNeededLocked(preserving: id)
        }
        lock.unlock()
        return (entry.mimeType, data)
    }

    func contains(id: String) -> Bool {
        lock.lock()
        let exists = entries[id] != nil
        lock.unlock()
        return exists
    }

    func remove(id: String) {
        lock.lock()
        if let removed = entries.removeValue(forKey: id) {
            totalBytes = max(0, totalBytes - removed.cost)
        }
        lock.unlock()
    }

    func removeAll() {
        lock.lock()
        entries.removeAll(keepingCapacity: false)
        totalBytes = 0
        lock.unlock()
    }

    private func evictIfNeededLocked(preserving protectedID: String) {
        while (totalBytes > maxTotalBytes || entries.count > maxEntryCount), entries.count > 1 {
            guard let victimKey = entries
                .filter({ $0.key != protectedID })
                .min(by: { $0.value.lastUsedTick < $1.value.lastUsedTick })?
                .key else {
                break
            }
            if let removed = entries.removeValue(forKey: victimKey) {
                totalBytes = max(0, totalBytes - removed.cost)
            }
        }
    }

    private static func normalizeMimeType(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.isEmpty ? "image/png" : trimmed
    }
}

struct TranscriptCachedImageAssetRef {
    var id: String
    var mimeType: String
    var base64Data: String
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
    var fileIcon: String
    var kind: String // "created" | "modified" | "deleted" | "read"
    var additions: Int?
    var deletions: Int?
}

struct WebToolDetailPayload: Equatable, Codable, Sendable {
    var kind: String // "terminal" | "diff" | "code" | "generic"
    var command: String?
    var language: String?
    var code: String?
    var arguments: String?
    var output: String?
    var details: String?
    var isError: Bool
    var isTruncated: Bool
    var filePath: String?
    var startLine: Int?
    var lineCountLabel: String?
}

struct WebCodemodePayload: Equatable, Codable, Sendable {
    var code: String?
    var codeLineCount: Int
    var codeLinesLabel: String?
    var codeTruncated: Bool
    var output: String?
    var consoleOutput: String?
    var scriptError: String?
    var outputLineCount: Int
    var outputLinesLabel: String?
    var outputPreview: String?
    var isTruncated: Bool
    var fullOutputPath: String?
    var totalCalls: Int
    var callsLabel: String?
    var runningCalls: Int
    var failedCalls: Int
}

struct WebNestedCall: Equatable, Codable, Sendable {
    var id: String
    var parentItemId: String
    var name: String
    var icon: String
    var fileIcon: String?
    var label: String
    var target: String
    var directoryHint: String?
    var metaBadge: String?
    var status: String // "running" | "ok" | "error" | "cancelled"
    var additions: Int?
    var deletions: Int?
    var durationText: String?
    var costText: String?
    var error: String?
    var outputPreview: String?
    var diffPreview: String?
    var isCommand: Bool
    var opensToolDiff: Bool
    var filePath: String?
    var startLine: Int?
}

struct WebActivityStep: Equatable, Codable, Sendable {
    var id: String
    var kind: String // "thinking" | "codemode" | "tool" | "commentary" | "subGroup"
    var icon: String
    var fileIcon: String?
    var label: String
    var summary: String?
    var directoryHint: String?
    var metaBadge: String?
    var isCommand: Bool
    var status: String // "pending" | "running" | "success" | "failure" | "cancelled"
    var durationText: String?
    var additions: Int?
    var deletions: Int?
    var isStreaming: Bool
    var thinkingBlocks: [WebMarkdownBlock]
    var images: [WebImageItem]
    var subagentId: String?
    var opensToolDiff: Bool
    var diffPaths: [String]
    var filePath: String?
    var startLine: Int?
    var nestedCalls: [WebNestedCall]
    var nestedOmitted: Int
    var codemode: WebCodemodePayload?
    var toolDetail: WebToolDetailPayload?
    var subSteps: [WebActivityStep]? = nil
    /// True when heavy step detail (`toolDetail`, `codemode`, `nestedCalls`,
    /// `thinkingBlocks`, or `subSteps`) was deferred until the user expands
    /// this specific step via `hydrateStep`.
    var detailDeferred: Bool? = nil
    var hasExpandableBody: Bool? = nil
    var deferredDiffAction: WebGroupDiffAction? = nil
}

struct WebSingleStepAction: Equatable, Codable, Sendable {
    var itemId: String
    var subagentId: String?
    var opensToolDiff: Bool
    var filePath: String?
}

struct WebGroupDiffAction: Equatable, Codable, Sendable {
    /// "toolDiff" | "groupReview"
    var kind: String
    var itemId: String?
    var nestedId: String?
}

struct WebPromptContextChip: Equatable, Codable, Sendable {
    var id: String
    var kind: String // "sidecarLinked" | "quote" | "annotations" | "sidecarConclusion" | "subagentReport" | "browserContext"
    var icon: String // "branch-up" | "quote-open" | "message-multiple-01" | "user-multiple" | "globe"
    var prefixText: String?
    var quotedText: String?
    var wrapInQuotes: Bool
    var detailMarkdown: String
}

struct WebUserPromptPayload: Equatable, Codable, Sendable {
    var itemId: String
    var text: String
    var rawText: String?
    var rawContextPrefix: String?
    var previewText: String?
    var skillName: String?
    var contexts: [WebPromptContextChip]
    var timestampText: String?
    var forkEntryId: String?
    var checkpointId: String?
    var branchNav: UserBranchNavigation? = nil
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
    /// True when heavy step bodies were deferred for a collapsed settled group
    /// and should be hydrated on demand via `hydrateGroup` when expanded.
    var stepsDeferred: Bool? = nil
    var hasExpandableBody: Bool? = nil
    var isDirectStyle: Bool? = nil
    var deferredDiffAction: WebGroupDiffAction? = nil
    var deferredDiffPaths: [String]? = nil
    /// Optional header style variant: `nil` = standard tool/focus badge header;
    /// `"turnSummary"` = quiet Codex-style completed-turn CoT/work fold (`Worked for 7m 2s >`).
    var headerStyle: String? = nil
}

struct WebAssistantProsePayload: Equatable, Codable, Sendable {
    var itemId: String
    var blocks: [WebMarkdownBlock]
    var isStreaming: Bool
    var images: [WebImageItem]
}

struct WebBackgroundTaskNotice: Equatable, Codable, Sendable {
    var taskId: String
    var kind: String // "shell" | "codemode"
    var subkind: String
    var status: String // "completed" | "failed" | "timed_out" | "interrupted"
    var statusLabel: String
    var subjectLabel: String
    var command: String
    var commandPreview: String
    var elapsedText: String?
    var outputPath: String?
    var previewTail: String?
    var remainingRunning: [String]
}

struct WebNoticePayload: Equatable, Codable, Sendable {
    var itemId: String
    var noticeKind: String // "system" | "error" | "compaction" | "retry" | "turnDuration" | "subagentParent" | "backgroundTask"
    var title: String?
    var text: String
    var blocks: [WebMarkdownBlock]
    var stopReason: String?
    var isStreaming: Bool
    var backgroundTask: WebBackgroundTaskNotice? = nil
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
    var hasEarlierTranscript: Bool?
}

enum TranscriptWebDiffEngine {
    static func diff(
        old: [TranscriptWebRow],
        new: [TranscriptWebRow],
        forceFull: Bool = false,
        pinToBottom: Bool? = nil,
        resetExpansion: Bool = false,
        hasEarlierTranscript: Bool? = nil
    ) -> TranscriptWebPatch? {
        if forceFull || old.isEmpty || new.isEmpty {
            if !forceFull && old.isEmpty && new.isEmpty {
                return nil
            }
            return TranscriptWebPatch(
                op: "full",
                rows: new,
                pinToBottom: pinToBottom,
                resetExpansion: resetExpansion,
                hasEarlierTranscript: hasEarlierTranscript
            )
        }

        // Fast Path 1: Exact same row IDs — single pass, emit ONLY changed rows (O(1) during streaming!).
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
                pinToBottom: pinToBottom,
                hasEarlierTranscript: hasEarlierTranscript
            )
        }

        // Fast Path 2: Pure prepend at the top (loading earlier history).
        if let prepend = detectPrepend(old: old, new: new) {
            return TranscriptWebPatch(
                op: "prepend",
                rows: prepend.insertedRows,
                removeLeadingCount: prepend.removeLeadingCount,
                pinToBottom: false,
                hasEarlierTranscript: hasEarlierTranscript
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
            if removeCount == 0 && insertRows.isEmpty && updates.isEmpty {
                return nil
            }
            return TranscriptWebPatch(
                op: "delta",
                commonPrefix: prefix,
                removeMidCount: removeCount,
                insertMidRows: insertRows,
                updatedRows: updates,
                pinToBottom: pinToBottom,
                hasEarlierTranscript: hasEarlierTranscript
            )
        }

        return TranscriptWebPatch(
            op: "full",
            rows: new,
            pinToBottom: pinToBottom,
            resetExpansion: resetExpansion,
            hasEarlierTranscript: hasEarlierTranscript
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
        var localeID: String
        var subagentsFingerprint: Int
        var gitChangesFingerprint: Int
        var isDeferred: Bool
        var hydratedStepsFingerprint: Int
        var row: TranscriptWebRow?
        var imageAssets: [TranscriptCachedImageAssetRef]
    }

    private struct CachedStepEntry {
        var source: TranscriptItem
        var localeID: String
        var subagentsFingerprint: Int
        var step: WebActivityStep
        var imageAssets: [TranscriptCachedImageAssetRef]
    }

    private struct CachedFoldedTurnEntry {
        var source: FoldedTurnWorkSlice
        var bottomGap: Double
        var localeID: String
        var subagentsFingerprint: Int
        var isDeferred: Bool
        var hydratedStepsFingerprint: Int
        var row: TranscriptWebRow?
        var imageAssets: [TranscriptCachedImageAssetRef]
    }

    private var entries: [String: CachedEntry] = [:]
    private var foldedTurnEntries: [String: CachedFoldedTurnEntry] = [:]
    private var stepEntries: [String: CachedStepEntry] = [:]
    private var shallowStepEntries: [String: CachedStepEntry] = [:]

    static func fingerprint(stepIDs: Set<String>) -> Int {
        guard !stepIDs.isEmpty else { return 0 }
        var hasher = Hasher()
        hasher.combine(stepIDs.count)
        for id in stepIDs.sorted() {
            hasher.combine(id)
        }
        return hasher.finalize()
    }

    static func fingerprint(subagents: [String: SubagentSessionSummary]) -> Int {
        guard !subagents.isEmpty else { return 0 }
        var hasher = Hasher()
        hasher.combine(subagents.count)
        for key in subagents.keys.sorted() {
            guard let summary = subagents[key] else { continue }
            hasher.combine(key)
            hasher.combine(summary.state)
            hasher.combine(summary.outcome)
            hasher.combine(summary.childPath)
            hasher.combine(summary.lastReportSummary)
            hasher.combine(summary.profileName)
        }
        return hasher.finalize()
    }

    static func fingerprint(gitChanges: [GitFileChange]) -> Int {
        guard !gitChanges.isEmpty else { return 0 }
        var hasher = Hasher()
        hasher.combine(gitChanges.count)
        for change in gitChanges {
            hasher.combine(change.path)
            hasher.combine(change.additions)
            hasher.combine(change.deletions)
            hasher.combine(change.status)
        }
        return hasher.finalize()
    }

    /// Caches settled steps inside live streaming `activityGroup` rows so a
    /// 30-step agentic run does not re-serialize 29 finished steps every 33ms.
    func step(
        for item: TranscriptItem,
        localeID: String,
        subagentsFingerprint: Int,
        shallow: Bool = false,
        build: () -> WebActivityStep
    ) -> WebActivityStep {
        let isSettled = !item.isStreaming
            && item.toolStatus != .running
            && item.toolStatus != .pending
        if shallow {
            if isSettled,
               let cached = shallowStepEntries[item.id],
               cached.localeID == localeID,
               cached.subagentsFingerprint == subagentsFingerprint,
               cached.source == item {
                return cached.step
            }
            let built = build()
            if isSettled {
                if shallowStepEntries.count > 2_048 {
                    shallowStepEntries.removeAll(keepingCapacity: true)
                }
                shallowStepEntries[item.id] = CachedStepEntry(
                    source: item,
                    localeID: localeID,
                    subagentsFingerprint: subagentsFingerprint,
                    step: built,
                    imageAssets: []
                )
            }
            return built
        }
        if isSettled,
           let cached = stepEntries[item.id],
           cached.localeID == localeID,
           cached.subagentsFingerprint == subagentsFingerprint,
           cached.source == item {
            reRegisterImages(cached.imageAssets)
            return cached.step
        }
        let built = build()
        if isSettled {
            if stepEntries.count > 2_048 {
                stepEntries.removeAll(keepingCapacity: true)
            }
            stepEntries[item.id] = CachedStepEntry(
                source: item,
                localeID: localeID,
                subagentsFingerprint: subagentsFingerprint,
                step: built,
                imageAssets: TranscriptWebPayloadBuilder.imageAssetRefs(for: item)
            )
        }
        return built
    }

    func row(
        for entry: TranscriptRenderEntry,
        thinkingMode: PreferencesStore.ThinkingDisplayMode,
        showTurnMetadata: Bool,
        bottomGap: Double,
        localeID: String,
        subagentsFingerprint: Int,
        gitChangesFingerprint: Int = 0,
        isDeferred: Bool = false,
        hydratedStepsFingerprint: Int = 0,
        build: () -> TranscriptWebRow?
    ) -> TranscriptWebRow? {
        // Scope invalidation keys strictly to row kinds that depend on them:
        // only `.activityGroup` uses subagents/thinkingMode/isDeferred, and only `.turnFooter`
        // uses gitChanges/showTurnMetadata; all localized rows depend on localeID.
        let relevantSubagentsFingerprint: Int
        let relevantGitChangesFingerprint: Int
        let relevantThinkingMode: PreferencesStore.ThinkingDisplayMode
        let relevantShowTurnMetadata: Bool
        let relevantIsDeferred: Bool
        let relevantHydratedStepsFingerprint: Int
        switch entry {
        case .activityGroup:
            relevantSubagentsFingerprint = subagentsFingerprint
            relevantGitChangesFingerprint = 0
            relevantThinkingMode = thinkingMode
            relevantShowTurnMetadata = false
            relevantIsDeferred = isDeferred
            relevantHydratedStepsFingerprint = isDeferred ? 0 : hydratedStepsFingerprint
        case .turnFooter:
            relevantSubagentsFingerprint = 0
            relevantGitChangesFingerprint = gitChangesFingerprint
            relevantThinkingMode = .summary
            relevantShowTurnMetadata = showTurnMetadata
            relevantIsDeferred = false
            relevantHydratedStepsFingerprint = 0
        case .userPrompt, .assistantProse, .notice:
            relevantSubagentsFingerprint = 0
            relevantGitChangesFingerprint = 0
            relevantThinkingMode = .summary
            relevantShowTurnMetadata = false
            relevantIsDeferred = false
            relevantHydratedStepsFingerprint = 0
        }

        // Never cache live streaming/running entries that mutate every tick.
        if !entry.isStreamingTail,
           let cached = entries[entry.id],
           cached.localeID == localeID,
           cached.thinkingMode == relevantThinkingMode,
           cached.showTurnMetadata == relevantShowTurnMetadata,
           abs(cached.bottomGap - bottomGap) < 0.1,
           cached.subagentsFingerprint == relevantSubagentsFingerprint,
           cached.gitChangesFingerprint == relevantGitChangesFingerprint,
           cached.isDeferred == relevantIsDeferred,
           cached.hydratedStepsFingerprint == relevantHydratedStepsFingerprint,
           cached.source == entry {
            reRegisterImages(cached.imageAssets)
            return cached.row
        }
        let built = build()
        if !entry.isStreamingTail {
            entries[entry.id] = CachedEntry(
                source: entry,
                thinkingMode: relevantThinkingMode,
                showTurnMetadata: relevantShowTurnMetadata,
                bottomGap: bottomGap,
                localeID: localeID,
                subagentsFingerprint: relevantSubagentsFingerprint,
                gitChangesFingerprint: relevantGitChangesFingerprint,
                isDeferred: relevantIsDeferred,
                hydratedStepsFingerprint: relevantHydratedStepsFingerprint,
                row: built,
                imageAssets: TranscriptWebPayloadBuilder.imageAssetRefs(for: entry)
            )
        }
        return built
    }

    func foldedTurnRow(
        for slice: FoldedTurnWorkSlice,
        bottomGap: Double,
        localeID: String,
        subagentsFingerprint: Int,
        isDeferred: Bool,
        hydratedStepsFingerprint: Int = 0,
        build: () -> TranscriptWebRow?
    ) -> TranscriptWebRow? {
        let relevantStepsFingerprint = isDeferred ? 0 : hydratedStepsFingerprint
        if let cached = foldedTurnEntries[slice.groupID],
           cached.localeID == localeID,
           abs(cached.bottomGap - bottomGap) < 0.1,
           cached.subagentsFingerprint == subagentsFingerprint,
           cached.isDeferred == isDeferred,
           cached.hydratedStepsFingerprint == relevantStepsFingerprint,
           cached.source == slice {
            reRegisterImages(cached.imageAssets)
            return cached.row
        }
        let built = build()
        foldedTurnEntries[slice.groupID] = CachedFoldedTurnEntry(
            source: slice,
            bottomGap: bottomGap,
            localeID: localeID,
            subagentsFingerprint: subagentsFingerprint,
            isDeferred: isDeferred,
            hydratedStepsFingerprint: relevantStepsFingerprint,
            row: built,
            imageAssets: TranscriptWebPayloadBuilder.imageAssetRefs(for: slice)
        )
        return built
    }

    /// Re-registers every image asset referenced by cached rows in this session
    /// so checking out a warm parked WebView always has live assets in the store.
    func ensureImagesRegistered(in store: TranscriptImageAssetStore = .shared) {
        for cached in entries.values where !cached.imageAssets.isEmpty {
            reRegisterImages(cached.imageAssets, in: store)
        }
        for cached in foldedTurnEntries.values where !cached.imageAssets.isEmpty {
            reRegisterImages(cached.imageAssets, in: store)
        }
        for cached in stepEntries.values where !cached.imageAssets.isEmpty {
            reRegisterImages(cached.imageAssets, in: store)
        }
    }

    private func reRegisterImages(
        _ refs: [TranscriptCachedImageAssetRef],
        in store: TranscriptImageAssetStore = .shared
    ) {
        guard !refs.isEmpty else { return }
        for ref in refs {
            store.register(id: ref.id, mimeType: ref.mimeType, base64Data: ref.base64Data)
        }
    }

    /// Removes entries no longer present in the current visible window once the
    /// cache exceeds its soft budget, preventing the >400-row 0% hit-rate cliff.
    func pruneUnused(keeping activeIDs: Set<String>) {
        let softLimit = max(2048, activeIDs.count + 256)
        if entries.count > softLimit {
            entries = entries.filter { activeIDs.contains($0.key) }
        }
        if foldedTurnEntries.count > softLimit {
            foldedTurnEntries = foldedTurnEntries.filter { activeIDs.contains($0.key) }
        }
    }

    func clear() {
        entries.removeAll(keepingCapacity: true)
        foldedTurnEntries.removeAll(keepingCapacity: true)
        stepEntries.removeAll(keepingCapacity: true)
        shallowStepEntries.removeAll(keepingCapacity: true)
    }
}

struct FoldedTurnWorkSlice: Equatable {
    var turnID: String
    var groupID: String
    var segments: [TurnSegment]
    var duration: TimeInterval?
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
        let resolvedPalette = preferences.resolvedTheme(isDark: isDark)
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
            locale: preferences.effectiveLocale.identifier.replacingOccurrences(of: "_", with: "-"),
            colors: WebThemeColors(palette: resolvedPalette),
            syntax: WebSyntaxPalette(syntax: resolvedPalette.syntax),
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
        rowCache: TranscriptWebRowCache? = nil,
        deferCollapsedDetails: Bool = false,
        hydratedGroupIDs: Set<String> = [],
        hydratedStepIDs: Set<String> = []
    ) -> [TranscriptWebRow] {
        let hidingThinking = thinkingDisplayMode == .hidden
        let isBusy = controller.runtime.isBusy
        let subagents = controller.subagentsByID
        let gitChanges = controller.git.changes
        let localeID = AppLocalization.effectiveLocale.identifier
        let subagentsFingerprint = TranscriptWebRowCache.fingerprint(subagents: subagents)
        let gitChangesFingerprint = TranscriptWebRowCache.fingerprint(gitChanges: gitChanges)
        let hydratedStepsFingerprint = deferCollapsedDetails
            ? TranscriptWebRowCache.fingerprint(stepIDs: hydratedStepIDs)
            : 0
        let projectPath = controller.projectPath
        let spacing = Double(rowSpacing)

        // Lazily build git change index only on cache-miss turn footers that need it.
        var cachedGitChangeIndex: [String: GitFileChange]?
        func resolveGitChangeIndex() -> [String: GitFileChange] {
            if let cachedGitChangeIndex { return cachedGitChangeIndex }
            let built: [String: GitFileChange]
            if gitChanges.isEmpty {
                built = [:]
            } else {
                var index: [String: GitFileChange] = [:]
                index.reserveCapacity(gitChanges.count * 2)
                for change in gitChanges {
                    index[change.path] = change
                    let abs = change.path.isAbsolutePath
                        ? change.path
                        : (projectPath as NSString).appendingPathComponent(change.path)
                    index[CanonicalPath.of(abs)] = change
                }
                built = index
            }
            cachedGitChangeIndex = built
            return built
        }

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

        var visibleEntries: [DisplayEntry] = []
        visibleEntries.reserveCapacity(controller.renderEntries.count)
        for turn in controller.turns {
            if let prompt = turn.prompt {
                visibleEntries.append(.standard(.userPrompt(turnID: turn.id, item: prompt)))
            }

            let foldedEntries = extractFoldedTurnWorks(
                from: turn,
                runsByID: controller.runsByID,
                thinkingDisplayMode: thinkingDisplayMode,
                isBusy: isBusy
            )
            var segmentCursor = 0
            for folded in foldedEntries {
                if segmentCursor < folded.range.lowerBound {
                    for seg in turn.segments[segmentCursor..<folded.range.lowerBound] {
                        appendVisibleSegment(seg, turnID: turn.id, hidingThinking: hidingThinking, into: &visibleEntries)
                    }
                }
                visibleEntries.append(.foldedTurnWork(folded.slice))
                segmentCursor = folded.range.upperBound
            }
            if segmentCursor < turn.segments.count {
                for seg in turn.segments[segmentCursor...] {
                    appendVisibleSegment(seg, turnID: turn.id, hidingThinking: hidingThinking, into: &visibleEntries)
                }
            }

            if let summary = turn.summary {
                if turn.isLastTurn && isBusy { continue }
                let response = summary.asResponseMetadata(endsTurn: true, isLastTurn: turn.isLastTurn)
                let hasFileStrip = showTurnMetadata && !response.modifiedFiles.isEmpty
                let hasFooter = !response.text.isEmpty
                if hasFileStrip || hasFooter {
                    visibleEntries.append(
                        .standard(
                            .turnFooter(
                                turnID: turn.id,
                                response: response,
                                isLastTurn: turn.isLastTurn,
                                hasPrecedingSegments: !turn.segments.isEmpty
                            )
                        )
                    )
                }
            }
        }

        var userTurnCounter = 0
        for idx in visibleEntries.indices {
            let displayEntry = visibleEntries[idx]
            let currentUserTurnIndex: Int
            if case .standard(.userPrompt) = displayEntry {
                currentUserTurnIndex = userTurnCounter
                userTurnCounter += 1
            } else {
                currentUserTurnIndex = userTurnCounter
            }
            let nextEntry = idx + 1 < visibleEntries.count ? visibleEntries[idx + 1] : nil
            let gap: Double
            if case .standard(.turnFooter(_, _, _, let hasPreceding)) = nextEntry, hasPreceding {
                gap = 6
            } else if case .foldedTurnWork = displayEntry, case .standard(.assistantProse) = nextEntry {
                gap = min(spacing, 10)
            } else {
                gap = spacing
            }

            let builtRow: TranscriptWebRow?
            switch displayEntry {
            case .foldedTurnWork(let slice):
                let entryIsDeferred = deferCollapsedDetails && !hydratedGroupIDs.contains(slice.groupID)
                let deferSteps = deferCollapsedDetails && !entryIsDeferred
                let buildFolded: () -> TranscriptWebRow? = {
                    buildFoldedTurnWorkRow(
                        slice: slice,
                        subagents: subagents,
                        localeID: localeID,
                        subagentsFingerprint: subagentsFingerprint,
                        bottomGap: gap,
                        rowCache: rowCache,
                        deferCollapsedDetails: entryIsDeferred,
                        deferStepDetails: deferSteps,
                        hydratedStepIDs: hydratedStepIDs
                    )
                }
                if let rowCache {
                    builtRow = rowCache.foldedTurnRow(
                        for: slice,
                        bottomGap: gap,
                        localeID: localeID,
                        subagentsFingerprint: subagentsFingerprint,
                        isDeferred: entryIsDeferred,
                        hydratedStepsFingerprint: deferSteps ? hydratedStepsFingerprint : 0,
                        build: buildFolded
                    )
                } else {
                    builtRow = buildFolded()
                }

            case .standard(let entry):
                let entryIsDeferred: Bool
                let deferSteps: Bool
                if deferCollapsedDetails, case .activityGroup(_, let row) = entry {
                    entryIsDeferred = !row.isLiveTurn && !hydratedGroupIDs.contains(row.id)
                    deferSteps = !row.isLiveTurn && !entryIsDeferred
                } else {
                    entryIsDeferred = false
                    deferSteps = false
                }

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
                            localeID: localeID,
                            subagentsFingerprint: subagentsFingerprint,
                            bottomGap: gap,
                            rowCache: rowCache,
                            deferCollapsedDetails: entryIsDeferred,
                            deferStepDetails: deferSteps,
                            hydratedStepIDs: hydratedStepIDs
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
                            gitChangeIndex: showTurnMetadata ? resolveGitChangeIndex() : [:],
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
                        localeID: localeID,
                        subagentsFingerprint: subagentsFingerprint,
                        gitChangesFingerprint: gitChangesFingerprint,
                        isDeferred: entryIsDeferred,
                        hydratedStepsFingerprint: deferSteps ? hydratedStepsFingerprint : 0,
                        build: buildBlock
                    )
                } else {
                    builtRow = buildBlock()
                }
            }

            if var builtRow {
                if case .standard(.userPrompt(_, let item)) = displayEntry {
                    builtRow.userPrompt?.checkpointId = controller.checkpointID(
                        forUserPromptItem: item,
                        turnIndex: currentUserTurnIndex
                    )
                    if let entryId = item.forkEntryId {
                        builtRow.userPrompt?.branchNav = controller.userBranchNavigationByEntryId[entryId]
                    }
                }
                rows.append(builtRow)
            }
        }

        if let rowCache, !visibleEntries.isEmpty {
            var activeIDs = Set<String>()
            activeIDs.reserveCapacity(visibleEntries.count)
            for entry in visibleEntries {
                activeIDs.insert(entry.id)
            }
            rowCache.pruneUnused(keeping: activeIDs)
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
        let parsed = PromptContextCodec.parse(item.text)
        let displayBody = parsed.userText
        let preview = displayBody.isEmpty ? nil : TranscriptStyle.collapsedPreview(of: displayBody)
        let webContexts: [WebPromptContextChip] = parsed.contexts.enumerated().map { idx, ctx in
            let iconName: String
            let wrapInQuotes: Bool
            switch ctx.kind {
            case .sidecarLinked:
                iconName = "branch-up"
                wrapInQuotes = true
            case .quote, .annotations:
                iconName = "quote-open"
                wrapInQuotes = false
            case .sidecarConclusion:
                iconName = "branch-up"
                wrapInQuotes = true
            case .subagentReport:
                iconName = "user-multiple"
                wrapInQuotes = true
            case .browserContext:
                iconName = "globe"
                wrapInQuotes = false
            }
            return WebPromptContextChip(
                id: "ctx-\(idx)",
                kind: ctx.kind.rawValue,
                icon: iconName,
                prefixText: ctx.pillPrefixText,
                quotedText: ctx.preview.isEmpty ? nil : ctx.preview,
                wrapInQuotes: wrapInQuotes,
                detailMarkdown: ctx.readableBody
            )
        }
        let fallbackRawText: String? = parsed.contexts.isEmpty
            ? nil
            : parsed.contexts.map(\.readableBody).joined(separator: "\n\n")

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
                rawText: fallbackRawText,
                rawContextPrefix: parsed.rawContextPrefix,
                previewText: preview,
                skillName: parsed.skill?.name,
                contexts: webContexts,
                timestampText: item.timestamp.map { Format.timestamp($0) },
                forkEntryId: item.forkEntryId,
                checkpointId: nil,
                images: serializeImages(item.images, ownerID: item.id)
            )
        )
    }

    /// Finds the single turn owning a `turn-work-<turnID>[--<proseID>]` group ID
    /// without running `extractFoldedTurnWorks` across every earlier turn.
    private static func resolveFoldedTurnSlice(
        groupID: String,
        controller: PiSessionController,
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode
    ) -> FoldedTurnWorkSlice? {
        guard groupID.hasPrefix("turn-work-") else { return nil }
        let suffix = String(groupID.dropFirst("turn-work-".count))
        let isBusy = controller.runtime.isBusy

        // Fast path: match the owning turn directly by `turn.id` prefix.
        for turn in controller.turns {
            guard suffix == turn.id || suffix.hasPrefix(turn.id + "--") else { continue }
            let foldedEntries = extractFoldedTurnWorks(
                from: turn,
                runsByID: controller.runsByID,
                thinkingDisplayMode: thinkingDisplayMode,
                isBusy: isBusy
            )
            if let matched = foldedEntries.first(where: { $0.slice.groupID == groupID }) {
                return matched.slice
            }
        }
        return nil
    }

    /// Builds a single `WebActivityGroupPayload` on demand when the user expands
    /// (or hover-prefetches) a previously deferred collapsed activity group.
    ///
    /// Pass `deferStepDetails: true` for two-stage lazy hydration: multi-step
    /// groups and `turnSummary` folds emit lightweight step/subGroup skeletons
    /// immediately (skipping heavy diffs, tool outputs, codemode scripts, and
    /// collapsed thinking markdown) while single-step direct groups still emit
    /// their single step in full.
    static func buildHydratedActivityGroup(
        groupID: String,
        controller: PiSessionController,
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode,
        rowCache: TranscriptWebRowCache? = nil,
        deferStepDetails: Bool = false,
        hydratedStepIDs: Set<String> = []
    ) -> WebActivityGroupPayload? {
        let subagents = controller.subagentsByID
        let localeID = AppLocalization.effectiveLocale.identifier
        let subagentsFingerprint = TranscriptWebRowCache.fingerprint(subagents: subagents)

        if groupID.hasPrefix("turn-work-"),
           let slice = resolveFoldedTurnSlice(
               groupID: groupID,
               controller: controller,
               thinkingDisplayMode: thinkingDisplayMode
           ) {
            return buildFoldedTurnWorkRow(
                slice: slice,
                subagents: subagents,
                localeID: localeID,
                subagentsFingerprint: subagentsFingerprint,
                bottomGap: 0,
                rowCache: rowCache,
                deferCollapsedDetails: false,
                deferStepDetails: deferStepDetails,
                hydratedStepIDs: hydratedStepIDs
            )?.activityGroup
        }

        for entry in controller.renderEntries {
            guard case .activityGroup(let turnID, let row) = entry, row.id == groupID else { continue }
            return buildActivityGroupRow(
                turnID: turnID,
                row: row,
                thinkingDisplayMode: thinkingDisplayMode,
                subagents: subagents,
                localeID: localeID,
                subagentsFingerprint: subagentsFingerprint,
                bottomGap: 0,
                rowCache: rowCache,
                deferCollapsedDetails: false,
                deferStepDetails: deferStepDetails,
                hydratedStepIDs: hydratedStepIDs
            )?.activityGroup
        }
        return nil
    }

    /// Hydrates a single deferred step (either a `subGroup` row or a leaf
    /// tool/codemode/thinking step) on demand when expanded or hover-prefetched.
    static func buildHydratedActivityStep(
        groupID: String,
        stepID: String,
        controller: PiSessionController,
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode,
        rowCache: TranscriptWebRowCache? = nil,
        deferNestedStepDetails: Bool = true,
        hydratedStepIDs: Set<String> = []
    ) -> WebActivityStep? {
        let subagents = controller.subagentsByID
        let localeID = AppLocalization.effectiveLocale.identifier
        let subagentsFingerprint = TranscriptWebRowCache.fingerprint(subagents: subagents)

        func buildFullStep(_ item: TranscriptItem) -> WebActivityStep {
            if let rowCache {
                return rowCache.step(for: item, localeID: localeID, subagentsFingerprint: subagentsFingerprint, shallow: false) {
                    serializeActivityStep(item, subagents: subagents)
                }
            }
            return serializeActivityStep(item, subagents: subagents)
        }

        if groupID.hasPrefix("turn-work-"),
           let slice = resolveFoldedTurnSlice(
               groupID: groupID,
               controller: controller,
               thinkingDisplayMode: thinkingDisplayMode
           ) {
            for segment in slice.segments {
                guard case .activityGroup(let row) = segment else { continue }
                if row.id == stepID {
                    return serializeSubGroupStep(
                        row,
                        subagents: subagents,
                        localeID: localeID,
                        subagentsFingerprint: subagentsFingerprint,
                        rowCache: rowCache,
                        deferChildren: false,
                        deferChildDetails: deferNestedStepDetails,
                        hydratedStepIDs: hydratedStepIDs
                    )
                }
                if let matched = row.steps(includingThinking: true).first(where: { $0.id == stepID }) {
                    return buildFullStep(matched)
                }
            }
            return nil
        }

        let includesThinking = thinkingDisplayMode != .hidden
        for entry in controller.renderEntries {
            guard case .activityGroup(_, let row) = entry, row.id == groupID else { continue }
            if let matched = row.steps(includingThinking: includesThinking).first(where: { $0.id == stepID }) {
                return buildFullStep(matched)
            }
            return nil
        }
        return nil
    }

    // MARK: - Completed-Turn CoT / Work Folding

    private enum DisplayEntry {
        case standard(TranscriptRenderEntry)
        case foldedTurnWork(FoldedTurnWorkSlice)

        var id: String {
            switch self {
            case .standard(let entry): return entry.id
            case .foldedTurnWork(let slice): return slice.groupID
            }
        }
    }

    private static func appendVisibleSegment(
        _ segment: TurnSegment,
        turnID: String,
        hidingThinking: Bool,
        into output: inout [DisplayEntry]
    ) {
        if hidingThinking && segment.isThinkingOnly { return }
        switch segment {
        case .activityGroup(let row):
            output.append(.standard(.activityGroup(turnID: turnID, row: row)))
        case .assistantProse(let item):
            output.append(.standard(.assistantProse(turnID: turnID, item: item)))
        case .notice(let item):
            output.append(.standard(.notice(turnID: turnID, item: item)))
        }
    }

    private struct FoldedTurnWorkEntry {
        var range: Range<Int>
        var slice: FoldedTurnWorkSlice
    }

    /// Detects completed response cycles within a `ConversationTurn` whose
    /// pre-reply CoT and intermediate work (thinking blocks, tool/subagent runs,
    /// and transitional commentary) should fold into a quiet Codex-style
    /// disclosure row (`Worked for 7m 2s >`) right above that cycle's final
    /// assistant reply.
    ///
    /// A single user-prompt `ConversationTurn` can contain multiple completed
    /// replies when an async background subagent (`agent_settled` / `agent_message`)
    /// or background task (`background_task_settled`) wakes the agent up after
    /// it already finished replying. Each completed final reply acts as a barrier
    /// and gets its own independent fold slice so an earlier user-facing reply is
    /// never swallowed into a later follow-up's fold.
    private static func extractFoldedTurnWorks(
        from turn: ConversationTurn,
        runsByID: [String: PiSessionRun] = [:],
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode,
        isBusy: Bool
    ) -> [FoldedTurnWorkEntry] {
        guard thinkingDisplayMode == .summary, !turn.segments.isEmpty else {
            return []
        }

        let turnIsActivelyLive = turn.isLive || (turn.isLastTurn && isBusy)
        let segmentRuns: [String?] = turn.segments.map(segmentRunID)

        func isRunSettled(_ runId: String?, at index: Int) -> Bool {
            if let runId, let run = runsByID[runId], run.outcome.isTerminal {
                return true
            }
            if !turnIsActivelyLive {
                return true
            }
            if let runId {
                // If a later segment already belongs to a different durable run, this run settled.
                for later in (index + 1)..<segmentRuns.count {
                    if let laterRun = segmentRuns[later], laterRun != runId {
                        return true
                    }
                }
            }
            return index < turn.segments.count - 1
        }

        var anchorSet = Set<Int>()

        // 1. Collect all explicitly completed user-facing replies in this turn.
        //    While the turn is still live, only already-settled earlier replies
        //    (or replies whose durable run already terminated) may fold.
        for index in turn.segments.indices {
            guard isCompletedFinalAssistantProse(at: index, in: turn.segments) else { continue }
            if !turnIsActivelyLive || isRunSettled(segmentRuns[index], at: index) {
                anchorSet.insert(index)
            }
        }

        // 2. Durable `runId` boundaries: for each distinct settled durable run in
        //    this turn, anchor its final visible assistant prose (provided no
        //    activity group ran later inside that same run) even if the provider
        //    omitted `stopReason` and `phase`.
        var lastAssistantByRun: [String: Int] = [:]
        for (index, segment) in turn.segments.enumerated() {
            guard let runId = segmentRuns[index] else { continue }
            if case .assistantProse(let prose) = segment, hasVisibleAssistantContent(prose) {
                lastAssistantByRun[runId] = index
            }
        }
        for (runId, index) in lastAssistantByRun {
            guard isRunSettled(runId, at: index) else { continue }
            let hasLaterActivityInSameRun = ((index + 1)..<turn.segments.count).contains { later in
                guard segmentRuns[later] == runId else { return false }
                if case .activityGroup = turn.segments[later] { return true }
                return false
            }
            if !hasLaterActivityInSameRun {
                anchorSet.insert(index)
            }
        }

        // 3. When the turn has fully settled, always include the trailing visible
        //    assistant reply even if its provider omitted `runId` / `stopReason` / `phase`
        //    (or emitted only a `commentary` block with no later `final_answer`),
        //    provided no activity group ran after it.
        if !turnIsActivelyLive,
           let lastAssistantIndex = turn.segments.lastIndex(where: { segment in
               if case .assistantProse = segment { return true }
               return false
           }),
           !anchorSet.contains(lastAssistantIndex),
           case .assistantProse(let trailingProse) = turn.segments[lastAssistantIndex],
           hasVisibleAssistantContent(trailingProse) {
            let hasTrailingActivity = turn.segments[(lastAssistantIndex + 1)...].contains { segment in
                if case .activityGroup = segment { return true }
                return false
            }
            if !hasTrailingActivity {
                anchorSet.insert(lastAssistantIndex)
            }
        }

        let anchorIndices = anchorSet.sorted()
        guard !anchorIndices.isEmpty else { return [] }

        var anchorCountByRun: [String: Int] = [:]
        for anchorIndex in anchorIndices {
            if let runId = segmentRuns[anchorIndex] {
                anchorCountByRun[runId, default: 0] += 1
            }
        }

        let isSingleCycle = anchorIndices.count == 1 && !turnIsActivelyLive
        var results: [FoldedTurnWorkEntry] = []
        results.reserveCapacity(anchorIndices.count)

        for (cycleIndex, anchorIndex) in anchorIndices.enumerated() {
            guard anchorIndex > 0,
                  case .assistantProse(let finalProse) = turn.segments[anchorIndex] else {
                continue
            }

            let anchorRunID = segmentRuns[anchorIndex]
            let floorIndex = cycleIndex > 0 ? (anchorIndices[cycleIndex - 1] + 1) : 0
            let nextAnchorIndex = (cycleIndex + 1 < anchorIndices.count)
                ? anchorIndices[cycleIndex + 1]
                : turn.segments.count

            // Never fold a cycle that encountered an error notice or immediately
            // ended with an error note attached to its reply.
            let hasErrorInCycle = turn.segments[floorIndex..<anchorIndex].enumerated().contains { offset, segment in
                let segIndex = floorIndex + offset
                if let anchorRunID, let segRunID = segmentRuns[segIndex], segRunID != anchorRunID {
                    return false
                }
                if case .notice(let item) = segment, item.kind == .error { return true }
                return false
            }
            if hasErrorInCycle { continue }

            var hasImmediateErrorAfterAnchor = false
            for trailingIndex in (anchorIndex + 1)..<nextAnchorIndex {
                if let anchorRunID, let trailingRun = segmentRuns[trailingIndex], trailingRun != anchorRunID {
                    break
                }
                let trailing = turn.segments[trailingIndex]
                switch trailing {
                case .notice(let item) where item.kind == .error:
                    hasImmediateErrorAfterAnchor = true
                case .activityGroup, .assistantProse:
                    break
                default:
                    continue
                }
                if hasImmediateErrorAfterAnchor { break }
                if case .activityGroup = trailing { break }
                if case .assistantProse = trailing { break }
            }
            if hasImmediateErrorAfterAnchor { continue }

            // Walk backward from this cycle's final reply to gather all foldable
            // pre-answer work, stopping before durable `runId` boundaries and
            // barriers that must stay surfaced (errors, compactions, parent steer,
            // visual media, or an earlier completed final reply).
            var foldStart = anchorIndex
            scan: while foldStart > floorIndex {
                let candidateIndex = foldStart - 1
                if let anchorRunID, let candidateRunID = segmentRuns[candidateIndex], candidateRunID != anchorRunID {
                    break scan
                }
                let candidate = turn.segments[candidateIndex]
                switch candidate {
                case .activityGroup(let row):
                    if row.isLiveTurn || row.isLive { break scan }
                    foldStart -= 1
                case .assistantProse(let item):
                    if item.isStreaming
                        || proseHasVisualDeliverable(item)
                        || isCompletedFinalAssistantProse(at: candidateIndex, in: turn.segments) {
                        break scan
                    }
                    foldStart -= 1
                case .notice(let item):
                    if item.kind == .error
                        || item.kind == .compaction
                        || (item.kind == .subagentEvent && item.subagentId == "parent") {
                        break scan
                    }
                    foldStart -= 1
                }
            }

            let range = foldStart..<anchorIndex
            guard !range.isEmpty else { continue }
            let sliceSegments = Array(turn.segments[range])

            var hasActivityGroup = false
            var hasThinking = false
            var meaningfulSegmentCount = 0
            for segment in sliceSegments {
                switch segment {
                case .activityGroup(let row):
                    hasActivityGroup = true
                    meaningfulSegmentCount += 1
                    if !row.thinkingItems.isEmpty {
                        hasThinking = true
                    }
                case .assistantProse(let item):
                    if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        meaningfulSegmentCount += 1
                    }
                case .notice(let item):
                    if item.kind != .turnDuration {
                        meaningfulSegmentCount += 1
                    }
                }
            }
            guard hasActivityGroup else { continue }
            // Keep single non-thinking tool/subagent groups as their compact 1-line row;
            // fold cycles with CoT or multi-round work (e.g. tools + commentary + tools).
            guard hasThinking || meaningfulSegmentCount >= 2 else { continue }

            let durableRunDuration: TimeInterval?
            if let anchorRunID,
               (anchorCountByRun[anchorRunID] ?? 0) == 1,
               let runDuration = runsByID[anchorRunID]?.duration,
               runDuration >= 0.5 {
                durableRunDuration = runDuration
            } else {
                durableRunDuration = nil
            }

            let duration = durableRunDuration ?? resolvedFoldedTurnDuration(
                for: turn,
                sliceSegments: sliceSegments,
                finalProse: finalProse,
                isSingleCycle: isSingleCycle,
                isFirstCycle: cycleIndex == 0
            )
            let groupID = cycleIndex == 0
                ? "turn-work-\(turn.id)"
                : "turn-work-\(turn.id)--\(finalProse.id)"
            let slice = FoldedTurnWorkSlice(
                turnID: turn.id,
                groupID: groupID,
                segments: sliceSegments,
                duration: duration
            )
            results.append(FoldedTurnWorkEntry(range: range, slice: slice))
        }

        return results
    }

    private static func segmentRunID(_ segment: TurnSegment) -> String? {
        switch segment {
        case .activityGroup(let row):
            return row.items.first(where: { $0.runId != nil })?.runId
        case .assistantProse(let item), .notice(let item):
            return item.runId
        }
    }

    private static func hasVisibleAssistantContent(_ item: TranscriptItem) -> Bool {
        !item.isStreaming
            && (!item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !item.images.isEmpty)
    }

    /// Identifies assistant prose that represents a completed user-facing reply
    /// rather than mid-turn commentary before tool calls:
    /// 1. Prose sharing a `PiMessage` with tool calls is always pre-tool commentary.
    /// 2. Explicit OpenAI Responses API `phase` (`final_answer` vs `commentary`)
    ///    takes precedence when present.
    /// 3. Universal provider `stopReason` (`stop`/`end_turn`/`length` vs `toolUse`).
    /// 4. Legacy/synthetic fallback (no `phase` and no `stopReason`): treat prose
    ///    as a completed reply when immediately followed by an async wake-up
    ///    (`agent_settled`/`agent_message` or `background_task_settled`).
    private static func isCompletedFinalAssistantProse(
        at index: Int,
        in segments: [TurnSegment]
    ) -> Bool {
        guard case .assistantProse(let item) = segments[index],
              hasVisibleAssistantContent(item) else {
            return false
        }
        if item.hasSiblingToolCall {
            return false
        }
        if let phase = item.messagePhase {
            return phase == .finalAnswer
        }
        if let rawStop = item.stopReason?.trimmingCharacters(in: .whitespacesAndNewlines),
           !rawStop.isEmpty {
            switch rawStop.lowercased() {
            case "stop", "end_turn", "end", "stop_sequence", "length", "max_tokens":
                return true
            case "tooluse", "tool_use", "tool_calls", "function_call":
                return false
            default:
                return false
            }
        }
        if index + 1 < segments.count, isAsyncWakeUpSegment(segments[index + 1]) {
            return true
        }
        return false
    }

    private static func isAsyncWakeUpSegment(_ segment: TurnSegment) -> Bool {
        switch segment {
        case .activityGroup(let row):
            guard let firstNonThinking = row.items.first(where: { $0.kind != .thinking }) else {
                return false
            }
            return firstNonThinking.kind == .subagentEvent && firstNonThinking.subagentId != "parent"
        case .notice(let item):
            return parseBackgroundTaskNotice(from: item) != nil
        case .assistantProse:
            return false
        }
    }

    private static func proseHasVisualDeliverable(_ item: TranscriptItem) -> Bool {
        if !item.images.isEmpty { return true }
        let text = item.text
        guard text.contains("```") || text.contains("~~~") else { return false }
        let visualLangs: Set<String> = [
            "visual", "preview", "html-preview", "pie-visual", "widget", "html", "htm", "svg"
        ]
        for rawLine in text.split(omittingEmptySubsequences: true, whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            let fenceLen: Int
            if trimmed.hasPrefix("```") {
                fenceLen = trimmed.prefix(while: { $0 == "`" }).count
            } else if trimmed.hasPrefix("~~~") {
                fenceLen = trimmed.prefix(while: { $0 == "~" }).count
            } else {
                continue
            }
            let rest = trimmed.dropFirst(fenceLen).trimmingCharacters(in: .whitespaces)
            if let token = rest.split(whereSeparator: \.isWhitespace).first,
               visualLangs.contains(token.lowercased()) {
                return true
            }
        }
        return false
    }

    private static func resolvedFoldedTurnDuration(
        for turn: ConversationTurn,
        sliceSegments: [TurnSegment],
        finalProse: TranscriptItem,
        isSingleCycle: Bool,
        isFirstCycle: Bool
    ) -> TimeInterval? {
        if isSingleCycle, let summaryDuration = turn.summary?.duration, summaryDuration >= 0.8 {
            return summaryDuration
        }
        var timestamps: [Date] = []
        for segment in sliceSegments {
            switch segment {
            case .activityGroup(let row):
                for item in row.items {
                    if let d = item.toolStartedAt { timestamps.append(d) }
                    if let d = item.toolEndedAt { timestamps.append(d) }
                    if let d = item.timestamp { timestamps.append(d) }
                }
            case .assistantProse(let item), .notice(let item):
                if let d = item.timestamp { timestamps.append(d) }
            }
        }
        if let end = finalProse.timestamp {
            timestamps.append(end)
        }
        if let minDate = timestamps.min(), let maxDate = timestamps.max(), maxDate > minDate {
            let delta = maxDate.timeIntervalSince(minDate)
            if delta >= 0.5 {
                return delta
            }
        }
        if isFirstCycle,
           let promptDate = turn.prompt?.timestamp,
           let endDate = finalProse.timestamp ?? timestamps.max(),
           endDate > promptDate {
            let delta = endDate.timeIntervalSince(promptDate)
            if delta >= 0.5 && delta < 86_400 {
                return delta
            }
        }
        if isSingleCycle, let summaryDuration = turn.summary?.duration, summaryDuration >= 0.5 {
            return summaryDuration
        }
        return nil
    }

    private static func buildFoldedTurnWorkRow(
        slice: FoldedTurnWorkSlice,
        subagents: [String: SubagentSessionSummary],
        localeID: String,
        subagentsFingerprint: Int,
        bottomGap: Double,
        rowCache: TranscriptWebRowCache? = nil,
        deferCollapsedDetails: Bool = false,
        deferStepDetails: Bool = false,
        hydratedStepIDs: Set<String> = []
    ) -> TranscriptWebRow? {
        var allProcessItems: [TranscriptItem] = []
        var hasCommentary = false
        var hasNonDurationNotice = false
        var failedCount = 0
        var allFileChanges: [FileChange] = []
        var targets: [String] = [slice.groupID, slice.turnID]

        for segment in slice.segments {
            switch segment {
            case .activityGroup(let row):
                targets.append(row.id)
                for item in row.items {
                    targets.append(item.id)
                }
                let rowSteps = row.steps(includingThinking: true)
                allProcessItems.append(contentsOf: rowSteps)
                failedCount += row.failedStepCount
                allFileChanges.append(contentsOf: row.visibleSteps.flatMap(\.fileChanges).filter { $0.kind != .read })
            case .assistantProse(let item):
                targets.append(item.id)
                if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hasCommentary = true
                }
            case .notice(let item):
                targets.append(item.id)
                if item.kind != .turnDuration,
                   !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hasNonDurationNotice = true
                }
            }
        }

        guard !allProcessItems.isEmpty || hasCommentary || hasNonDurationNotice else { return nil }

        let isThinkingOnly = !allProcessItems.isEmpty
            && allProcessItems.allSatisfy { $0.kind == .thinking }
            && !hasCommentary
            && !hasNonDurationNotice

        var actionCount = 0
        for item in allProcessItems where item.kind != .thinking {
            if !item.nestedCalls.isEmpty {
                actionCount += item.nestedCalls.count
            } else {
                actionCount += 1
            }
        }
        if hasCommentary {
            actionCount += slice.segments.reduce(0) { count, seg in
                if case .assistantProse(let item) = seg,
                   !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return count + 1
                }
                return count
            }
        }

        let title = ProcessFocusNarrator.turnFoldSummaryTitle(
            isThinkingOnly: isThinkingOnly,
            duration: slice.duration,
            actionCount: actionCount
        )

        let mergedChanges = TranscriptItem.deduplicatedFileChanges(allFileChanges)
        let additions = mergedChanges.reduce(0) { $0 + ($1.additions ?? 0) }
        let deletions = mergedChanges.reduce(0) { $0 + ($1.deletions ?? 0) }
        let hasDiffStats = additions > 0 || deletions > 0

        if deferCollapsedDetails {
            let (diffAction, diffPaths) = resolveDeferredGroupDiff(steps: allProcessItems)
            return TranscriptWebRow(
                id: slice.groupID,
                kind: "activityGroup",
                scrollTargets: targets,
                bottomGap: bottomGap,
                activityGroup: WebActivityGroupPayload(
                    groupId: slice.groupID,
                    title: title,
                    subtitle: nil,
                    icon: isThinkingOnly ? "bulb" : "sparkles",
                    isActive: false,
                    isThinkingOnly: isThinkingOnly,
                    liveStartMs: nil,
                    settledDurationText: nil,
                    liveThinkingPreviewBlocks: [],
                    additions: hasDiffStats ? additions : nil,
                    deletions: hasDiffStats ? deletions : nil,
                    failedCount: failedCount,
                    defaultExpanded: false,
                    singleAction: nil,
                    steps: [],
                    stepsDeferred: true,
                    hasExpandableBody: true,
                    isDirectStyle: false,
                    deferredDiffAction: diffAction,
                    deferredDiffPaths: diffPaths.isEmpty ? nil : diffPaths,
                    headerStyle: "turnSummary"
                )
            )
        }

        let usesSubGroups = slice.segments.count > 1
        var serializedSteps: [WebActivityStep] = []
        serializedSteps.reserveCapacity(usesSubGroups ? slice.segments.count : (allProcessItems.count + 4))
        for segment in slice.segments {
            switch segment {
            case .activityGroup(let row):
                if usesSubGroups {
                    let deferSubGroupChildren = deferStepDetails && !hydratedStepIDs.contains(row.id)
                    if let subGroup = serializeSubGroupStep(
                        row,
                        subagents: subagents,
                        localeID: localeID,
                        subagentsFingerprint: subagentsFingerprint,
                        rowCache: rowCache,
                        deferChildren: deferSubGroupChildren,
                        deferChildDetails: deferStepDetails,
                        hydratedStepIDs: hydratedStepIDs
                    ) {
                        serializedSteps.append(subGroup)
                    }
                } else {
                    let items = row.steps(includingThinking: true)
                    // A single-thinking turnSummary renders its thinking blocks directly
                    // on expand (`groupHasDirectThinkingDetail`), so keep it hydrated.
                    let directSingleThinking = items.count == 1 && items[0].kind == .thinking
                    for item in items {
                        let useShallow = deferStepDetails
                            && !directSingleThinking
                            && !hydratedStepIDs.contains(item.id)
                        let step: WebActivityStep
                        if let rowCache {
                            step = rowCache.step(
                                for: item,
                                localeID: localeID,
                                subagentsFingerprint: subagentsFingerprint,
                                shallow: useShallow
                            ) {
                                useShallow
                                    ? serializeShallowActivityStep(item, subagents: subagents)
                                    : serializeActivityStep(item, subagents: subagents)
                            }
                        } else {
                            step = useShallow
                                ? serializeShallowActivityStep(item, subagents: subagents)
                                : serializeActivityStep(item, subagents: subagents)
                        }
                        serializedSteps.append(step)
                    }
                }
            case .assistantProse(let item):
                if !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    let step: WebActivityStep
                    if let rowCache {
                        step = rowCache.step(for: item, localeID: localeID, subagentsFingerprint: subagentsFingerprint) {
                            serializeCommentaryStep(item)
                        }
                    } else {
                        step = serializeCommentaryStep(item)
                    }
                    serializedSteps.append(step)
                }
            case .notice(let item):
                if let step = serializeFoldedNoticeStep(item) {
                    serializedSteps.append(step)
                }
            }
        }
        guard !serializedSteps.isEmpty else { return nil }

        return TranscriptWebRow(
            id: slice.groupID,
            kind: "activityGroup",
            scrollTargets: targets,
            bottomGap: bottomGap,
            activityGroup: WebActivityGroupPayload(
                groupId: slice.groupID,
                title: title,
                subtitle: nil,
                icon: isThinkingOnly ? "bulb" : "sparkles",
                isActive: false,
                isThinkingOnly: isThinkingOnly,
                liveStartMs: nil,
                settledDurationText: nil,
                liveThinkingPreviewBlocks: [],
                additions: hasDiffStats ? additions : nil,
                deletions: hasDiffStats ? deletions : nil,
                failedCount: failedCount,
                defaultExpanded: false,
                singleAction: nil,
                steps: serializedSteps,
                headerStyle: "turnSummary"
            )
        )
    }

    private static func serializeSubGroupStep(
        _ row: TranscriptRow,
        subagents: [String: SubagentSessionSummary],
        localeID: String,
        subagentsFingerprint: Int,
        rowCache: TranscriptWebRowCache?,
        deferChildren: Bool = false,
        deferChildDetails: Bool = false,
        hydratedStepIDs: Set<String> = []
    ) -> WebActivityStep? {
        let items = row.steps(includingThinking: true)
        guard !items.isEmpty else { return nil }

        let summary = ProcessFocusNarrator.compactSubGroupSummary(
            for: row,
            includingThinking: true,
            subagentsByID: subagents
        )
        let directSubagentID: String?
        if items.count == 1, let only = items.first, only.kind != .thinking {
            directSubagentID = openableSubagentID(for: only, subagents: subagents)
        } else {
            directSubagentID = nil
        }

        let status: String = row.failedStepCount > 0 ? "failure" : "success"
        if deferChildren && directSubagentID == nil {
            return WebActivityStep(
                id: row.id,
                kind: "subGroup",
                icon: summary.icon,
                fileIcon: nil,
                label: summary.title,
                summary: nil,
                directoryHint: nil,
                metaBadge: nil,
                isCommand: false,
                status: status,
                durationText: nil,
                additions: nil,
                deletions: nil,
                isStreaming: false,
                thinkingBlocks: [],
                images: [],
                subagentId: nil,
                opensToolDiff: false,
                diffPaths: [],
                filePath: nil,
                startLine: nil,
                nestedCalls: [],
                nestedOmitted: 0,
                codemode: nil,
                toolDetail: nil,
                subSteps: nil,
                detailDeferred: true,
                hasExpandableBody: true
            )
        }

        // A single-thinking subGroup renders its thinking blocks directly on expand.
        let directSingleThinking = items.count == 1 && items[0].kind == .thinking
        let children: [WebActivityStep] = items.map { item in
            let useShallow = deferChildDetails
                && !directSingleThinking
                && !hydratedStepIDs.contains(item.id)
            if let rowCache {
                return rowCache.step(
                    for: item,
                    localeID: localeID,
                    subagentsFingerprint: subagentsFingerprint,
                    shallow: useShallow
                ) {
                    useShallow
                        ? serializeShallowActivityStep(item, subagents: subagents)
                        : serializeActivityStep(item, subagents: subagents)
                }
            }
            return useShallow
                ? serializeShallowActivityStep(item, subagents: subagents)
                : serializeActivityStep(item, subagents: subagents)
        }

        return WebActivityStep(
            id: row.id,
            kind: "subGroup",
            icon: summary.icon,
            fileIcon: nil,
            label: summary.title,
            summary: nil,
            directoryHint: nil,
            metaBadge: nil,
            isCommand: false,
            status: status,
            durationText: nil,
            additions: nil,
            deletions: nil,
            isStreaming: false,
            thinkingBlocks: [],
            images: [],
            subagentId: directSubagentID,
            opensToolDiff: false,
            diffPaths: [],
            filePath: nil,
            startLine: nil,
            nestedCalls: [],
            nestedOmitted: 0,
            codemode: nil,
            toolDetail: nil,
            subSteps: directSubagentID == nil ? children : nil
        )
    }

    private static func serializeCommentaryStep(_ item: TranscriptItem) -> WebActivityStep {
        WebActivityStep(
            id: item.id,
            kind: "commentary",
            icon: "message-01",
            fileIcon: nil,
            label: "",
            summary: nil,
            directoryHint: nil,
            metaBadge: nil,
            isCommand: false,
            status: "success",
            durationText: nil,
            additions: nil,
            deletions: nil,
            isStreaming: false,
            thinkingBlocks: makeMarkdownBlocks(item.text, isStreaming: false),
            images: [],
            subagentId: nil,
            opensToolDiff: false,
            diffPaths: [],
            filePath: nil,
            startLine: nil,
            nestedCalls: [],
            nestedOmitted: 0,
            codemode: nil,
            toolDetail: nil
        )
    }

    private static func serializeFoldedNoticeStep(_ item: TranscriptItem) -> WebActivityStep? {
        if item.kind == .turnDuration { return nil }
        if let bg = parseBackgroundTaskNotice(from: item) {
            let status: String
            switch bg.status {
            case "failed", "timed_out": status = "failure"
            case "interrupted": status = "cancelled"
            default: status = "success"
            }
            var detailSections: [String] = []
            if !bg.command.isEmpty {
                detailSections.append("\(bg.subjectLabel): \(bg.command)")
            }
            if let path = bg.outputPath, !path.isEmpty {
                detailSections.append("\(L10n.string("Log file")): \(path)")
            }
            if !bg.remainingRunning.isEmpty {
                detailSections.append("\(L10n.string("Still running")): \(bg.remainingRunning.joined(separator: ", "))")
            }
            let outputBody = bg.previewTail?.trimmingCharacters(in: .newlines)
            let toolDetail: WebToolDetailPayload? = (!detailSections.isEmpty || (outputBody?.isEmpty == false))
                ? WebToolDetailPayload(
                    kind: "generic",
                    command: nil,
                    language: nil,
                    code: nil,
                    arguments: detailSections.isEmpty ? nil : detailSections.joined(separator: "\n"),
                    output: outputBody,
                    details: nil,
                    isError: status == "failure",
                    isTruncated: false,
                    filePath: nil,
                    startLine: nil,
                    lineCountLabel: nil
                )
                : nil
            return WebActivityStep(
                id: item.id,
                kind: "tool",
                icon: bg.kind == "codemode" ? "code" : "terminal",
                fileIcon: nil,
                label: "\(bg.taskId) · \(bg.statusLabel)",
                summary: bg.commandPreview.isEmpty ? nil : bg.commandPreview,
                directoryHint: nil,
                metaBadge: nil,
                isCommand: bg.kind != "codemode",
                status: status,
                durationText: bg.elapsedText,
                additions: nil,
                deletions: nil,
                isStreaming: false,
                thinkingBlocks: [],
                images: [],
                subagentId: nil,
                opensToolDiff: false,
                diffPaths: [],
                filePath: nil,
                startLine: nil,
                nestedCalls: [],
                nestedOmitted: 0,
                codemode: nil,
                toolDetail: toolDetail
            )
        }
        let trimmed = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return WebActivityStep(
            id: item.id,
            kind: "tool",
            icon: item.kind == .retry ? "refresh" : "alert-01",
            fileIcon: nil,
            label: item.badge ?? (item.kind == .retry ? L10n.string("Retry") : L10n.string("System notice")),
            summary: trimmed.oneLinePreview(limit: 110),
            directoryHint: nil,
            metaBadge: nil,
            isCommand: false,
            status: "success",
            durationText: nil,
            additions: nil,
            deletions: nil,
            isStreaming: false,
            thinkingBlocks: [],
            images: [],
            subagentId: nil,
            opensToolDiff: false,
            diffPaths: [],
            filePath: nil,
            startLine: nil,
            nestedCalls: [],
            nestedOmitted: 0,
            codemode: nil,
            toolDetail: nil
        )
    }

    private static func buildActivityGroupRow(
        turnID: String,
        row: TranscriptRow,
        thinkingDisplayMode: PreferencesStore.ThinkingDisplayMode,
        subagents: [String: SubagentSessionSummary],
        localeID: String,
        subagentsFingerprint: Int,
        bottomGap: Double,
        rowCache: TranscriptWebRowCache? = nil,
        deferCollapsedDetails: Bool = false,
        deferStepDetails: Bool = false,
        hydratedStepIDs: Set<String> = []
    ) -> TranscriptWebRow? {
        let includesThinking = thinkingDisplayMode != .hidden
        let steps = row.steps(includingThinking: includesThinking)
        guard !steps.isEmpty else { return nil }

        let focus = ProcessFocusNarrator.summarize(
            row: row,
            includingThinking: includesThinking,
            subagentsByID: subagents
        )

        // Only single-step subagent groups navigate directly to a read-only subagent tab;
        // every regular tool and codemode step unfolds its details inline in the conversation.
        let singleAction: WebSingleStepAction?
        if !row.isThinkingOnly, steps.count == 1, let only = steps.first,
           only.kind != .thinking,
           let subID = openableSubagentID(for: only, subagents: subagents) {
            singleAction = WebSingleStepAction(
                itemId: only.id,
                subagentId: subID,
                opensToolDiff: false,
                filePath: nil
            )
        } else {
            singleAction = nil
        }

        let diffStats = row.aggregatedDiffStats
        let settledDurationText: String?
        if !focus.isActive, let dur = focus.settledDuration, dur >= 0.8 {
            settledDurationText = ProcessFocusNarrator.compactDuration(dur)
        } else {
            settledDurationText = nil
        }

        var targets = [row.id, turnID]
        for item in row.items {
            targets.append(item.id)
        }

        let defaultExpanded = thinkingDisplayMode == .expanded && !row.thinkingItems.isEmpty
        let shouldDeferSteps = deferCollapsedDetails
            && !focus.isActive
            && !defaultExpanded
            && singleAction == nil

        if shouldDeferSteps {
            let directStyle = isDirectSubtitleStyle(steps: steps, subagents: subagents)
            let expandable = hasDeferredExpandableBody(steps: steps)
            let (diffAction, diffPaths) = resolveDeferredGroupDiff(steps: steps)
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
                    isActive: false,
                    isThinkingOnly: row.isThinkingOnly,
                    liveStartMs: nil,
                    settledDurationText: settledDurationText,
                    liveThinkingPreviewBlocks: [],
                    additions: diffStats?.additions,
                    deletions: diffStats?.deletions,
                    failedCount: row.failedStepCount,
                    defaultExpanded: false,
                    singleAction: nil,
                    steps: [],
                    stepsDeferred: true,
                    hasExpandableBody: expandable,
                    isDirectStyle: directStyle,
                    deferredDiffAction: diffAction,
                    deferredDiffPaths: diffPaths.isEmpty ? nil : diffPaths
                )
            )
        }

        let allowShallowSteps = deferStepDetails
            && !focus.isActive
            && !defaultExpanded
            && steps.count > 1
        let serializedSteps: [WebActivityStep] = steps.map { item in
            let useShallow = allowShallowSteps
                && !hydratedStepIDs.contains(item.id)
                && !(thinkingDisplayMode == .expanded && item.kind == .thinking)
            if let rowCache {
                return rowCache.step(
                    for: item,
                    localeID: localeID,
                    subagentsFingerprint: subagentsFingerprint,
                    shallow: useShallow
                ) {
                    useShallow
                        ? serializeShallowActivityStep(item, subagents: subagents)
                        : serializeActivityStep(item, subagents: subagents)
                }
            }
            return useShallow
                ? serializeShallowActivityStep(item, subagents: subagents)
                : serializeActivityStep(item, subagents: subagents)
        }

        // Reuse the already-built `thinkingBlocks` from the serialized streaming
        // thinking step instead of running `makeMarkdownBlocks` a second time!
        var liveThinkingPreviewBlocks: [WebMarkdownBlock] = []
        if includesThinking,
           thinkingDisplayMode == .summary,
           row.isLiveTurn,
           row.activeToolStep == nil,
           let streamingThought = row.streamingThinkingItem {
            let trimmedCount = streamingThought.text.utf8.count
            let cleanedHeading = focus.title.trimmingCharacters(in: CharacterSet(charactersIn: "… "))
            if trimmedCount > cleanedHeading.utf8.count + 24 {
                if let matched = serializedSteps.first(where: { $0.id == streamingThought.id }),
                   !matched.thinkingBlocks.isEmpty {
                    liveThinkingPreviewBlocks = matched.thinkingBlocks
                } else {
                    liveThinkingPreviewBlocks = makeMarkdownBlocks(streamingThought.text, isStreaming: true)
                }
            }
        }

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

    private static func openableSubagentID(
        for item: TranscriptItem,
        subagents: [String: SubagentSessionSummary]
    ) -> String? {
        guard let subID = SubagentSessionParser.agentID(forToolItem: item) else { return nil }
        if item.toolStatus == .failure && subagents[subID] == nil {
            return nil
        }
        return subID
    }

    private static func isDirectSubtitleStyle(
        steps: [TranscriptItem],
        subagents: [String: SubagentSessionSummary]
    ) -> Bool {
        guard steps.count == 1, let only = steps.first, only.kind != .thinking else { return false }
        if openableSubagentID(for: only, subagents: subagents) != nil { return false }
        if CodemodeNestedParser.isProgramTool(only.toolName) {
            let run = only.nestedRun
            return (run?.calls.isEmpty ?? true) && (run?.omitted ?? 0) == 0
        }
        return true
    }

    private static func hasDeferredExpandableBody(steps: [TranscriptItem]) -> Bool {
        guard !steps.isEmpty else { return false }
        if steps.count > 1 { return true }
        let only = steps[0]
        if only.kind == .thinking {
            return !only.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        if !only.images.isEmpty { return true }
        if CodemodeNestedParser.isProgramTool(only.toolName) {
            if only.scriptCode != nil { return true }
            if let run = only.nestedRun, !run.calls.isEmpty || run.omitted > 0 { return true }
            return only.toolOutput?.isEmpty == false
        }
        if only.commandText != nil || only.toolOutput?.isEmpty == false || !only.editBlocks.isEmpty {
            return true
        }
        if only.toolArguments != nil { return true }
        if let details = only.toolDetails, !details.isNull { return true }
        return only.toolStatus == .failure || only.toolStatus == .cancelled
    }

    private static func resolveDeferredGroupDiff(
        steps: [TranscriptItem]
    ) -> (action: WebGroupDiffAction?, paths: [String]) {
        var allPaths: [String] = []
        var seenAll = Set<String>()
        var stepActions: [WebGroupDiffAction] = []

        for item in steps where item.kind != .thinking {
            let subID = SubagentSessionParser.agentID(forToolItem: item)
            let isProgram = CodemodeNestedParser.isProgramTool(item.toolName)
            let isCodemode = isProgram && (
                !item.nestedCalls.isEmpty
                || item.scriptCode != nil
                || item.toolOutput?.isEmpty == false
            )
            let stepOpensToolDiff = subID == nil && !isCodemode && SessionWriteDiffBuilder.isFileWriteTool(item.toolName)

            var stepPaths: [String] = []
            var seenStep = Set<String>()
            for change in item.fileChanges where change.kind != .read && !change.path.isEmpty {
                if seenStep.insert(change.path).inserted { stepPaths.append(change.path) }
                if seenAll.insert(change.path).inserted { allPaths.append(change.path) }
            }
            if isCodemode {
                let run = item.nestedRun
                let writeCalls = (run?.calls ?? []).filter { SessionWriteDiffBuilder.isFileWriteTool($0.name) }
                for call in writeCalls {
                    if let path = call.filePath, !path.isEmpty {
                        if seenStep.insert(path).inserted { stepPaths.append(path) }
                        if seenAll.insert(path).inserted { allPaths.append(path) }
                    }
                }
                if writeCalls.count == 1 && stepPaths.count <= 1 && (run?.omitted ?? 0) == 0 {
                    stepActions.append(WebGroupDiffAction(kind: "toolDiff", itemId: item.id, nestedId: writeCalls[0].id))
                } else if !stepPaths.isEmpty {
                    stepActions.append(WebGroupDiffAction(kind: "groupReview", itemId: nil, nestedId: nil))
                } else if let first = writeCalls.first {
                    stepActions.append(WebGroupDiffAction(kind: "toolDiff", itemId: item.id, nestedId: first.id))
                }
            } else if stepOpensToolDiff {
                if let path = item.toolFilePath, !path.isEmpty {
                    if seenStep.insert(path).inserted { stepPaths.append(path) }
                    if seenAll.insert(path).inserted { allPaths.append(path) }
                }
                stepActions.append(WebGroupDiffAction(kind: "toolDiff", itemId: item.id, nestedId: nil))
            }
        }

        if steps.count == 1 {
            return (stepActions.first, allPaths)
        }
        if stepActions.count == 1 && stepActions[0].kind == "toolDiff" {
            return (stepActions[0], allPaths)
        }
        if !allPaths.isEmpty {
            return (WebGroupDiffAction(kind: "groupReview", itemId: nil, nestedId: nil), allPaths)
        }
        return (stepActions.first, allPaths)
    }

    /// Lightweight step skeleton used during Stage 1 group expansion so opening a
    /// folded turn/group never serializes heavy diffs, tool outputs, codemode
    /// scripts, or collapsed thinking markdown until the user opens that step.
    private static func serializeShallowActivityStep(
        _ item: TranscriptItem,
        subagents: [String: SubagentSessionSummary]
    ) -> WebActivityStep {
        if item.kind == .thinking {
            let preview = item.thinkingPreview(limit: 110)
            let expandable = !item.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            return WebActivityStep(
                id: item.id,
                kind: "thinking",
                icon: "bulb",
                fileIcon: nil,
                label: L10n.string("Thinking"),
                summary: preview.isEmpty ? nil : preview,
                directoryHint: nil,
                metaBadge: nil,
                isCommand: false,
                status: item.isStreaming ? "running" : "success",
                durationText: nil,
                additions: nil,
                deletions: nil,
                isStreaming: item.isStreaming,
                thinkingBlocks: [],
                images: [],
                subagentId: nil,
                opensToolDiff: false,
                diffPaths: [],
                filePath: nil,
                startLine: nil,
                nestedCalls: [],
                nestedOmitted: 0,
                codemode: nil,
                toolDetail: nil,
                detailDeferred: expandable ? true : nil,
                hasExpandableBody: expandable
            )
        }

        let family = QuietFamily.of(item)
        let subID = openableSubagentID(for: item, subagents: subagents)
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

        let isProgramTool = CodemodeNestedParser.isProgramTool(item.toolName)
        let isCodemode = isProgramTool && (
            !item.nestedCalls.isEmpty
            || item.scriptCode != nil
            || item.toolOutput?.isEmpty == false
            || item.toolStatus == .running
            || item.isStreaming
        )

        let durationText: String?
        if let dur = item.duration, item.toolStatus.isTerminal, dur >= 0.01 {
            durationText = Format.duration(dur)
        } else {
            durationText = nil
        }

        let fileIcon: String?
        if let path = item.toolFilePath, !path.isEmpty, family == .read || family == .edit {
            fileIcon = FileIconResolver.iconName(for: path)
        } else {
            fileIcon = nil
        }

        let stepOpensToolDiff = subID == nil && !isCodemode && SessionWriteDiffBuilder.isFileWriteTool(item.toolName)
        var stepDiffPaths: [String] = []
        var seenDiffPaths = Set<String>()
        for change in changes where !change.path.isEmpty {
            if seenDiffPaths.insert(change.path).inserted {
                stepDiffPaths.append(change.path)
            }
        }
        var deferredDiffAction: WebGroupDiffAction? = nil
        if isCodemode {
            let run = item.nestedRun
            let writeCalls = (run?.calls ?? []).filter { SessionWriteDiffBuilder.isFileWriteTool($0.name) }
            for call in writeCalls {
                if let path = call.filePath, !path.isEmpty, seenDiffPaths.insert(path).inserted {
                    stepDiffPaths.append(path)
                }
            }
            if writeCalls.count == 1 && stepDiffPaths.count <= 1 && (run?.omitted ?? 0) == 0 {
                deferredDiffAction = WebGroupDiffAction(kind: "toolDiff", itemId: item.id, nestedId: writeCalls[0].id)
            } else if !stepDiffPaths.isEmpty {
                deferredDiffAction = WebGroupDiffAction(kind: "stepReview", itemId: nil, nestedId: nil)
            } else if let first = writeCalls.first {
                deferredDiffAction = WebGroupDiffAction(kind: "toolDiff", itemId: item.id, nestedId: first.id)
            }
        } else if stepOpensToolDiff, let path = item.toolFilePath, !path.isEmpty,
                  seenDiffPaths.insert(path).inserted {
            stepDiffPaths.append(path)
        }

        let stepIsCommand = family == .command || item.commandText != nil
        let stepOpenablePath = openableFilePath(for: item, allowRead: family == .read || stepOpensToolDiff)
        let stepStartLine = startLine(for: item.toolArguments)
        let stepDirectoryHint = (family == .read || family == .edit) ? compactDirectoryHint(for: item.toolFilePath) : nil
        let stepMetaBadge = standaloneMetaBadge(for: item, family: family)
        let expandable = subID == nil && hasDeferredExpandableBody(steps: [item])

        return WebActivityStep(
            id: item.id,
            kind: isCodemode ? "codemode" : "tool",
            icon: QuietFamily.stepIcon(for: item),
            fileIcon: fileIcon,
            label: QuietFamily.stepLabel(for: item),
            summary: summary,
            directoryHint: stepDirectoryHint,
            metaBadge: stepMetaBadge,
            isCommand: stepIsCommand,
            status: statusString,
            durationText: durationText,
            additions: hasDiff ? additions : nil,
            deletions: hasDiff ? deletions : nil,
            isStreaming: item.isStreaming,
            thinkingBlocks: [],
            images: [],
            subagentId: subID,
            opensToolDiff: stepOpensToolDiff,
            diffPaths: stepDiffPaths,
            filePath: stepOpenablePath,
            startLine: stepStartLine,
            nestedCalls: [],
            nestedOmitted: 0,
            codemode: nil,
            toolDetail: nil,
            detailDeferred: expandable ? true : nil,
            hasExpandableBody: expandable,
            deferredDiffAction: deferredDiffAction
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
                fileIcon: nil,
                label: L10n.string("Thinking"),
                summary: preview.isEmpty ? nil : preview,
                directoryHint: nil,
                metaBadge: nil,
                isCommand: false,
                status: item.isStreaming ? "running" : "success",
                durationText: nil,
                additions: nil,
                deletions: nil,
                isStreaming: item.isStreaming,
                thinkingBlocks: makeMarkdownBlocks(item.text, isStreaming: item.isStreaming),
                images: [],
                subagentId: nil,
                opensToolDiff: false,
                diffPaths: [],
                filePath: nil,
                startLine: nil,
                nestedCalls: [],
                nestedOmitted: 0,
                codemode: nil,
                toolDetail: nil
            )
        }

        let family = QuietFamily.of(item)
        let subID = openableSubagentID(for: item, subagents: subagents)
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

        let isProgramTool = CodemodeNestedParser.isProgramTool(item.toolName)
        let parsedCodemodeOutput = isProgramTool
            ? CodemodeOutputParser.parse(rawOutput: item.toolOutput, details: item.toolDetails)
            : nil

        let durationText: String?
        if let dur = item.duration, item.toolStatus.isTerminal, dur >= 0.01 {
            durationText = Format.duration(dur)
        } else if isProgramTool, item.toolStatus.isTerminal,
                  let wall = parsedCodemodeOutput?.wallTimeSeconds, wall >= 0.01 {
            durationText = Format.duration(wall)
        } else {
            durationText = nil
        }

        let isCodemode = isProgramTool && (
            !item.nestedCalls.isEmpty
            || item.scriptCode != nil
            || parsedCodemodeOutput?.hasVisibleContent == true
            || item.toolStatus == .running
            || item.isStreaming
        )

        let nestedCalls: [WebNestedCall]
        let nestedOmitted: Int
        let codemodePayload: WebCodemodePayload?
        if isCodemode {
            let run = item.nestedRun
            let calls = run?.calls ?? []
            nestedCalls = calls.map { call in
                let change = call.fileChange
                let callAdds = (change?.additions ?? 0) > 0 ? change?.additions : nil
                let callDels = (change?.deletions ?? 0) > 0 ? change?.deletions : nil
                let callDur: String? = if let ms = call.durationMs, ms >= 1 {
                    Format.duration(ms / 1000.0)
                } else {
                    nil
                }
                let callCost: String? = call.cost.map { Format.cost($0) }
                let callFileIcon = call.filePath.flatMap { $0.isEmpty ? nil : FileIconResolver.iconName(for: $0) }
                let callOpensToolDiff = SessionWriteDiffBuilder.isFileWriteTool(call.name)
                let canOpenFile = (callOpensToolDiff || call.isFileReadTool) && change?.kind != .deleted
                let callOpenablePath = canOpenFile ? call.filePath : nil
                let callDiffText: String? = callOpensToolDiff
                    ? (SessionWriteDiffBuilder.toolDiff(for: item, nestedCallId: call.id)?.diffText ?? call.diff)
                    : call.diff
                let metaBadge: String?
                if let tech = call.technicalMetaBadge {
                    metaBadge = tech
                } else if let editCount = call.editBlockCount {
                    metaBadge = L10n.string("\(editCount) hunks")
                } else {
                    metaBadge = nil
                }
                return WebNestedCall(
                    id: call.id,
                    parentItemId: item.id,
                    name: call.name,
                    icon: QuietFamily.stepIcon(forToolName: call.name),
                    fileIcon: callFileIcon,
                    label: QuietFamily.stepLabel(forToolName: call.name),
                    target: call.primaryTarget,
                    directoryHint: call.secondaryPathHint,
                    metaBadge: metaBadge,
                    status: call.status.rawValue,
                    additions: callAdds,
                    deletions: callDels,
                    durationText: callDur,
                    costText: callCost,
                    error: call.error.map { cappedPreview($0, limit: 1200) },
                    outputPreview: call.output.map { cappedPreview($0, limit: 2400) },
                    diffPreview: callDiffText.map { cappedPreview($0, limit: 4000) },
                    isCommand: call.isCommandTool,
                    opensToolDiff: callOpensToolDiff,
                    filePath: callOpenablePath,
                    startLine: canOpenFile ? call.startLine : nil
                )
            }
            nestedOmitted = run?.omitted ?? 0

            let rawCode = item.scriptCode?.trimmingCharacters(in: .newlines)
            let codeLineCount = rawCode.map { TranscriptItem.lineCount($0) } ?? 0
            let codeCap = 16_000
            let codeTruncated = (rawCode?.count ?? 0) > codeCap
            let displayCode = rawCode.map { cappedPreview($0, limit: codeCap) }

            let totalCalls = run?.totalCount ?? 0
            let callsLabel: String? = totalCalls > 0
                ? (totalCalls == 1 ? L10n.string("1 call") : L10n.string("\(totalCalls) calls"))
                : nil
            let runningCalls = calls.filter { $0.status == .running }.count
            let failedCalls = calls.filter { $0.status == .error }.count

            let outLineCount = parsedCodemodeOutput?.totalLineCount ?? 0
            let outLinesLabel: String? = outLineCount > 0 ? Format.lineCount(outLineCount) : nil
            let outputCap = 12_000
            let isTruncated = (parsedCodemodeOutput?.isTruncated ?? false)
                || ((parsedCodemodeOutput?.body?.count ?? 0) > outputCap)
                || ((parsedCodemodeOutput?.consoleOutput?.count ?? 0) > outputCap)

            codemodePayload = WebCodemodePayload(
                code: displayCode,
                codeLineCount: codeLineCount,
                codeLinesLabel: codeLineCount > 0 ? Format.lineCount(codeLineCount) : nil,
                codeTruncated: codeTruncated,
                output: parsedCodemodeOutput?.body.map { cappedPreview(stripANSI($0), limit: outputCap) },
                consoleOutput: parsedCodemodeOutput?.consoleOutput.map { cappedPreview(stripANSI($0), limit: outputCap) },
                scriptError: parsedCodemodeOutput?.scriptError.map { cappedPreview(stripANSI($0), limit: 4000) },
                outputLineCount: outLineCount,
                outputLinesLabel: outLinesLabel,
                outputPreview: parsedCodemodeOutput?.previewLine.map(stripANSI),
                isTruncated: isTruncated,
                fullOutputPath: parsedCodemodeOutput?.fullOutputPath ?? item.fullOutputPath,
                totalCalls: totalCalls,
                callsLabel: callsLabel,
                runningCalls: runningCalls,
                failedCalls: failedCalls
            )
        } else {
            nestedCalls = []
            nestedOmitted = 0
            codemodePayload = nil
        }

        let fileIcon: String?
        if let path = item.toolFilePath, !path.isEmpty, family == .read || family == .edit {
            fileIcon = FileIconResolver.iconName(for: path)
        } else {
            fileIcon = nil
        }

        let stepOpensToolDiff = subID == nil && !isCodemode && SessionWriteDiffBuilder.isFileWriteTool(item.toolName)
        var stepDiffPaths: [String] = []
        var seenDiffPaths = Set<String>()
        for change in changes where !change.path.isEmpty {
            if seenDiffPaths.insert(change.path).inserted {
                stepDiffPaths.append(change.path)
            }
        }
        if isCodemode {
            for call in nestedCalls where call.opensToolDiff {
                if let path = call.filePath, !path.isEmpty, seenDiffPaths.insert(path).inserted {
                    stepDiffPaths.append(path)
                }
            }
        } else if stepOpensToolDiff, let path = item.toolFilePath, !path.isEmpty,
                  seenDiffPaths.insert(path).inserted {
            stepDiffPaths.append(path)
        }
        let stepIsCommand = family == .command || item.commandText != nil
        let stepOpenablePath = openableFilePath(for: item, allowRead: family == .read || stepOpensToolDiff)
        let stepStartLine = startLine(for: item.toolArguments)
        let stepDirectoryHint = (family == .read || family == .edit) ? compactDirectoryHint(for: item.toolFilePath) : nil
        let stepMetaBadge = standaloneMetaBadge(for: item, family: family)
        let stepToolDetail = (!isCodemode && subID == nil)
            ? buildToolDetail(for: item, openablePath: stepOpenablePath, startLine: stepStartLine)
            : nil

        return WebActivityStep(
            id: item.id,
            kind: isCodemode ? "codemode" : "tool",
            icon: QuietFamily.stepIcon(for: item),
            fileIcon: fileIcon,
            label: QuietFamily.stepLabel(for: item),
            summary: summary,
            directoryHint: stepDirectoryHint,
            metaBadge: stepMetaBadge,
            isCommand: stepIsCommand,
            status: statusString,
            durationText: durationText,
            additions: hasDiff ? additions : nil,
            deletions: hasDiff ? deletions : nil,
            isStreaming: item.isStreaming,
            thinkingBlocks: [],
            images: serializeImages(item.images, ownerID: item.id),
            subagentId: subID,
            opensToolDiff: stepOpensToolDiff,
            diffPaths: stepDiffPaths,
            filePath: stepOpenablePath,
            startLine: stepStartLine,
            nestedCalls: nestedCalls,
            nestedOmitted: nestedOmitted,
            codemode: codemodePayload,
            toolDetail: stepToolDetail
        )
    }

    private static func buildToolDetail(
        for item: TranscriptItem,
        openablePath: String?,
        startLine: Int?
    ) -> WebToolDetailPayload? {
        let isErr = item.toolStatus == .failure
        switch InspectorArtifactRendering.content(for: item) {
        case .terminal(let command, let output):
            let cleanOutput = output.map { stripANSI($0).trimmingCharacters(in: .newlines) }.flatMap { $0.isEmpty ? nil : $0 }
            let cap = 12_000
            let truncated = (cleanOutput?.count ?? 0) > cap
            let body = cleanOutput.map { cappedPreview($0, limit: cap) }
            guard command != nil || body != nil else { return nil }
            let lines = body.map { TranscriptItem.lineCount($0) } ?? 0
            return WebToolDetailPayload(
                kind: "terminal",
                command: command,
                language: "sh",
                code: nil,
                arguments: nil,
                output: body,
                details: nil,
                isError: isErr,
                isTruncated: truncated,
                filePath: nil,
                startLine: nil,
                lineCountLabel: lines > 0 ? Format.lineCount(lines) : nil
            )

        case .diff(let diff):
            let trimmed = diff.trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty else { return nil }
            let cap = 16_000
            let truncated = trimmed.count > cap
            let lines = TranscriptItem.lineCount(trimmed)
            return WebToolDetailPayload(
                kind: "diff",
                command: nil,
                language: "diff",
                code: cappedPreview(trimmed, limit: cap),
                arguments: nil,
                output: nil,
                details: nil,
                isError: isErr,
                isTruncated: truncated,
                filePath: openablePath,
                startLine: startLine,
                lineCountLabel: Format.lineCount(lines)
            )

        case .code(let text, _):
            let clean = stripANSI(text).trimmingCharacters(in: .newlines)
            guard !clean.isEmpty else { return nil }
            let cap = 14_000
            let truncated = clean.count > cap
            let lines = TranscriptItem.lineCount(clean)
            let lang = codeHighlightLanguage(forPath: item.toolFilePath, text: clean)
            return WebToolDetailPayload(
                kind: "code",
                command: nil,
                language: lang,
                code: cappedPreview(clean, limit: cap),
                arguments: nil,
                output: nil,
                details: nil,
                isError: isErr,
                isTruncated: truncated,
                filePath: openablePath,
                startLine: startLine,
                lineCountLabel: Format.lineCount(lines)
            )

        case .generic(let arguments, let output, let details):
            let cleanOut = output.map { stripANSI($0).trimmingCharacters(in: .newlines) }.flatMap { $0.isEmpty ? nil : $0 }
            let cleanArgs = arguments.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
            let cleanDetails = (cleanOut == nil)
                ? details.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 }
                : nil
            guard cleanArgs != nil || cleanOut != nil || cleanDetails != nil else { return nil }
            let outCap = 12_000
            let truncated = (cleanOut?.count ?? 0) > outCap || (cleanDetails?.count ?? 0) > 6_000
            let lang = cleanOut.flatMap { codeHighlightLanguage(forPath: nil, text: $0) }
            let lines = (cleanOut ?? cleanDetails).map { TranscriptItem.lineCount($0) } ?? 0
            return WebToolDetailPayload(
                kind: "generic",
                command: nil,
                language: lang,
                code: nil,
                arguments: cleanArgs.map { cappedPreview($0, limit: 4_000) },
                output: cleanOut.map { cappedPreview($0, limit: outCap) },
                details: cleanDetails.map { cappedPreview($0, limit: 6_000) },
                isError: isErr,
                isTruncated: truncated,
                filePath: openablePath,
                startLine: startLine,
                lineCountLabel: lines > 0 ? Format.lineCount(lines) : nil
            )

        case .codemode, .running:
            return nil

        case .empty(let message, let isFailure):
            guard isFailure else { return nil }
            return WebToolDetailPayload(
                kind: "generic",
                command: nil,
                language: nil,
                code: nil,
                arguments: nil,
                output: message,
                details: nil,
                isError: true,
                isTruncated: false,
                filePath: nil,
                startLine: nil,
                lineCountLabel: nil
            )
        }
    }

    private static func startLine(for arguments: JSONValue?) -> Int? {
        for key in ["offset", "start_line", "line"] {
            if let v = arguments?.int(key), v > 0 { return v }
        }
        return nil
    }

    private static func compactDirectoryHint(for rawPath: String?) -> String? {
        guard let rawPath, !rawPath.isEmpty else { return nil }
        var normalized = rawPath
        while normalized.hasPrefix("./") { normalized.removeFirst(2) }
        let dir = (normalized as NSString).deletingLastPathComponent
        guard !dir.isEmpty, dir != ".", dir != "/" else { return nil }
        let parts = dir.split(separator: "/").map(String.init)
        guard !parts.isEmpty else { return nil }
        if parts.count <= 2 {
            return parts.joined(separator: "/") + "/"
        }
        return "…/" + parts.suffix(2).joined(separator: "/") + "/"
    }

    private static func standaloneMetaBadge(for item: TranscriptItem, family: QuietFamily?) -> String? {
        if family == .read {
            let offset = item.toolArguments?.int("offset").flatMap { $0 > 0 ? $0 : nil }
            let limit = item.toolArguments?.int("limit").flatMap { $0 > 0 ? $0 : nil }
            if let offset, let limit {
                let end = offset + limit - 1
                return end <= offset ? "L\(offset)" : "L\(offset)–\(end)"
            }
            if let start = item.toolArguments?.int("start_line"), start > 0,
               let end = item.toolArguments?.int("end_line"), end >= start {
                return end == start ? "L\(start)" : "L\(start)–\(end)"
            }
            if let offset { return "L\(offset)+" }
            if let limit { return "L1–\(limit)" }
        }
        if family == .edit, let edits = item.toolArguments?.array("edits"), edits.count > 1 {
            return L10n.string("\(edits.count) hunks")
        }
        return nil
    }

    private static func codeHighlightLanguage(forPath path: String?, text: String) -> String {
        if let path, !path.isEmpty {
            let ext = (path as NSString).pathExtension.lowercased()
            if !ext.isEmpty { return ext }
        }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if (trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
            || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]")) {
            return "json"
        }
        return "plain"
    }

    private static let ansiRegex = try? NSRegularExpression(
        pattern: #"\x1B(?:\[[0-9;?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"#
    )

    private static func stripANSI(_ text: String) -> String {
        guard text.contains("\u{001B}"), let regex = ansiRegex else { return text }
        let range = NSRange(text.startIndex..., in: text)
        return regex.stringByReplacingMatches(in: text, range: range, withTemplate: "")
    }

    private static func cappedPreview(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(limit)) + "\n…"
    }

    private static func openableFilePath(for item: TranscriptItem, allowRead: Bool) -> String? {
        guard allowRead, let path = item.toolFilePath, !path.isEmpty else { return nil }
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
        var backgroundTask: WebBackgroundTaskNotice? = nil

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
            if let parsed = parseBackgroundTaskNotice(from: item) {
                noticeKind = "backgroundTask"
                title = "\(parsed.taskId) · \(parsed.statusLabel)"
                backgroundTask = parsed
            } else {
                noticeKind = "system"
                blocks = makeMarkdownBlocks(item.text, isStreaming: false)
            }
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
                isStreaming: item.isStreaming,
                backgroundTask: backgroundTask
            )
        )
    }

    static func parseBackgroundTaskNotice(from item: TranscriptItem) -> WebBackgroundTaskNotice? {
        let isTagged = item.badge == "background_task_settled"
        let looksLikeSettledText = item.kind == .system
            && item.text.hasPrefix("Background ")
            && item.text.contains(" task bg-")
        guard isTagged || looksLikeSettledText else { return nil }

        let details = item.toolDetails
        var taskId = details?.string("taskId")
        var kind = details?.string("kind")
        var subkind = details?.string("subkind") ?? details?.string("shell")
        var status = details?.string("status")
        var exitCode = details?.int("exitCode")
        var elapsedText: String? = details?.double("elapsedMs").flatMap { ms -> String? in
            guard ms.isFinite, ms >= 0 else { return nil }
            let seconds = ms / 1000.0
            return seconds < 1.0 ? "<1s" : Format.duration(seconds)
        }
        var command = details?.string("command")
        var outputPath = details?.string("outputPath")
        var previewTail = details?.string("previewTail")
        var remainingRunning = details?.array("remainingRunning")?.compactMap(\.stringValue) ?? []

        // Fallback parsing from rendered text when details metadata is absent (e.g. legacy logs).
        let lines = item.text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if let header = lines.first, header.hasPrefix("Background "),
           let taskMarker = header.range(of: " task ") {
            let parsedSubkind = String(header[header.index(header.startIndex, offsetBy: "Background ".count)..<taskMarker.lowerBound])
                .trimmingCharacters(in: .whitespaces)
            if subkind == nil, !parsedSubkind.isEmpty { subkind = parsedSubkind }
            let rest = String(header[taskMarker.upperBound...])
            let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
            if taskId == nil, let first = parts.first { taskId = String(first) }
            if parts.count > 1 {
                let tailHeader = String(parts[1])
                if status == nil {
                    if tailHeader.hasPrefix("completed") {
                        status = "completed"
                    } else if tailHeader.hasPrefix("timed out") {
                        status = "timed_out"
                    } else if tailHeader.hasPrefix("stopped") {
                        status = "interrupted"
                    } else if tailHeader.hasPrefix("failed") {
                        status = "failed"
                    }
                }
                if exitCode == nil,
                   let open = tailHeader.range(of: "(exit code "),
                   let close = tailHeader[open.upperBound...].firstIndex(of: ")") {
                    exitCode = Int(tailHeader[open.upperBound..<close])
                }
                if elapsedText == nil, let afterRange = tailHeader.range(of: " after ") {
                    let rawElapsed = String(tailHeader[afterRange.upperBound...])
                        .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                    if !rawElapsed.isEmpty { elapsedText = rawElapsed }
                }
            }
        }

        var tailStartIndex: Int? = nil
        for (idx, line) in lines.enumerated().dropFirst() {
            if command == nil, line.hasPrefix("Command: ") {
                command = String(line.dropFirst("Command: ".count))
            } else if command == nil, line.hasPrefix("Script: ") {
                command = String(line.dropFirst("Script: ".count))
                if kind == nil { kind = "codemode" }
            } else if outputPath == nil, line.hasPrefix("Log file: ") {
                outputPath = String(line.dropFirst("Log file: ".count))
            } else if remainingRunning.isEmpty,
                      line.hasPrefix("Other background task"),
                      let colon = line.range(of: "): ") {
                let list = String(line[colon.upperBound...])
                    .trimmingCharacters(in: CharacterSet(charactersIn: ". "))
                remainingRunning = list
                    .split(separator: ",")
                    .map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { !$0.isEmpty }
            } else if line == "Recent output (tail):" {
                tailStartIndex = idx + 1
                break
            }
        }
        if previewTail == nil, let tailStartIndex, tailStartIndex < lines.count {
            previewTail = lines[tailStartIndex...].joined(separator: "\n")
        }

        let resolvedTaskId = (taskId?.isEmpty == false ? taskId! : "bg")
        let resolvedSubkind = (subkind?.isEmpty == false ? subkind! : "bash")
        let resolvedKind = kind ?? (resolvedSubkind == "codemode" ? "codemode" : "shell")
        let resolvedStatus = status ?? "completed"
        let statusLabel: String
        switch resolvedStatus {
        case "completed":
            statusLabel = L10n.string("Completed")
        case "timed_out":
            statusLabel = L10n.string("Timed out")
        case "interrupted":
            statusLabel = L10n.string("Stopped")
        default:
            if let exitCode {
                statusLabel = "\(L10n.string("Failed")) (\(exitCode))"
            } else {
                statusLabel = L10n.string("Failed")
            }
        }
        let resolvedCommand = (command ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanedTail = previewTail
            .map { stripANSI($0).trimmingCharacters(in: .whitespacesAndNewlines) }
            .flatMap { $0.isEmpty ? nil : cappedPreview($0, limit: 6000) }
        let cleanedPath = outputPath?.trimmingCharacters(in: .whitespacesAndNewlines)

        return WebBackgroundTaskNotice(
            taskId: resolvedTaskId,
            kind: resolvedKind,
            subkind: resolvedSubkind,
            status: resolvedStatus,
            statusLabel: statusLabel,
            subjectLabel: resolvedKind == "codemode" ? L10n.string("Script") : L10n.string("Command"),
            command: resolvedCommand,
            commandPreview: resolvedCommand.oneLinePreview(limit: 96),
            elapsedText: elapsedText,
            outputPath: cleanedPath?.isEmpty == false ? cleanedPath : nil,
            previewTail: cleanedTail,
            remainingRunning: remainingRunning
        )
    }

    private static func buildTurnFooterRow(
        turnID: String,
        response: TranscriptResponseMetadata,
        showTurnMetadata: Bool,
        gitChangeIndex: [String: GitFileChange],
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
            if (change.additions ?? 0) == 0 && (change.deletions ?? 0) == 0 && !gitChangeIndex.isEmpty {
                let match: GitFileChange? = gitChangeIndex[change.path] ?? {
                    let abs = change.path.isAbsolutePath
                        ? change.path
                        : (projectPath as NSString).appendingPathComponent(change.path)
                    return gitChangeIndex[CanonicalPath.of(abs)]
                }()
                if let match {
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
                fileIcon: FileIconResolver.iconName(for: change.path),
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

    static func imageAssetKey(ownerID: String, index: Int, base64Data: String) -> String {
        let hash = fnv1a64(base64Data.utf8)
        return "\(ownerID)-\(index)-\(base64Data.utf8.count)-\(String(hash, radix: 16))"
    }

    static func imageAssetRefs(for item: TranscriptItem) -> [TranscriptCachedImageAssetRef] {
        imageAssetRefs(for: item.images, ownerID: item.id)
    }

    static func imageAssetRefs(for entry: TranscriptRenderEntry) -> [TranscriptCachedImageAssetRef] {
        switch entry {
        case .userPrompt(_, let item), .assistantProse(_, let item):
            return imageAssetRefs(for: item)
        case .activityGroup(_, let row):
            var refs: [TranscriptCachedImageAssetRef] = []
            for item in row.items where !item.images.isEmpty {
                refs.append(contentsOf: imageAssetRefs(for: item))
            }
            return refs
        case .notice, .turnFooter:
            return []
        }
    }

    static func imageAssetRefs(for slice: FoldedTurnWorkSlice) -> [TranscriptCachedImageAssetRef] {
        var refs: [TranscriptCachedImageAssetRef] = []
        for segment in slice.segments {
            switch segment {
            case .activityGroup(let row):
                for item in row.items where !item.images.isEmpty {
                    refs.append(contentsOf: imageAssetRefs(for: item))
                }
            case .assistantProse(let item):
                if !item.images.isEmpty {
                    refs.append(contentsOf: imageAssetRefs(for: item))
                }
            case .notice:
                break
            }
        }
        return refs
    }

    private static func imageAssetRefs(
        for blocks: [PiContentBlock],
        ownerID: String
    ) -> [TranscriptCachedImageAssetRef] {
        guard !blocks.isEmpty else { return [] }
        var refs: [TranscriptCachedImageAssetRef] = []
        refs.reserveCapacity(blocks.count)
        for (idx, block) in blocks.enumerated() {
            guard let data = block.imageData, !data.isEmpty else { continue }
            let mime = block.imageMimeType ?? "image/png"
            let key = imageAssetKey(ownerID: ownerID, index: idx, base64Data: data)
            refs.append(TranscriptCachedImageAssetRef(id: key, mimeType: mime, base64Data: data))
        }
        return refs
    }

    private static func serializeImages(_ blocks: [PiContentBlock], ownerID: String) -> [WebImageItem] {
        let refs = imageAssetRefs(for: blocks, ownerID: ownerID)
        guard !refs.isEmpty else { return [] }
        return refs.map { ref in
            let url = TranscriptImageAssetStore.shared.register(
                id: ref.id,
                mimeType: ref.mimeType,
                base64Data: ref.base64Data
            )
            return WebImageItem(url: url)
        }
    }

    private static func fnv1a64(_ bytes: String.UTF8View) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in bytes {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return hash
    }
}
