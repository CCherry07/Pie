//
//  InspectorPanes.swift
//  PiCode
//
//  Line-numbered read-only code viewer and Pi bash terminal pane.
//

import AppKit
import SwiftUI

/// Line-numbered, syntax-highlighted, read-only file view backed by AppKit's
/// `NSTextView` + a synchronized side-by-side line-number gutter view for native
/// cross-line selection, clickable gutter line annotation, context menus, and
/// Tier 1 `StructuredProvider` capture.
///
/// Uses a sibling gutter `NSView` rather than `NSScrollView.verticalRulerView`
/// because macOS 27's `NSScrollPocket` / `NSHardPocketView` ruler compositing
/// occludes the `NSClipView` document canvas when embedded in SwiftUI.
struct CodeViewer: View {
    var text: String
    var language: SyntaxLanguage
    var highlightLine: Int?
    var wrapsText = false
    var annotationFilePath: String? = nil
    var state: AppState? = nil

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.piAppearanceRevision) private var envAppearanceRevision

    var body: some View {
        let appearanceRevision = state?.preferences.appearanceRevision ?? envAppearanceRevision
        let isDark = colorScheme == .dark
        let palette = state?.preferences.resolvedTheme(isDark: isDark) ?? AppTheme.resolved(isDark: isDark)
        let fontSize = max(11, Typography.baseSize - 2)
        let codeFontFamily = Typography.codeFontFamilyName ?? ""

        CodeViewerRepresentable(
            text: text,
            language: language,
            highlightLine: highlightLine,
            wrapsText: wrapsText,
            palette: palette,
            fontSize: fontSize,
            codeFontFamily: codeFontFamily,
            appearanceRevision: appearanceRevision,
            annotationFilePath: annotationFilePath,
            state: state
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }
}

private struct CodeViewerRenderKey: Equatable {
    var textLength: Int
    var textHash: Int
    var language: SyntaxLanguage
    var themeSignature: String
    var fontSizeTenths: Int
    var codeFontFamily: String
    var appearanceRevision: Int
}

private enum CodeViewerMenuAction: Int {
    case annotate = 1
    case askSidecar = 2
    case quoteInMain = 3
}

private enum CodeViewerSyntaxRenderer {
    static let syncHighlightLimitBytes = 120_000
    static let maxHighlightBytes = 400_000

    static func makeAttributedString(
        text: String,
        language: SyntaxLanguage,
        palette: ResolvedThemePalette,
        fontSize: CGFloat,
        codeFontFamily: String?,
        precomputedTokens: [SyntaxHighlighter.Token]? = nil
    ) -> NSAttributedString {
        let font = resolveMonospacedFont(size: fontSize, familyName: codeFontFamily)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineHeightMultiple = 1.32

        let baseAttributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: palette.foreground.nsColor(),
            .paragraphStyle: paragraph
        ]
        let attributed = NSMutableAttributedString(string: text, attributes: baseAttributes)
        guard !text.isEmpty, text.utf8.count <= maxHighlightBytes else {
            return attributed
        }

        if language.family == .diff {
            applyDiffAttributes(to: attributed, text: text, palette: palette)
            return attributed
        }

        let tokens = precomputedTokens ?? SyntaxHighlighter.tokens(in: text, language: language)
        let totalLength = attributed.length
        for token in tokens {
            let range = token.range
            guard range.location >= 0, NSMaxRange(range) <= totalLength else { continue }
            attributed.addAttribute(
                .foregroundColor,
                value: nsColor(for: token.kind, palette: palette),
                range: range
            )
        }
        return attributed
    }

    private static func resolveMonospacedFont(size: CGFloat, familyName: String?) -> NSFont {
        if let familyName, !familyName.isEmpty,
           let custom = NSFont(name: familyName, size: size) {
            return custom
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: .regular)
    }

    private static func nsColor(for kind: TokenKind, palette: ResolvedThemePalette) -> NSColor {
        switch kind {
        case .keyword: return palette.syntax.keyword.nsColor()
        case .type: return palette.syntax.type.nsColor()
        case .string: return palette.syntax.string.nsColor()
        case .number: return palette.syntax.number.nsColor()
        case .comment: return palette.syntax.comment.nsColor()
        case .function: return palette.syntax.function.nsColor()
        case .attribute: return palette.syntax.attribute.nsColor()
        case .inserted: return palette.syntax.inserted.nsColor()
        case .deleted: return palette.syntax.deleted.nsColor()
        case .plain: return palette.foreground.nsColor()
        }
    }

    private static func applyDiffAttributes(
        to attributed: NSMutableAttributedString,
        text: String,
        palette: ResolvedThemePalette
    ) {
        let ns = text as NSString
        let total = ns.length
        var offset = 0
        while offset < total {
            let lineRange = ns.lineRange(for: NSRange(location: offset, length: 0))
            let line = ns.substring(with: lineRange)
            if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("diff ") || line.hasPrefix("index ") {
                attributed.addAttribute(.foregroundColor, value: palette.syntax.comment.nsColor(), range: lineRange)
            } else if line.hasPrefix("@@") {
                attributed.addAttribute(.foregroundColor, value: palette.syntax.attribute.nsColor(), range: lineRange)
            } else if line.hasPrefix("+") {
                attributed.addAttribute(.foregroundColor, value: palette.syntax.inserted.nsColor(), range: lineRange)
            } else if line.hasPrefix("-") {
                attributed.addAttribute(.foregroundColor, value: palette.syntax.deleted.nsColor(), range: lineRange)
            }
            offset = NSMaxRange(lineRange)
        }
    }
}

private final class CodeViewerNSTextView: NSTextView {
    var supportsFileAnnotations = false
    var allowsSidecarAction = true
    var onContextMenuAction: ((CodeViewerMenuAction, NSRange?) -> Void)?

    private var lastContextClickRange: NSRange?

    override func menu(for event: NSEvent) -> NSMenu? {
        let baseMenu = super.menu(for: event) ?? NSMenu()
        guard supportsFileAnnotations, onContextMenuAction != nil else {
            return baseMenu
        }

        let currentSel = selectedRange()
        let hasSelection = currentSel.length > 0
        let targetRange: NSRange?
        if hasSelection {
            targetRange = currentSel
        } else {
            let localPoint = convert(event.locationInWindow, from: nil)
            let charIdx = characterIndexForInsertion(at: localPoint)
            let ns = string as NSString
            if ns.length > 0 {
                let clamped = min(max(0, charIdx), max(0, ns.length - 1))
                targetRange = ns.lineRange(for: NSRange(location: clamped, length: 0))
            } else {
                targetRange = nil
            }
        }
        lastContextClickRange = targetRange

        let menu = (baseMenu.copy() as? NSMenu) ?? NSMenu()
        var insertIndex = 0
        func insertItem(title: String, action: CodeViewerMenuAction, iconName: String) {
            let item = NSMenuItem(title: title, action: #selector(handleCodeViewerMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            let img = NSImage.huge(iconName)
            img.size = NSSize(width: 14, height: 14)
            item.image = img
            menu.insertItem(item, at: insertIndex)
            insertIndex += 1
        }

        insertItem(
            title: hasSelection ? L10n.string("Annotate Selection…") : L10n.string("Annotate Line…"),
            action: .annotate,
            iconName: "edit-02"
        )
        if allowsSidecarAction {
            insertItem(title: L10n.string("Ask Sidecar"), action: .askSidecar, iconName: "message-multiple-01")
        }
        insertItem(title: L10n.string("Quote in Main Chat"), action: .quoteInMain, iconName: "message-01")
        menu.insertItem(.separator(), at: insertIndex)
        return menu
    }

    @objc
    private func handleCodeViewerMenuItem(_ sender: NSMenuItem) {
        guard let action = CodeViewerMenuAction(rawValue: sender.tag) else { return }
        onContextMenuAction?(action, lastContextClickRange)
    }

    func selectionScreenRect(for range: NSRange, fallbackPoint: CGPoint?) -> CGRect {
        guard let window else { return .zero }
        if let layoutManager, let textContainer, range.length > 0 {
            let glyphRange = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            if glyphRange.length > 0 {
                var rect = layoutManager.boundingRect(forGlyphRange: glyphRange, in: textContainer)
                rect.origin.x += textContainerOrigin.x
                rect.origin.y += textContainerOrigin.y
                let visible = visibleRect
                let clipped = rect.intersection(visible)
                let targetRect = clipped.isNull ? rect : clipped
                if !targetRect.isEmpty {
                    let winRect = convert(targetRect, to: nil)
                    return window.convertToScreen(winRect)
                }
            }
        }
        if let fallbackPoint {
            return CGRect(x: fallbackPoint.x - 16, y: fallbackPoint.y - 10, width: 32, height: 20)
        }
        let winRect = convert(visibleRect, to: nil)
        let screenRect = window.convertToScreen(winRect)
        return CGRect(x: screenRect.midX - 16, y: screenRect.midY - 10, width: 32, height: 20)
    }
}

private final class CodeViewerLineNumberGutterView: NSView {
    override var isFlipped: Bool { true }

    weak var scrollView: NSScrollView?
    weak var textView: NSTextView?
    var preferredWidth: CGFloat = 42
    var onPreferredWidthChange: (() -> Void)?
    var highlightLine: Int? {
        didSet {
            if oldValue != highlightLine { needsDisplay = true }
        }
    }
    var palette: ResolvedThemePalette = AppTheme.resolved(isDark: false) {
        didSet {
            if oldValue.signature != palette.signature { needsDisplay = true }
        }
    }
    var allowsGutterAnnotation: Bool = false
    var onAnnotateLines: ((Int, Int) -> Void)?

    private var hoveredLine: Int? {
        didSet {
            if oldValue != hoveredLine { needsDisplay = true }
        }
    }
    private var dragStartLine: Int?
    private var dragCurrentLine: Int?
    private var trackingArea: NSTrackingArea?
    private var lineStartOffsets: [Int] = [0]

    init(scrollView: NSScrollView, textView: NSTextView) {
        self.scrollView = scrollView
        self.textView = textView
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func rebuildLineIndex(for text: String) {
        let ns = text as NSString
        let len = ns.length
        var starts: [Int] = [0]
        starts.reserveCapacity(max(16, len / 40))
        var idx = 0
        while idx < len {
            if ns.character(at: idx) == 0x0A {
                starts.append(idx + 1)
            }
            idx += 1
        }
        lineStartOffsets = starts
        let digits = max(2, String(starts.count).count)
        let desiredWidth = CGFloat(max(38, digits * 8 + 18))
        if abs(preferredWidth - desiredWidth) > 0.5 {
            preferredWidth = desiredWidth
            onPreferredWidthChange?()
        }
        needsDisplay = true
    }

    func characterRange(forLines startLine: Int, through endLine: Int) -> NSRange? {
        guard let textView else { return nil }
        let ns = textView.string as NSString
        let total = ns.length
        guard total > 0, !lineStartOffsets.isEmpty else { return nil }
        let lo = min(max(1, min(startLine, endLine)), lineStartOffsets.count)
        let hi = min(max(lo, max(startLine, endLine)), lineStartOffsets.count)
        let startOffset = lineStartOffsets[lo - 1]
        let endOffset: Int
        if hi < lineStartOffsets.count {
            // Exclude trailing newline so quoted snippet stays tidy
            endOffset = max(startOffset, lineStartOffsets[hi] - 1)
        } else {
            endOffset = total
        }
        let clampedStart = min(startOffset, total)
        let clampedEnd = min(max(clampedStart, endOffset), total)
        return NSRange(location: clampedStart, length: clampedEnd - clampedStart)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard allowsGutterAnnotation else { return }
        let point = convert(event.locationInWindow, from: nil)
        hoveredLine = lineNumber(atRulerY: point.y)
        if hoveredLine != nil {
            NSCursor.pointingHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func mouseExited(with event: NSEvent) {
        hoveredLine = nil
        if allowsGutterAnnotation {
            NSCursor.arrow.set()
        }
    }

    override func mouseDown(with event: NSEvent) {
        guard allowsGutterAnnotation else {
            super.mouseDown(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let line = lineNumber(atRulerY: point.y) else { return }
        dragStartLine = line
        dragCurrentLine = line
        selectLineRange(line, line)
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard allowsGutterAnnotation, let start = dragStartLine else {
            super.mouseDragged(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        guard let current = lineNumber(atRulerY: point.y) else { return }
        if current != dragCurrentLine {
            dragCurrentLine = current
            selectLineRange(start, current)
            needsDisplay = true
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard allowsGutterAnnotation, let start = dragStartLine else {
            super.mouseUp(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let end = lineNumber(atRulerY: point.y) ?? dragCurrentLine ?? start
        dragStartLine = nil
        dragCurrentLine = nil
        let lo = min(start, end)
        let hi = max(start, end)
        selectLineRange(lo, hi)
        needsDisplay = true
        onAnnotateLines?(lo, hi)
    }

    private func selectLineRange(_ startLine: Int, _ endLine: Int) {
        guard let textView, let range = characterRange(forLines: startLine, through: endLine) else { return }
        textView.window?.makeFirstResponder(textView)
        textView.setSelectedRange(range)
    }

    private func lineNumber(atRulerY rulerY: CGFloat) -> Int? {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return nil
        }
        let pointInTextView = textView.convert(NSPoint(x: 0, y: rulerY), from: self)
        let containerPoint = NSPoint(
            x: 0,
            y: max(0, pointInTextView.y - textView.textContainerOrigin.y)
        )
        var fraction: CGFloat = 0
        let glyphIndex = layoutManager.glyphIndex(
            for: containerPoint,
            in: textContainer,
            fractionOfDistanceThroughGlyph: &fraction
        )
        let charIndex = layoutManager.characterIndexForGlyph(at: glyphIndex)
        return lineNumber(forCharacterOffset: charIndex)
    }

    private func lineNumber(forCharacterOffset offset: Int) -> Int {
        guard !lineStartOffsets.isEmpty else { return 1 }
        var lo = 0
        var hi = lineStartOffsets.count - 1
        while lo <= hi {
            let mid = (lo + hi) / 2
            if lineStartOffsets[mid] <= offset {
                lo = mid + 1
            } else {
                hi = mid - 1
            }
        }
        return max(1, hi + 1)
    }

    override func scrollWheel(with event: NSEvent) {
        if let scrollView {
            scrollView.scrollWheel(with: event)
        } else {
            super.scrollWheel(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let textView,
              let layoutManager = textView.layoutManager,
              let textContainer = textView.textContainer else {
            return
        }

        let bgColor = palette.background.nsColor()
        bgColor.setFill()
        dirtyRect.fill()

        let sepColor = (palette.isDark ? ThemeColor.white : ThemeColor.black)
            .nsColor(alpha: palette.isDark ? 0.08 : 0.07)
        sepColor.setFill()
        NSRect(x: bounds.maxX - 0.5, y: dirtyRect.minY, width: 0.5, height: dirtyRect.height).fill()

        let visibleTextRect = textView.visibleRect
        let glyphRange = layoutManager.glyphRange(forBoundingRect: visibleTextRect, in: textContainer)
        let charRange = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)

        let startLine = lineNumber(forCharacterOffset: charRange.location)
        let endLine = min(lineNumber(forCharacterOffset: NSMaxRange(charRange)), lineStartOffsets.count)
        guard startLine <= endLine else { return }

        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }

        if let contentView = scrollView?.contentView {
            let contentInGutter = convert(contentView.bounds, from: contentView)
            let clipRect = NSRect(
                x: 0,
                y: contentInGutter.minY,
                width: max(0, bounds.width - 0.5),
                height: max(0, contentInGutter.height)
            ).intersection(bounds)
            if clipRect.isEmpty { return }
            clipRect.clip()
        }

        let font = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .regular)
        let accentFont = NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold)
        let normalColor = palette.foreground.nsColor(alpha: palette.isDark ? 0.42 : 0.40)
        let accentColor = palette.accent.nsColor()

        let activeDragRange: ClosedRange<Int>? = {
            guard let s = dragStartLine, let c = dragCurrentLine else { return nil }
            return min(s, c)...max(s, c)
        }()

        let ns = textView.string as NSString
        let totalLength = ns.length

        for line in startLine...endLine {
            let charOffset = lineStartOffsets[line - 1]
            let lineRect: CGRect
            if totalLength == 0 || charOffset >= totalLength {
                let extra = layoutManager.extraLineFragmentRect
                guard !extra.isEmpty else { continue }
                lineRect = extra
            } else {
                let glyphIdx = layoutManager.glyphIndexForCharacter(at: charOffset)
                var effective = NSRange()
                lineRect = layoutManager.lineFragmentRect(forGlyphAt: glyphIdx, effectiveRange: &effective)
            }

            let yInTextView = lineRect.minY + textView.textContainerOrigin.y
            let yInGutter = convert(NSPoint(x: 0, y: yInTextView), from: textView).y

            let isHighlighted = (highlightLine == line)
                || (allowsGutterAnnotation && hoveredLine == line)
                || (activeDragRange?.contains(line) == true)

            if isHighlighted {
                accentColor.withAlphaComponent(0.10).setFill()
                NSRect(x: 0, y: yInGutter, width: bounds.width - 0.5, height: lineRect.height).fill()
            }

            let label = "\(line)" as NSString
            let attrs: [NSAttributedString.Key: Any] = [
                .font: isHighlighted ? accentFont : font,
                .foregroundColor: isHighlighted ? accentColor : normalColor
            ]
            let size = label.size(withAttributes: attrs)
            let drawPoint = NSPoint(
                x: bounds.width - size.width - 8,
                y: yInGutter + (lineRect.height - size.height) / 2
            )
            label.draw(at: drawPoint, withAttributes: attrs)
        }
    }
}

/// `NSScrollView` subclass that keeps its hosted `NSTextView` and `NSTextContainer`
/// sized cleanly whenever SwiftUI lays out or resizes the scroll view (including
/// initial mount from `.zero` bounds with `wrapsText == true`).
private final class CodeViewerScrollView: NSScrollView {
    var wrapsText = false
    weak var gutterView: CodeViewerLineNumberGutterView?
    private var isSyncingLayout = false
    private var lastSyncedContentSize: CGSize = .zero

    override func layout() {
        super.layout()
        syncDocumentLayout(force: false)
    }

    func syncDocumentLayout(force: Bool) {
        guard !isSyncingLayout,
              let textView = documentView as? NSTextView,
              let container = textView.textContainer,
              let layoutManager = textView.layoutManager else {
            return
        }
        let visibleSize = contentSize
        guard visibleSize.width > 1, visibleSize.height > 1 else { return }
        if !force,
           abs(visibleSize.width - lastSyncedContentSize.width) < 0.5,
           abs(visibleSize.height - lastSyncedContentSize.height) < 0.5,
           textView.frame.height >= visibleSize.height - 0.5,
           textView.frame.width >= visibleSize.width - 0.5 {
            return
        }

        isSyncingLayout = true
        defer { isSyncingLayout = false }
        lastSyncedContentSize = visibleSize

        let inset = textView.textContainerInset
        if wrapsText {
            let containerWidth = max(1, visibleSize.width - inset.width * 2)
            if abs(textView.frame.width - visibleSize.width) > 0.5 {
                textView.setFrameSize(NSSize(
                    width: visibleSize.width,
                    height: max(visibleSize.height, textView.frame.height)
                ))
            }
            if abs(container.containerSize.width - containerWidth) > 0.5
                || container.containerSize.height < CGFloat.greatestFiniteMagnitude / 2 {
                container.containerSize = NSSize(width: containerWidth, height: CGFloat.greatestFiniteMagnitude)
            }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            let targetSize = NSSize(
                width: visibleSize.width,
                height: max(visibleSize.height, ceil(used.height + inset.height * 2))
            )
            if abs(textView.frame.width - targetSize.width) > 0.5
                || abs(textView.frame.height - targetSize.height) > 0.5 {
                textView.setFrameSize(targetSize)
            }
        } else {
            if container.containerSize.width < CGFloat.greatestFiniteMagnitude / 2
                || container.containerSize.height < CGFloat.greatestFiniteMagnitude / 2 {
                container.containerSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude,
                    height: CGFloat.greatestFiniteMagnitude
                )
            }
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container)
            let targetSize = NSSize(
                width: max(visibleSize.width, ceil(used.width + inset.width * 2)),
                height: max(visibleSize.height, ceil(used.height + inset.height * 2))
            )
            if abs(textView.frame.width - targetSize.width) > 0.5
                || abs(textView.frame.height - targetSize.height) > 0.5 {
                textView.setFrameSize(targetSize)
            }
        }
        reflectScrolledClipView(contentView)
        textView.needsDisplay = true
        gutterView?.needsDisplay = true
    }
}

private final class CodeViewerContainerView: NSView {
    override var isFlipped: Bool { true }

    let gutterView: CodeViewerLineNumberGutterView
    let scrollView: CodeViewerScrollView

    init(scrollView: CodeViewerScrollView, gutterView: CodeViewerLineNumberGutterView) {
        self.scrollView = scrollView
        self.gutterView = gutterView
        super.init(frame: .zero)
        addSubview(gutterView)
        addSubview(scrollView)
        gutterView.onPreferredWidthChange = { [weak self] in
            guard let self else { return }
            self.updateSubviewFrames()
            self.needsLayout = true
        }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func updateSubviewFrames() {
        let width = bounds.width
        let height = bounds.height
        guard width > 0, height > 0 else { return }
        let gutterWidth = min(max(0, gutterView.preferredWidth), width)
        let gutterFrame = NSRect(x: 0, y: 0, width: gutterWidth, height: height)
        let scrollFrame = NSRect(x: gutterWidth, y: 0, width: max(0, width - gutterWidth), height: height)
        if gutterView.frame != gutterFrame {
            gutterView.frame = gutterFrame
        }
        if scrollView.frame != scrollFrame {
            scrollView.frame = scrollFrame
        }
    }

    override func layout() {
        super.layout()
        updateSubviewFrames()
        scrollView.syncDocumentLayout(force: false)
        gutterView.needsDisplay = true
    }
}

private struct CodeViewerRepresentable: NSViewRepresentable {
    var text: String
    var language: SyntaxLanguage
    var highlightLine: Int?
    var wrapsText: Bool
    var palette: ResolvedThemePalette
    var fontSize: CGFloat
    var codeFontFamily: String
    var appearanceRevision: Int
    var annotationFilePath: String?
    var state: AppState?

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> CodeViewerContainerView {
        let scrollView = CodeViewerScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = !wrapsText
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true

        let textView = CodeViewerNSTextView(frame: .zero)
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = true
        textView.importsGraphics = false
        textView.usesFindBar = true
        textView.isIncrementalSearchingEnabled = true
        textView.allowsUndo = false
        textView.textContainerInset = NSSize(width: 8, height: 6)
        textView.isVerticallyResizable = true
        textView.minSize = NSSize(width: 0, height: 0)
        // `NSTextView(frame: .zero)` defaults `maxSize` to `(0, 0)`, which clamps
        // vertical height to 0 whenever `wrapsText == true` on initial mount.
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)

        scrollView.documentView = textView

        let gutterView = CodeViewerLineNumberGutterView(scrollView: scrollView, textView: textView)
        scrollView.gutterView = gutterView
        let containerView = CodeViewerContainerView(scrollView: scrollView, gutterView: gutterView)

        let coordinator = context.coordinator
        coordinator.attach(containerView: containerView, scrollView: scrollView, textView: textView, gutterView: gutterView)
        updateNSView(containerView, context: context)
        return containerView
    }

    func updateNSView(_ containerView: CodeViewerContainerView, context: Context) {
        let coordinator = context.coordinator
        let renderKey = CodeViewerRenderKey(
            textLength: text.utf8.count,
            textHash: text.hashValue,
            language: language,
            themeSignature: palette.signature,
            fontSizeTenths: Int(fontSize * 10),
            codeFontFamily: codeFontFamily,
            appearanceRevision: appearanceRevision
        )
        coordinator.update(
            text: text,
            language: language,
            highlightLine: highlightLine,
            wrapsText: wrapsText,
            palette: palette,
            fontSize: fontSize,
            codeFontFamily: codeFontFamily,
            renderKey: renderKey,
            annotationFilePath: annotationFilePath,
            state: state
        )
    }

    static func dismantleNSView(_ containerView: CodeViewerContainerView, coordinator: Coordinator) {
        coordinator.detach()
    }

    @MainActor
    final class Coordinator {
        private let providerID = UUID()
        private weak var containerView: CodeViewerContainerView?
        private weak var scrollView: CodeViewerScrollView?
        private weak var textView: CodeViewerNSTextView?
        private weak var gutterView: CodeViewerLineNumberGutterView?
        private weak var registeredRegistry: AnnotationSurfaceRegistry?
        private weak var state: AppState?

        private var annotationFilePath: String?
        private var lastRenderKey: CodeViewerRenderKey?
        private var lastWrapsText: Bool?
        private var lastHighlightLine: Int?
        private var highlightTask: Task<Void, Never>?
        private var boundsObserver: NSObjectProtocol?
        private var frameObserver: NSObjectProtocol?

        func attach(
            containerView: CodeViewerContainerView,
            scrollView: CodeViewerScrollView,
            textView: CodeViewerNSTextView,
            gutterView: CodeViewerLineNumberGutterView
        ) {
            self.containerView = containerView
            self.scrollView = scrollView
            self.textView = textView
            self.gutterView = gutterView

            scrollView.contentView.postsBoundsChangedNotifications = true
            scrollView.contentView.postsFrameChangedNotifications = true
            let markGutterNeedsDisplay: @Sendable (Notification) -> Void = { [weak gutterView] _ in
                if Thread.isMainThread {
                    MainActor.assumeIsolated {
                        gutterView?.needsDisplay = true
                    }
                } else {
                    Task { @MainActor in
                        gutterView?.needsDisplay = true
                    }
                }
            }
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView,
                queue: nil,
                using: markGutterNeedsDisplay
            )
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView,
                queue: nil,
                using: markGutterNeedsDisplay
            )

            textView.onContextMenuAction = { [weak self] action, targetRange in
                self?.handleContextMenuAction(action, targetRange: targetRange)
            }
            gutterView.onAnnotateLines = { [weak self] startLine, endLine in
                self?.annotateGutterLines(startLine: startLine, endLine: endLine)
            }
        }

        func detach() {
            highlightTask?.cancel()
            highlightTask = nil
            if let boundsObserver {
                NotificationCenter.default.removeObserver(boundsObserver)
                self.boundsObserver = nil
            }
            if let frameObserver {
                NotificationCenter.default.removeObserver(frameObserver)
                self.frameObserver = nil
            }
            registeredRegistry?.unregisterStructuredProvider(id: providerID)
            registeredRegistry = nil
            textView?.onContextMenuAction = nil
            gutterView?.onAnnotateLines = nil
        }

        func update(
            text: String,
            language: SyntaxLanguage,
            highlightLine: Int?,
            wrapsText: Bool,
            palette: ResolvedThemePalette,
            fontSize: CGFloat,
            codeFontFamily: String,
            renderKey: CodeViewerRenderKey,
            annotationFilePath: String?,
            state: AppState?
        ) {
            self.state = state
            self.annotationFilePath = annotationFilePath

            let canAnnotate = (annotationFilePath != nil && state != nil)
            textView?.supportsFileAnnotations = canAnnotate
            textView?.allowsSidecarAction = state?.activeController?.canWriteSession ?? true
            gutterView?.allowsGutterAnnotation = canAnnotate
            gutterView?.palette = palette
            gutterView?.highlightLine = highlightLine

            updateProviderRegistration(canAnnotate: canAnnotate, registry: state?.annotationSurfaces)

            let targetAppearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
            if containerView?.appearance?.name != targetAppearance?.name {
                containerView?.appearance = targetAppearance
            }
            let bgColor = palette.background.nsColor()
            scrollView?.backgroundColor = bgColor
            textView?.backgroundColor = bgColor
            let sel = palette.selectionRGBA
            textView?.selectedTextAttributes = [
                .backgroundColor: NSColor(
                    srgbRed: sel.r,
                    green: sel.g,
                    blue: sel.b,
                    alpha: sel.a
                )
            ]

            if lastWrapsText != wrapsText {
                lastWrapsText = wrapsText
                applyWrapMode(wrapsText)
            }

            if lastRenderKey != renderKey {
                lastRenderKey = renderKey
                applyText(
                    text,
                    language: language,
                    palette: palette,
                    fontSize: fontSize,
                    codeFontFamily: codeFontFamily
                )
            }

            if lastHighlightLine != highlightLine {
                lastHighlightLine = highlightLine
                if let highlightLine {
                    scrollToLine(highlightLine)
                }
            }
        }

        private func updateProviderRegistration(canAnnotate: Bool, registry: AnnotationSurfaceRegistry?) {
            let target = canAnnotate ? registry : nil
            guard registeredRegistry !== target else { return }
            registeredRegistry?.unregisterStructuredProvider(id: providerID)
            registeredRegistry = target
            target?.registerStructuredProvider(
                AnnotationSurfaceRegistry.StructuredProvider(
                    id: providerID,
                    surfaceKind: "codeViewer",
                    windowNumberProvider: { [weak self] in
                        self?.textView?.window?.windowNumber
                    },
                    screenRectProvider: { [weak self] in
                        self?.scrollScreenRect ?? .zero
                    },
                    selectionProvider: { [weak self] pointerScreenPoint in
                        self?.captureCurrentSelection(pointerScreenPoint: pointerScreenPoint)
                    }
                )
            )
        }

        private var scrollScreenRect: CGRect {
            guard let containerView, let window = containerView.window, !containerView.isHiddenOrHasHiddenAncestor else {
                return .zero
            }
            return window.convertToScreen(containerView.convert(containerView.bounds, to: nil))
        }

        private func applyWrapMode(_ wrapsText: Bool) {
            guard let scrollView, let textView, let container = textView.textContainer else { return }
            scrollView.wrapsText = wrapsText
            scrollView.hasHorizontalScroller = !wrapsText
            textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
            if wrapsText {
                textView.isHorizontallyResizable = false
                textView.autoresizingMask = [.width]
                container.widthTracksTextView = true
                let visibleWidth = scrollView.contentSize.width
                if visibleWidth > 1 {
                    let inset = textView.textContainerInset.width * 2
                    textView.frame.size.width = visibleWidth
                    container.containerSize = NSSize(
                        width: max(1, visibleWidth - inset),
                        height: CGFloat.greatestFiniteMagnitude
                    )
                } else {
                    container.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
                }
            } else {
                textView.isHorizontallyResizable = true
                textView.autoresizingMask = []
                container.widthTracksTextView = false
                container.containerSize = NSSize(
                    width: CGFloat.greatestFiniteMagnitude,
                    height: CGFloat.greatestFiniteMagnitude
                )
            }
            scrollView.syncDocumentLayout(force: true)
            gutterView?.needsDisplay = true
        }

        private func applyText(
            _ text: String,
            language: SyntaxLanguage,
            palette: ResolvedThemePalette,
            fontSize: CGFloat,
            codeFontFamily: String
        ) {
            highlightTask?.cancel()
            highlightTask = nil
            guard let textView else { return }

            let family = codeFontFamily.isEmpty ? nil : codeFontFamily
            if text.utf8.count <= CodeViewerSyntaxRenderer.syncHighlightLimitBytes {
                let attributed = CodeViewerSyntaxRenderer.makeAttributedString(
                    text: text,
                    language: language,
                    palette: palette,
                    fontSize: fontSize,
                    codeFontFamily: family
                )
                textView.textStorage?.setAttributedString(attributed)
                gutterView?.rebuildLineIndex(for: text)
                scrollView?.syncDocumentLayout(force: true)
                if let highlightLine = lastHighlightLine {
                    scrollToLine(highlightLine)
                }
                return
            }

            // Show plain text immediately for large previews, then apply syntax colors off-main.
            let plain = CodeViewerSyntaxRenderer.makeAttributedString(
                text: text,
                language: .plain,
                palette: palette,
                fontSize: fontSize,
                codeFontFamily: family
            )
            textView.textStorage?.setAttributedString(plain)
            gutterView?.rebuildLineIndex(for: text)
            scrollView?.syncDocumentLayout(force: true)

            let expectedKey = lastRenderKey
            highlightTask = Task { @MainActor [weak self] in
                let precomputedTokens: [SyntaxHighlighter.Token]?
                if language.family == .diff || text.utf8.count > CodeViewerSyntaxRenderer.maxHighlightBytes {
                    precomputedTokens = nil
                } else {
                    precomputedTokens = await Task.detached(priority: .userInitiated) {
                        SyntaxHighlighter.tokens(in: text, language: language)
                    }.value
                }
                guard !Task.isCancelled, let self, self.lastRenderKey == expectedKey, let tv = self.textView else {
                    return
                }
                let highlighted = CodeViewerSyntaxRenderer.makeAttributedString(
                    text: text,
                    language: language,
                    palette: palette,
                    fontSize: fontSize,
                    codeFontFamily: family,
                    precomputedTokens: precomputedTokens
                )
                let savedSelection = tv.selectedRange()
                let savedOrigin = self.scrollView?.contentView.bounds.origin
                tv.textStorage?.setAttributedString(highlighted)
                self.scrollView?.syncDocumentLayout(force: true)
                if NSMaxRange(savedSelection) <= (tv.string as NSString).length {
                    tv.setSelectedRange(savedSelection)
                }
                if let savedOrigin, let sv = self.scrollView {
                    sv.contentView.scroll(to: savedOrigin)
                    sv.reflectScrolledClipView(sv.contentView)
                }
                self.gutterView?.needsDisplay = true
            }
        }

        private func scrollToLine(_ line: Int) {
            guard let textView,
                  let range = gutterView?.characterRange(forLines: line, through: line) else { return }
            textView.scrollRangeToVisible(range)
            gutterView?.needsDisplay = true
        }

        private func captureCurrentSelection(pointerScreenPoint: CGPoint?) -> TextSelectionSnapshot? {
            guard let textView,
                  let window = textView.window,
                  !textView.isHiddenOrHasHiddenAncestor,
                  let filePath = annotationFilePath else {
                return nil
            }
            let range = textView.selectedRange()
            guard range.length > 0 else { return nil }
            return makeSnapshot(for: range, filePath: filePath, window: window, pointerScreenPoint: pointerScreenPoint)
        }

        private func makeSnapshot(
            for range: NSRange,
            filePath: String,
            window: NSWindow,
            pointerScreenPoint: CGPoint?
        ) -> TextSelectionSnapshot? {
            guard let textView else { return nil }
            let ns = textView.string as NSString
            guard range.location >= 0, NSMaxRange(range) <= ns.length else { return nil }
            let selected = ns.substring(with: range)
            guard !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let lineRange = FilePreviewSourceLocator.lineRange(forUTF16Range: range, in: ns)
            let screenRect = textView.selectionScreenRect(for: range, fallbackPoint: pointerScreenPoint)
            return TextSelectionSnapshot(
                source: .file(
                    filePath: filePath,
                    startLine: lineRange.lowerBound,
                    endLine: lineRange.upperBound
                ),
                selectedText: selected,
                screenRect: screenRect,
                windowNumber: window.windowNumber,
                origin: .inspectorTab
            )
        }

        private func annotateGutterLines(startLine: Int, endLine: Int) {
            guard let state,
                  let textView,
                  let window = textView.window,
                  let filePath = annotationFilePath,
                  let range = gutterView?.characterRange(forLines: startLine, through: endLine) else {
                return
            }
            let ns = textView.string as NSString
            let selected = (range.location >= 0 && NSMaxRange(range) <= ns.length)
                ? ns.substring(with: range)
                : ""
            let effectiveText = selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "Line \(startLine)"
                : selected
            let snapshot = TextSelectionSnapshot(
                source: .file(filePath: filePath, startLine: startLine, endLine: endLine),
                selectedText: effectiveText,
                screenRect: textView.selectionScreenRect(for: range, fallbackPoint: nil),
                windowNumber: window.windowNumber,
                origin: .inspectorTab
            )
            state.presentQuickAnnotation(for: snapshot)
        }

        private func handleContextMenuAction(_ action: CodeViewerMenuAction, targetRange: NSRange?) {
            guard let state,
                  let textView,
                  let window = textView.window,
                  let filePath = annotationFilePath else {
                return
            }
            let chosenRange: NSRange = {
                let live = textView.selectedRange()
                if live.length > 0 { return live }
                return targetRange ?? NSRange(location: 0, length: min(1_200, (textView.string as NSString).length))
            }()
            guard let snapshot = makeSnapshot(
                for: chosenRange,
                filePath: filePath,
                window: window,
                pointerScreenPoint: nil
            ) else {
                return
            }
            switch action {
            case .annotate:
                state.presentQuickAnnotation(for: snapshot)
            case .askSidecar:
                Task { await state.sendSelection(snapshot, note: nil, to: .sidecar) }
            case .quoteInMain:
                Task { await state.sendSelection(snapshot, note: nil, to: .main) }
            }
        }
    }
}

// MARK: - Terminal

/// Pi's bash surface. Every command goes through Pi's own `bash` tool, so what
/// the user runs here and what the agent ran share one history in one session.
struct TerminalPane: View {
    var controller: PiSessionController

    @State private var command = ""
    @State private var expandedIds: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            history
            Divider()
            input
        }
    }

    private var history: some View {
        Group {
            if commands.isEmpty {
                EmptyStateView(
                    systemImage: "terminal",
                    title: "No commands yet",
                    message: "Run a command here, or let Pi run one — both show up in this list."
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(commands.reversed()) { item in
                            bashCard(item)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func bashCard(_ item: TranscriptItem) -> some View {
        let id = item.toolCallId ?? item.id
        let isExpanded = expandedIds.contains(id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HugeIcon(name: statusIcon(item.toolStatus))
                    .foregroundStyle(statusColor(item.toolStatus))
                    .imageScale(.small)
                Text("$ " + item.text)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(isExpanded ? nil : 1)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if let exitCode = exitCode(from: item) {
                    Text("exit \(exitCode)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(exitCode == 0 ? Color.secondary : Color.red)
                }
                CopyButton(text: item.toolOutput ?? "", help: "Copy output")
            }
            if let output = item.toolOutput, !output.isEmpty {
                Text(ANSIParser.plainText(output))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let expandLabel: LocalizedStringKey = isExpanded ? "Show less" : "Show all"
            Button(expandLabel) {
                if isExpanded { expandedIds.remove(id) } else { expandedIds.insert(id) }
            }
            .buttonStyle(.link)
            .font(.caption2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var input: some View {
        HStack(spacing: 8) {
            Text("$")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.tertiary)
            TextField("ls -la", text: $command)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .onSubmit(run)
            if isRunning {
                Button("Stop") { Task { await controller.abortBash() } }
                    .buttonStyle(.settingsPill)
            }
            Button("Run", action: run)
                .buttonStyle(.settingsPillProminent)
                .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty || isRunning)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var commands: [TranscriptItem] {
        controller.items.filter { $0.toolName == "bash" }
    }

    private var isRunning: Bool {
        commands.contains { !$0.toolStatus.isTerminal }
    }

    private func run() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning else { return }
        command = ""
        Task { await controller.runBash(trimmed) }
    }

    private func exitCode(from item: TranscriptItem) -> Int? {
        guard let details = item.toolDetails else { return nil }
        return details.int("exitCode") ?? details.int("exit_code")
    }

    private func statusIcon(_ status: ToolStatus) -> String {
        switch status {
        case .pending: return "clock-01"
        case .running: return "circle-dashed"
        case .success: return "checkmark-circle-01"
        case .failure: return "cancel-circle"
        case .cancelled: return "slash"
        }
    }

    private func statusColor(_ status: ToolStatus) -> Color {
        switch status {
        case .success: return .green
        case .failure: return .red
        case .cancelled: return .orange
        default: return .secondary
        }
    }
}
