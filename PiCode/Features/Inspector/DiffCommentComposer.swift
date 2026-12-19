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
    let linePreview: String
}

struct DiffCommentComposer: View {
    var side: DiffReviewComment.Side
    var lineNumber: Int
    var isEditing: Bool = false
    @Binding var text: String
    var onSubmit: () -> Void
    var onCancel: () -> Void

    private var canSubmit: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Circle()
                    .fill(sideAccentColor)
                    .frame(width: 6, height: 6)
                Text(headerLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
                Text("⌘↩ Submit · Esc Cancel")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
            }

            DiffCommentTextView(
                text: $text,
                placeholder: L10n.string("Write a review comment…"),
                onSubmit: {
                    if canSubmit { onSubmit() }
                },
                onCancel: onCancel
            )
            .frame(height: 64)
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(AppTheme.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(AppTheme.cardStroke, lineWidth: 1)
            )

            HStack(spacing: 8) {
                Spacer(minLength: 0)
                Button("Cancel", action: onCancel)
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                Button(isEditing ? "Save comment" : "Add comment") {
                    if canSubmit { onSubmit() }
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                .disabled(!canSubmit)
            }
        }
        .padding(10)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppTheme.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var headerLabel: String {
        L10n.string("Line \(lineNumber) (\(side.rawValue))")
    }

    private var sideAccentColor: Color {
        switch side {
        case .old: return AppTheme.diffRemovedAccent
        case .new: return AppTheme.diffAddedAccent
        case .context: return .accentColor
        }
    }
}

struct DiffCommentCard: View {
    var comment: DiffReviewComment
    var isStale: Bool = false
    var onEdit: () -> Void
    var onDelete: () -> Void

    @State private var isHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(sideAccentColor)
                    .frame(width: 6, height: 6)
                Text(headerLabel)
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                if isStale {
                    Text("Unanchored")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                }
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Button(action: onEdit) {
                        HugeIcon(name: "edit-02", size: 12)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Edit")
                    .accessibilityLabel("Edit comment")

                    Button(action: onDelete) {
                        HugeIcon(name: "delete-01", size: 12)
                            .frame(width: 18, height: 18)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Delete")
                    .accessibilityLabel("Delete comment")
                }
                .opacity(isHovering ? 1 : 0.65)
            }

            if isStale && !comment.linePreview.isEmpty {
                Text(verbatim: comment.linePreview)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(verbatim: comment.body)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(AppTheme.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isStale ? Color.orange.opacity(0.35) : AppTheme.cardStroke, lineWidth: 1)
        )
        .padding(.horizontal, 10)
        .padding(.vertical, 4)
        .onHover { isHovering = $0 }
    }

    private var headerLabel: String {
        L10n.string("Line \(comment.lineNumber) (\(comment.side.rawValue))")
    }

    private var sideAccentColor: Color {
        switch comment.side {
        case .old: return AppTheme.diffRemovedAccent
        case .new: return AppTheme.diffAddedAccent
        case .context: return .accentColor
        }
    }
}

// MARK: - AppKit multiline editor with IME-safe shortcuts

private struct DiffCommentTextView: NSViewRepresentable {
    @Binding var text: String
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
        textView.textContainerInset = NSSize(width: 2, height: 2)
        textView.drawsBackground = false
        textView.font = NSFont.systemFont(ofSize: 12)
        textView.textColor = .labelColor
        textView.insertionPointColor = .labelColor
        textView.placeholder = placeholder
        textView.string = text
        textView.setAccessibilityLabel(placeholder)
        textView.onSubmit = { context.coordinator.parent.onSubmit() }
        textView.onCancel = { context.coordinator.parent.onCancel() }

        scrollView.documentView = textView
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        context.coordinator.parent = self
        guard let textView = scrollView.documentView as? DiffCommentNSTextView else { return }
        textView.placeholder = placeholder
        textView.setAccessibilityLabel(placeholder)
        textView.onSubmit = { context.coordinator.parent.onSubmit() }
        textView.onCancel = { context.coordinator.parent.onCancel() }

        if !textView.hasMarkedText() && textView.string != text {
            let selectedRange = textView.selectedRange()
            textView.string = text
            let maxLocation = (text as NSString).length
            let safeLocation = min(selectedRange.location, maxLocation)
            textView.setSelectedRange(NSRange(location: safeLocation, length: 0))
            textView.needsDisplay = true
        }
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: DiffCommentTextView

        init(_ parent: DiffCommentTextView) {
            self.parent = parent
        }

        func textDidChange(_ notification: Notification) {
            guard let textView = notification.object as? NSTextView else { return }
            parent.text = textView.string
            textView.needsDisplay = true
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
    private var didRequestInitialFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window, !didRequestInitialFocus else { return }
        didRequestInitialFocus = true
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, self.window === window else { return }
            window.makeFirstResponder(self)
        }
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
            .font: font ?? NSFont.systemFont(ofSize: 12),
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
