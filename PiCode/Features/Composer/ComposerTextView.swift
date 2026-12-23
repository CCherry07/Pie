//
//  ComposerTextView.swift
//  PiCode
//
//  AppKit STTextView-backed plain-text editor for the composer.
//
//  STTextView (TextKit 2) provides modern viewport layout, plugin hooks, and
//  exact NSTextInputClient control while letting us arbitrate IME composition,
//  suggestions, send chords, paste payloads, and programmatic range replacement
//  before the text system mutates text.
//

import AppKit
import STTextView
import SwiftUI

/// Snapshot of the composer text and caret screen geometry for floating overlays.
@MainActor
struct ComposerCaretContext: @MainActor Equatable {
    var text: String
    var utf16Offset: Int
    var caretScreenRect: NSRect
    weak var window: NSWindow?

    static func == (lhs: ComposerCaretContext, rhs: ComposerCaretContext) -> Bool {
        lhs.text == rhs.text
            && lhs.utf16Offset == rhs.utf16Offset
            && lhs.caretScreenRect == rhs.caretScreenRect
            && lhs.window === rhs.window
    }
}

/// Request to replace a UTF-16 range inside the editor while keeping undo coherent.
struct ComposerRangeReplacement: Equatable, Sendable {
    var id: UUID
    var utf16Range: NSRange
    var insertion: String

    init(id: UUID = UUID(), utf16Range: NSRange, insertion: String) {
        self.id = id
        self.utf16Range = utf16Range
        self.insertion = insertion
    }
}

/// Structured representation of a pasteboard operation intercepted by the editor.
struct ComposerPastePayload: Equatable, Sendable {
    var fileURLs: [URL]
    var imageData: Data?
    var plainText: String?
    var forcePlainText: Bool

    init(
        fileURLs: [URL] = [],
        imageData: Data? = nil,
        plainText: String? = nil,
        forcePlainText: Bool = false
    ) {
        self.fileURLs = fileURLs
        self.imageData = imageData
        self.plainText = plainText
        self.forcePlainText = forcePlainText
    }
}

struct ComposerTextView: NSViewRepresentable {
    /// Insets around the scrollable text view content so the placeholder and
    /// real text share the exact same coordinate origin.
    static let textInset = NSSize(width: 2, height: 2)

    /// Same size as the transcript content and the sidebar menu — the app's one
    /// reading size (`Typography.baseSize`).
    static let fontSize: CGFloat = Typography.baseSize

    /// Adaptive colors matching `AppTheme.composerFill` in light and dark mode.
    static var textColor: NSColor {
        let darkColor = AppTheme.resolved(isDark: true).foreground.nsColor()
        let lightColor = AppTheme.resolved(isDark: false).foreground.nsColor()
        return adaptive(dark: darkColor, light: lightColor)
    }
    static var caretColor: NSColor { textColor }
    static var placeholderColor: NSColor {
        let darkColor = AppTheme.resolved(isDark: true).foreground.nsColor(alpha: 0.42)
        let lightColor = AppTheme.resolved(isDark: false).foreground.nsColor(alpha: 0.38)
        return adaptive(dark: darkColor, light: lightColor)
    }

    private static func adaptive(dark: NSColor, light: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        }
    }

    /// Two lines always visible, six before scrolling takes over.
    static let minimumLines = 2
    static let maximumLines = 6

    /// Single-line height derived from the editor font itself.
    static let lineHeight = ceil(NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: fontSize)))

    /// Height required to display `lines` lines including vertical insets.
    static func height(forLines lines: Int) -> CGFloat {
        CGFloat(lines) * lineHeight + textInset.height * 2
    }

    @Binding var text: String
    var placeholder: String
    var focusTick: Int
    var sendKey: PreferencesStore.SendKey
    var suggestionsActive: Bool
    var isEnabled: Bool

    var onSend: () -> Void
    var onFollowUp: () -> Void
    var onEscape: () -> Void
    var onDismissSuggestions: (() -> Void)? = nil
    var onMoveSuggestion: (Int) -> Void
    var onAcceptSuggestion: () -> Void

    var onCaretContextChange: ((ComposerCaretContext) -> Void)? = nil
    var onPastePayload: ((ComposerPastePayload) -> Bool)? = nil
    var onFocusChange: ((Bool) -> Void)? = nil
    var pendingReplacement: Binding<ComposerRangeReplacement?> = .constant(nil)
    var plugins: [any STPlugin] = []
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    @MainActor
    final class Coordinator: NSObject, STTextViewDelegate {
        var parent: ComposerTextView
        weak var textView: ComposerSTTextView?
        var lastFocusTick = 0
        var lastAppliedAppearanceRevision = -1
        var lastAppliedReplacementID: UUID?
        var pendingBaseText: String?
        var pendingTextSync: String?
        var lastSyncedText: String?
        var lastEmittedCaretContext: ComposerCaretContext?
        var lastReportedFocus: Bool?
        var isProgrammaticChange = false

        init(parent: ComposerTextView) {
            self.parent = parent
        }

        nonisolated func textViewDidChangeText(_ notification: Notification) {
            MainActor.assumeIsolated {
                guard let textView else { return }
                textView.updatePlaceholderVisibility()
                guard !isProgrammaticChange else { return }
                pendingBaseText = nil
                pendingTextSync = nil
                let updatedText = textView.text ?? ""
                lastSyncedText = updatedText
                if parent.text != updatedText {
                    parent.text = updatedText
                }
                emitCaretContext(for: textView)
            }
        }

        nonisolated func textViewDidChangeSelection(_ notification: Notification) {
            MainActor.assumeIsolated {
                guard let textView else { return }
                textView.updatePlaceholderVisibility()
                guard !isProgrammaticChange else { return }
                emitCaretContext(for: textView)
            }
        }

        func handleAction(_ action: ComposerKeyAction) {
            switch action {
            case .send:
                parent.onSend()
            case .followUp:
                parent.onFollowUp()
            case .acceptSuggestion:
                parent.onAcceptSuggestion()
            case .moveSuggestion(let delta):
                parent.onMoveSuggestion(delta)
            case .dismissSuggestions:
                if let onDismissSuggestions = parent.onDismissSuggestions {
                    onDismissSuggestions()
                } else {
                    parent.onEscape()
                }
            case .escape:
                parent.onEscape()
            case .passThrough, .insertNewline:
                break
            }
        }

        func handlePastePayload(_ payload: ComposerPastePayload) -> Bool {
            parent.onPastePayload?(payload) ?? false
        }

        func handleFocusChange(_ isFocused: Bool) {
            guard lastReportedFocus != isFocused else { return }
            lastReportedFocus = isFocused
            DispatchQueue.main.async { [weak self] in
                guard let self, self.lastReportedFocus == isFocused else { return }
                self.parent.onFocusChange?(isFocused)
            }
        }

        func applyPendingReplacement(_ replacement: ComposerRangeReplacement, to textView: ComposerSTTextView) {
            lastAppliedReplacementID = replacement.id
            let baseText = parent.text

            isProgrammaticChange = true
            if textView.hasMarkedText() {
                textView.inputContext?.discardMarkedText()
                textView.unmarkText()
            }

            let current = textView.text ?? ""
            let utf16Length = (current as NSString).length
            let start = max(0, min(replacement.utf16Range.location, utf16Length))
            let end = max(start, min(replacement.utf16Range.location + max(0, replacement.utf16Range.length), utf16Length))
            let clampedRange = NSRange(location: start, length: end - start)

            guard let textRange = NSTextRange(clampedRange, in: textView.textContentManager) else {
                isProgrammaticChange = false
                clearPendingReplacement(id: replacement.id)
                return
            }

            textView.breakUndoCoalescing()
            textView.replaceCharacters(in: textRange, with: replacement.insertion)
            textView.breakUndoCoalescing()

            let updatedText = textView.text ?? ""
            lastSyncedText = updatedText
            let updatedLength = (updatedText as NSString).length
            let newCaret = min(clampedRange.location + (replacement.insertion as NSString).length, updatedLength)
            textView.textSelection = NSRange(location: newCaret, length: 0)
            textView.updatePlaceholderVisibility()
            isProgrammaticChange = false
            pendingBaseText = baseText
            pendingTextSync = updatedText

            DispatchQueue.main.async { [weak self, weak textView] in
                guard let self else { return }
                if self.pendingTextSync == updatedText, self.parent.text == baseText {
                    if self.parent.text != updatedText {
                        self.parent.text = updatedText
                    }
                    self.pendingBaseText = nil
                    self.pendingTextSync = nil
                }
                if self.parent.pendingReplacement.wrappedValue?.id == replacement.id {
                    self.parent.pendingReplacement.wrappedValue = nil
                }
                if let textView {
                    self.emitCaretContext(for: textView)
                }
            }
        }

        private func clearPendingReplacement(id: UUID) {
            if parent.pendingReplacement.wrappedValue?.id == id {
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.parent.pendingReplacement.wrappedValue?.id == id else { return }
                    self.parent.pendingReplacement.wrappedValue = nil
                }
            }
        }

        func emitCaretContext(for textView: ComposerSTTextView) {
            guard let callback = parent.onCaretContextChange else { return }
            let currentText = textView.text ?? ""
            let utf16Length = (currentText as NSString).length
            let selected = textView.selectedRange()
            let rawOffset = selected.location == NSNotFound ? 0 : selected.location
            let clampedOffset = max(0, min(rawOffset, utf16Length))
            // Only force TextKit 2 layout + screen-rect projection while the caret
            // sits inside an active `/`, `@`, or `#` completion trigger; plain prose
            // typing never shows the floating popover and skips per-keystroke layout.
            let hasTrigger = ComposerTriggerScanner.activeTrigger(
                in: currentText,
                caretUTF16Offset: clampedOffset
            ) != nil
            let rect: NSRect = hasTrigger
                ? Self.caretScreenRect(for: textView, utf16Offset: clampedOffset, utf16Length: utf16Length)
                : .zero
            let context = ComposerCaretContext(
                text: currentText,
                utf16Offset: clampedOffset,
                caretScreenRect: rect,
                window: hasTrigger ? textView.window : nil
            )
            // Deduplicate identical consecutive emissions (e.g. textViewDidChangeText +
            // textViewDidChangeSelection firing back-to-back for the same keystroke).
            guard lastEmittedCaretContext != context else { return }
            lastEmittedCaretContext = context
            callback(context)
        }

        private static func caretScreenRect(
            for textView: STTextView,
            utf16Offset: Int,
            utf16Length: Int
        ) -> NSRect {
            guard let window = textView.window else { return .zero }
            let tlm = textView.textLayoutManager
            let tcm = textView.textContentManager
            let clamped = max(0, min(utf16Offset, utf16Length))
            let fallbackLocal = NSRect(
                x: textView.textContainer.lineFragmentPadding,
                y: 0,
                width: 1,
                height: ComposerTextView.lineHeight
            )

            guard let location = tcm.location(tcm.documentRange.location, offsetBy: clamped)
                    ?? tlm.documentRange.location as (any NSTextLocation)? else {
                return window.convertToScreen(textView.convert(fallbackLocal, to: nil))
            }
            let textRange = NSTextRange(location: location)

            tlm.ensureLayout(for: textRange)
            var segmentRect: NSRect = .zero
            tlm.enumerateTextSegments(in: textRange, type: .standard, options: .rangeNotRequired) { _, rect, _, _ in
                segmentRect = rect
                return false
            }

            if segmentRect == .zero {
                segmentRect = fallbackLocal
            } else if segmentRect.height <= 0 {
                segmentRect.size.height = ComposerTextView.lineHeight
            }
            return window.convertToScreen(textView.convert(segmentRect, to: nil))
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    /// Computes the desired editor height from TextKit 2 layout fragments without
    /// mutating `textContainer.size` during SwiftUI's layout pass.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        guard let textView = nsView.documentView as? STTextView else { return nil }
        let tlm = textView.textLayoutManager
        let docRange = tlm.documentRange
        let utf16Count = ((textView.text ?? "") as NSString).length

        let minHeight = Self.height(forLines: Self.minimumLines)
        let maxHeight = Self.height(forLines: Self.maximumLines)
        let maxUsedHeight = maxHeight - Self.textInset.height * 2

        var usedHeight: CGFloat = 0
        if utf16Count == 0 {
            usedHeight = Self.lineHeight
        } else if utf16Count <= 20_000 {
            // Enumerate fragments incrementally and stop immediately once the composer's
            // 6-line maximum height is reached so long pasted prompts don't lay out
            // hundreds of offscreen lines on every keystroke.
            tlm.enumerateTextLayoutFragments(
                from: docRange.location,
                options: [.ensuresLayout, .ensuresExtraLineFragment]
            ) { fragment in
                usedHeight = max(usedHeight, fragment.layoutFragmentFrame.maxY)
                return usedHeight < maxUsedHeight
            }
        } else {
            usedHeight = maxUsedHeight
        }

        let height = min(max(usedHeight + Self.textInset.height * 2, minHeight), maxHeight)
        return CGSize(width: proposal.width ?? nsView.frame.width, height: height)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = ComposerSTTextView.scrollableTextView()
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.automaticallyAdjustsContentInsets = false
        scrollView.contentInsets = NSEdgeInsets(
            top: Self.textInset.height,
            left: Self.textInset.width,
            bottom: Self.textInset.height,
            right: Self.textInset.width
        )

        guard let textView = scrollView.documentView as? ComposerSTTextView else {
            return scrollView
        }

        textView.textDelegate = context.coordinator
        textView.placeholder = placeholder
        textView.placeholderColor = Self.placeholderColor
        textView.sendKey = sendKey
        textView.isSuggestionsActive = suggestionsActive
        textView.onKeyAction = { [weak coordinator = context.coordinator] action in
            coordinator?.handleAction(action)
        }
        textView.onPastePayload = { [weak coordinator = context.coordinator] payload in
            coordinator?.handlePastePayload(payload) ?? false
        }
        textView.onFocusChange = { [weak coordinator = context.coordinator] focused in
            coordinator?.handleFocusChange(focused)
        }

        textView.backgroundColor = nil
        textView.allowsUndo = true
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.isAutomaticTextCompletionEnabled = false
        textView.isContinuousSpellCheckingEnabled = false
        textView.isGrammarCheckingEnabled = false
        textView.font = .systemFont(ofSize: Self.fontSize)
        textView.syncPlaceholderAppearance()
        textView.textColor = Self.textColor
        textView.insertionPointColor = Self.caretColor
        textView.isEditable = isEnabled
        textView.isSelectable = true

        // Plain-text composer: wrap horizontally to the clip view width and grow vertically.
        textView.isHorizontallyResizable = false
        textView.isVerticallyResizable = true

        context.coordinator.isProgrammaticChange = true
        textView.text = text
        context.coordinator.lastSyncedText = text
        let initialLength = (text as NSString).length
        textView.textSelection = NSRange(location: initialLength, length: 0)
        textView.updatePlaceholderVisibility()
        context.coordinator.isProgrammaticChange = false

        for plugin in plugins {
            textView.addPlugin(plugin)
        }

        context.coordinator.textView = textView
        context.coordinator.lastAppliedAppearanceRevision = appearanceRevision
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? ComposerSTTextView else { return }

        if context.coordinator.lastAppliedAppearanceRevision != appearanceRevision {
            context.coordinator.lastAppliedAppearanceRevision = appearanceRevision
            textView.refreshThemeColors()
            for plugin in plugins {
                if let tokenPlugin = plugin as? ComposerTokenHighlightPlugin {
                    tokenPlugin.refreshForThemeChange()
                }
            }
        }

        if textView.placeholder != placeholder {
            textView.placeholder = placeholder
        }
        if textView.sendKey != sendKey {
            textView.sendKey = sendKey
        }
        if textView.isSuggestionsActive != suggestionsActive {
            textView.isSuggestionsActive = suggestionsActive
        }
        if textView.isEditable != isEnabled {
            textView.isEditable = isEnabled
        }

        if let replacement = pendingReplacement.wrappedValue,
           replacement.id != context.coordinator.lastAppliedReplacementID {
            context.coordinator.applyPendingReplacement(replacement, to: textView)
        } else {
            var shouldSyncExternalText = true
            if let pendingTextSync = context.coordinator.pendingTextSync {
                if text == pendingTextSync {
                    context.coordinator.pendingBaseText = nil
                    context.coordinator.pendingTextSync = nil
                    shouldSyncExternalText = false
                } else if text == context.coordinator.pendingBaseText {
                    shouldSyncExternalText = false
                } else {
                    // External state changed (e.g. Send, draft switch, prefill); drop stale deferred sync.
                    context.coordinator.pendingBaseText = nil
                    context.coordinator.pendingTextSync = nil
                }
            }

            if shouldSyncExternalText,
               context.coordinator.lastSyncedText != text,
               (textView.text ?? "") != text {
                context.coordinator.isProgrammaticChange = true
                if textView.hasMarkedText() {
                    textView.inputContext?.discardMarkedText()
                    textView.unmarkText()
                }
                let selected = textView.selectedRange()
                let previousLocation = selected.location == NSNotFound ? 0 : selected.location
                textView.text = text
                context.coordinator.lastSyncedText = text
                let limit = (text as NSString).length
                textView.textSelection = NSRange(location: min(previousLocation, limit), length: 0)
                textView.updatePlaceholderVisibility()
                context.coordinator.isProgrammaticChange = false
                let coordinator = context.coordinator
                DispatchQueue.main.async { [weak coordinator, weak textView] in
                    guard let coordinator, let textView else { return }
                    coordinator.emitCaretContext(for: textView)
                }
            } else {
                textView.updatePlaceholderVisibility()
            }
        }

        if context.coordinator.lastFocusTick != focusTick {
            context.coordinator.lastFocusTick = focusTick
            DispatchQueue.main.async {
                textView.window?.makeFirstResponder(textView)
            }
        }
    }
}

/// Custom `STTextView` subclass enforcing IME-first key arbitration, plain-text
/// paste interception, and baseline-aligned placeholder rendering.
@MainActor
final class ComposerSTTextView: STTextView {
    private static let noopSelector = Selector(("noop:"))

    var placeholder: String = "" {
        didSet {
            placeholderView.text = placeholder
            updatePlaceholderVisibility()
        }
    }

    var placeholderColor: NSColor = ComposerTextView.placeholderColor {
        didSet {
            placeholderView.color = placeholderColor
        }
    }

    var sendKey: PreferencesStore.SendKey = .returnKey
    var isSuggestionsActive: Bool = false
    var onKeyAction: ((ComposerKeyAction) -> Void)?
    var onPastePayload: ((ComposerPastePayload) -> Bool)?
    var onFocusChange: ((Bool) -> Void)?

    override class func scrollableTextView(frame: NSRect = .zero) -> NSScrollView {
        let scrollView = ComposerScrollView(frame: frame)
        let textView = Self()

        scrollView.clipsToBounds = true
        scrollView.wantsLayer = true
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.drawsBackground = false
        scrollView.documentView = textView
        return scrollView
    }

    private let placeholderView = PlaceholderOverlayView()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupPlaceholder()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    private func setupPlaceholder() {
        syncPlaceholderAppearance()
        placeholderView.text = placeholder
        addSubview(placeholderView)
        updatePlaceholderVisibility()
    }

    func syncPlaceholderAppearance() {
        placeholderView.font = font
        placeholderView.color = placeholderColor
    }

    override func layout() {
        super.layout()
        let padding = textContainer.lineFragmentPadding
        placeholderView.frame = NSRect(
            x: padding,
            y: 0,
            width: max(0, bounds.width - padding * 2),
            height: ComposerTextView.lineHeight
        )
    }

    func refreshThemeColors() {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let resolved = AppTheme.resolved(isDark: isDark)
        let fg = resolved.foreground.nsColor()
        let ph = resolved.foreground.nsColor(alpha: isDark ? 0.42 : 0.38)
        let targetFont = NSFont.systemFont(ofSize: Typography.baseSize)
        if font != targetFont {
            font = targetFont
        }
        textColor = fg
        insertionPointColor = fg
        placeholderColor = ph
        syncPlaceholderAppearance()
        placeholderView.needsDisplay = true
        needsDisplay = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshThemeColors()
    }

    func updatePlaceholderVisibility() {
        let isEmpty = (text ?? "").isEmpty
        placeholderView.isHidden = !isEmpty || hasMarkedText() || placeholder.isEmpty
    }

    override func didChangeText() {
        super.didChangeText()
        updatePlaceholderVisibility()
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted {
            onFocusChange?(true)
        }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            onFocusChange?(false)
        }
        return resigned
    }

    // MARK: - Keyboard & IME arbitration

    /// Filters stray non-printable control characters (notably `U+0008` Backspace
    /// that some macOS IMEs emit through `insertText(_:replacementRange:)`, which
    /// standard `NSTextView` drops but `STTextView` otherwise inserts verbatim and
    /// WKWebView later renders as a `▯` tofu box).
    override func insertText(_ string: Any, replacementRange: NSRange) {
        if let rawString = string as? String {
            let cleaned = PromptContextCodec.strippingNonPrintableControls(rawString)
            if cleaned.isEmpty && !rawString.isEmpty {
                if hasMarkedText() {
                    unmarkText()
                }
                if replacementRange.location != NSNotFound && replacementRange.length > 0 {
                    super.insertText("", replacementRange: replacementRange)
                }
                return
            }
            super.insertText(cleaned, replacementRange: replacementRange)
            return
        }

        if let attributed = string as? NSAttributedString {
            let rawString = attributed.string
            let cleaned = PromptContextCodec.strippingNonPrintableControls(rawString)
            if cleaned != rawString {
                if cleaned.isEmpty && !rawString.isEmpty {
                    if hasMarkedText() {
                        unmarkText()
                    }
                    if replacementRange.location != NSNotFound && replacementRange.length > 0 {
                        super.insertText("", replacementRange: replacementRange)
                    }
                    return
                }
                super.insertText(cleaned, replacementRange: replacementRange)
                return
            }
        }

        super.insertText(string, replacementRange: replacementRange)
    }

    override func keyDown(with event: NSEvent) {
        guard isEditable else {
            super.keyDown(with: event)
            return
        }

        // Strict IME priority: never intercept while composition is active.
        if hasMarkedText() {
            super.keyDown(with: event)
            return
        }

        let action = ComposerKeyArbitrator.resolve(
            key: Self.composerKeyEvent(from: event),
            hasMarkedText: false,
            suggestionsActive: isSuggestionsActive,
            sendKey: sendKey
        )

        switch action {
        case .passThrough:
            super.keyDown(with: event)
        case .insertNewline:
            insertNewline(nil)
        case .send, .followUp, .acceptSuggestion, .moveSuggestion, .dismissSuggestions, .escape:
            onKeyAction?(action)
        }
    }

    override func doCommand(by selector: Selector) {
        guard isEditable else {
            super.doCommand(by: selector)
            return
        }

        if hasMarkedText() {
            super.doCommand(by: selector)
            return
        }

        guard let key = Self.composerKey(from: selector) else {
            super.doCommand(by: selector)
            return
        }

        let modifiers = Self.composerModifiers(from: NSApp.currentEvent?.modifierFlags ?? [])
        let action = ComposerKeyArbitrator.resolve(
            key: ComposerKeyEvent(key: key, modifiers: modifiers),
            hasMarkedText: false,
            suggestionsActive: isSuggestionsActive,
            sendKey: sendKey
        )

        switch action {
        case .passThrough:
            super.doCommand(by: selector)
        case .insertNewline:
            insertNewline(nil)
        case .send, .followUp, .acceptSuggestion, .moveSuggestion, .dismissSuggestions, .escape:
            onKeyAction?(action)
        }
    }

    private static func composerKeyEvent(from event: NSEvent) -> ComposerKeyEvent {
        let key: ComposerKeyEvent.Key
        switch event.keyCode {
        case 36, 76:
            key = .returnKey
        case 48:
            key = .tab
        case 53:
            key = .escape
        case 126:
            key = .upArrow
        case 125:
            key = .downArrow
        default:
            key = .other
        }
        return ComposerKeyEvent(key: key, modifiers: composerModifiers(from: event.modifierFlags))
    }

    private static func composerKey(from selector: Selector) -> ComposerKeyEvent.Key? {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)),
             #selector(NSResponder.insertNewlineIgnoringFieldEditor(_:)):
            return .returnKey
        case noopSelector:
            guard let code = NSApp.currentEvent?.keyCode, code == 36 || code == 76 else {
                return nil
            }
            return .returnKey
        case #selector(NSResponder.insertTab(_:)),
             #selector(NSResponder.insertTabIgnoringFieldEditor(_:)):
            return .tab
        case #selector(NSResponder.cancelOperation(_:)):
            return .escape
        case #selector(NSResponder.moveUp(_:)):
            return .upArrow
        case #selector(NSResponder.moveDown(_:)):
            return .downArrow
        default:
            return nil
        }
    }

    private static func composerModifiers(from flags: NSEvent.ModifierFlags) -> ComposerKeyEvent.Modifiers {
        let deviceFlags = flags.intersection(.deviceIndependentFlagsMask)
        var modifiers: ComposerKeyEvent.Modifiers = []
        if deviceFlags.contains(.shift) { modifiers.insert(.shift) }
        if deviceFlags.contains(.option) { modifiers.insert(.option) }
        if deviceFlags.contains(.command) { modifiers.insert(.command) }
        return modifiers
    }

    // MARK: - Paste interception

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard isEditable,
              window?.firstResponder === self,
              event.type == .keyDown,
              event.charactersIgnoringModifiers?.lowercased() == "v" else {
            return super.performKeyEquivalent(with: event)
        }

        let modifiers = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        if modifiers == [.command] {
            paste(nil)
            return true
        } else if modifiers == [.command, .option, .shift] {
            pasteAsPlainText(nil)
            return true
        }

        return super.performKeyEquivalent(with: event)
    }

    override func paste(_ sender: Any?) {
        guard isEditable else { return }
        if handlePaste(forcePlainText: false) { return }
        super.pasteAsPlainText(sender)
    }

    override func pasteAsPlainText(_ sender: Any?) {
        guard isEditable else { return }
        if handlePaste(forcePlainText: true) { return }
        super.pasteAsPlainText(sender)
    }

    override func pasteAsRichText(_ sender: Any?) {
        pasteAsPlainText(sender)
    }

    private func handlePaste(forcePlainText: Bool) -> Bool {
        guard let onPastePayload else { return false }
        let payload = Self.makePastePayload(from: NSPasteboard.general, forcePlainText: forcePlainText)
        return onPastePayload(payload)
    }

    static func makePastePayload(from pasteboard: NSPasteboard, forcePlainText: Bool) -> ComposerPastePayload {
        let fileURLs = (pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [URL]) ?? []

        let imageData: Data?
        if fileURLs.isEmpty && !forcePlainText {
            imageData = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff)
        } else {
            imageData = nil
        }

        let plainText = pasteboard.string(forType: .string)
        return ComposerPastePayload(
            fileURLs: fileURLs,
            imageData: imageData,
            plainText: plainText,
            forcePlainText: forcePlainText
        )
    }
}

/// Scroll container for `ComposerSTTextView` that routes clicks in blank areas
/// (content insets or empty clip-view space below short text) directly into the
/// editor instead of dropping focus.
@MainActor
final class ComposerScrollView: NSScrollView {
    override func mouseDown(with event: NSEvent) {
        if let textView = documentView as? ComposerSTTextView, textView.isEditable {
            let wasFocused = window?.firstResponder === textView
            window?.makeFirstResponder(textView)
            let localPoint = textView.convert(event.locationInWindow, from: nil)
            if !wasFocused || localPoint.y >= textView.bounds.maxY || localPoint.x >= textView.bounds.maxX {
                let end = (textView.text as NSString?)?.length ?? 0
                textView.textSelection = NSRange(location: end, length: 0)
            }
            return
        }
        super.mouseDown(with: event)
    }

    override func resetCursorRects() {
        super.resetCursorRects()
        if let textView = documentView as? ComposerSTTextView, textView.isEditable {
            addCursorRect(bounds, cursor: .iBeam)
        }
    }
}

/// Non-hit-testable overlay drawing the placeholder at the exact origin where
/// TextKit 2 renders the first line fragment.
private final class PlaceholderOverlayView: NSView {
    var text: String = "" {
        didSet { needsDisplay = true }
    }

    var font: NSFont = .systemFont(ofSize: ComposerTextView.fontSize) {
        didSet { needsDisplay = true }
    }

    var color: NSColor = ComposerTextView.placeholderColor {
        didSet { needsDisplay = true }
    }

    override var isFlipped: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? {
        nil
    }

    override func draw(_ dirtyRect: NSRect) {
        guard !text.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color
        ]
        (text as NSString).draw(at: .zero, withAttributes: attributes)
    }
}
