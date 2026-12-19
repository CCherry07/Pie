//
//  DiffCommentComposer.swift
//  PiCode
//
//  Inline multiline composer and compact card for line-level diff review
//  comments. Supports ⌘Return to submit and Esc to cancel while respecting
//  active IME marked text.
//

import AppKit
import SwiftUI

struct DiffCommentAnchor: Equatable, Hashable, Sendable {
    let side: DiffReviewComment.Side
    let lineNumber: Int
    let endLineNumber: Int
    let linePreview: String
    let codeSnippet: String?
    let selectedLineIDs: Set<Int>
    let firstLineID: Int?
    let lastLineID: Int?
    let startUTF16Offset: Int?
    let endUTF16Offset: Int?

    var isMultiLine: Bool {
        endLineNumber > lineNumber || selectedLineIDs.count > 1
    }

    var lineCount: Int {
        max(selectedLineIDs.count, endLineNumber - lineNumber + 1)
    }

    init(
        side: DiffReviewComment.Side,
        lineNumber: Int,
        endLineNumber: Int? = nil,
        linePreview: String,
        codeSnippet: String? = nil,
        selectedLineIDs: Set<Int> = [],
        firstLineID: Int? = nil,
        lastLineID: Int? = nil,
        startUTF16Offset: Int? = nil,
        endUTF16Offset: Int? = nil
    ) {
        self.side = side
        let end = endLineNumber ?? lineNumber
        self.lineNumber = min(lineNumber, end)
        self.endLineNumber = max(lineNumber, end)
        self.linePreview = linePreview
        self.codeSnippet = codeSnippet
        self.selectedLineIDs = selectedLineIDs
        self.firstLineID = firstLineID
        self.lastLineID = lastLineID
        self.startUTF16Offset = startUTF16Offset
        self.endUTF16Offset = endUTF16Offset
    }

    init(
        selection: DiffSelectionRangeAnchor,
        firstLineID: Int? = nil,
        lastLineID: Int? = nil
    ) {
        self.side = selection.side
        self.lineNumber = selection.startLine
        self.endLineNumber = selection.endLine
        self.linePreview = selection.linePreview
        self.codeSnippet = selection.codeSnippet
        self.selectedLineIDs = selection.selectedLineIDs
        self.firstLineID = firstLineID
        self.lastLineID = lastLineID
        self.startUTF16Offset = selection.startUTF16Offset
        self.endUTF16Offset = selection.endUTF16Offset
    }
}

struct DiffCommentComposer: View {
    var side: DiffReviewComment.Side
    var lineNumber: Int
    var endLineNumber: Int? = nil
    var codeSnippet: String? = nil
    var isEditing: Bool = false
    @Binding var text: String
    var onCopySnippet: (() -> Void)? = nil
    var onAskSidecar: (() -> Void)? = nil
    var onSubmit: () -> Void
    var onCancel: () -> Void

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    @State private var didCopySnippet = false
    @State private var isSnippetHovered = false
    @State private var isEditorFocused = false
    @State private var editorHeight: CGFloat = 52

    private var resolvedEndLine: Int {
        max(lineNumber, endLineNumber ?? lineNumber)
    }

    private var displayedLineCount: Int {
        let snippetCount = codeSnippet?
            .split(separator: "\n", omittingEmptySubsequences: false)
            .count ?? 0
        return max(resolvedEndLine - lineNumber + 1, snippetCount)
    }

    private var isMultiLine: Bool {
        resolvedEndLine > lineNumber
    }

    private var canSubmit: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 6) {
                DiffCommentAnchorPill(
                    side: side,
                    lineNumber: lineNumber,
                    endLineNumber: resolvedEndLine
                )

                if displayedLineCount > 1 {
                    Text(L10n.string("\(displayedLineCount) lines"))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(AppTheme.sidebarRowHighlight.opacity(0.8), in: Capsule())
                }

                if isEditing {
                    Text("Editing")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                }

                Spacer(minLength: 4)
            }

            if let snippet = codeSnippet, !snippet.isEmpty {
                let previewLines = snippet.split(separator: "\n", omittingEmptySubsequences: false)
                let shownLines = previewLines.prefix(3).joined(separator: "\n")
                let overflowCount = max(0, previewLines.count - 3)
                ZStack(alignment: .topTrailing) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(verbatim: shownLines)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .lineSpacing(2)
                            .lineLimit(3)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if overflowCount > 0 {
                            Text(L10n.string("+\(overflowCount) more lines"))
                                .font(.system(size: 10, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .padding(.leading, 11)
                    .padding(.trailing, onCopySnippet == nil ? 10 : 30)
                    .padding(.vertical, 7)

                    if let onCopySnippet {
                        DiffCircularIconButton(
                            iconName: didCopySnippet ? "checkmark-circle-01" : "copy-01",
                            iconSize: 11,
                            diameter: 22,
                            isActive: didCopySnippet,
                            activeColor: AppTheme.diffAddedAccent,
                            help: didCopySnippet ? "Copied" : "Copy"
                        ) {
                            onCopySnippet()
                            didCopySnippet = true
                            Task {
                                try? await Task.sleep(nanoseconds: 1_300_000_000)
                                didCopySnippet = false
                            }
                        }
                        .padding(4)
                        .opacity(isSnippetHovered || didCopySnippet ? 1 : 0.45)
                    }
                }
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(reduceTransparency ? AppTheme.background.opacity(0.85) : Color.primary.opacity(0.045))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(
                            reduceTransparency ? AppTheme.cardStroke.opacity(0.6) : Color.primary.opacity(0.07),
                            lineWidth: 0.5
                        )
                )
                .overlay(alignment: .leading) {
                    Capsule()
                        .fill(sideAccentColor.opacity(0.75))
                        .frame(width: 2)
                        .padding(.vertical, 5)
                        .padding(.leading, 3.5)
                }
                .onHover { isSnippetHovered = $0 }
            }

            DiffCommentTextView(
                text: $text,
                measuredHeight: $editorHeight,
                isFocused: $isEditorFocused,
                placeholder: L10n.string("Write a review comment…"),
                onSubmit: {
                    if canSubmit { onSubmit() }
                },
                onCancel: onCancel
            )
            .frame(height: editorHeight)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(reduceTransparency ? AppTheme.background : AppTheme.background.opacity(0.58))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(
                        isEditorFocused
                            ? sideAccentColor.opacity(0.55)
                            : (reduceTransparency ? AppTheme.cardStroke.opacity(0.8) : Color.primary.opacity(0.09)),
                        lineWidth: isEditorFocused ? 1 : 0.65
                    )
            )
            .animation(.easeOut(duration: 0.14), value: isEditorFocused)

            HStack(spacing: 8) {
                HStack(spacing: 4) {
                    DiffKeycapBadge(label: "⌘↩")
                    DiffKeycapBadge(label: "Esc")
                }

                Spacer(minLength: 4)

                DiffCommentSecondaryPill(title: "Cancel", action: onCancel)

                if let onAskSidecar, !isEditing {
                    Button {
                        onAskSidecar()
                    } label: {
                        HStack(spacing: 4) {
                            HugeIcon(name: "message-multiple-01", size: 11)
                            Text("Sidecar")
                                .font(.caption.weight(.medium))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.accentColor.opacity(0.28), lineWidth: 0.5)
                        )
                        .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .help("Send this selection and note to Sidecar Chat")
                }

                DiffCommentPrimaryPill(
                    title: isEditing ? "Save comment" : "Add comment",
                    isEnabled: canSubmit
                ) {
                    if canSubmit { onSubmit() }
                }
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 12)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(sideAccentColor.opacity(isEditorFocused ? 0.95 : 0.75))
                .frame(width: 2.5)
                .padding(.vertical, 11)
                .padding(.leading, 4.5)
        }
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 16, style: .continuous),
            interactive: false,
            tint: isEditorFocused ? sideAccentColor.opacity(0.05) : nil,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: isEditorFocused ? sideAccentColor.opacity(0.38) : AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
        .overlay {
            if !reduceTransparency && isEditorFocused {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(sideAccentColor.opacity(0.34), lineWidth: 0.75)
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 4)
    }

    private var sideAccentColor: Color {
        DiffCommentVisuals.accentColor(for: side)
    }
}

struct DiffCommentCard: View {
    var comment: DiffReviewComment
    var isStale: Bool = false
    var onEdit: () -> Void
    var onDelete: () -> Void
    var onHoverChange: ((Bool) -> Void)? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                DiffCommentAnchorPill(
                    side: comment.side,
                    lineNumber: comment.lineNumber,
                    endLineNumber: comment.endLineNumber,
                    tintOverride: isStale ? .orange : nil
                )

                if comment.isMultiLine {
                    Text(L10n.string("\(comment.selectedLineCount) lines"))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6.5)
                        .padding(.vertical, 2)
                        .background(AppTheme.sidebarRowHighlight.opacity(0.8), in: Capsule())
                }

                if isStale {
                    Text("Unanchored")
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.orange.opacity(0.13), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.orange.opacity(0.28), lineWidth: 0.5)
                        )
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    DiffCircularIconButton(
                        iconName: "edit-02",
                        iconSize: 12,
                        diameter: 22,
                        help: "Edit",
                        accessibilityLabel: "Edit comment",
                        action: onEdit
                    )

                    DiffCircularIconButton(
                        iconName: "delete-01",
                        iconSize: 12,
                        diameter: 22,
                        hoverTint: AppTheme.diffRemovedAccent,
                        help: "Delete",
                        accessibilityLabel: "Delete comment",
                        action: onDelete
                    )
                }
                .opacity(isHovering ? 1 : 0.38)
                .animation(.easeOut(duration: 0.14), value: isHovering)
            }

            if let quote = displayedQuote {
                Text(verbatim: quote)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(isStale ? .tertiary : .secondary)
                    .lineSpacing(1.5)
                    .lineLimit(2)
                    .truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 10)
                    .padding(.trailing, 8)
                    .padding(.vertical, 5)
                    .background(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .fill(reduceTransparency ? AppTheme.background.opacity(0.8) : Color.primary.opacity(0.045))
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .stroke(
                                reduceTransparency ? AppTheme.cardStroke.opacity(0.5) : Color.primary.opacity(0.07),
                                lineWidth: 0.5
                            )
                    )
                    .overlay(alignment: .leading) {
                        Capsule()
                            .fill(accentColor.opacity(0.68))
                            .frame(width: 2)
                            .padding(.vertical, 4)
                            .padding(.leading, 3)
                    }
            }

            Text(verbatim: comment.body)
                .font(.callout)
                .foregroundStyle(.primary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.leading, 16)
        .padding(.trailing, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .leading) {
            Capsule()
                .fill(accentColor.opacity(isHovering ? 0.95 : 0.68))
                .frame(width: 2.5)
                .padding(.vertical, 10)
                .padding(.leading, 4.5)
        }
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 16, style: .continuous),
            interactive: true,
            tint: isStale
                ? Color.orange.opacity(0.08)
                : (isHovering ? accentColor.opacity(0.04) : nil),
            fallbackFill: AppTheme.elevated,
            fallbackStroke: isStale
                ? Color.orange.opacity(isHovering ? 0.5 : 0.35)
                : (isHovering ? accentColor.opacity(0.36) : AppTheme.cardStroke),
            fallbackShadow: AppTheme.composerShadow
        )
        .overlay {
            if !reduceTransparency && (isHovering || isStale) {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(
                        isStale ? Color.orange.opacity(0.32) : accentColor.opacity(0.32),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 3)
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { hovering in
            isHovering = hovering
            onHoverChange?(hovering)
        }
    }

    private var accentColor: Color {
        isStale ? .orange : DiffCommentVisuals.accentColor(for: comment.side)
    }

    private var displayedQuote: String? {
        if isStale {
            let trimmed = comment.linePreview.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        if let snippet = comment.codeSnippet {
            let lines = snippet
                .split(separator: "\n", omittingEmptySubsequences: false)
                .prefix(2)
                .joined(separator: "\n")
                .trimmingCharacters(in: .newlines)
            return lines.isEmpty ? nil : lines
        }
        return nil
    }
}

// MARK: - Shared Review Annotation Primitives

enum DiffCommentVisuals {
    static func accentColor(for side: DiffReviewComment.Side) -> Color {
        switch side {
        case .old: return AppTheme.diffRemovedAccent
        case .new: return AppTheme.diffAddedAccent
        case .context: return .accentColor
        }
    }

    static func sideSymbol(for side: DiffReviewComment.Side) -> String {
        switch side {
        case .old: return "−"
        case .new: return "+"
        case .context: return "•"
        }
    }

    static func compactLineLabel(lineNumber: Int, endLineNumber: Int) -> String {
        if endLineNumber > lineNumber {
            return "L\(lineNumber)–\(endLineNumber)"
        }
        return "L\(lineNumber)"
    }

    static func accessibleHeaderLabel(
        side: DiffReviewComment.Side,
        lineNumber: Int,
        endLineNumber: Int
    ) -> String {
        if endLineNumber > lineNumber {
            return L10n.string("Lines \(lineNumber)–\(endLineNumber) (\(side.rawValue))")
        }
        return L10n.string("Line \(lineNumber) (\(side.rawValue))")
    }
}

struct DiffCommentAnchorPill: View {
    var side: DiffReviewComment.Side
    var lineNumber: Int
    var endLineNumber: Int
    var tintOverride: Color? = nil

    private var tint: Color {
        tintOverride ?? DiffCommentVisuals.accentColor(for: side)
    }

    var body: some View {
        HStack(spacing: 4) {
            Text(verbatim: DiffCommentVisuals.sideSymbol(for: side))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            Text(verbatim: DiffCommentVisuals.compactLineLabel(lineNumber: lineNumber, endLineNumber: endLineNumber))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 7.5)
        .padding(.vertical, 2.5)
        .background(tint.opacity(0.12), in: Capsule())
        .overlay(
            Capsule()
                .stroke(tint.opacity(0.28), lineWidth: 0.5)
        )
        .accessibilityLabel(
            DiffCommentVisuals.accessibleHeaderLabel(
                side: side,
                lineNumber: lineNumber,
                endLineNumber: endLineNumber
            )
        )
    }
}

struct DiffKeycapBadge: View {
    var label: String

    var body: some View {
        Text(verbatim: label)
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.tertiary)
            .padding(.horizontal, 5.5)
            .padding(.vertical, 2)
            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 0.5)
            )
    }
}

struct DiffCommentSecondaryPill: View {
    var title: LocalizedStringKey
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .padding(.horizontal, 11)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(AppTheme.sidebarRowHighlight.opacity(isHovered ? 0.95 : 0.65))
                )
                .overlay(
                    Capsule()
                        .stroke(AppTheme.cardStroke.opacity(isHovered ? 0.8 : 0.5), lineWidth: 0.5)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

struct DiffCommentPrimaryPill: View {
    var title: LocalizedStringKey
    var isEnabled: Bool
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(.medium))
                .foregroundStyle(AppTheme.prominentPillText)
                .padding(.horizontal, 13)
                .padding(.vertical, 5)
                .background(
                    Capsule()
                        .fill(AppTheme.prominentPillFill)
                        .opacity(isEnabled ? (isHovered ? 0.9 : 1) : 0.42)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - AppKit multiline editor with auto-grow, focus tracking, and IME-safe shortcuts

struct DiffCommentTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var isFocused: Bool
    var placeholder: String
    var onSubmit: () -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let textView = DiffCommentNSTextView()
        textView.delegate = context.coordinator
        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsUndo = true
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.textContainer?.widthTracksTextView = true
        textView.textContainerInset = NSSize(width: 3, height: 4)
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 12.5)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.placeholder = placeholder
        textView.string = text
        textView.setAccessibilityLabel(placeholder)
        textView.onSubmit = { context.coordinator.parent.onSubmit() }
        textView.onCancel = { context.coordinator.parent.onCancel() }
        textView.onFocusChange = { focused in
            context.coordinator.updateFocus(focused)
        }
        textView.onHeightNeeded = { height in
            context.coordinator.updateHeight(height)
        }

        scrollView.documentView = textView
        DispatchQueue.main.async {
            textView.notifyMeasuredHeight()
        }
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? DiffCommentNSTextView else { return }
        textView.placeholder = placeholder
        textView.setAccessibilityLabel(placeholder)
        textView.onSubmit = { context.coordinator.parent.onSubmit() }
        textView.onCancel = { context.coordinator.parent.onCancel() }
        textView.onFocusChange = { focused in
            context.coordinator.updateFocus(focused)
        }
        textView.onHeightNeeded = { height in
            context.coordinator.updateHeight(height)
        }

        if !textView.hasMarkedText() && textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            let maxLocation = (text as NSString).length
            let safeLocation = min(selectedRange.location, maxLocation)
            textView.setSelectedRange(NSRange(location: safeLocation, length: 0))
            textView.needsDisplay = true
            textView.notifyMeasuredHeight()
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DiffCommentTextView

        init(_ parent: DiffCommentTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? DiffCommentNSTextView else { return }
            parent.text = textView.string
            textView.needsDisplay = true
            textView.notifyMeasuredHeight()
        }

        func updateFocus(_ focused: Bool) {
            guard parent.isFocused != focused else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.isFocused != focused else { return }
                self.parent.isFocused = focused
            }
        }

        func updateHeight(_ height: CGFloat) {
            let clamped = min(136, max(52, height))
            guard abs(parent.measuredHeight - clamped) > 1.0 else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, abs(self.parent.measuredHeight - clamped) > 1.0 else { return }
                self.parent.measuredHeight = clamped
            }
        }
    }
}

private final class DiffCommentNSTextView: NSTextView {
    var placeholder: String = "" {
        didSet {
            if oldValue != placeholder { needsDisplay = true }
        }
    }
    var onSubmit: (() -> Void)?
    var onCancel: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?
    var onHeightNeeded: ((CGFloat) -> Void)?
    private var didRequestInitialFocus = false
    private var lastReportedWidth: CGFloat = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didRequestInitialFocus else { return }
        didRequestInitialFocus = true
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { onFocusChange?(true) }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok { onFocusChange?(false) }
        return ok
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        if abs(newSize.width - lastReportedWidth) > 2 {
            lastReportedWidth = newSize.width
            notifyMeasuredHeight()
        }
    }

    func notifyMeasuredHeight() {
        guard let layoutManager, let textContainer else { return }
        layoutManager.ensureLayout(for: textContainer)
        let used = layoutManager.usedRect(for: textContainer)
        let lineHeight = font.map { ceil($0.ascender - $0.descender + $0.leading) } ?? 16
        let contentHeight = max(used.height, lineHeight) + textContainerInset.height * 2 + 4
        onHeightNeeded?(ceil(contentHeight))
    }

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            .subtracting([.numericPad, .function, .capsLock])
        let isReturnKey = event.keyCode == 36 || event.keyCode == 76
        if !hasMarkedText(), isReturnKey, flags == .command {
            onSubmit?()
            return
        }
        super.keyDown(with: event)
    }

    override func cancelOperation(_ sender: Any?) {
        if !hasMarkedText() {
            onCancel?()
            return
        }
        super.cancelOperation(sender)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !hasMarkedText(), !placeholder.isEmpty else { return }
        let attributes: [NSAttributedString.Key: Any] = [
            .font: font ?? NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor.tertiaryLabelColor
        ]
        let origin = textContainerOrigin
        let padding = textContainer?.lineFragmentPadding ?? 5
        let rect = NSRect(
            x: origin.x + padding,
            y: origin.y,
            width: max(0, bounds.width - origin.x - padding * 2),
            height: max(0, bounds.height - origin.y)
        )
        (placeholder as NSString).draw(in: rect, withAttributes: attributes)
    }
}
