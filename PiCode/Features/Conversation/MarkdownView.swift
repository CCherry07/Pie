//
//  MarkdownView.swift
//  PiCode
//
//  Renders assistant Markdown with Textual (`StructuredText` / `InlineText`),
//  collapsible code blocks, softened inline code styling, weight-only headings
//  matching `Typography.baseSize`, and clickable `picode://` file references.
//

import AppKit
import SwiftUI
import Textual

// MARK: - File link handling

enum PiCodeActionIdentity: Hashable, Sendable {
    case disabled
    case unique(UUID)
    case object(ObjectIdentifier)
    case tag(String)
}

/// Called when the user clicks a `picode://file?path=…` link. Implementations
/// open the file in the Files inspector at the referenced line.
struct PiCodeOpenFileAction: Equatable, Sendable {
    /// What the handler acts for. Two actions with the same identity are the same
    /// action: the transcript rebuilds its environment on every update, and a
    /// closure never compares equal, so without this every row would redraw
    /// whenever the transcript did.
    var identity: PiCodeActionIdentity = .unique(UUID())
    var handler: @MainActor @Sendable (String, Int?) -> Void

    init(identity: PiCodeActionIdentity = .unique(UUID()),
         handler: @escaping @MainActor @Sendable (String, Int?) -> Void) {
        self.identity = identity
        self.handler = handler
    }

    init(identity: ObjectIdentifier,
         handler: @escaping @MainActor @Sendable (String, Int?) -> Void) {
        self.identity = .object(identity)
        self.handler = handler
    }

    init(identity: String,
         handler: @escaping @MainActor @Sendable (String, Int?) -> Void) {
        self.identity = .tag(identity)
        self.handler = handler
    }

    static func == (lhs: PiCodeOpenFileAction, rhs: PiCodeOpenFileAction) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor
    func callAsFunction(_ path: String, _ line: Int?) {
        handler(path, line)
    }

    static let disabled = PiCodeOpenFileAction(identity: .disabled) { _, _ in }
}

private struct PiCodeOpenFileKey: EnvironmentKey {
    static let defaultValue = PiCodeOpenFileAction.disabled
}

/// Called when the user selects a file the agent changed (a tool card's change
/// chip). Implementations open the Changes inspector on that file's diff.
struct PiCodeOpenChangeAction: Equatable, Sendable {
    /// What the handler acts for. Two actions with the same identity are the same
    /// action: the transcript rebuilds its environment on every update, and a
    /// closure never compares equal, so without this every row would redraw
    /// whenever the transcript did.
    var identity: PiCodeActionIdentity = .unique(UUID())
    var handler: @MainActor @Sendable (String) -> Void

    init(identity: PiCodeActionIdentity = .unique(UUID()),
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = identity
        self.handler = handler
    }

    init(identity: ObjectIdentifier,
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = .object(identity)
        self.handler = handler
    }

    init(identity: String,
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = .tag(identity)
        self.handler = handler
    }

    static func == (lhs: PiCodeOpenChangeAction, rhs: PiCodeOpenChangeAction) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor
    func callAsFunction(_ path: String) {
        handler(path)
    }

    static let disabled = PiCodeOpenChangeAction(identity: .disabled) { _ in }
}

private struct PiCodeOpenChangeKey: EnvironmentKey {
    static let defaultValue = PiCodeOpenChangeAction.disabled
}

/// Called when the user selects a tool action in the transcript (a command, a
/// read, an edit, or any other call). Implementations open that call's content in
/// the right panel, identified by the transcript item's id.
struct PiCodeOpenToolAction: Equatable, Sendable {
    /// What the handler acts for. Two actions with the same identity are the same
    /// action: the transcript rebuilds its environment on every update, and a
    /// closure never compares equal, so without this every row would redraw
    /// whenever the transcript did.
    var identity: PiCodeActionIdentity = .unique(UUID())
    var handler: @MainActor @Sendable (String) -> Void

    init(identity: PiCodeActionIdentity = .unique(UUID()),
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = identity
        self.handler = handler
    }

    init(identity: ObjectIdentifier,
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = .object(identity)
        self.handler = handler
    }

    init(identity: String,
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = .tag(identity)
        self.handler = handler
    }

    static func == (lhs: PiCodeOpenToolAction, rhs: PiCodeOpenToolAction) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor
    func callAsFunction(_ id: String) {
        handler(id)
    }

    static let disabled = PiCodeOpenToolAction(identity: .disabled) { _ in }
}

private struct PiCodeOpenToolKey: EnvironmentKey {
    static let defaultValue = PiCodeOpenToolAction.disabled
}

/// Called when the user clicks a subagent activity strip or `spawn_agent` step in
/// the conversation. Opens that subagent's read-only session tab in the right panel.
struct PiCodeOpenSubagentAction: Equatable, Sendable {
    var identity: PiCodeActionIdentity = .unique(UUID())
    var handler: @MainActor @Sendable (String) -> Void

    init(identity: PiCodeActionIdentity = .unique(UUID()),
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = identity
        self.handler = handler
    }

    init(identity: ObjectIdentifier,
         handler: @escaping @MainActor @Sendable (String) -> Void) {
        self.identity = .object(identity)
        self.handler = handler
    }

    static func == (lhs: PiCodeOpenSubagentAction, rhs: PiCodeOpenSubagentAction) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor
    func callAsFunction(_ agentID: String) {
        handler(agentID)
    }

    static let disabled = PiCodeOpenSubagentAction(identity: .disabled) { _ in }
}

private struct PiCodeOpenSubagentKey: EnvironmentKey {
    static let defaultValue = PiCodeOpenSubagentAction.disabled
}

/// Invoked from transcript response actions to annotate or route a passage to Sidecar/Main.
struct PiCodeTranscriptAnnotateAction: Equatable, Sendable {
    var identity: PiCodeActionIdentity = .unique(UUID())
    /// `target == nil` opens Quick Annotation; `.sidecar` / `.main` routes directly.
    var handler: @MainActor @Sendable (String, String, AnnotationRouteTarget?) -> Void

    init(identity: PiCodeActionIdentity = .unique(UUID()),
         handler: @escaping @MainActor @Sendable (String, String, AnnotationRouteTarget?) -> Void) {
        self.identity = identity
        self.handler = handler
    }

    init(identity: ObjectIdentifier,
         handler: @escaping @MainActor @Sendable (String, String, AnnotationRouteTarget?) -> Void) {
        self.identity = .object(identity)
        self.handler = handler
    }

    static func == (lhs: PiCodeTranscriptAnnotateAction, rhs: PiCodeTranscriptAnnotateAction) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor
    func callAsFunction(messageID: String, text: String, target: AnnotationRouteTarget?) {
        handler(messageID, text, target)
    }

    static let disabled = PiCodeTranscriptAnnotateAction(identity: .disabled) { _, _, _ in }
}

private struct PiCodeTranscriptAnnotateKey: EnvironmentKey {
    static let defaultValue = PiCodeTranscriptAnnotateAction.disabled
}

extension EnvironmentValues {
    var piCodeOpenTool: PiCodeOpenToolAction {
        get { self[PiCodeOpenToolKey.self] }
        set { self[PiCodeOpenToolKey.self] = newValue }
    }

    var piCodeOpenSubagent: PiCodeOpenSubagentAction {
        get { self[PiCodeOpenSubagentKey.self] }
        set { self[PiCodeOpenSubagentKey.self] = newValue }
    }

    var piCodeTranscriptAnnotate: PiCodeTranscriptAnnotateAction {
        get { self[PiCodeTranscriptAnnotateKey.self] }
        set { self[PiCodeTranscriptAnnotateKey.self] = newValue }
    }
}

extension EnvironmentValues {
    var piCodeOpenChange: PiCodeOpenChangeAction {
        get { self[PiCodeOpenChangeKey.self] }
        set { self[PiCodeOpenChangeKey.self] = newValue }
    }
}

struct PiCodeOpenWebURLAction: Equatable, Sendable {
    var identity: PiCodeActionIdentity
    var handler: @MainActor @Sendable (URL) -> Void

    init(identity: PiCodeActionIdentity = .unique(UUID()),
         handler: @escaping @MainActor @Sendable (URL) -> Void) {
        self.identity = identity
        self.handler = handler
    }

    init(identity: ObjectIdentifier,
         handler: @escaping @MainActor @Sendable (URL) -> Void) {
        self.identity = .object(identity)
        self.handler = handler
    }

    static func == (lhs: PiCodeOpenWebURLAction, rhs: PiCodeOpenWebURLAction) -> Bool {
        lhs.identity == rhs.identity
    }

    @MainActor
    func callAsFunction(_ url: URL) {
        handler(url)
    }

    static let fallbackExternal = PiCodeOpenWebURLAction(identity: .disabled) { url in
        WorkspaceLauncher.openWebURL(url.absoluteString)
    }
}

private struct PiCodeOpenWebURLKey: EnvironmentKey {
    static let defaultValue = PiCodeOpenWebURLAction.fallbackExternal
}

extension EnvironmentValues {
    var piCodeOpenFile: PiCodeOpenFileAction {
        get { self[PiCodeOpenFileKey.self] }
        set { self[PiCodeOpenFileKey.self] = newValue }
    }

    var piCodeOpenWebURL: PiCodeOpenWebURLAction {
        get { self[PiCodeOpenWebURLKey.self] }
        set { self[PiCodeOpenWebURLKey.self] = newValue }
    }
}

/// Routes `picode://` links to the file handler and http(s) links through the
/// app's browser link-routing policy (falling back to the system browser).
struct PiCodeLinkHandler: ViewModifier {
    @Environment(\.piCodeOpenFile) private var openFile
    @Environment(\.piCodeOpenWebURL) private var openWebURL

    func body(content: Content) -> some View {
        content.environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "picode" else {
                openWebURL(url)
                return .handled
            }
            let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let path = components?.queryItems?.first(where: { $0.name == "path" })?.value
            let line = components?.queryItems?.first(where: { $0.name == "line" })?.value.flatMap(Int.init)
            if let path {
                openFile(path, line)
            }
            return .handled
        })
    }
}

extension View {
    func handlesPiCodeLinks() -> some View { modifier(PiCodeLinkHandler()) }
}

// MARK: - Markdown

struct MarkdownView: View, Equatable {
    var text: String
    var isStreaming: Bool = false

    @State private var fadeSession = StreamingFadeSession()

    nonisolated static func == (lhs: MarkdownView, rhs: MarkdownView) -> Bool {
        lhs.text == rhs.text && lhs.isStreaming == rhs.isStreaming
    }

    /// Softened inline code pill (`AppTheme.inlineCodeFill` + 90% primary text)
    /// and crisp link styling shared between block and inline Markdown surfaces.
    nonisolated static let inlineStyle: InlineStyle = InlineStyle()
        .code(
            .font(Typography.codeBlock.weight(.regular)),
            .foregroundColor(Color.primary.opacity(0.90)),
            .backgroundColor(AppTheme.inlineCodeFill)
        )
        .strong(.fontWeight(.semibold))
        .link(.foregroundColor(.blue), .underlineStyle(.single))

    var body: some View {
        let prepared = MarkdownFileLinkPreprocessor.preprocess(text)
        StructuredText(markdown: prepared)
            .font(Typography.body)
            .textual.structuredTextStyle(
                PiStructuredTextStyle(
                    isStreaming: isStreaming,
                    codeBlockStyle: PiCodeBlockStyle(isStreaming: isStreaming)
                )
            )
            .environment(\.streamingFadeSession, fadeSession)
            .textual.highlighterTheme(.default)
            .textual.textSelection(.enabled)
            .handlesPiCodeLinks()
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Inline-only Markdown view backed by Textual (`InlineText`) for single-block
/// surfaces like system notices in the transcript.
struct MarkdownInlineView: View {
    var source: String

    var body: some View {
        InlineText(markdown: MarkdownFileLinkPreprocessor.preprocess(source))
            .textual.inlineStyle(MarkdownView.inlineStyle)
            .textual.textSelection(.enabled)
            .handlesPiCodeLinks()
    }
}

// MARK: - Streaming Per-Glyph Fade-In

/// Tracks per-glyph birth timestamps for a single rendered Markdown text block so newly
/// streamed tokens glide in smoothly with a left-to-right ease wave instead of snapping
/// abruptly, while historical non-streaming blocks pay zero animation overhead.
@MainActor
final class StreamingTextRevealTracker {
    /// Duration over which each newly arrived glyph fades from 0 → 1 opacity.
    nonisolated static let fadeDuration: TimeInterval = 0.24
    /// Stagger delay between adjacent glyphs in normal streaming chunks.
    nonisolated static let perGlyphStagger: TimeInterval = 0.015
    /// Upper bound on total stagger spread for a single burst so large chunks feel
    /// crisp and never lag behind the incoming stream.
    nonisolated static let maxBatchStaggerSpan: TimeInterval = 0.14
    /// Cap on how far ahead of wall-clock `now` consecutive chunks may queue.
    nonisolated static let maxLeadLag: TimeInterval = 0.09

    private(set) var birthTimes: [TimeInterval] = []
    private(set) var fadeUntil: TimeInterval = 0
    private(set) var wasEverStreaming = false
    private var hasRecordedInitialSnapshot = false

    func recordSliceCount(_ count: Int, isStreaming: Bool, now: TimeInterval) {
        let clampedCount = max(0, count)
        if !hasRecordedInitialSnapshot {
            hasRecordedInitialSnapshot = true
            if isStreaming {
                wasEverStreaming = true
                appendStaggeredBirths(count: clampedCount, now: now)
            } else {
                // Historical message loaded from disk: immediately fully visible.
                birthTimes = Array(repeating: -.infinity, count: clampedCount)
                fadeUntil = 0
            }
            return
        }

        if isStreaming {
            wasEverStreaming = true
        }

        if clampedCount > birthTimes.count {
            let added = clampedCount - birthTimes.count
            if isStreaming || wasEverStreaming {
                appendStaggeredBirths(count: added, now: now)
            } else {
                birthTimes.append(contentsOf: repeatElement(-.infinity, count: added))
            }
        } else if clampedCount < birthTimes.count {
            // Markdown delimiter resolution (e.g. `**bold**` collapsing `*` markers) can
            // shrink the rendered glyph count; trim trailing entries without blinking.
            birthTimes.removeLast(birthTimes.count - clampedCount)
        }
    }

    func isAnimating(at now: TimeInterval) -> Bool {
        wasEverStreaming && fadeUntil > now
    }

    private func appendStaggeredBirths(count added: Int, now: TimeInterval) {
        guard added > 0 else { return }
        let step: TimeInterval = added > 1
            ? min(Self.perGlyphStagger, Self.maxBatchStaggerSpan / Double(added - 1))
            : 0
        let baseStart: TimeInterval = if let lastBirth = birthTimes.last, lastBirth.isFinite {
            min(max(now, lastBirth + step), now + Self.maxLeadLag)
        } else {
            now
        }

        birthTimes.reserveCapacity(birthTimes.count + added)
        for offset in 0..<added {
            birthTimes.append(baseStart + Double(offset) * step)
        }
        if let newest = birthTimes.last {
            fadeUntil = max(fadeUntil, newest + Self.fadeDuration)
        }
    }

    nonisolated static func countSlices(in layouts: Text.LayoutKey.Value) -> Int {
        var total = 0
        for anchored in layouts {
            for line in anchored.layout {
                for run in line {
                    total += run.count
                }
            }
        }
        return total
    }

    /// Computes smoothstep opacity (`t²(3 - 2t)`) for glyph `index` at wall-clock `now`.
    nonisolated static func opacity(
        forSliceAt index: Int,
        birthTimes: [TimeInterval],
        now: TimeInterval,
        fadeDuration: TimeInterval = StreamingTextRevealTracker.fadeDuration,
        hidesUnregisteredTail: Bool
    ) -> Double {
        guard index < birthTimes.count else {
            return hidesUnregisteredTail ? 0 : 1
        }
        let birth = birthTimes[index]
        guard birth.isFinite else { return 1 }
        let elapsed = now - birth
        if elapsed <= 0 { return 0 }
        if elapsed >= fadeDuration { return 1 }
        let t = elapsed / fadeDuration
        return t * t * (3 - 2 * t)
    }
}

/// Preserves heading reveal continuity across Textual's `.id(content.slugified())` rebuilds
/// while a Markdown heading is streaming character by character.
@MainActor
final class StreamingFadeSession {
    private struct ActiveHeading {
        let level: Int
        let tracker: StreamingTextRevealTracker
        var lastSliceCount: Int
        var lastUpdated: TimeInterval
    }

    private var activeHeading: ActiveHeading?

    func peekActiveHeadingTracker(level: Int) -> StreamingTextRevealTracker? {
        guard let activeHeading, activeHeading.level == level else { return nil }
        return activeHeading.tracker
    }

    func acquireHeadingTracker(
        level: Int,
        sliceCount: Int,
        isStreaming: Bool,
        now: TimeInterval
    ) -> StreamingTextRevealTracker {
        if var existing = activeHeading,
           existing.level == level,
           sliceCount >= max(0, existing.lastSliceCount - 2),
           now - existing.lastUpdated < 2.0 {
            existing.tracker.recordSliceCount(sliceCount, isStreaming: isStreaming, now: now)
            existing.lastSliceCount = sliceCount
            existing.lastUpdated = now
            activeHeading = existing
            return existing.tracker
        }

        let fresh = StreamingTextRevealTracker()
        fresh.recordSliceCount(sliceCount, isStreaming: isStreaming, now: now)
        if isStreaming {
            activeHeading = ActiveHeading(
                level: level,
                tracker: fresh,
                lastSliceCount: sliceCount,
                lastUpdated: now
            )
        }
        return fresh
    }
}

private struct StreamingFadeSessionKey: EnvironmentKey {
    static let defaultValue: StreamingFadeSession? = nil
}

private extension EnvironmentValues {
    var streamingFadeSession: StreamingFadeSession? {
        get { self[StreamingFadeSessionKey.self] }
        set { self[StreamingFadeSessionKey.self] = newValue }
    }
}

/// GPU-native SwiftUI `TextRenderer` drawing each streamed glyph slice with its smoothstep
/// fade-in opacity, falling back to fast full-line drawing once settled.
private struct StreamingFadeTextRenderer: TextRenderer {
    let birthTimes: [TimeInterval]
    let now: TimeInterval
    let fadeDuration: TimeInterval
    let hidesUnregisteredTail: Bool
    let isPassthrough: Bool

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        if isPassthrough {
            for line in layout {
                context.draw(line)
            }
            return
        }

        var sliceIndex = 0
        for line in layout {
            for run in line {
                for slice in run {
                    let alpha = StreamingTextRevealTracker.opacity(
                        forSliceAt: sliceIndex,
                        birthTimes: birthTimes,
                        now: now,
                        fadeDuration: fadeDuration,
                        hidesUnregisteredTail: hidesUnregisteredTail
                    )
                    if alpha >= 0.999 {
                        context.draw(slice)
                    } else if alpha > 0.001 {
                        var copy = context
                        copy.opacity = alpha
                        copy.draw(slice)
                    }
                    sliceIndex += 1
                }
            }
        }
    }
}

/// Applies per-glyph soft fade-in to a stably-identified Markdown text block (paragraph,
/// code block, or table cell). Completely transparent for historical non-streaming blocks
/// and when Reduce Motion is enabled.
private struct StreamingFadeTextModifier: ViewModifier {
    let isStreaming: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var tracker = StreamingTextRevealTracker()
    @State private var trackedVersion = 0
    @State private var isAnimating = false

    func body(content: Content) -> some View {
        let shouldManageFade = !reduceMotion && (isStreaming || tracker.wasEverStreaming)
        if shouldManageFade {
            let _ = trackedVersion
            TimelineView(.animation(paused: !isAnimating)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let fadeActive = tracker.isAnimating(at: now)
                content
                    .textRenderer(
                        StreamingFadeTextRenderer(
                            birthTimes: tracker.birthTimes,
                            now: now,
                            fadeDuration: StreamingTextRevealTracker.fadeDuration,
                            hidesUnregisteredTail: isStreaming,
                            isPassthrough: !fadeActive && !isStreaming
                        )
                    )
                    .onChange(of: fadeActive, initial: true) { _, stillActive in
                        if !stillActive && isAnimating {
                            isAnimating = false
                        }
                    }
            }
            .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                let sliceCount = StreamingTextRevealTracker.countSlices(in: layouts)
                Color.clear
                    .onChange(of: sliceCount, initial: true) { _, newCount in
                        let now = Date.timeIntervalSinceReferenceDate
                        tracker.recordSliceCount(newCount, isStreaming: isStreaming, now: now)
                        trackedVersion &+= 1
                        isAnimating = tracker.isAnimating(at: now)
                    }
            }
        } else {
            content
        }
    }
}

/// Heading-specific wrapper that preserves glyph birth times across Textual's slug `.id()`
/// recreations while a heading streams in.
private struct StreamingHeadingFadeModifier: ViewModifier {
    let isStreaming: Bool
    let level: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.streamingFadeSession) private var session
    @State private var boundTracker: StreamingTextRevealTracker?
    @State private var trackedVersion = 0
    @State private var isAnimating = false

    func body(content: Content) -> some View {
        let activeTracker = boundTracker ?? (isStreaming ? session?.peekActiveHeadingTracker(level: level) : nil)
        let shouldManageFade = !reduceMotion && (isStreaming || (activeTracker?.wasEverStreaming == true))
        if shouldManageFade {
            let _ = trackedVersion
            TimelineView(.animation(paused: !isAnimating)) { timeline in
                let now = timeline.date.timeIntervalSinceReferenceDate
                let fadeActive = activeTracker?.isAnimating(at: now) ?? isStreaming
                content
                    .textRenderer(
                        StreamingFadeTextRenderer(
                            birthTimes: activeTracker?.birthTimes ?? [],
                            now: now,
                            fadeDuration: StreamingTextRevealTracker.fadeDuration,
                            hidesUnregisteredTail: isStreaming,
                            isPassthrough: !fadeActive && !isStreaming
                        )
                    )
                    .onChange(of: fadeActive, initial: true) { _, stillActive in
                        if !stillActive && isAnimating {
                            isAnimating = false
                        }
                    }
            }
            .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                let sliceCount = StreamingTextRevealTracker.countSlices(in: layouts)
                Color.clear
                    .onChange(of: sliceCount, initial: true) { _, newCount in
                        let now = Date.timeIntervalSinceReferenceDate
                        let resolved: StreamingTextRevealTracker
                        if let existing = boundTracker {
                            existing.recordSliceCount(newCount, isStreaming: isStreaming, now: now)
                            resolved = existing
                        } else if let session {
                            resolved = session.acquireHeadingTracker(
                                level: level,
                                sliceCount: newCount,
                                isStreaming: isStreaming,
                                now: now
                            )
                            boundTracker = resolved
                        } else {
                            let fresh = StreamingTextRevealTracker()
                            fresh.recordSliceCount(newCount, isStreaming: isStreaming, now: now)
                            boundTracker = fresh
                            resolved = fresh
                        }
                        trackedVersion &+= 1
                        isAnimating = resolved.isAnimating(at: now)
                    }
            }
        } else {
            content
        }
    }
}

private extension View {
    func streamingTextFade(isStreaming: Bool) -> some View {
        modifier(StreamingFadeTextModifier(isStreaming: isStreaming))
    }

    func streamingHeadingFade(isStreaming: Bool, level: Int) -> some View {
        modifier(StreamingHeadingFadeModifier(isStreaming: isStreaming, level: level))
    }
}

// MARK: - Textual Styles

private struct PiStructuredTextStyle: StructuredText.Style {
    let inlineStyle: InlineStyle = MarkdownView.inlineStyle
    let headingStyle: PiHeadingStyle
    let paragraphStyle: PiParagraphStyle
    let blockQuoteStyle = PiBlockQuoteStyle()
    let codeBlockStyle: PiCodeBlockStyle
    let listItemStyle: StructuredText.DefaultListItemStyle = .default
    let unorderedListMarker: StructuredText.HierarchicalSymbolListMarker = .hierarchical(.disc, .circle, .square)
    let orderedListMarker: StructuredText.DecimalListMarker = .decimal
    let tableStyle: StructuredText.OverflowTableStyle = .overflow
    let tableCellStyle: PiTableCellStyle
    let thematicBreakStyle: StructuredText.GitHubThematicBreakStyle = .gitHub

    init(isStreaming: Bool, codeBlockStyle: PiCodeBlockStyle) {
        self.headingStyle = PiHeadingStyle(isStreaming: isStreaming)
        self.paragraphStyle = PiParagraphStyle(isStreaming: isStreaming)
        self.codeBlockStyle = codeBlockStyle
        self.tableCellStyle = PiTableCellStyle(isStreaming: isStreaming)
    }
}

/// Headings keep `Typography.baseSize` and distinguish hierarchy by weight only,
/// preserving Pie's single-size transcript reading rhythm.
private struct PiHeadingStyle: StructuredText.HeadingStyle {
    let isStreaming: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .streamingHeadingFade(isStreaming: isStreaming, level: configuration.headingLevel)
            .font(configuration.headingLevel == 1 ? Typography.body.weight(.bold) : Typography.bodySemibold)
            .lineSpacing(TranscriptStyle.lineSpacing)
            .textual.blockSpacing(.init(top: configuration.headingLevel <= 2 ? 14 : 10, bottom: 6))
    }
}

private struct PiParagraphStyle: StructuredText.ParagraphStyle {
    let isStreaming: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .streamingTextFade(isStreaming: isStreaming)
            .lineSpacing(TranscriptStyle.lineSpacing)
            .textual.blockSpacing(.init(top: 0, bottom: 12))
    }
}

private struct PiTableCellStyle: StructuredText.TableCellStyle {
    let isStreaming: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .streamingTextFade(isStreaming: isStreaming)
            .fontWeight(configuration.row == 0 ? .semibold : .regular)
            .padding(.vertical, 6)
            .padding(.horizontal, 13)
            .textual.lineSpacing(.fontScaled(0.25))
    }
}

private struct PiBlockQuoteStyle: StructuredText.BlockQuoteStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .top, spacing: 10) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(.tertiary)
                .frame(width: 3)
            configuration.label
                .foregroundStyle(.secondary)
                .lineSpacing(TranscriptStyle.lineSpacing)
        }
        .textual.blockSpacing(.init(top: 0, bottom: 12))
    }
}

// MARK: - Collapsible Code Block Style

struct PiCodeBlockStyle: StructuredText.CodeBlockStyle {
    var isStreaming: Bool

    func makeBody(configuration: Configuration) -> some View {
        PiCodeBlockBodyView(configuration: configuration, isStreaming: isStreaming)
    }
}

private struct PiCodeBlockMetrics: Equatable {
    var lineCount: Int
    var collapsedHeight: CGFloat?

    static let empty = PiCodeBlockMetrics(lineCount: 0, collapsedHeight: nil)

    static func measure(
        from layouts: Text.LayoutKey.Value,
        lineLimit: Int,
        verticalPadding: CGFloat
    ) -> PiCodeBlockMetrics {
        let lines = layouts.flatMap { Array($0.layout) }
        let count = lines.count
        guard count > lineLimit else {
            return PiCodeBlockMetrics(lineCount: count, collapsedHeight: nil)
        }
        let firstTop = lines[0].typographicBounds.rect.minY
        let cutoffBottom = lines[lineLimit - 1].typographicBounds.rect.maxY
        let height = max(1, ceil(cutoffBottom - firstTop)) + verticalPadding * 2
        return PiCodeBlockMetrics(lineCount: count, collapsedHeight: height)
    }
}

/// Interactive non-selectable bar inside a `CodeBlockStyle`.
///
/// Wrapping header/footer buttons in Textual's `Overflow` (with scrolling and
/// selection disabled) publishes their rect to `OverflowFrameKey`, so the outer
/// `StructuredText`'s `NSTextInteractionView` excludes them from hit-testing
/// and buttons remain reliably clickable when `.textual.textSelection(.enabled)`
/// is active.
private struct PiCodeBlockInteractiveBar<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        Overflow { state in
            let width = state.containerWidth.flatMap { $0 > 0 ? $0 : nil }
            content()
                .frame(width: width, alignment: .leading)
        }
        .scrollDisabled(true)
        .scrollIndicators(.hidden)
        .textual.textSelection(.disabled)
    }
}

/// Per-block stateful body rendered inside `StructuredText`'s `BlockContent`
/// (`ForEach(runs.indices, id: \.self)`), preserving each block's expand/collapse
/// state stably by block index across re-renders and streaming transitions.
private struct PiCodeBlockBodyView: View {
    let configuration: StructuredText.CodeBlockStyleConfiguration
    let isStreaming: Bool

    @State private var metrics: PiCodeBlockMetrics = .empty
    @State private var userExpanded: Bool?

    private static let collapsedLineLimit = 24
    private static let verticalPadding: CGFloat = 10
    private static let codeLineSpacing: CGFloat = 3

    private static let estimatedLineHeight: CGFloat = {
        let font = NSFont.monospacedSystemFont(ofSize: Typography.baseSize - 1, weight: .regular)
        return NSLayoutManager().defaultLineHeight(for: font)
    }()

    private static let estimatedCollapsedHeight: CGFloat = {
        CGFloat(collapsedLineLimit) * estimatedLineHeight
            + CGFloat(collapsedLineLimit - 1) * codeLineSpacing
            + verticalPadding * 2
    }()

    private var languageLabel: String {
        SyntaxLanguage(identifier: configuration.languageHint).label
    }

    private var isLongBlock: Bool {
        metrics.lineCount > Self.collapsedLineLimit
    }

    private var isCollapsed: Bool {
        if let userExpanded {
            return !userExpanded
        }
        if isStreaming {
            return false
        }
        return isLongBlock
    }

    /// Short (`<= 24` line) blocks can still be manually folded away via the
    /// header toggle; long (`> 24` line) blocks collapse to a 24-line preview
    /// with a disclosure bar below.
    private var hidesCodeBody: Bool {
        !isLongBlock && userExpanded == false
    }

    private var activeMaxHeight: CGFloat? {
        if isStreaming {
            return (isLongBlock && userExpanded == false)
                ? (metrics.collapsedHeight ?? Self.estimatedCollapsedHeight)
                : nil
        }
        if metrics.lineCount == 0 && userExpanded != true {
            return Self.estimatedCollapsedHeight
        }
        if isLongBlock && isCollapsed {
            return metrics.collapsedHeight ?? Self.estimatedCollapsedHeight
        }
        return nil
    }

    private var remainingLineCount: Int {
        max(0, metrics.lineCount - Self.collapsedLineLimit)
    }

    private func toggleExpansion() {
        userExpanded = isCollapsed
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PiCodeBlockInteractiveBar {
                header
            }

            if !hidesCodeBody {
                Divider()

                Overflow { state in
                    let minWidth = state.containerWidth.flatMap { $0 > 0 ? $0 : nil }
                    configuration.label
                        .streamingTextFade(isStreaming: isStreaming)
                        .font(Typography.codeBlock)
                        .lineSpacing(Self.codeLineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)
                        .padding(.vertical, Self.verticalPadding)
                        .frame(minWidth: minWidth, alignment: .leading)
                        .backgroundPreferenceValue(Text.LayoutKey.self) { layouts in
                            let measured = PiCodeBlockMetrics.measure(
                                from: layouts,
                                lineLimit: Self.collapsedLineLimit,
                                verticalPadding: Self.verticalPadding
                            )
                            Color.clear
                                .onChange(of: measured, initial: true) { _, newValue in
                                    if metrics != newValue {
                                        metrics = newValue
                                    }
                                }
                        }
                        .frame(maxHeight: activeMaxHeight, alignment: .top)
                        .clipped()
                }
            }

            if !isStreaming && isLongBlock {
                Divider()

                PiCodeBlockInteractiveBar {
                    footerToggle
                }
            }
        }
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(.separator.opacity(0.6))
        )
        .textual.blockSpacing(.init(top: 0, bottom: 12))
    }

    private var header: some View {
        HStack(spacing: 8) {
            Text(languageLabel)
                .font(Typography.notice)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if metrics.lineCount > 0, isCollapsed || isLongBlock {
                Text(metrics.lineCount == 1 ? "1 line" : "\(metrics.lineCount) lines")
                    .font(Typography.notice)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }

            Spacer(minLength: 8)

            Button {
                withAnimation(.easeOut(duration: 0.15)) {
                    toggleExpansion()
                }
            } label: {
                HugeIcon(name: isCollapsed ? "arrow-down-01" : "arrow-up-01")
                    .imageScale(.small)
            }
            .buttonStyle(.light)
            .foregroundStyle(.secondary)
            .help(isCollapsed ? "Show this code block" : "Hide this code block")
            .accessibilityLabel(isCollapsed ? "Show code" : "Hide code")

            CopyButton(help: "Copy code") {
                configuration.codeBlock.copyToPasteboard()
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var footerToggle: some View {
        Button {
            withAnimation(.easeOut(duration: 0.15)) {
                toggleExpansion()
            }
        } label: {
            let toggleKey: LocalizedStringKey = if isCollapsed {
                remainingLineCount == 1
                    ? "Show 1 more line"
                    : "Show \(remainingLineCount) more lines"
            } else {
                "Show less"
            }
            HStack(spacing: 6) {
                Label(toggleKey, huge: isCollapsed ? "arrow-down-01" : "arrow-up-01")
                    .font(Typography.notice)
                    .foregroundStyle(isCollapsed ? Color.accentColor : Color.secondary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
