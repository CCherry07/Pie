//
//  PiMarkdownStyles.swift
//  PiCode
//
//  Textual `StructuredText.Style` components (headings, paragraphs, blockquotes,
//  tables, and collapsible syntax-highlighted code blocks) extracted from
//  `MarkdownView.swift` for clean separation of concerns.
//

import AppKit
import SwiftUI
import Textual

struct PiStructuredTextStyle: StructuredText.Style {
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

struct PiHeadingStyle: StructuredText.HeadingStyle {
    let isStreaming: Bool

    private func headingFont(for level: Int) -> Font {
        let base = Typography.baseSize
        switch level {
        case 1: return Font.system(size: base + 4, weight: .bold)
        case 2: return Font.system(size: base + 2, weight: .semibold)
        case 3: return Font.system(size: base + 1, weight: .semibold)
        default: return Font.system(size: base, weight: .semibold)
        }
    }

    private func headingSpacing(for level: Int) -> StructuredText.BlockSpacing {
        switch level {
        case 1: return .init(top: 18, bottom: 8)
        case 2: return .init(top: 16, bottom: 7)
        case 3: return .init(top: 12, bottom: 5)
        default: return .init(top: 10, bottom: 4)
        }
    }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(headingFont(for: configuration.headingLevel))
            .lineSpacing(TranscriptStyle.lineSpacing)
            .textual.blockSpacing(headingSpacing(for: configuration.headingLevel))
    }
}

struct PiParagraphStyle: StructuredText.ParagraphStyle {
    let isStreaming: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .lineSpacing(TranscriptStyle.lineSpacing)
            .textual.blockSpacing(.init(top: 0, bottom: 12))
    }
}

struct PiTableCellStyle: StructuredText.TableCellStyle {
    let isStreaming: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(configuration.row == 0 ? .semibold : .regular)
            .padding(.vertical, 6)
            .padding(.horizontal, 13)
            .textual.lineSpacing(.fontScaled(0.25))
    }
}

struct PiBlockQuoteStyle: StructuredText.BlockQuoteStyle {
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

private struct PiCodeBlockBodyView: View {
    let configuration: StructuredText.CodeBlockStyleConfiguration
    let isStreaming: Bool

    @State private var metrics: PiCodeBlockMetrics = .empty
    @State private var userExpanded: Bool?

    private static let collapsedLineLimit = 24
    private static let verticalPadding: CGFloat = 10
    private static let codeLineSpacing: CGFloat = 3

    private var estimatedLineHeight: CGFloat {
        let font = Typography.monospacedNSFont(size: Typography.baseSize - 1, weight: .regular)
        return NSLayoutManager().defaultLineHeight(for: font)
    }

    private var estimatedCollapsedHeight: CGFloat {
        CGFloat(Self.collapsedLineLimit) * estimatedLineHeight
            + CGFloat(Self.collapsedLineLimit - 1) * Self.codeLineSpacing
            + Self.verticalPadding * 2
    }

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

    private var hidesCodeBody: Bool {
        !isLongBlock && userExpanded == false
    }

    private var activeMaxHeight: CGFloat? {
        if isStreaming {
            return (isLongBlock && userExpanded == false)
                ? (metrics.collapsedHeight ?? estimatedCollapsedHeight)
                : nil
        }
        if metrics.lineCount == 0 && userExpanded != true {
            return estimatedCollapsedHeight
        }
        if isLongBlock && isCollapsed {
            return metrics.collapsedHeight ?? estimatedCollapsedHeight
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
