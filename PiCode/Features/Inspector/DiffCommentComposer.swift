//
//  DiffCommentComposer.swift
//  PiCode
//
//  Sleek single-surface inline composer and compact card for line-level diff
//  review comments. Supports ⌘Return to submit, Esc to cancel, and ⌘C to copy
//  the selected diff snippet when the comment editor has no text selected,
//  while respecting active IME marked text.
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

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.speechDictationController) private var dictationController
    @Environment(\.speechDictationPreferOnDevice) private var dictationPreferOnDevice
    @Environment(\.speechDictationLocale) private var dictationLocale
    @Environment(\.speechDictationErrorReporter) private var dictationErrorReporter

    @State private var didCopySnippet = false
    @State private var isSnippetExpanded = false
    @State private var isSnippetToggleHovered = false
    @State private var isSidecarHovered = false
    @State private var isEditorFocused = false
    @State private var editorHeight: CGFloat = 34
    @State private var dictationTargetID = "diff-comment-\(UUID().uuidString)"

    private var resolvedEndLine: Int {
        max(lineNumber, endLineNumber ?? lineNumber)
    }

    private var singleSideSpan: Int {
        max(1, resolvedEndLine - lineNumber + 1)
    }

    private var snippetLines: [Substring] {
        guard let codeSnippet, !codeSnippet.isEmpty else { return [] }
        return codeSnippet.split(separator: "\n", omittingEmptySubsequences: false)
    }

    private var displayedLineCount: Int {
        max(singleSideSpan, snippetLines.count)
    }

    private var singleLineSnippetSummary: String? {
        guard !snippetLines.isEmpty else { return nil }
        let firstNonEmpty = snippetLines
            .first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty })
            ?? snippetLines[0]
        let trimmed = firstNonEmpty.trimmingCharacters(in: .whitespaces)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var canSubmit: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @Environment(\.locale) private var locale
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        VStack(alignment: .leading, spacing: 0) {
            headerBar

            if isSnippetExpanded, !snippetLines.isEmpty {
                expandedSnippetPreview
                    .padding(.horizontal, 11)
                    .padding(.bottom, 6)
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }

            DiffCommentTextView(
                text: $text,
                measuredHeight: $editorHeight,
                isFocused: $isEditorFocused,
                placeholder: L10n.string("Write a review comment…"),
                minHeight: 34,
                onCopyFallback: onCopySnippet != nil ? {
                    triggerCopySnippet()
                    return true
                } : nil,
                onSubmit: {
                    if canSubmit { onSubmit() }
                },
                onCancel: onCancel
            )
            .frame(height: editorHeight)
            .padding(.horizontal, 9)
            .padding(.top, 2)
            .padding(.bottom, 6)

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(colorScheme == .dark ? 0.55 : 0.48))
                .frame(height: 0.5)

            footerBar
        }
        .background(AppTheme.composerFill, in: shape)
        .overlay {
            shape.strokeBorder(
                isEditorFocused
                    ? AppTheme.accent.opacity(colorScheme == .dark ? 0.50 : 0.42)
                    : AppTheme.cardStroke.opacity(colorScheme == .dark ? 0.95 : 0.90),
                lineWidth: isEditorFocused ? 1 : 0.75
            )
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.24 : 0.055),
            radius: 6,
            y: 2
        )
        .animation(.easeOut(duration: 0.14), value: isEditorFocused)
        .animation(.easeOut(duration: 0.14), value: isSnippetExpanded)
        .onChange(of: codeSnippet) { _, _ in
            isSnippetExpanded = false
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
    }

    private var headerBar: some View {
        HStack(spacing: 6) {
            DiffCommentAnchorPill(
                side: side,
                lineNumber: lineNumber,
                endLineNumber: resolvedEndLine
            )

            if displayedLineCount > singleSideSpan {
                Text(L10n.string("\(displayedLineCount) lines"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            if isEditing {
                Text("Editing")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            if let summary = singleLineSnippetSummary {
                let canExpand = snippetLines.count > 1
                Button {
                    if canExpand {
                        isSnippetExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 4) {
                        Text(verbatim: summary)
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(isSnippetToggleHovered && canExpand ? .secondary : .tertiary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if canExpand {
                            HugeIcon(
                                name: isSnippetExpanded ? "arrow-down-01" : "arrow-right-01",
                                size: 9
                            )
                            .foregroundStyle(.quaternary)
                        }
                    }
                    .padding(.vertical, 2)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(!canExpand)
                .onHover { isSnippetToggleHovered = $0 }
            }

            Spacer(minLength: 4)

            if onCopySnippet != nil {
                DiffCircularIconButton(
                    iconName: didCopySnippet ? "checkmark-circle-01" : "copy-01",
                    iconSize: 11,
                    diameter: 22,
                    isActive: didCopySnippet,
                    activeColor: AppTheme.diffAddedAccent,
                    help: didCopySnippet ? "Copied" : "Copy"
                ) {
                    triggerCopySnippet()
                }
            }
        }
        .padding(.leading, 11)
        .padding(.trailing, 8)
        .padding(.top, 7)
        .padding(.bottom, 3)
    }

    private var expandedSnippetPreview: some View {
        let shownLines = snippetLines.prefix(6).joined(separator: "\n")
        let overflowCount = max(0, snippetLines.count - 6)
        return VStack(alignment: .leading, spacing: 3) {
            Text(verbatim: shownLines)
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineSpacing(2)
                .lineLimit(6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .textSelection(.enabled)

            if overflowCount > 0 {
                Text(L10n.string("+\(overflowCount) more lines"))
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 6)
        .background(
            Color.primary.opacity(colorScheme == .dark ? 0.045 : 0.032),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
    }

    private var footerBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                Text(verbatim: "⌘↩")
                Text(verbatim: "·")
                Text(verbatim: "Esc")
            }
            .font(.system(size: 10, weight: .medium, design: .monospaced))
            .foregroundStyle(.quaternary)
            .fixedSize()

            if let dictationController {
                DictationMicButton(
                    targetID: dictationTargetID,
                    controller: dictationController,
                    text: $text,
                    preferOnDevice: dictationPreferOnDevice,
                    localeIdentifier: dictationLocale,
                    iconSize: 12,
                    controlSize: 22,
                    compactPill: true,
                    registerShortcut: false,
                    onError: dictationErrorReporter
                )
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
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(AppTheme.accent)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4.5)
                    .background(
                        AppTheme.accent.opacity(isSidecarHovered ? 0.15 : 0.085),
                        in: RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
                }
                .buttonStyle(.plain)
                .onHover { isSidecarHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isSidecarHovered)
                .help("Send this selection and note to Sidecar Chat")
            }

            DiffCommentPrimaryPill(
                title: isEditing ? "Save comment" : "Add comment",
                isEnabled: canSubmit,
                usesCapsuleShape: false
            ) {
                if canSubmit { onSubmit() }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private func triggerCopySnippet() {
        guard let onCopySnippet else { return }
        onCopySnippet()
        didCopySnippet = true
        Task {
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            didCopySnippet = false
        }
    }
}

struct DiffCommentCard: View {
    var comment: DiffReviewComment
    var isStale: Bool = false
    var onEdit: () -> Void
    var onDelete: () -> Void
    var onHoverChange: ((Bool) -> Void)? = nil

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovering = false

    private var singleSideSpan: Int {
        max(1, comment.endLineNumber - comment.lineNumber + 1)
    }

    @Environment(\.locale) private var locale
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
        let shape = RoundedRectangle(cornerRadius: 11, style: .continuous)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                DiffCommentAnchorPill(
                    side: comment.side,
                    lineNumber: comment.lineNumber,
                    endLineNumber: comment.endLineNumber,
                    tintOverride: isStale ? .orange : nil
                )

                if comment.selectedLineCount > singleSideSpan {
                    Text(L10n.string("\(comment.selectedLineCount) lines"))
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .fixedSize()
                }

                if isStale {
                    Text("Unanchored")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(
                            Color.orange.opacity(colorScheme == .dark ? 0.18 : 0.11),
                            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
                        )
                        .fixedSize()
                }

                if let quote = inlineQuotePreview {
                    Text(verbatim: quote)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    DiffCircularIconButton(
                        iconName: "edit-02",
                        iconSize: 11.5,
                        diameter: 22,
                        help: "Edit",
                        accessibilityLabel: "Edit comment",
                        action: onEdit
                    )

                    DiffCircularIconButton(
                        iconName: "delete-01",
                        iconSize: 11.5,
                        diameter: 22,
                        hoverTint: AppTheme.diffRemovedAccent,
                        help: "Delete",
                        accessibilityLabel: "Delete comment",
                        action: onDelete
                    )
                }
                .opacity(isHovering ? 1 : 0.30)
                .animation(.easeOut(duration: 0.14), value: isHovering)
            }

            Text(verbatim: comment.body)
                .font(.system(size: 12.5))
                .foregroundStyle(.primary)
                .lineSpacing(2.5)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 11)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.composerFill, in: shape)
        .overlay {
            shape.strokeBorder(
                isStale
                    ? Color.orange.opacity(isHovering ? 0.48 : 0.32)
                    : (isHovering ? AppTheme.cardStroke : AppTheme.cardStroke.opacity(0.75)),
                lineWidth: 0.75
            )
        }
        .shadow(
            color: Color.black.opacity(colorScheme == .dark ? 0.16 : 0.035),
            radius: 4,
            y: 1
        )
        .padding(.horizontal, 12)
        .padding(.vertical, 2)
        .animation(.easeOut(duration: 0.14), value: isHovering)
        .onHover { hovering in
            isHovering = hovering
            onHoverChange?(hovering)
        }
    }

    private var inlineQuotePreview: String? {
        let sourceText: String? = if isStale {
            comment.linePreview
        } else {
            comment.codeSnippet
        }
        guard let sourceText else { return nil }
        let lines = sourceText.split(separator: "\n", omittingEmptySubsequences: false)
        let firstNonEmpty = lines.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) ?? lines.first
        let trimmed = firstNonEmpty?.trimmingCharacters(in: .whitespaces) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Shared Review Annotation Primitives

enum DiffCommentVisuals {
    static func accentColor(for side: DiffReviewComment.Side) -> Color {
        switch side {
        case .old: return AppTheme.diffRemovedAccent
        case .new: return AppTheme.diffAddedAccent
        case .context: return AppTheme.accent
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

    @Environment(\.colorScheme) private var colorScheme

    private var tint: Color {
        tintOverride ?? DiffCommentVisuals.accentColor(for: side)
    }

    var body: some View {
        HStack(spacing: 3) {
            Text(verbatim: DiffCommentVisuals.sideSymbol(for: side))
                .font(.system(size: 10.5, weight: .bold, design: .monospaced))
            Text(verbatim: DiffCommentVisuals.compactLineLabel(lineNumber: lineNumber, endLineNumber: endLineNumber))
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(
            tint.opacity(colorScheme == .dark ? 0.16 : 0.10),
            in: RoundedRectangle(cornerRadius: 5, style: .continuous)
        )
        .fixedSize()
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
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4.5)
                .background(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .fill(isHovered ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6.5, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

struct DiffCommentPrimaryPill: View {
    var title: LocalizedStringKey
    var isEnabled: Bool
    var usesCapsuleShape: Bool = true
    var action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        let cornerRadius: CGFloat = usesCapsuleShape ? 999 : 6.5
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        Button(action: action) {
            Text(title)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    isEnabled
                        ? AppTheme.prominentPillText
                        : Color.secondary.opacity(colorScheme == .dark ? 0.55 : 0.60)
                )
                .padding(.horizontal, usesCapsuleShape ? 13 : 11)
                .padding(.vertical, usesCapsuleShape ? 5 : 4.5)
                .background(
                    shape.fill(
                        isEnabled
                            ? AppTheme.prominentPillFill.opacity(isHovered ? 0.88 : 1)
                            : Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055)
                    )
                )
                .overlay {
                    if !isEnabled {
                        shape.strokeBorder(AppTheme.cardStroke.opacity(0.65), lineWidth: 0.5)
                    }
                }
                .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

// MARK: - AppKit multiline editor with auto-grow, focus tracking, copy fallback, and IME-safe shortcuts

struct DiffCommentTextView: NSViewRepresentable {
    @Binding var text: String
    @Binding var measuredHeight: CGFloat
    @Binding var isFocused: Bool
    var placeholder: String
    var minHeight: CGFloat = 52
    var onCopyFallback: (() -> Bool)? = nil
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
        textView.textContainerInset = NSSize(width: 2, height: 3)
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 12.5)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.placeholder = placeholder
        textView.string = text
        textView.setAccessibilityLabel(placeholder)
        textView.onCopyFallback = onCopyFallback != nil
            ? { context.coordinator.parent.onCopyFallback?() ?? false }
            : nil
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
        textView.onCopyFallback = onCopyFallback != nil
            ? { context.coordinator.parent.onCopyFallback?() ?? false }
            : nil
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
            let floorHeight = parent.minHeight
            let clamped = min(136, max(floorHeight, height))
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
    var onCopyFallback: (() -> Bool)?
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

    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.copy(_:)),
           selectedRange().length == 0,
           onCopyFallback != nil {
            return true
        }
        return super.validateUserInterfaceItem(item)
    }

    override func copy(_ sender: Any?) {
        if selectedRange().length == 0, let onCopyFallback, onCopyFallback() {
            return
        }
        super.copy(sender)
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
