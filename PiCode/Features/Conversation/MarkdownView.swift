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
                PiStructuredTextStyle(codeBlockStyle: PiCodeBlockStyle(isStreaming: isStreaming))
            )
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

// MARK: - Textual Styles

private struct PiStructuredTextStyle: StructuredText.Style {
    let inlineStyle: InlineStyle = MarkdownView.inlineStyle
    let headingStyle = PiHeadingStyle()
    let paragraphStyle = PiParagraphStyle()
    let blockQuoteStyle = PiBlockQuoteStyle()
    let codeBlockStyle: PiCodeBlockStyle
    let listItemStyle: StructuredText.DefaultListItemStyle = .default
    let unorderedListMarker: StructuredText.HierarchicalSymbolListMarker = .hierarchical(.disc, .circle, .square)
    let orderedListMarker: StructuredText.DecimalListMarker = .decimal
    let tableStyle: StructuredText.OverflowTableStyle = .overflow
    let tableCellStyle: StructuredText.GitHubTableCellStyle = .gitHub
    let thematicBreakStyle: StructuredText.GitHubThematicBreakStyle = .gitHub
}

/// Headings keep `Typography.baseSize` and distinguish hierarchy by weight only,
/// preserving Pie's single-size transcript reading rhythm.
private struct PiHeadingStyle: StructuredText.HeadingStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(configuration.headingLevel == 1 ? Typography.body.weight(.bold) : Typography.bodySemibold)
            .lineSpacing(TranscriptStyle.lineSpacing)
            .textual.blockSpacing(.init(top: configuration.headingLevel <= 2 ? 14 : 10, bottom: 6))
    }
}

private struct PiParagraphStyle: StructuredText.ParagraphStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineSpacing(TranscriptStyle.lineSpacing)
            .textual.blockSpacing(.init(top: 0, bottom: 12))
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
