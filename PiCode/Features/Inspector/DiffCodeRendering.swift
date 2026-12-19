//
//  DiffCodeRendering.swift
//  PiCode
//
//  Presentation helpers and subviews for the upgraded native DiffReviewView:
//  - Syntax-highlighted code lines layered with Myers intra-line word-diff
//    fills and in-diff search highlights
//  - Elevated Hunk header bars with function context, hunk stats, and
//    single-hunk Stage / Unstage / Revert actions
//  - Expandable unchanged context separator bars
//  - Compact inline Find bar
//

import AppKit
import SwiftUI

// MARK: - Syntax + Word Diff + Search + Selection AttributedString Builder

enum DiffCodeLineRenderer {
    private static let syntaxHighlightLimit = 4_000

    static func attributedText(
        line: GitDiffLine,
        language: SyntaxLanguage,
        wordRanges: [DiffUTF16Range],
        searchMatches: [DiffSearchMatch],
        activeSearchMatch: DiffSearchMatch?,
        selectionRange: DiffUTF16Range? = nil
    ) -> AttributedString {
        let text = line.text
        var attributed: AttributedString

        if (line.kind == .context || line.kind == .addition || line.kind == .deletion),
           language.family != .plain,
           text.count <= syntaxHighlightLimit {
            attributed = SyntaxHighlighter.highlight(text, language: language)
        } else {
            attributed = AttributedString(text)
        }

        attributed.font = Typography.codeBlockCompact

        if !wordRanges.isEmpty {
            let wordFill: Color? = switch line.kind {
            case .addition: AppTheme.diffAddedWordFill
            case .deletion: AppTheme.diffRemovedWordFill
            default: nil
            }
            if let wordFill {
                for range in wordRanges {
                    applyBackground(wordFill, utf16Range: range, in: text, to: &attributed)
                }
            }
        }

        if !searchMatches.isEmpty {
            for match in searchMatches where match.lineID == line.id {
                let isCurrent = match == activeSearchMatch
                let fill = isCurrent ? Color.orange.opacity(0.55) : Color.yellow.opacity(0.30)
                applyBackground(fill, utf16Range: match.range, in: text, to: &attributed)
            }
        }

        if let selectionRange, selectionRange.length > 0 {
            applyBackground(AppTheme.diffTextSelectionFill, utf16Range: selectionRange, in: text, to: &attributed)
        }

        return attributed
    }

    private static func applyBackground(
        _ color: Color,
        utf16Range: DiffUTF16Range,
        in source: String,
        to attributed: inout AttributedString
    ) {
        guard utf16Range.length > 0,
              let stringRange = Range(utf16Range.nsRange, in: source),
              let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
              let upper = AttributedString.Index(stringRange.upperBound, within: attributed),
              lower < upper else {
            return
        }
        attributed[lower..<upper].backgroundColor = color
    }
}

// MARK: - TextKit Character Hit-Testing for Native Diff Selection

@MainActor
enum DiffTextHitTester {
    static var codeFont: NSFont {
        NSFont.monospacedSystemFont(ofSize: Typography.baseSize - 2, weight: .regular)
    }

    /// Maps a point in a code text view's local coordinate space to a safe
    /// UTF-16 character boundary in `text`, respecting wrapping and CJK/Emoji.
    static func utf16Offset(
        at localPoint: CGPoint,
        in text: String,
        maxWidth: CGFloat,
        wrapsText: Bool
    ) -> Int {
        let nsText = text as NSString
        let length = nsText.length
        guard length > 0 else { return 0 }

        let storage = NSTextStorage(string: text, attributes: [.font: codeFont])
        let layoutManager = NSLayoutManager()
        let containerWidth = wrapsText ? max(1, maxWidth) : CGFloat.greatestFiniteMagnitude
        let container = NSTextContainer(size: NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)

        let used = layoutManager.usedRect(for: container)
        if localPoint.y < 0 { return 0 }
        if localPoint.y > used.maxY { return length }

        let clampedPoint = CGPoint(x: max(0, localPoint.x), y: max(0, localPoint.y))
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: clampedPoint,
            in: container,
            fractionOfDistanceThroughGlyph: &fraction
        )
        var charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        if fraction >= 0.5 && charIndex < length {
            charIndex = nsText.rangeOfComposedCharacterSequence(at: charIndex).upperBound
        } else if charIndex < length {
            charIndex = nsText.rangeOfComposedCharacterSequence(at: charIndex).location
        }
        return min(max(0, charIndex), length)
    }

    /// Expands a UTF-16 offset to the enclosing word/identifier range for double-click selection.
    static func wordRange(around utf16Offset: Int, in text: String) -> DiffUTF16Range? {
        let nsText = text as NSString
        let length = nsText.length
        guard length > 0 else { return nil }
        let clamped = min(max(0, utf16Offset), length - 1)
        let composed = nsText.rangeOfComposedCharacterSequence(at: clamped)
        guard let charRange = Range(composed, in: text), charRange.lowerBound < text.endIndex else {
            return DiffUTF16Range(location: 0, length: length)
        }
        let index = charRange.lowerBound

        let isWordChar: (Character) -> Bool = { ch in
            ch.isLetter || ch.isNumber || ch == "_"
        }
        let targetIsWord = isWordChar(text[index])
        if text[index].isWhitespace {
            return DiffUTF16Range(location: 0, length: length)
        }

        var lower = index
        while lower > text.startIndex {
            let prev = text.index(before: lower)
            if isWordChar(text[prev]) == targetIsWord && !text[prev].isWhitespace {
                lower = prev
            } else {
                break
            }
        }
        var upper = text.index(after: index)
        while upper < text.endIndex {
            if isWordChar(text[upper]) == targetIsWord && !text[upper].isWhitespace {
                upper = text.index(after: upper)
            } else {
                break
            }
        }
        let loc = lower.utf16Offset(in: text)
        let end = upper.utf16Offset(in: text)
        guard end > loc else { return nil }
        return DiffUTF16Range(location: loc, length: end - loc)
    }
}

// MARK: - macOS 27 Concentric Capsule Segmented Control

struct DiffSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: LocalizedStringKey
    var id: Value { value }
}

/// Restrained macOS 27 concentric capsule switcher with sliding spring thumb
/// and monochrome styling that stays quiet alongside syntax-highlighted code.
struct DiffSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [DiffSegmentedOption<Value>]
    var expandsHorizontally: Bool = false

    @Namespace private var selectionNamespace
    @State private var hoveredValue: Value?

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options) { option in
                let isSelected = selection == option.value
                let isHovered = hoveredValue == option.value
                Button {
                    withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                        selection = option.value
                    }
                } label: {
                    Text(option.title)
                        .font(.system(size: 11, weight: isSelected ? .medium : .regular))
                        .foregroundStyle(
                            isSelected
                                ? Color.primary
                                : (isHovered ? Color.primary.opacity(0.88) : Color.secondary)
                        )
                        .lineLimit(1)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3.5)
                        .frame(maxWidth: expandsHorizontally ? .infinity : nil)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(AppTheme.settingsCard)
                                    .overlay(
                                        Capsule()
                                            .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 0.5)
                                    )
                                    .shadow(color: Color.black.opacity(0.08), radius: 1.5, y: 0.5)
                                    .matchedGeometryEffect(id: "activeSegment", in: selectionNamespace)
                            } else if isHovered {
                                Capsule()
                                    .fill(AppTheme.sidebarRowHighlight.opacity(0.5))
                            }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .onHover { inside in
                    if inside {
                        hoveredValue = option.value
                    } else if hoveredValue == option.value {
                        hoveredValue = nil
                    }
                }
            }
        }
        .padding(2.5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.065))
        )
        .overlay(
            Capsule()
                .stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
        )
        .fixedSize(horizontal: !expandsHorizontally, vertical: true)
    }
}

// MARK: - macOS 27 Circular Icon Button

struct DiffCircularIconButton: View {
    var iconName: String
    var iconSize: CGFloat = 13
    var diameter: CGFloat = 24
    var isActive: Bool = false
    var activeColor: Color = .accentColor
    var hoverTint: Color? = nil
    var isDisabled: Bool = false
    var help: LocalizedStringKey
    var accessibilityLabel: LocalizedStringKey? = nil
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HugeIcon(name: iconName, size: iconSize)
                .foregroundStyle(foregroundColor)
                .frame(width: diameter, height: diameter)
                .background(
                    Circle()
                        .fill(backgroundColor)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .opacity(isDisabled ? 0.4 : 1)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help(help)
        .accessibilityLabel(accessibilityLabel ?? help)
    }

    private var foregroundColor: Color {
        if isActive { return activeColor }
        if isHovering && !isDisabled { return hoverTint ?? .primary }
        return .secondary
    }

    private var backgroundColor: Color {
        if isActive { return activeColor.opacity(0.14) }
        if isHovering && !isDisabled {
            return hoverTint.map { $0.opacity(0.13) } ?? AppTheme.sidebarRowHighlight.opacity(0.85)
        }
        return .clear
    }
}

// MARK: - Elevated Hunk Header Bar

struct DiffHunkHeaderRowView: View {
    var rawLine: GitDiffLine
    var hunk: DiffHunk?
    var source: DiffSource
    var ignoreWhitespace: Bool
    var isApplying: Bool
    var contentWidth: CGFloat?
    var onStageHunk: ((DiffHunk) -> Void)?
    var onUnstageHunk: ((DiffHunk) -> Void)?
    var onRevertHunk: ((DiffHunk) -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            if let hunk {
                Text(verbatim: lineRangeLabel(for: hunk.header))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(AppTheme.sidebarRowHighlight.opacity(0.85), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 0.5)
                    )
                    .fixedSize()

                if let heading = hunk.header.sectionHeading {
                    Text(verbatim: heading)
                        .font(Typography.codeBlockCompact)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if hunk.additions > 0 || hunk.deletions > 0 {
                    HStack(spacing: 4) {
                        if hunk.additions > 0 {
                            Text(verbatim: "+\(hunk.additions)")
                                .foregroundStyle(AppTheme.diffAddedAccent)
                        }
                        if hunk.deletions > 0 {
                            Text(verbatim: "-\(hunk.deletions)")
                                .foregroundStyle(AppTheme.diffRemovedAccent)
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .fixedSize()
                }
            } else {
                Text(verbatim: rawLine.text)
                    .font(Typography.codeBlockCompact)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let hunk, hunk.canApply, (source == .workingTree || source == .staged) {
                hunkActionButtons(for: hunk)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .frame(width: contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
        .background(AppTheme.elevated.opacity(0.82))
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.5)).frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.5)).frame(height: 0.5)
        }
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private func hunkActionButtons(for hunk: DiffHunk) -> some View {
        if isApplying {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
        } else if ignoreWhitespace {
            Text("Whitespace ignored")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .help("Turn off Ignore Whitespace to stage or revert individual hunks.")
        } else {
            HStack(spacing: 5) {
                if source == .workingTree {
                    if let onStageHunk {
                        DiffHunkActionPill(
                            title: "Stage",
                            tint: AppTheme.diffAddedAccent,
                            help: "Stage this hunk",
                            action: { onStageHunk(hunk) }
                        )
                    }
                    if let onRevertHunk {
                        DiffHunkActionPill(
                            title: "Revert",
                            tint: AppTheme.diffRemovedAccent,
                            help: "Discard changes in this hunk",
                            action: { onRevertHunk(hunk) }
                        )
                    }
                } else if source == .staged, let onUnstageHunk {
                    DiffHunkActionPill(
                        title: "Unstage",
                        tint: .secondary,
                        help: "Unstage this hunk",
                        action: { onUnstageHunk(hunk) }
                    )
                }
            }
            .opacity(isHovering ? 1 : 0.84)
        }
    }

    private func lineRangeLabel(for header: DiffHunkHeader) -> String {
        if header.newCount > 0 {
            if header.newStart == header.newEnd {
                return "L\(header.newStart)"
            }
            return "L\(header.newStart)–\(header.newEnd)"
        }
        if header.oldStart == header.oldEnd {
            return "−L\(header.oldStart)"
        }
        return "−L\(header.oldStart)–\(header.oldEnd)"
    }
}

private struct DiffHunkActionPill: View {
    var title: LocalizedStringKey
    var tint: Color
    var help: LocalizedStringKey
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 9)
                .padding(.vertical, 2.5)
                .background(
                    Capsule()
                        .fill(tint.opacity(isHovered ? 0.19 : 0.11))
                )
                .overlay(
                    Capsule()
                        .stroke(tint.opacity(isHovered ? 0.36 : 0.22), lineWidth: 0.75)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(help)
    }
}

// MARK: - Expandable Context Separator Row

struct DiffExpandGapRowView: View {
    var gap: DiffContextGap
    var onExpandDown: () -> Void
    var onExpandUp: () -> Void
    var onExpandAll: () -> Void

    private static let step = 20

    var body: some View {
        HStack(spacing: 8) {
            guideRule
                .frame(width: 18)

            if gap.hiddenCount <= 25 {
                DiffExpandPillButton(
                    icon: "arrow-down-01",
                    label: L10n.string("Show \(gap.hiddenCount) unchanged lines"),
                    action: onExpandAll
                )
            } else {
                switch gap.position {
                case .leading:
                    DiffExpandPillButton(
                        icon: "arrow-up-01",
                        label: L10n.string("Expand ↑ \(Self.step)"),
                        action: onExpandUp
                    )
                    expandAllChip
                case .trailing:
                    DiffExpandPillButton(
                        icon: "arrow-down-01",
                        label: L10n.string("Expand ↓ \(Self.step)"),
                        action: onExpandDown
                    )
                    expandAllChip
                case .between:
                    DiffExpandPillButton(
                        icon: "arrow-down-01",
                        label: L10n.string("Expand ↓ \(Self.step)"),
                        action: onExpandDown
                    )
                    expandAllChip
                    DiffExpandPillButton(
                        icon: "arrow-up-01",
                        label: L10n.string("Expand ↑ \(Self.step)"),
                        action: onExpandUp
                    )
                }
            }

            guideRule
                .frame(maxWidth: .infinity)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .background(Color.primary.opacity(0.02))
    }

    private var guideRule: some View {
        Rectangle()
            .fill(AppTheme.cardStroke.opacity(0.45))
            .frame(height: 0.5)
    }

    private var expandAllChip: some View {
        Button(action: onExpandAll) {
            Text(L10n.string("\(gap.hiddenCount) hidden lines"))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Expand all hidden lines")
    }
}

private struct DiffExpandPillButton: View {
    var icon: String
    var label: String
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                HugeIcon(name: icon, size: 10)
                Text(verbatim: label)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(isHovered ? Color.primary : Color.secondary)
            .padding(.horizontal, 9)
            .padding(.vertical, 2.5)
            .background(
                Capsule()
                    .fill(AppTheme.sidebarRowHighlight.opacity(isHovered ? 0.95 : 0.65))
            )
            .overlay(
                Capsule()
                    .stroke(AppTheme.cardStroke.opacity(isHovered ? 0.8 : 0.45), lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - Floating macOS 27 Liquid Glass Find Capsule

struct DiffFindBarView: View {
    @Binding var query: String
    var matchCount: Int
    var currentMatchIndex: Int
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onClose: () -> Void

    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            HugeIcon(name: "search-01", size: 12)
                .foregroundStyle(.secondary)

            TextField("Find in diff…", text: $query)
                .textFieldStyle(.plain)
                .font(.caption)
                .focused($isFieldFocused)
                .onSubmit { onNext() }
                .onExitCommand { onClose() }

            if !query.isEmpty {
                Text(verbatim: matchCount > 0 ? "\(currentMatchIndex + 1)/\(matchCount)" : L10n.string("No matches"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(matchCount > 0 ? .secondary : .tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.sidebarRowHighlight.opacity(0.75), in: Capsule())
                    .fixedSize()
            }

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.6))
                .frame(width: 0.5, height: 14)

            HStack(spacing: 1) {
                DiffCircularIconButton(
                    iconName: "arrow-up-01",
                    iconSize: 11,
                    diameter: 22,
                    isDisabled: matchCount == 0,
                    help: "Previous match",
                    action: onPrevious
                )

                DiffCircularIconButton(
                    iconName: "arrow-down-01",
                    iconSize: 11,
                    diameter: 22,
                    isDisabled: matchCount == 0,
                    help: "Next match",
                    action: onNext
                )

                DiffCircularIconButton(
                    iconName: "cancel-circle",
                    iconSize: 12,
                    diameter: 22,
                    help: "Close search",
                    action: onClose
                )
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 5)
        .padding(.vertical, 4)
        .piGlassSurface(
            in: Capsule(),
            interactive: true,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
        .onAppear { isFieldFocused = true }
    }
}
