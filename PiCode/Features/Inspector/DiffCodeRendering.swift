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
    private static let baseLineCache = RenderCache<AttributedString>(totalCostLimit: 2_500_000)

    static func attributedText(
        line: GitDiffLine,
        language: SyntaxLanguage,
        wordRanges: [DiffUTF16Range],
        searchMatches: [DiffSearchMatch],
        activeSearchMatch: DiffSearchMatch?,
        selectionRange: DiffUTF16Range? = nil
    ) -> AttributedString {
        let base = cachedBaseAttributedText(
            line: line,
            language: language,
            wordRanges: wordRanges
        )
        let hasSelection = (selectionRange?.length ?? 0) > 0
        guard !searchMatches.isEmpty || hasSelection else {
            return base
        }

        var attributed = base
        let text = line.text

        if !searchMatches.isEmpty {
            for match in searchMatches where match.lineID == line.id {
                let isCurrent = match == activeSearchMatch
                if isCurrent {
                    applyHighlight(
                        background: DiffVisualMetrics.activeSearchMatchTokenFill,
                        foreground: .white,
                        utf16Range: match.range,
                        in: text,
                        to: &attributed
                    )
                } else {
                    applyBackground(
                        DiffVisualMetrics.inactiveSearchMatchTokenFill,
                        utf16Range: match.range,
                        in: text,
                        to: &attributed
                    )
                }
            }
        }

        if let selectionRange, selectionRange.length > 0 {
            applyBackground(AppTheme.diffTextSelectionFill, utf16Range: selectionRange, in: text, to: &attributed)
        }

        return attributed
    }

    private static func cachedBaseAttributedText(
        line: GitDiffLine,
        language: SyntaxLanguage,
        wordRanges: [DiffUTF16Range]
    ) -> AttributedString {
        let theme = SyntaxTheme.active
        let text = line.text
        var prefix = "\(theme.id)\u{1F}\(Int(Typography.baseSize * 10))\u{1F}\(Typography.codeFontFamilyName ?? "")\u{1F}\(language.family.rawValue)\u{1F}\(line.kind)"
        if !wordRanges.isEmpty {
            prefix.append("\u{1F}")
            for range in wordRanges {
                prefix.append("\(range.location):\(range.length),")
            }
        }
        let key = RenderCache<AttributedString>.compactKey(prefix: prefix, content: text)

        return baseLineCache.value(forKey: key, cost: max(16, text.utf8.count)) {
            var attributed: AttributedString
            if (line.kind == .context || line.kind == .addition || line.kind == .deletion),
               language.family != .plain,
               text.count <= syntaxHighlightLimit {
                // Avoid double-caching in SyntaxHighlighter.cache since baseLineCache owns the final attributed line.
                attributed = SyntaxHighlighter.highlight(text, language: language, theme: theme, useCache: false)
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
            return attributed
        }
    }

    private static func applyBackground(
        _ color: Color,
        utf16Range: DiffUTF16Range,
        in source: String,
        to attributed: inout AttributedString
    ) {
        applyHighlight(
            background: color,
            foreground: nil,
            utf16Range: utf16Range,
            in: source,
            to: &attributed
        )
    }

    private static func applyHighlight(
        background: Color,
        foreground: Color?,
        utf16Range: DiffUTF16Range,
        in source: String,
        to attributed: inout AttributedString
    ) {
        guard utf16Range.length > 0 else { return }
        let targetRange: Range<AttributedString.Index>?
        if let direct = Range(utf16Range.nsRange, in: attributed) {
            targetRange = direct
        } else if let stringRange = Range(utf16Range.nsRange, in: source),
                  let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
                  let upper = AttributedString.Index(stringRange.upperBound, within: attributed),
                  lower < upper {
            targetRange = lower..<upper
        } else {
            targetRange = nil
        }
        guard let targetRange else { return }
        attributed[targetRange].backgroundColor = background
        if let foreground {
            attributed[targetRange].foregroundColor = foreground
        }
    }
}

// MARK: - TextKit Character Hit-Testing for Native Diff Selection

@MainActor
enum DiffTextHitTester {
    static var codeFont: NSFont {
        Typography.monospacedNSFont(size: Typography.baseSize - 2, weight: .regular)
    }

    // Reusable scratch TextKit 1 stack (avoids per-pixel drag allocations).
    private static let scratchStorage = NSTextStorage()
    private static let scratchLayoutManager: NSLayoutManager = {
        let lm = NSLayoutManager()
        scratchStorage.addLayoutManager(lm)
        lm.addTextContainer(scratchContainer)
        return lm
    }()
    private static let scratchContainer: NSTextContainer = {
        let tc = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude))
        tc.lineFragmentPadding = 0
        return tc
    }()

    private static var cachedAdvanceKey: String = ""
    private static var cachedMonoAdvance: CGFloat = 0

    private static func monospacedASCIIAdvance(for font: NSFont) -> CGFloat {
        let key = "\(font.fontName):\(font.pointSize)"
        if key == cachedAdvanceKey, cachedMonoAdvance > 0 {
            return cachedMonoAdvance
        }
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        if width > 0 {
            cachedAdvanceKey = key
            cachedMonoAdvance = width
        }
        return width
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
        if localPoint.y < 0 { return 0 }

        let font = codeFont

        // O(1) fast path for single-line unwrapped printable ASCII (no tabs/CJK/emoji).
        if !wrapsText && text.utf8.allSatisfy({ $0 >= 0x20 && $0 < 0x7F }) {
            let advance = monospacedASCIIAdvance(for: font)
            if advance > 0 {
                let col = Int(round(max(0, localPoint.x) / advance))
                return min(max(0, col), length)
            }
        }

        let containerWidth = wrapsText ? max(1, maxWidth) : CGFloat.greatestFiniteMagnitude
        scratchContainer.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
        scratchStorage.setAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        let layoutManager = scratchLayoutManager
        layoutManager.ensureLayout(for: scratchContainer)

        let used = layoutManager.usedRect(for: scratchContainer)
        if localPoint.y > used.maxY { return length }

        let clampedPoint = CGPoint(x: max(0, localPoint.x), y: max(0, localPoint.y))
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: clampedPoint,
            in: scratchContainer,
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

enum DiffSegmentedStyle: Equatable {
    /// Standalone floating macOS 27 Liquid Glass capsule with luminous sliding thumb.
    case liquidGlass
    /// Compact monochrome capsule embedded inside an already-glass container (avoids glass-on-glass).
    case embedded
}

/// Restrained macOS 27 concentric capsule switcher with sliding spring thumb.
/// Uses `.liquidGlass` when floating directly in a `GlassEffectContainer`, or
/// `.embedded` when nested inside an existing glass card.
struct DiffSegmentedControl<Value: Hashable>: View {
    @Binding var selection: Value
    var options: [DiffSegmentedOption<Value>]
    var expandsHorizontally: Bool = false
    var style: DiffSegmentedStyle = .embedded

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride
    @Namespace private var selectionNamespace
    @State private var hoveredValue: Value?

    private var usesSolidFallback: Bool {
        reduceTransparency || reduceTransparencyOverride
    }

    var body: some View {
        let content = HStack(spacing: 2) {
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
                        .padding(.horizontal, 10)
                        .padding(.vertical, style == .liquidGlass ? 4 : 3.5)
                        .frame(maxWidth: expandsHorizontally ? .infinity : nil)
                        .background {
                            if isSelected {
                                activeSegmentBackground
                                    .matchedGeometryEffect(id: "activeSegment", in: selectionNamespace)
                            } else if isHovered {
                                Capsule()
                                    .fill(
                                        style == .liquidGlass && !usesSolidFallback
                                            ? Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055)
                                            : AppTheme.sidebarRowHighlight.opacity(0.5)
                                    )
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
        .padding(style == .liquidGlass ? 3 : 2.5)
        .fixedSize(horizontal: !expandsHorizontally, vertical: true)

        switch style {
        case .liquidGlass:
            content
                .piGlassSurface(
                    in: Capsule(),
                    interactive: true,
                    fallbackFill: AppTheme.elevated,
                    fallbackStroke: AppTheme.cardStroke,
                    fallbackShadow: AppTheme.composerShadow
                )
        case .embedded:
            content
                .background(
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
                )
                .overlay(
                    Capsule()
                        .stroke(AppTheme.cardStroke.opacity(0.5), lineWidth: 0.5)
                )
        }
    }

    private var activeSegmentBackground: some View {
        DiffSlidingCapsuleThumb(
            usesSolidFallback: usesSolidFallback,
            isLiquidGlass: style == .liquidGlass
        )
    }
}

/// Shared sliding capsule thumb used across `DiffSegmentedControl`
/// and `DiffLayoutControlGroup`.
struct DiffSlidingCapsuleThumb: View {
    var usesSolidFallback: Bool = false
    var isLiquidGlass: Bool = false

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if !usesSolidFallback {
            Capsule()
                .fill(
                    isLiquidGlass
                        ? LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.22), Color.white.opacity(0.11)]
                                : [Color.white.opacity(0.72), Color.white.opacity(0.42)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                        : LinearGradient(
                            colors: colorScheme == .dark
                                ? [Color.white.opacity(0.19), Color.white.opacity(0.11)]
                                : [Color.white.opacity(0.95), Color.white.opacity(0.78)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: colorScheme == .dark
                                    ? [Color.white.opacity(0.32), Color.white.opacity(0.08)]
                                    : [Color.white.opacity(0.96), Color.black.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
                .shadow(
                    color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.07),
                    radius: colorScheme == .dark ? 2.5 : 2,
                    y: 0.75
                )
        } else {
            Capsule()
                .fill(AppTheme.settingsCard)
                .overlay(
                    Capsule()
                        .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 1.5, y: 0.5)
        }
    }
}

// MARK: - macOS 27 Circular Icon Button

struct DiffCircularIconButton: View {
    var iconName: String = ""
    var systemImage: String? = nil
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
            Group {
                if let systemImage {
                    Image(systemName: systemImage)
                        .font(.system(size: iconSize, weight: .medium))
                } else {
                    HugeIcon(name: iconName, size: iconSize)
                }
            }
            .foregroundStyle(foregroundColor)
            .frame(width: diameter, height: diameter)
            .background(
                Circle()
                    .fill(backgroundColor)
            )
            .overlay {
                if isActive {
                    Circle()
                        .strokeBorder(activeColor.opacity(0.28), lineWidth: 0.75)
                }
            }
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

// MARK: - Unified Flat Diff Visual Metrics & Gutter Helpers

/// Monotonically-tokenized scroll request so repeated jumps to the same row ID
/// (e.g. multiple search matches on one line, or refocusing after scrolling away)
/// always fire `ScrollViewReader`'s `onChange`.
struct DiffScrollTarget: Equatable, Sendable {
    var id: String
    var token: Int
}

enum DiffVisualMetrics {
    static let unifiedGutterWidth: CGFloat = 48
    static let splitGutterWidth: CGFloat = 40
    static let minimumLineHeight: CGFloat = 20

    /// Vertically centers the target diff line without drifting horizontally on
    /// 2D `ScrollView([.vertical, .horizontal])` canvases when line wrapping is off.
    static let scrollAnchor = UnitPoint(x: 0, y: 0.5)

    static let activeSearchMatchAccent = Color(red: 0.94, green: 0.48, blue: 0.06)
    static let activeSearchMatchTokenFill = Color(red: 0.94, green: 0.48, blue: 0.06)
    static let inactiveSearchMatchTokenFill = Color.yellow.opacity(0.34)
    static let activeSearchMatchRowWash = Color.orange.opacity(0.11)
    static let activeSearchMatchHairline = Color.orange.opacity(0.35)

    @ViewBuilder
    static func gutterRule(
        for kind: GitDiffLine.Kind,
        isSelected: Bool = false,
        isSearchFocused: Bool = false
    ) -> some View {
        if isSelected {
            Rectangle()
                .fill(AppTheme.diffSelectionAccent)
                .frame(width: 2.5)
        } else if isSearchFocused {
            Rectangle()
                .fill(activeSearchMatchAccent)
                .frame(width: 2.5)
        } else {
            switch kind {
            case .addition:
                Rectangle()
                    .fill(AppTheme.diffAddedAccent)
                    .frame(width: 2.5)
            case .deletion:
                Rectangle()
                    .fill(AppTheme.diffRemovedAccent)
                    .frame(width: 2.5)
            default:
                Rectangle()
                    .fill(AppTheme.cardStroke.opacity(0.55))
                    .frame(width: 1)
            }
        }
    }

    static func codeBackground(for kind: GitDiffLine.Kind, isSelected: Bool = false) -> Color {
        if isSelected { return AppTheme.diffSelectionFill }
        switch kind {
        case .addition: return AppTheme.diffAddedFill
        case .deletion: return AppTheme.diffRemovedFill
        default: return .clear
        }
    }

    static func lineRangeLabel(for header: DiffHunkHeader) -> String {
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

// MARK: - Shared Flat Diff Controls (Used by both TurnDiffReviewView and DiffReviewView)

struct DiffSourceSegmentedControl: View {
    @Binding var selection: DiffSource

    var body: some View {
        DiffSegmentedControl(
            selection: $selection,
            options: [
                DiffSegmentedOption(value: DiffSource.workingTree, title: "Working Tree"),
                DiffSegmentedOption(value: DiffSource.staged, title: "Staged"),
                DiffSegmentedOption(value: DiffSource.sessionWrite, title: "Session Write")
            ],
            style: .embedded
        )
    }
}

struct DiffLayoutControlGroup: View {
    @Binding var selection: DiffLayoutMode
    var isSplitFallback: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride
    @Namespace private var selectionNamespace
    @State private var hoveredMode: DiffLayoutMode?

    private var usesSolidFallback: Bool {
        reduceTransparency || reduceTransparencyOverride
    }

    var body: some View {
        HStack(spacing: 5) {
            HStack(spacing: 2) {
                modeButton(
                    .unified,
                    help: "Unified"
                )
                modeButton(
                    .split,
                    help: isSplitFallback
                        ? "Split view requires at least 400 pt of width; showing Unified instead."
                        : "Split"
                )
            }
            .padding(2.5)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
            )
            .overlay(
                Capsule()
                    .stroke(AppTheme.cardStroke.opacity(0.5), lineWidth: 0.5)
            )
            .fixedSize()

            if isSplitFallback {
                HugeIcon(name: "information-circle", size: 13)
                    .foregroundStyle(.secondary)
                    .help("Split view requires at least 400 pt of width; showing Unified instead.")
                    .accessibilityLabel("Split view requires at least 400 pt of width; showing Unified instead.")
            }
        }
    }

    private func modeButton(
        _ mode: DiffLayoutMode,
        help: LocalizedStringKey
    ) -> some View {
        let isSelected = selection == mode
        let isHovered = hoveredMode == mode

        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                selection = mode
            }
        } label: {
            DiffLayoutModeIcon(mode: mode)
                .foregroundStyle(
                    isSelected
                        ? Color.primary
                        : (isHovered ? Color.primary.opacity(0.88) : Color.secondary)
                )
                .frame(width: 26, height: 20)
                .background {
                    if isSelected {
                        selectedThumbBackground
                            .matchedGeometryEffect(id: "diffLayoutModeThumb", in: selectionNamespace)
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
                hoveredMode = mode
            } else if hoveredMode == mode {
                hoveredMode = nil
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }

    private var selectedThumbBackground: some View {
        DiffSlidingCapsuleThumb(usesSolidFallback: usesSolidFallback)
    }
}

/// Shared right-hand diff toolbar cluster (selection badge, Ignore Whitespace dismiss
/// chip, Hunk stepper, and Unified/Split layout toggle) used by `DiffReviewView`,
/// `TurnDiffReviewView`, and `ToolDiffReviewView`.
struct DiffRightControlsCluster: View {
    var selectionLineCount: Int? = nil
    var showsIgnoreWhitespaceChip: Bool = false
    var onClearIgnoreWhitespace: (() -> Void)? = nil
    var hunkCount: Int
    var currentHunkIndex: Int
    var onPreviousHunk: () -> Void
    var onNextHunk: () -> Void
    @Binding var layoutMode: DiffLayoutMode
    var isSplitFallback: Bool

    var body: some View {
        HStack(spacing: 6) {
            if let selectionLineCount, selectionLineCount > 1 {
                Text(L10n.string("Selected \(selectionLineCount) lines"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(AppTheme.diffSelectionAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(AppTheme.diffSelectionFill))
                    .overlay(
                        Capsule()
                            .strokeBorder(AppTheme.diffSelectionAccent.opacity(0.28), lineWidth: 0.75)
                    )
                    .fixedSize()
            }

            if showsIgnoreWhitespaceChip, let onClearIgnoreWhitespace {
                Button(action: onClearIgnoreWhitespace) {
                    HStack(spacing: 4) {
                        Text("Ignore Whitespace")
                            .font(.system(size: 10.5, weight: .medium))
                        HugeIcon(name: "cancel-circle", size: 10)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(Color.primary.opacity(0.055)))
                    .overlay(
                        Capsule()
                            .strokeBorder(AppTheme.cardStroke.opacity(0.5), lineWidth: 0.5)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            if hunkCount > 1 {
                DiffHunkStepperControl(
                    currentIndex: currentHunkIndex,
                    totalCount: hunkCount,
                    onPrevious: onPreviousHunk,
                    onNext: onNextHunk
                )
            }

            DiffLayoutControlGroup(
                selection: $layoutMode,
                isSplitFallback: isSplitFallback
            )
        }
    }
}

/// Shared viewer-settings gear menu across `DiffReviewView` and `ToolDiffReviewView`.
struct DiffHeaderSettingsMenu: View {
    @Binding var wrapsText: Bool
    var ignoreWhitespace: Binding<Bool>? = nil
    var showRawHeaders: Binding<Bool>? = nil
    var allowsIgnoreWhitespace: Bool = false

    @State private var isHovering = false

    var body: some View {
        Menu {
            Toggle(isOn: $wrapsText) {
                Label("Text Wrap", huge: "text-align-left")
            }
            if allowsIgnoreWhitespace, let ignoreWhitespace {
                Toggle(isOn: ignoreWhitespace) {
                    Label("Ignore Whitespace", huge: "shrink")
                }
            }
            if let showRawHeaders {
                Divider()
                Toggle(isOn: showRawHeaders) {
                    Text("Show Raw Git Headers")
                }
            }
        } label: {
            HugeIcon(name: "settings-02", size: 13)
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isHovering ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help("Viewer settings")
        .accessibilityLabel("Viewer settings")
    }
}

/// Shared helper that folds a `diff --session` step header with its immediately
/// following single hunk (when that hunk has no distinct function heading).
enum DiffSessionStepMerger {
    static func merge(
        rawItems: [DiffDisplayItem],
        hunksByID: [Int: DiffHunk],
        source: DiffSource,
        showRawHeaders: Bool
    ) -> (items: [DiffDisplayItem], attachedByMetadataID: [Int: DiffHunk]) {
        guard source == .sessionWrite && !showRawHeaders else {
            return (rawItems, [:])
        }
        var attached: [Int: DiffHunk] = [:]
        var absorbedHunkIDs: Set<Int> = []
        for index in rawItems.indices {
            guard case .line(let metaLine) = rawItems[index],
                  metaLine.kind == .metadata,
                  DiffSessionStepHeader.parse(metaLine.text) != nil,
                  index + 1 < rawItems.count,
                  case .line(let nextLine) = rawItems[index + 1],
                  nextLine.kind == .hunk,
                  let hunk = hunksByID[nextLine.id],
                  hunk.header.sectionHeading == nil else {
                continue
            }
            attached[metaLine.id] = hunk
            absorbedHunkIDs.insert(nextLine.id)
        }
        let filtered = absorbedHunkIDs.isEmpty
            ? rawItems
            : rawItems.filter { item in
                guard case .line(let line) = item, line.kind == .hunk else { return true }
                return !absorbedHunkIDs.contains(line.id)
            }
        return (filtered, attached)
    }
}

/// Crisp rounded-stroke layout glyph matching Hugeicons stroke weight:
/// single-column lines for `.unified` and two side-by-side columns for `.split`.
private struct DiffLayoutModeIcon: View {
    var mode: DiffLayoutMode

    var body: some View {
        Canvas { context, size in
            let strokeStyle = StrokeStyle(lineWidth: 1.25, lineCap: .round, lineJoin: .round)
            let frameRect = CGRect(
                x: 0.75,
                y: 1.25,
                width: size.width - 1.5,
                height: size.height - 2.5
            )
            let border = Path(roundedRect: frameRect, cornerRadius: 2.5)
            context.stroke(border, with: .foreground, style: strokeStyle)

            switch mode {
            case .unified:
                let leftX = frameRect.minX + 2.75
                let topY = frameRect.minY + frameRect.height * 0.36
                let bottomY = frameRect.minY + frameRect.height * 0.66
                var lines = Path()
                lines.move(to: CGPoint(x: leftX, y: topY))
                lines.addLine(to: CGPoint(x: frameRect.maxX - 2.75, y: topY))
                lines.move(to: CGPoint(x: leftX, y: bottomY))
                lines.addLine(to: CGPoint(x: frameRect.maxX - 4.25, y: bottomY))
                context.stroke(lines, with: .foreground, style: strokeStyle)

            case .split:
                let midX = frameRect.midX
                var divider = Path()
                divider.move(to: CGPoint(x: midX, y: frameRect.minY))
                divider.addLine(to: CGPoint(x: midX, y: frameRect.maxY))
                context.stroke(divider, with: .foreground, style: strokeStyle)
            }
        }
        .frame(width: 14, height: 13)
    }
}

struct DiffHunkStepperControl: View {
    var currentIndex: Int
    var totalCount: Int
    var onPrevious: () -> Void
    var onNext: () -> Void

    var body: some View {
        let clampedCurrent = totalCount > 0 ? min(max(currentIndex, 0) + 1, totalCount) : 0
        HStack(spacing: 1) {
            DiffCircularIconButton(
                iconName: "arrow-up-01",
                iconSize: 11,
                diameter: 20,
                isDisabled: totalCount <= 1,
                help: "Previous hunk",
                action: onPrevious
            )

            Text(verbatim: "\(clampedCurrent)/\(totalCount)")
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(.secondary)
                .padding(.horizontal, 3)
                .fixedSize()

            DiffCircularIconButton(
                iconName: "arrow-down-01",
                iconSize: 11,
                diameter: 20,
                isDisabled: totalCount <= 1,
                help: "Next hunk",
                action: onNext
            )
        }
        .padding(.horizontal, 3)
        .padding(.vertical, 2)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.055))
        )
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.cardStroke.opacity(0.5), lineWidth: 0.5)
        )
        .fixedSize()
    }
}

// MARK: - Session Step Header Parsing & Metadata Row

struct DiffSessionStepHeader: Equatable, Sendable {
    var stepBadge: String
    var toolLabel: String
    var path: String

    /// Parses `diff --session #1 (codemode · write) src/index.css` into a quiet
    /// structured header so session-write patches don't expose raw protocol text.
    static func parse(_ rawLine: String) -> DiffSessionStepHeader? {
        let prefix = "diff --session "
        guard rawLine.hasPrefix(prefix) else { return nil }
        let rest = rawLine.dropFirst(prefix.count)
        guard let openParen = rest.firstIndex(of: "("),
              let closeParen = rest[openParen...].firstIndex(of: ")") else {
            return nil
        }
        let stepBadge = rest[..<openParen].trimmingCharacters(in: .whitespaces)
        let toolStart = rest.index(after: openParen)
        let toolLabel = rest[toolStart..<closeParen].trimmingCharacters(in: .whitespaces)
        let pathStart = rest.index(after: closeParen)
        let path = rest[pathStart...].trimmingCharacters(in: .whitespaces)
        guard !stepBadge.isEmpty, !toolLabel.isEmpty else { return nil }
        return DiffSessionStepHeader(stepBadge: stepBadge, toolLabel: toolLabel, path: path)
    }
}

struct DiffMetadataRowView: View {
    var line: GitDiffLine
    var attachedHunk: DiffHunk? = nil
    var gutterWidth: CGFloat = DiffVisualMetrics.unifiedGutterWidth
    var contentWidth: CGFloat? = nil

    var body: some View {
        let parsedSession = DiffSessionStepHeader.parse(line.text)

        HStack(spacing: 0) {
            if gutterWidth > 0 {
                Color.clear
                    .frame(width: gutterWidth)
            }

            HStack(spacing: 7) {
                if let step = parsedSession {
                    Text(verbatim: step.stepBadge)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.sidebarRowHighlight.opacity(0.85), in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                        .fixedSize()

                    Text(verbatim: step.toolLabel)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)

                    if let hunk = attachedHunk {
                        Text(verbatim: DiffVisualMetrics.lineRangeLabel(for: hunk.header))
                            .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .fixedSize()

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
                    }
                } else {
                    Text(verbatim: line.text)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(AppTheme.elevated.opacity(0.55))
            .overlay(alignment: .leading) {
                if gutterWidth > 0 {
                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.55))
                        .frame(width: 1)
                }
            }
        }
        .frame(width: contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.background)
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.45)).frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.45)).frame(height: 0.5)
        }
    }
}

// MARK: - Flat Hunk Header Bar

struct DiffHunkHeaderRowView: View {
    var rawLine: GitDiffLine
    var hunk: DiffHunk?
    var source: DiffSource
    var ignoreWhitespace: Bool
    var isApplying: Bool
    var gutterWidth: CGFloat = DiffVisualMetrics.unifiedGutterWidth
    var contentWidth: CGFloat?
    var onStageHunk: ((DiffHunk) -> Void)?
    var onUnstageHunk: ((DiffHunk) -> Void)?
    var onRevertHunk: ((DiffHunk) -> Void)?

    var body: some View {
        HStack(spacing: 0) {
            if gutterWidth > 0 {
                Color.clear
                    .frame(width: gutterWidth)
            }

            HStack(spacing: 7) {
                if let hunk {
                    Text(verbatim: DiffVisualMetrics.lineRangeLabel(for: hunk.header))
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(
                            AppTheme.composerContextFill.opacity(0.95),
                            in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(AppTheme.cardStroke.opacity(0.6), lineWidth: 0.5)
                        )
                        .fixedSize()

                    if let heading = hunk.header.sectionHeading {
                        Text(verbatim: heading)
                            .font(.system(size: 11, design: .monospaced))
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
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 8)

                if let hunk, hunk.canApply, (source == .workingTree || source == .staged) {
                    hunkActionButtons(for: hunk)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 12)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
            .background(AppTheme.elevated.opacity(0.55))
            .overlay(alignment: .leading) {
                if gutterWidth > 0 {
                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.55))
                        .frame(width: 1)
                }
            }
        }
        .frame(width: contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.background)
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.45)).frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.45)).frame(height: 0.5)
        }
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
        }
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
                .padding(.horizontal, 8)
                .padding(.vertical, 2)
                .background(
                    tint.opacity(isHovered ? 0.16 : 0.09),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(tint.opacity(isHovered ? 0.35 : 0.20), lineWidth: 0.5)
                )
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovered)
        .help(help)
    }
}

// MARK: - Centered Expandable Context Gap Bar (+N more lines | +10 / +10)

struct DiffExpandGapRowView: View {
    var gap: DiffContextGap
    var gutterWidth: CGFloat = DiffVisualMetrics.unifiedGutterWidth
    var centerInRow: Bool = true
    var step: Int = 10
    var onExpandDown: () -> Void
    var onExpandUp: () -> Void
    var onExpandAll: () -> Void

    private var canExpandDown: Bool {
        switch gap.position {
        case .leading: return gap.newStartLine > 1
        case .between, .trailing: return true
        }
    }

    private var canExpandUp: Bool {
        switch gap.position {
        case .leading, .between: return true
        case .trailing: return false
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            if gutterWidth > 0 {
                Color.clear
                    .frame(width: gutterWidth)
            }

            HStack(spacing: 6) {
                if centerInRow {
                    Spacer(minLength: 8)
                }

                DiffGapPillButton(
                    label: L10n.string("+\(gap.hiddenCount) more lines"),
                    help: "Expand all hidden lines",
                    action: onExpandAll
                )

                if gap.hiddenCount > step {
                    if canExpandDown && canExpandUp {
                        VStack(spacing: 2) {
                            DiffGapStepButton(
                                label: "+\(step)",
                                help: "Expand 10 lines down",
                                action: onExpandDown
                            )
                            DiffGapStepButton(
                                label: "+\(step)",
                                help: "Expand 10 lines up",
                                action: onExpandUp
                            )
                        }
                    } else if canExpandDown {
                        DiffGapStepButton(
                            label: "+\(step)",
                            help: "Expand 10 lines down",
                            action: onExpandDown
                        )
                    } else if canExpandUp {
                        DiffGapStepButton(
                            label: "+\(step)",
                            help: "Expand 10 lines up",
                            action: onExpandUp
                        )
                    }
                }

                Spacer(minLength: 8)
            }
            .padding(.leading, centerInRow ? 0 : 72)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay(alignment: .leading) {
                if gutterWidth > 0 {
                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.55))
                        .frame(width: 1)
                }
            }
        }
        .background(AppTheme.background)
    }
}

private struct DiffGapPillButton: View {
    var label: String
    var help: LocalizedStringKey
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(
                    isHovering ? AppTheme.sidebarRowHighlight : AppTheme.composerContextFill.opacity(0.9),
                    in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .strokeBorder(AppTheme.cardStroke.opacity(isHovering ? 0.9 : 0.65), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

private struct DiffGapStepButton: View {
    var label: String
    var help: LocalizedStringKey
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Text(verbatim: label)
                .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    isHovering ? AppTheme.sidebarRowHighlight : AppTheme.composerContextFill.opacity(0.9),
                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .strokeBorder(AppTheme.cardStroke.opacity(isHovering ? 0.9 : 0.65), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(help)
    }
}

// MARK: - Flat Inline Diff Find Bar

struct DiffFindBarView: View {
    @Binding var query: String
    var matchCount: Int
    var currentMatchIndex: Int
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onClose: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            HugeIcon(name: "search-01", size: 12)
                .foregroundStyle(isFieldFocused ? Color.accentColor : Color.secondary.opacity(0.75))

            TextField("Find in diff…", text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 12))
                .focused($isFieldFocused)
                .onSubmit {
                    if NSEvent.modifierFlags.contains(.shift) {
                        onPrevious()
                    } else {
                        onNext()
                    }
                }
                .onExitCommand { onClose() }

            if !query.isEmpty {
                Text(verbatim: matchCount > 0 ? "\(currentMatchIndex + 1)/\(matchCount)" : L10n.string("No matches"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(matchCount > 0 ? .secondary : .tertiary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.065), in: Capsule())
                    .fixedSize()
            }

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.55))
                .frame(width: 0.5, height: 13)

            HStack(spacing: 1) {
                DiffCircularIconButton(
                    iconName: "arrow-up-01",
                    iconSize: 11,
                    diameter: 20,
                    isDisabled: matchCount == 0,
                    help: "Previous match",
                    action: onPrevious
                )

                DiffCircularIconButton(
                    iconName: "arrow-down-01",
                    iconSize: 11,
                    diameter: 20,
                    isDisabled: matchCount == 0,
                    help: "Next match",
                    action: onNext
                )

                DiffCircularIconButton(
                    iconName: "cancel-circle",
                    iconSize: 12,
                    diameter: 20,
                    help: "Close search",
                    action: onClose
                )
            }
        }
        .padding(.leading, 10)
        .padding(.trailing, 4)
        .padding(.vertical, 3.5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.048))
        )
        .overlay(
            Capsule()
                .strokeBorder(
                    isFieldFocused ? Color.accentColor.opacity(0.48) : AppTheme.cardStroke.opacity(0.55),
                    lineWidth: isFieldFocused ? 1 : 0.5
                )
        )
        .animation(.easeOut(duration: 0.14), value: isFieldFocused)
        .onAppear { isFieldFocused = true }
    }
}

// MARK: - Scoped ⌘F Handler (Shared by DiffReviewView and TurnDiffReviewView)

enum DiffFindShortcutAction: Equatable, Sendable {
    case toggleFind
    case nextMatch
    case previousMatch
}

enum DiffFindShortcutMatcher {
    static func shouldHandle(
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags,
        isInsideDiffView: Bool
    ) -> Bool {
        action(
            charactersIgnoringModifiers: charactersIgnoringModifiers,
            modifierFlags: modifierFlags,
            isInsideDiffView: isInsideDiffView,
            isFindVisible: false
        ) == .toggleFind
    }

    static func action(
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags,
        isInsideDiffView: Bool,
        isFindVisible: Bool
    ) -> DiffFindShortcutAction? {
        guard isInsideDiffView else { return nil }
        let normalized = modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let key = charactersIgnoringModifiers?.lowercased()
        if normalized == .command && key == "f" {
            return .toggleFind
        }
        guard isFindVisible else { return nil }
        if normalized == .command && key == "g" {
            return .nextMatch
        }
        if normalized == [.command, .shift] && key == "g" {
            return .previousMatch
        }
        return nil
    }
}

/// Intercepts `⌘F` (and `⌘G` / `⌘⇧G` when Find is open) only when keyboard
/// focus or the last pointer interaction is inside the owning diff view so
/// pressing shortcuts elsewhere (composer, transcript, or `CodeEditorTabView`)
/// is never hijacked.
/// Reusable AppKit local event monitor that tracks whether keyboard focus or the
/// latest mouse click lies inside the hosting SwiftUI view's window frame.
struct ScopedWindowKeyMonitor: NSViewRepresentable {
    var onKeyDown: (NSEvent, Bool) -> Bool

    func makeNSView(context: Context) -> ScopedWindowKeyMonitorNSView {
        let view = ScopedWindowKeyMonitorNSView()
        view.onKeyDown = onKeyDown
        return view
    }

    func updateNSView(_ nsView: ScopedWindowKeyMonitorNSView, context: Context) {
        nsView.onKeyDown = onKeyDown
    }

    static func dismantleNSView(_ nsView: ScopedWindowKeyMonitorNSView, coordinator: ()) {
        nsView.tearDownMonitors()
    }
}

final class ScopedWindowKeyMonitorNSView: NSView {
    var onKeyDown: ((NSEvent, Bool) -> Bool)?

    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var lastClickInside = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorsIfNeeded()
        } else {
            removeMonitors()
            lastClickInside = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeMonitors()
            lastClickInside = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installMonitorsIfNeeded() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let rectInWindow = self.convert(self.bounds, to: nil)
                self.lastClickInside = rectInWindow.contains(event.locationInWindow)
                return event
            }
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let inside = self.isFocusInsideView(in: window)
                if self.onKeyDown?(event, inside) == true {
                    return nil
                }
                return event
            }
        }
    }

    func tearDownMonitors() {
        removeMonitors()
        onKeyDown = nil
        lastClickInside = false
    }

    isolated deinit {
        removeMonitors()
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    private func isFocusInsideView(in window: NSWindow) -> Bool {
        let viewRect = convert(bounds, to: nil)
        guard !viewRect.isEmpty else { return false }

        if let responderView = window.firstResponder as? NSView {
            let responderRect = responderView.convert(responderView.bounds, to: nil)
            let spansWholeWindow = responderRect.width >= window.frame.width * 0.9
            if !spansWholeWindow && !responderRect.isEmpty {
                return viewRect.intersects(responderRect)
            }
        }
        return lastClickInside
    }
}

/// Focus-aware `⌘F` / `⌘G` / `⇧⌘G` plus optional `⌘C` / `Esc` shortcut monitor scoped to diff views.
struct DiffFindShortcutMonitor: View {
    var isFindVisible: Bool = false
    var onTriggerFind: () -> Void
    var onNextMatch: (() -> Void)? = nil
    var onPreviousMatch: (() -> Void)? = nil
    var onCopySelection: (() -> Bool)? = nil
    var onEscape: (() -> Bool)? = nil

    var body: some View {
        ScopedWindowKeyMonitor { event, inside in
            if let action = DiffFindShortcutMatcher.action(
                charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                modifierFlags: event.modifierFlags,
                isInsideDiffView: inside,
                isFindVisible: isFindVisible
            ) {
                switch action {
                case .toggleFind: onTriggerFind()
                case .nextMatch: onNextMatch?()
                case .previousMatch: onPreviousMatch?()
                }
                return true
            }

            guard inside else { return false }
            let responder = event.window?.firstResponder
            if Self.isEditableTextResponder(responder) {
                return false
            }

            let normalized = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            let key = event.charactersIgnoringModifiers?.lowercased()

            if normalized == .command, key == "c", let onCopySelection {
                return onCopySelection()
            }
            if !isFindVisible, normalized.isEmpty, event.keyCode == 53, let onEscape {
                return onEscape()
            }
            return false
        }
    }

    private static func isEditableTextResponder(_ responder: NSResponder?) -> Bool {
        if let textView = responder as? NSTextView, textView.isEditable {
            return true
        }
        if responder is NSTextField {
            return true
        }
        return false
    }
}

// MARK: - Shared Header Copy Icon Button

struct DiffHeaderCopyButton: View {
    var text: String
    var help: LocalizedStringKey

    @State private var didCopy = false

    var body: some View {
        DiffCircularIconButton(
            iconName: didCopy ? "checkmark-circle-01" : "copy-01",
            isActive: didCopy,
            help: help
        ) {
            WorkspaceLauncher.copyToPasteboard(text)
            didCopy = true
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                didCopy = false
            }
        }
    }
}

// MARK: - Shared Equatable Flat Unified & Split Diff Rows

struct FlatUnifiedDiffLineRow: View, @MainActor Equatable {
    var line: GitDiffLine
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var wrapsText: Bool
    var minWidth: CGFloat
    var appearanceRevision: Int = 0

    static func == (lhs: FlatUnifiedDiffLineRow, rhs: FlatUnifiedDiffLineRow) -> Bool {
        lhs.line == rhs.line
            && lhs.language == rhs.language
            && lhs.wordRanges == rhs.wordRanges
            && lhs.searchMatches == rhs.searchMatches
            && lhs.activeSearchMatch == rhs.activeSearchMatch
            && lhs.wrapsText == rhs.wrapsText
            && abs(lhs.minWidth - rhs.minWidth) < 0.5
            && lhs.appearanceRevision == rhs.appearanceRevision
    }

    var body: some View {
        let lineNumber = line.newLine ?? line.oldLine
        let isSearchFocused = activeSearchMatch != nil
        let attributed = DiffCodeLineRenderer.attributedText(
            line: line,
            language: language,
            wordRanges: wordRanges,
            searchMatches: searchMatches,
            activeSearchMatch: activeSearchMatch
        )

        HStack(alignment: .top, spacing: 0) {
            Text(lineNumber.map(String.init) ?? "")
                .font(.system(size: 11, weight: isSearchFocused ? .semibold : .regular, design: .monospaced).monospacedDigit())
                .foregroundStyle(isSearchFocused ? DiffVisualMetrics.activeSearchMatchAccent : Color.secondary.opacity(0.55))
                .frame(width: DiffVisualMetrics.unifiedGutterWidth - 8, alignment: .trailing)
                .padding(.trailing, 8)
                .padding(.vertical, 2)

            Text(attributed)
                .fixedSize(horizontal: !wrapsText, vertical: true)
                .padding(.leading, 9)
                .padding(.trailing, 12)
                .padding(.vertical, 2)
                .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, alignment: .leading)
                .background(DiffVisualMetrics.codeBackground(for: line.kind))
                .overlay {
                    if isSearchFocused {
                        DiffVisualMetrics.activeSearchMatchRowWash
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    DiffVisualMetrics.gutterRule(for: line.kind, isSearchFocused: isSearchFocused)
                }
        }
        .overlay(alignment: .top) {
            if isSearchFocused {
                Rectangle()
                    .fill(DiffVisualMetrics.activeSearchMatchHairline)
                    .frame(height: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if isSearchFocused {
                Rectangle()
                    .fill(DiffVisualMetrics.activeSearchMatchHairline)
                    .frame(height: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .frame(minWidth: minWidth, alignment: .leading)
    }
}

struct FlatSplitDiffPairRow: View, @MainActor Equatable {
    var oldLine: GitDiffLine?
    var newLine: GitDiffLine?
    var language: SyntaxLanguage
    var oldWordRanges: [DiffUTF16Range]
    var newWordRanges: [DiffUTF16Range]
    var oldMatches: [DiffSearchMatch]
    var newMatches: [DiffSearchMatch]
    var oldActiveMatch: DiffSearchMatch?
    var newActiveMatch: DiffSearchMatch?
    var availableWidth: CGFloat
    var columnWidth: CGFloat
    var wrapsText: Bool
    var appearanceRevision: Int = 0

    static func == (lhs: FlatSplitDiffPairRow, rhs: FlatSplitDiffPairRow) -> Bool {
        lhs.oldLine == rhs.oldLine
            && lhs.newLine == rhs.newLine
            && lhs.language == rhs.language
            && lhs.oldWordRanges == rhs.oldWordRanges
            && lhs.newWordRanges == rhs.newWordRanges
            && lhs.oldMatches == rhs.oldMatches
            && lhs.newMatches == rhs.newMatches
            && lhs.oldActiveMatch == rhs.oldActiveMatch
            && lhs.newActiveMatch == rhs.newActiveMatch
            && abs(lhs.availableWidth - rhs.availableWidth) < 0.5
            && lhs.wrapsText == rhs.wrapsText
            && lhs.appearanceRevision == rhs.appearanceRevision
    }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            splitCell(
                line: oldLine,
                isNewSide: false,
                wordRanges: oldWordRanges,
                matches: oldMatches,
                activeMatch: oldActiveMatch
            )

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.55))
                .frame(width: 1)

            splitCell(
                line: newLine,
                isNewSide: true,
                wordRanges: newWordRanges,
                matches: newMatches,
                activeMatch: newActiveMatch
            )
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(width: availableWidth, alignment: .leading)
    }

    @ViewBuilder
    private func splitCell(
        line: GitDiffLine?,
        isNewSide: Bool,
        wordRanges: [DiffUTF16Range],
        matches: [DiffSearchMatch],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        if let line {
            let lineNumber = isNewSide ? line.newLine : line.oldLine
            let isSearchFocused = activeMatch != nil
            let attributed = DiffCodeLineRenderer.attributedText(
                line: line,
                language: language,
                wordRanges: wordRanges,
                searchMatches: matches,
                activeSearchMatch: activeMatch
            )

            HStack(alignment: .top, spacing: 0) {
                Text(lineNumber.map(String.init) ?? "")
                    .font(.system(size: 11, weight: isSearchFocused ? .semibold : .regular, design: .monospaced).monospacedDigit())
                    .foregroundStyle(isSearchFocused ? DiffVisualMetrics.activeSearchMatchAccent : Color.secondary.opacity(0.55))
                    .frame(width: DiffVisualMetrics.splitGutterWidth - 6, alignment: .trailing)
                    .padding(.trailing, 6)
                    .padding(.vertical, 2)

                Group {
                    if wrapsText {
                        Text(attributed)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.leading, 8)
                            .padding(.trailing, 8)
                            .padding(.vertical, 2)
                            .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, maxHeight: .infinity, alignment: .topLeading)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(attributed)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.leading, 8)
                                .padding(.trailing, 8)
                                .padding(.vertical, 2)
                                .frame(minHeight: DiffVisualMetrics.minimumLineHeight, alignment: .leading)
                        }
                        .frame(maxWidth: .infinity, minHeight: DiffVisualMetrics.minimumLineHeight, maxHeight: .infinity, alignment: .topLeading)
                    }
                }
                .background(DiffVisualMetrics.codeBackground(for: line.kind))
                .overlay {
                    if isSearchFocused {
                        DiffVisualMetrics.activeSearchMatchRowWash
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .leading) {
                    DiffVisualMetrics.gutterRule(for: line.kind, isSearchFocused: isSearchFocused)
                }
            }
            .overlay(alignment: .top) {
                if isSearchFocused {
                    Rectangle()
                        .fill(DiffVisualMetrics.activeSearchMatchHairline)
                        .frame(height: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .overlay(alignment: .bottom) {
                if isSearchFocused {
                    Rectangle()
                        .fill(DiffVisualMetrics.activeSearchMatchHairline)
                        .frame(height: 0.75)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: columnWidth, alignment: .leading)
            .frame(minHeight: DiffVisualMetrics.minimumLineHeight, maxHeight: .infinity, alignment: .topLeading)
        } else {
            HStack(spacing: 0) {
                Color.clear
                    .frame(width: DiffVisualMetrics.splitGutterWidth)
                Color.primary.opacity(0.018)
                    .overlay(alignment: .leading) {
                        Rectangle()
                            .fill(AppTheme.cardStroke.opacity(0.45))
                            .frame(width: 1)
                    }
            }
            .frame(width: columnWidth, alignment: .leading)
            .frame(minHeight: DiffVisualMetrics.minimumLineHeight, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}
