//
//  ReviewAnnotation.swift
//  PiCode
//
//  Unified multi-surface annotation model supporting Diff, Code Editor,
//  Conversation Transcript, Tool Artifacts, and Embedded Terminal selections,
//  plus Sidecar presentation and context-summary helpers.
//

import CoreGraphics
import Foundation

/// Presentation mode of the full-capability Sidecar companion chat.
public enum SidecarPresentation: String, Equatable, Hashable, Sendable {
    case hidden
    case minimizedPill
    case dockedFloating
    case inspectorTab
    case poppedOutWindow

    /// True whenever the full interactive Sidecar chat UI is open (floating, docked in
    /// the right inspector tab, or popped out in a standalone window).
    public var isExpanded: Bool {
        self == .dockedFloating || self == .inspectorTab || self == .poppedOutWindow
    }

    /// True whenever any Sidecar surface (expanded panel, inspector tab, popped-out
    /// window, or minimized capsule) is visible.
    public var isVisible: Bool {
        self != .hidden
    }

    /// True when Sidecar renders inside the main window overlay (`dockedFloating` or `minimizedPill`).
    public var isInMainWindowOverlay: Bool {
        self == .dockedFloating || self == .minimizedPill
    }
}

/// Captures the most recent Sidecar presentation transition so floating overlays
/// and right-Inspector tabs can pick spatially coherent animations.
public struct SidecarPresentationTransition: Equatable, Sendable {
    public enum MotionKind: Equatable, Sendable {
        /// Liquid Glass morph between expanded floating panel and compact capsule.
        case overlayMorph
        /// Popping out to or returning from the standalone Sidecar window.
        case standaloneWindow
        /// Detaching from or docking into the right-hand Inspector column.
        case inspectorEdge
        /// Appearing from or dismissing to `.hidden`.
        case appearDismiss
    }

    public var from: SidecarPresentation
    public var to: SidecarPresentation
    public var revision: Int
    /// True when the transition originated from an in-tab overlay floating inside
    /// a right-Inspector tab rather than from the main conversation pane.
    public var fromInspectorTabOverlay: Bool = false

    public init(
        from: SidecarPresentation,
        to: SidecarPresentation,
        revision: Int,
        fromInspectorTabOverlay: Bool = false
    ) {
        self.from = from
        self.to = to
        self.revision = revision
        self.fromInspectorTabOverlay = fromInspectorTabOverlay
    }

    public static let initial = SidecarPresentationTransition(from: .hidden, to: .hidden, revision: 0)

    public var motionKind: MotionKind {
        if from.isInMainWindowOverlay && to.isInMainWindowOverlay {
            return .overlayMorph
        }
        if from == .poppedOutWindow || to == .poppedOutWindow {
            return .standaloneWindow
        }
        if from == .inspectorTab || to == .inspectorTab {
            return .inspectorEdge
        }
        return .appearDismiss
    }

    public var isExpandingOverlayMorph: Bool {
        from == .minimizedPill && to == .dockedFloating
    }

    public var isCollapsingOverlayMorph: Bool {
        from == .dockedFloating && to == .minimizedPill
    }

    /// True when the transition is a plain Inspector tab open/switch/close without
    /// handing off to/from a floating overlay or standalone window.
    public var isInspectorTabOnly: Bool {
        !fromInspectorTabOverlay
            && ((from == .hidden && to == .inspectorTab)
                || (from == .inspectorTab && to == .hidden)
                || (from == .inspectorTab && to == .inspectorTab))
    }
}

/// User-configurable default presentation mode when opening a Sidecar chat.
/// - `inspectorTab`: Fixed/docked tab in the right Inspector panel.
/// - `capsule`: In-window floating Liquid Glass panel that collapses into a draggable
///   capsule without obscuring right Inspector tabs.
/// - `floatingWindow`: Standalone popped-out Sidecar window supporting Always-on-Top
///   and multi-display placement.
public enum SidecarDefaultPresentation: String, CaseIterable, Identifiable, Codable, Equatable, Hashable, Sendable {
    case inspectorTab
    case capsule
    case floatingWindow

    public var id: String { rawValue }

    public var presentation: SidecarPresentation {
        switch self {
        case .inspectorTab: return .inspectorTab
        case .capsule: return .dockedFloating
        case .floatingWindow: return .poppedOutWindow
        }
    }

    public var label: String {
        switch self {
        case .inspectorTab: return PieCoreL10n.string("Fixed Tab")
        case .capsule: return PieCoreL10n.string("Capsule")
        case .floatingWindow: return PieCoreL10n.string("Floating Window")
        }
    }
}

/// Workspace region where a Sidecar trigger originated, used to resolve the
/// user's configured default presentation (`mainSession` vs `inspectorTab`).
public enum SidecarTriggerOrigin: String, Equatable, Hashable, Sendable {
    /// Initiated from the main conversation, toolbar, shortcuts, main pending annotations tray,
    /// or the bottom terminal panel.
    case mainSession
    /// Initiated from inside a right Inspector tab (Diff, Code Editor, Tool Artifact,
    /// Inspector Terminal, Browser tab, Subagent tab, or a Sidecar tab).
    case inspectorTab
}

/// Surface hosting an in-window floating/minimized Sidecar overlay.
/// - `mainPane`: Overlaid inside the main conversation workspace (`RootView`'s detail pane).
/// - `inspectorTab(tabID:)`: Overlaid directly on top of the originating right-Inspector tab
///   (or popped-out Browser tab window), following that tab's visibility instead of appearing
///   in the main session panel.
public enum SidecarOverlayHost: Equatable, Hashable, Sendable {
    case mainPane
    case inspectorTab(tabID: String)

    public var inspectorTabID: String? {
        guard case .inspectorTab(let tabID) = self else { return nil }
        return tabID
    }

    public var key: String {
        switch self {
        case .mainPane: return "mainPane"
        case .inspectorTab(let tabID): return "inspectorTab:\(tabID)"
        }
    }
}

/// Live overlay presentation state anchored to a specific right-Inspector tab.
public struct TabSidecarOverlayState: Equatable, Sendable {
    public var presentation: SidecarPresentation
    public var activeThreadID: UUID

    public init(presentation: SidecarPresentation, activeThreadID: UUID) {
        self.presentation = presentation
        self.activeThreadID = activeThreadID
    }
}

/// Metadata for a single live Sidecar thread belonging to a main session.
/// Multiple Sidecar threads can run in parallel per main session (each with its
/// own `PiSessionController`, isolated draft key, and optional right-inspector tab
/// or anchored tab overlay).
public struct SidecarThread: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var title: String
    public var createdAt: Date
    public var includeMainContextSummary: Bool
    public var sessionFile: String?
    /// Paired remote host ID when this Sidecar thread runs as an isolated remote
    /// daemon Sidecar (`sessionKind: "sidecar"`).
    public var remoteHostID: String?
    /// Remote daemon session ID for an isolated remote Sidecar thread.
    public var remoteSidecarSessionID: String?
    /// When initiated as an in-tab overlay from a specific right-Inspector tab (e.g.
    /// Diff, Code Editor, Browser, Tool Output, Inspector Terminal), tracks that tab's
    /// `InspectorTab.id` so the floating panel/capsule renders on that tab.
    public var anchoredInspectorTabID: String?

    public init(
        id: UUID = UUID(),
        title: String,
        createdAt: Date = Date(),
        includeMainContextSummary: Bool = true,
        sessionFile: String? = nil,
        remoteHostID: String? = nil,
        remoteSidecarSessionID: String? = nil,
        anchoredInspectorTabID: String? = nil
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.includeMainContextSummary = includeMainContextSummary
        self.sessionFile = sessionFile
        self.remoteHostID = remoteHostID
        self.remoteSidecarSessionID = remoteSidecarSessionID
        self.anchoredInspectorTabID = anchoredInspectorTabID
    }

    /// Generates a concise, recognizable tab/header label from a selection snapshot
    /// (e.g. `AppState.swift:42`, `bash`, `Terminal`) or a numbered fallback.
    public static func makeTitle(for snapshot: TextSelectionSnapshot?, fallbackIndex: Int) -> String {
        if let snapshot {
            switch snapshot.source {
            case .diff(let filePath, _, _, let startLine, _):
                let name = (filePath as NSString).lastPathComponent
                if !name.isEmpty { return "\(name):\(startLine)" }
            case .file(let filePath, let startLine, _):
                let name = (filePath as NSString).lastPathComponent
                if !name.isEmpty { return "\(name):\(startLine)" }
            case .toolOutput(_, let toolName):
                let trimmed = toolName.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            case .terminal:
                return PieCoreL10n.string("Terminal")
            case .browser(_, let urlString, let title, _):
                if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    return title.oneLinePreview(limit: 24)
                }
                if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
                    return url.port.map { "\(host):\($0)" } ?? host
                }
                return PieCoreL10n.string("Browser")
            case .transcript, .selection:
                if let snippet = SidecarPillSnapshot.sanitizePreview(snapshot.selectedText, maxLength: 18) {
                    return snippet
                }
            }
        }
        return fallbackTitle(index: fallbackIndex)
    }

    public static func fallbackTitle(index: Int) -> String {
        if index <= 1 {
            return PieCoreL10n.string("Sidecar")
        }
        return "\(PieCoreL10n.string("Sidecar")) \(index)"
    }
}

/// Live visual state shown inside the minimized Sidecar Liquid Glass capsule.
public enum SidecarPillStatus: Equatable, Sendable {
    case idle
    case thinking
    case replyReady
    case needsInput
    case failed

    public static func resolve(
        isBusy: Bool,
        isFailed: Bool,
        needsInput: Bool,
        hasUnreadReply: Bool
    ) -> SidecarPillStatus {
        if needsInput { return .needsInput }
        if isBusy { return .thinking }
        if isFailed { return .failed }
        if hasUnreadReply { return .replyReady }
        return .idle
    }
}

/// Live runtime activity inside the Sidecar session surfaced on the minimized capsule.
public enum SidecarPillActivity: Equatable, Sendable {
    case none
    case tool(name: String, detail: String?)
    case compacting
    case retrying
    case streamingReply(preview: String)
    case thinking
}

/// Complete, view-ready snapshot linking the minimized Liquid Glass capsule to the
/// live Sidecar session's running tools, streaming text, latest reply, and actions.
public struct SidecarPillSnapshot: Equatable, Sendable {
    public var status: SidecarPillStatus
    public var activity: SidecarPillActivity
    public var replyPreview: String?
    public var dialogTitle: String?
    public var errorPreview: String?
    public var canStop: Bool
    public var canSendConclusionToMain: Bool
    public var pendingAnnotationCount: Int
    public var isLinked: Bool

    public init(
        status: SidecarPillStatus,
        activity: SidecarPillActivity,
        replyPreview: String? = nil,
        dialogTitle: String? = nil,
        errorPreview: String? = nil,
        canStop: Bool,
        canSendConclusionToMain: Bool,
        pendingAnnotationCount: Int,
        isLinked: Bool
    ) {
        self.status = status
        self.activity = activity
        self.replyPreview = replyPreview
        self.dialogTitle = dialogTitle
        self.errorPreview = errorPreview
        self.canStop = canStop
        self.canSendConclusionToMain = canSendConclusionToMain
        self.pendingAnnotationCount = pendingAnnotationCount
        self.isLinked = isLinked
    }

    /// Produces a clean, single-line preview snippet from Markdown or plain text,
    /// skipping fenced code blocks when prose is available and stripping lightweight
    /// markdown markers so capsule text stays legible.
    public static func sanitizePreview(_ raw: String?, maxLength: Int = 44) -> String? {
        guard let raw else { return nil }
        let limit = max(8, maxLength)

        var insideCodeFence = false
        var chosen: String?
        var fallbackCodeLine: String?

        for rawLine in raw.components(separatedBy: .newlines) {
            var line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if line.hasPrefix("```") || line.hasPrefix("~~~") {
                insideCodeFence.toggle()
                continue
            }
            if insideCodeFence {
                if fallbackCodeLine == nil {
                    fallbackCodeLine = line
                }
                continue
            }
            if line.allSatisfy({ $0 == "-" || $0 == "*" || $0 == "_" || $0 == "=" }) { continue }

            // Strip lightweight leading Markdown prefixes (#, >, -, *)
            while line.hasPrefix("#") || line.hasPrefix(">") {
                line.removeFirst()
                line = line.trimmingCharacters(in: .whitespaces)
            }
            if line.hasPrefix("- ") || line.hasPrefix("* ") || line.hasPrefix("• ") {
                line = String(line.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            }
            // Strip inline backticks / emphasis markers lightly for clean single-line display
            line = line
                .replacingOccurrences(of: "`", with: "")
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "__", with: "")
            let collapsed = line
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !collapsed.isEmpty {
                chosen = collapsed
                break
            }
        }

        guard let text = chosen ?? fallbackCodeLine else { return nil }
        guard text.count > limit else { return text }
        let idx = text.index(text.startIndex, offsetBy: limit - 1)
        return String(text[..<idx]).trimmingCharacters(in: .whitespaces) + "…"
    }

    /// Formats a concise detail label for an active tool call (file basename, command, or query).
    public static func formatToolDetail(name: String, path: String?, command: String?, query: String?) -> String? {
        if let path = path?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty {
            let base = (path as NSString).lastPathComponent
            if !base.isEmpty { return sanitizePreview(base, maxLength: 26) }
        }
        if let command = command?.trimmingCharacters(in: .whitespacesAndNewlines), !command.isEmpty {
            return sanitizePreview(command, maxLength: 26)
        }
        if let query = query?.trimmingCharacters(in: .whitespacesAndNewlines), !query.isEmpty {
            return sanitizePreview(query, maxLength: 24)
        }
        return nil
    }
}

/// Destination chat channel when routing an annotation or selection quote.
public enum AnnotationRouteTarget: String, Equatable, Hashable, Sendable {
    case main
    case sidecar
}

/// Role metadata for annotations anchored inside the conversation transcript.
public enum AnnotationTranscriptRole: String, Codable, Equatable, Hashable, Sendable {
    case user
    case assistant
    case system

    public var promptLabel: String {
        switch self {
        case .user: return "User message"
        case .assistant: return "Assistant reply"
        case .system: return "System notice"
        }
    }
}

/// Semantic origin of a user selection or review annotation across all Pie text surfaces.
public enum AnnotationSource: Codable, Equatable, Hashable, Sendable {
    case diff(
        filePath: String,
        diffSource: DiffSource,
        side: DiffReviewComment.Side,
        startLine: Int,
        endLine: Int
    )
    case file(filePath: String, startLine: Int, endLine: Int)
    case transcript(messageID: String, role: AnnotationTranscriptRole, label: String?)
    case toolOutput(itemID: String, toolName: String)
    case terminal(workingDirectory: String?)
    case browser(tabID: UUID, url: String, title: String?, selector: String?)
    case selection(surfaceLabel: String)

    public var filePath: String? {
        switch self {
        case .diff(let filePath, _, _, _, _), .file(let filePath, _, _):
            return filePath
        default:
            return nil
        }
    }

    public var isDiff: Bool {
        if case .diff = self { return true }
        return false
    }

    /// Natural workspace origin of this annotation source when no explicit container
    /// override (such as an Inspector Terminal tab or Subagent tab) is provided.
    public var defaultSidecarTriggerOrigin: SidecarTriggerOrigin {
        switch self {
        case .diff, .file, .toolOutput, .browser:
            return .inspectorTab
        case .transcript, .terminal, .selection:
            return .mainSession
        }
    }

    public var compactBadgeText: String {
        switch self {
        case .diff(_, _, let side, let start, let end):
            let symbol = side == .old ? "−" : (side == .new ? "+" : "•")
            let range = end > start ? "L\(start)–\(end)" : "L\(start)"
            return "\(symbol) \(range)"
        case .file(_, let start, let end):
            return end > start ? "L\(start)–\(end)" : "L\(start)"
        case .transcript(_, let role, _):
            switch role {
            case .assistant: return PieCoreL10n.string("Assistant")
            case .user: return PieCoreL10n.string("You")
            case .system: return PieCoreL10n.string("System")
            }
        case .toolOutput(_, let toolName):
            return toolName
        case .terminal:
            return PieCoreL10n.string("Terminal")
        case .browser(_, let urlString, _, _):
            if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
                return url.port.map { "\(host):\($0)" } ?? host
            }
            return PieCoreL10n.string("Browser")
        case .selection(let label):
            return label
        }
    }

    public var displayTitle: String {
        switch self {
        case .diff(let filePath, _, _, _, _), .file(let filePath, _, _):
            return (filePath as NSString).lastPathComponent
        case .transcript(_, let role, let label):
            if let label, !label.isEmpty { return label }
            return role.promptLabel
        case .toolOutput(_, let toolName):
            return toolName
        case .terminal(let workingDirectory):
            if let dir = workingDirectory, !dir.isEmpty {
                return (dir as NSString).lastPathComponent
            }
            return PieCoreL10n.string("Terminal")
        case .browser(_, let urlString, let title, _):
            if let title, !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return title
            }
            if let url = URL(string: urlString), let host = url.host, !host.isEmpty {
                return url.port.map { "\(host):\($0)" } ?? host
            }
            return PieCoreL10n.string("Browser")
        case .selection(let surfaceLabel):
            return surfaceLabel
        }
    }
}

/// A live text selection captured from any Pie text surface, ready for
/// floating pill display, quick annotation, or direct routing to Main/Sidecar.
public struct TextSelectionSnapshot: Equatable, Sendable {
    public let source: AnnotationSource
    public let selectedText: String
    /// Screen-space anchor rect (AppKit global screen coordinates) near the selection.
    public let screenRect: CGRect
    /// Window number owning this selection.
    public let windowNumber: Int
    /// Workspace region owning this selection (defaults from `source` unless overridden
    /// by an explicit container such as an Inspector Terminal tab or Subagent tab).
    public let origin: SidecarTriggerOrigin

    public init(
        source: AnnotationSource,
        selectedText: String,
        screenRect: CGRect,
        windowNumber: Int,
        origin: SidecarTriggerOrigin? = nil
    ) {
        self.source = source
        self.selectedText = selectedText
        self.screenRect = screenRect
        self.windowNumber = windowNumber
        self.origin = origin ?? source.defaultSidecarTriggerOrigin
    }

    public var trimmedText: String {
        selectedText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    public var isEmpty: Bool {
        trimmedText.isEmpty
    }
}

/// Unified review annotation attached to any supported text surface.
public struct ReviewAnnotation: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let source: AnnotationSource
    public let linePreview: String
    public let quote: String?
    public var body: String
    public let createdAt: Date

    public init(
        id: UUID = UUID(),
        source: AnnotationSource,
        linePreview: String = "",
        quote: String? = nil,
        body: String,
        createdAt: Date = Date()
    ) {
        self.id = id
        self.source = source
        let resolvedPreviewSource = linePreview.isEmpty ? (quote ?? "") : linePreview
        let collapsed = resolvedPreviewSource.oneLinePreview(limit: 120)
        if collapsed.count > 120 {
            self.linePreview = String(collapsed.prefix(119)) + "…"
        } else {
            self.linePreview = collapsed
        }
        self.quote = Self.normalizeQuote(quote)
        self.body = body
        self.createdAt = createdAt
    }

    public init(diffComment: DiffReviewComment, createdAt: Date = Date()) {
        self.id = diffComment.id
        self.source = .diff(
            filePath: diffComment.filePath,
            diffSource: diffComment.source,
            side: diffComment.side,
            startLine: diffComment.lineNumber,
            endLine: diffComment.endLineNumber
        )
        self.linePreview = diffComment.linePreview
        self.quote = diffComment.codeSnippet
        self.body = diffComment.body
        self.createdAt = createdAt
    }

    public var asDiffComment: DiffReviewComment? {
        guard case .diff(let filePath, let diffSource, let side, let startLine, let endLine) = source else {
            return nil
        }
        return DiffReviewComment(
            id: id,
            filePath: filePath,
            source: diffSource,
            side: side,
            lineNumber: startLine,
            endLineNumber: endLine,
            linePreview: linePreview,
            codeSnippet: quote,
            body: body
        )
    }

    public static func normalizeQuote(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        let maxLines = 40
        let maxChars = 2_400
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        var clipped = lines.prefix(maxLines).joined(separator: "\n")
        if lines.count > maxLines {
            clipped += "\n…"
        }
        if clipped.count > maxChars {
            clipped = String(clipped.prefix(maxChars - 1)) + "…"
        }
        return clipped
    }
}

// MARK: - Formatting for Main & Sidecar Composers

public enum ReviewAnnotationFormatter {
    /// Formats a heterogeneous batch of review annotations into structured Markdown.
    /// When every annotation is a `.diff`, preserves the exact DiffCommentFormatter format.
    public static func format(_ annotations: [ReviewAnnotation]) -> String {
        guard !annotations.isEmpty else { return "" }

        let diffComments = annotations.compactMap(\.asDiffComment)
        if diffComments.count == annotations.count {
            return DiffCommentFormatter.format(diffComments)
        }

        var sections: [String] = ["Review annotations:"]

        if !diffComments.isEmpty {
            let formattedDiffs = DiffCommentFormatter.format(diffComments)
            let stripped = formattedDiffs.hasPrefix("Review comments:\n\n")
                ? String(formattedDiffs.dropFirst("Review comments:\n\n".count))
                : formattedDiffs
            sections.append(stripped)
        }

        let nonDiff = annotations.filter { !$0.source.isDiff }
        for annotation in nonDiff {
            sections.append(formatNonDiffAnnotation(annotation))
        }

        return sections.joined(separator: "\n\n")
    }

    /// Formats a single selection (with optional user note) for direct insertion
    /// into Main Chat or Sidecar Chat.
    public static func formatDirectQuote(
        _ snapshot: TextSelectionSnapshot,
        note: String? = nil
    ) -> String {
        let trimmedText = ReviewAnnotation.normalizeQuote(snapshot.selectedText) ?? snapshot.trimmedText
        guard !trimmedText.isEmpty else { return note?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }

        var parts: [String] = []
        let header = directHeader(for: snapshot.source)
        let fence = fencedCodeDelimiter(for: trimmedText)
        let useBlockquote: Bool
        switch snapshot.source {
        case .transcript:
            useBlockquote = true
        default:
            useBlockquote = false
        }

        if useBlockquote {
            var block: [String] = ["\(header):"]
            for line in trimmedText.split(separator: "\n", omittingEmptySubsequences: false) {
                block.append("> \(line)")
            }
            parts.append(block.joined(separator: "\n"))
        } else {
            let lang = codeFenceLanguage(for: snapshot.source)
            parts.append("\(header):\n\(fence)\(lang)\n\(trimmedText)\n\(fence)")
        }

        if let note {
            let trimmedNote = note.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedNote.isEmpty {
                parts.append(trimmedNote)
            }
        }
        return parts.joined(separator: "\n\n")
    }

    /// Formats a Sidecar assistant response cleanly for insertion back into Main Chat.
    public static func formatSidecarConclusion(_ response: String) -> String {
        let trimmed = response.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        return "From Sidecar:\n\n\(trimmed)"
    }

    private static func formatNonDiffAnnotation(_ annotation: ReviewAnnotation) -> String {
        let heading = sectionHeading(for: annotation.source)
        var lines: [String] = [heading]

        if let quote = annotation.quote, !quote.isEmpty {
            switch annotation.source {
            case .transcript:
                for qLine in quote.split(separator: "\n", omittingEmptySubsequences: false) {
                    lines.append("> \(qLine)")
                }
            default:
                let fence = fencedCodeDelimiter(for: quote)
                let lang = codeFenceLanguage(for: annotation.source)
                lines.append("\(fence)\(lang)")
                lines.append(quote)
                lines.append(fence)
            }
        }

        let trimmedBody = annotation.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedBody.isEmpty {
            lines.append(trimmedBody)
        }
        return lines.joined(separator: "\n")
    }

    private static func sectionHeading(for source: AnnotationSource) -> String {
        switch source {
        case .diff(let filePath, let diffSource, _, _, _):
            return "### `\(filePath)` (\(diffSource.promptLabel))"
        case .file(let filePath, let start, let end):
            let range = end > start ? "Lines \(start)–\(end)" : "Line \(start)"
            return "### `\(filePath)` (\(range))"
        case .transcript(_, let role, let label):
            if let label, !label.isEmpty {
                return "### \(role.promptLabel) (\(label))"
            }
            return "### \(role.promptLabel)"
        case .toolOutput(_, let toolName):
            return "### Tool `\(toolName)`"
        case .terminal(let workingDirectory):
            if let dir = workingDirectory, !dir.isEmpty {
                return "### Terminal (`\(dir)`)"
            }
            return "### Terminal"
        case .browser(_, let url, _, let selector):
            if let selector, !selector.isEmpty {
                return "### Browser (`\(url)` · `\(selector)`)"
            }
            return "### Browser (`\(url)`)"
        case .selection(let surfaceLabel):
            return "### \(surfaceLabel)"
        }
    }

    private static func directHeader(for source: AnnotationSource) -> String {
        switch source {
        case .diff(let filePath, let diffSource, let side, let start, let end):
            let range = end > start ? "L\(start)–\(end)" : "L\(start)"
            return "Regarding `\(filePath)` (\(diffSource.promptLabel), \(range) \(side.rawValue))"
        case .file(let filePath, let start, let end):
            let range = end > start ? "L\(start)–\(end)" : "L\(start)"
            return "Regarding `\(filePath):\(range)`"
        case .transcript(_, let role, _):
            return "Regarding \(role.promptLabel.lowercased())"
        case .toolOutput(_, let toolName):
            return "Regarding `\(toolName)` output"
        case .terminal(let workingDirectory):
            if let dir = workingDirectory, !dir.isEmpty {
                return "Regarding terminal output (`\((dir as NSString).lastPathComponent)`)"
            }
            return "Regarding terminal output"
        case .browser(_, let url, _, let selector):
            if let selector, !selector.isEmpty {
                return "Regarding `\(url)` (`\(selector)`)"
            }
            return "Regarding `\(url)`"
        case .selection(let surfaceLabel):
            return "Regarding \(surfaceLabel)"
        }
    }

    private static func codeFenceLanguage(for source: AnnotationSource) -> String {
        guard let path = source.filePath else { return "" }
        let ext = URL(fileURLWithPath: path).pathExtension.lowercased()
        switch ext {
        case "swift", "rs", "ts", "tsx", "js", "jsx", "py", "go", "json", "yaml", "yml", "toml", "sh", "zsh", "bash", "sql", "html", "css", "md":
            return ext
        default:
            return ""
        }
    }

    private static func fencedCodeDelimiter(for text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(3, longestRun + 1))
    }
}

// MARK: - Linked Main Context Summary Builder for Sidecar

public struct SidecarTurnDigest: Equatable, Sendable {
    public var role: AnnotationTranscriptRole
    public var text: String

    public init(role: AnnotationTranscriptRole, text: String) {
        self.role = role
        self.text = text
    }
}

public struct SidecarContextSummaryInput: Equatable, Sendable {
    public var projectName: String
    public var gitBranch: String?
    public var activeFilePath: String?
    public var recentTurns: [SidecarTurnDigest]

    public init(
        projectName: String,
        gitBranch: String? = nil,
        activeFilePath: String? = nil,
        recentTurns: [SidecarTurnDigest]
    ) {
        self.projectName = projectName
        self.gitBranch = gitBranch
        self.activeFilePath = activeFilePath
        self.recentTurns = recentTurns
    }
}

public enum SidecarContextBuilder {
    public static let maxTotalCharacters = 2_000
    public static let maxTurnSnippetCharacters = 320
    public static let maxTurns = 6

    /// Builds a concise, bounded snapshot of the parent Main Chat context
    /// to prepend on a fresh Linked Sidecar turn without mutating Main state.
    public static func buildContextPrefix(from input: SidecarContextSummaryInput) -> String? {
        var headerLines: [String] = []
        var workspaceMeta = "Project: \(input.projectName)"
        if let branch = input.gitBranch?.trimmingCharacters(in: .whitespacesAndNewlines), !branch.isEmpty {
            workspaceMeta += " (branch: \(branch))"
        }
        headerLines.append(workspaceMeta)
        if let activeFile = input.activeFilePath?.trimmingCharacters(in: .whitespacesAndNewlines), !activeFile.isEmpty {
            headerLines.append("Active inspector file: \(activeFile)")
        }

        let validTurns = input.recentTurns
            .map { turn in
                SidecarTurnDigest(
                    role: turn.role,
                    text: turn.text.trimmingCharacters(in: .whitespacesAndNewlines)
                )
            }
            .filter { !$0.text.isEmpty }
            .suffix(maxTurns)

        guard !validTurns.isEmpty || input.activeFilePath != nil else {
            return nil
        }

        var lines: [String] = [
            "[Linked main session context — read-only summary]",
            headerLines.joined(separator: " · ")
        ]

        if !validTurns.isEmpty {
            lines.append("Recent main conversation:")
            for turn in validTurns {
                let roleTag = turn.role == .user ? "User" : (turn.role == .assistant ? "Assistant" : "System")
                let snippet = truncate(turn.text, limit: maxTurnSnippetCharacters)
                lines.append("- \(roleTag): \(snippet)")
            }
        }

        let joined = lines.joined(separator: "\n")
        return truncate(joined, limit: maxTotalCharacters)
    }

    /// Combines an optional linked context prefix with the user's outgoing prompt.
    public static func decoratePrompt(_ prompt: String, contextPrefix: String?) -> String {
        guard let contextPrefix, !contextPrefix.isEmpty else { return prompt }
        let trimmedPrompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedPrompt.isEmpty else { return prompt }
        return "\(contextPrefix)\n\n---\n\n\(trimmedPrompt)"
    }

    private static func truncate(_ text: String, limit: Int) -> String {
        let collapsed = text.oneLinePreview(limit: limit)
        if collapsed.count > limit {
            return String(collapsed.prefix(max(1, limit - 1))) + "…"
        }
        return collapsed
    }
}
