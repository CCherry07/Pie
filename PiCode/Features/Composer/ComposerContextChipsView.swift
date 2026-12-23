//
//  ComposerContextChipsView.swift
//  PiCode
//
//  Compact single-line carried-context pills at the top of `ComposerView`
//  (selection quotes, review annotations, linked Sidecar main context,
//  Sidecar/subagent conclusions, and browser context), paired with a
//  non-activating floating hover preview card and click-to-inspect popover.
//

import AppKit
import SwiftUI

// MARK: - Non-Activating Floating Hover Preview Card

@MainActor
final class ComposerContextPreviewPanelController {
    nonisolated static let anchorGap: CGFloat = 6
    nonisolated static let shadowInset: CGFloat = 18
    nonisolated static let minCardWidth: CGFloat = 260
    nonisolated static let maxCardWidth: CGFloat = 460
    nonisolated static let maxCardHeight: CGFloat = 256

    /// Computes screen frame for the hover card anchored above `anchorScreenRect`
    /// (left-aligned to the pill, flipping below only when near the top of the screen),
    /// accounting for transparent shadow padding around the card.
    nonisolated static func panelFrame(
        relativeTo anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        cardSize: CGSize
    ) -> NSRect {
        let inset = shadowInset
        let panelWidth = cardSize.width + inset * 2
        let panelHeight = cardSize.height + inset * 2

        let desiredCardX = anchorScreenRect.minX
        let maxCardX = max(visibleScreenFrame.minX + 8, visibleScreenFrame.maxX - cardSize.width - 8)
        let cardX = min(max(desiredCardX, visibleScreenFrame.minX + 8), maxCardX)

        let aboveCardY = anchorScreenRect.maxY + anchorGap
        let belowCardY = anchorScreenRect.minY - anchorGap - cardSize.height
        let cardY: CGFloat
        if aboveCardY + cardSize.height <= visibleScreenFrame.maxY - 8 {
            cardY = aboveCardY
        } else if belowCardY >= visibleScreenFrame.minY + 8 {
            cardY = belowCardY
        } else {
            let maxY = max(visibleScreenFrame.minY + 8, visibleScreenFrame.maxY - cardSize.height - 8)
            cardY = min(max(aboveCardY, visibleScreenFrame.minY + 8), maxY)
        }

        return NSRect(
            x: cardX - inset,
            y: cardY - inset,
            width: panelWidth,
            height: panelHeight
        )
    }

    private(set) var visibleContextID: UUID?
    private var panel: NonKeyContextPreviewPanel?
    private var hostingView: NSHostingView<ComposerContextHoverCardContainer>?
    private weak var observedWindow: NSWindow?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []

    private var showTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var isPointerInsidePill = false
    private var isPointerInsidePanel = false

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
    }

    func pillHoverChanged(
        isHovering: Bool,
        context: PromptContext,
        anchorScreenRect: NSRect,
        parentWindow: NSWindow?
    ) {
        if isHovering {
            isPointerInsidePill = true
            hideTask?.cancel()
            hideTask = nil

            guard let parentWindow, parentWindow.isVisible else { return }
            if visibleContextID == context.id, panel?.isVisible == true {
                reposition(context: context, anchorScreenRect: anchorScreenRect, parentWindow: parentWindow)
                return
            }

            showTask?.cancel()
            showTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(135))
                guard !Task.isCancelled, let self, self.isPointerInsidePill else { return }
                self.present(context: context, anchorScreenRect: anchorScreenRect, parentWindow: parentWindow)
            }
        } else {
            isPointerInsidePill = false
            showTask?.cancel()
            showTask = nil
            scheduleHideIfNeeded()
        }
    }

    func hideImmediately() {
        showTask?.cancel()
        showTask = nil
        hideTask?.cancel()
        hideTask = nil
        isPointerInsidePill = false
        isPointerInsidePanel = false
        visibleContextID = nil
        stopObservingWindow()
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }

    private func scheduleHideIfNeeded() {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(140))
            guard !Task.isCancelled, let self else { return }
            guard !self.isPointerInsidePill && !self.isPointerInsidePanel else { return }
            self.hideImmediately()
        }
    }

    private func present(
        context: PromptContext,
        anchorScreenRect: NSRect,
        parentWindow: NSWindow
    ) {
        let targetWidth = min(
            Self.maxCardWidth,
            max(Self.minCardWidth, anchorScreenRect.width + 28)
        )
        let showsHeader = !(context.kind == .quote && context.sourceLabel == nil)
        let maxBodyHeight = showsHeader ? (Self.maxCardHeight - 36) : Self.maxCardHeight
        let bodyTextWidth = max(120, targetWidth - 28)
        let measuredBodyHeight = Self.measureBodyHeight(
            context.readableBody,
            width: bodyTextWidth,
            monospaced: context.prefersMonospacePreview
        )
        let verticalPadding: CGFloat = showsHeader ? 20 : 22
        let needsScroll = (measuredBodyHeight + verticalPadding) > maxBodyHeight

        let content = ComposerContextHoverCardContainer(
            context: context,
            cardWidth: targetWidth,
            maxBodyHeight: maxBodyHeight,
            needsScroll: needsScroll,
            shadowInset: Self.shadowInset,
            onHoverChanged: { [weak self] inside in
                guard let self else { return }
                self.isPointerInsidePanel = inside
                if inside {
                    self.hideTask?.cancel()
                    self.hideTask = nil
                } else {
                    self.scheduleHideIfNeeded()
                }
            }
        )

        ensurePanel(content: content)
        guard let panel, let hostingView else { return }

        hostingView.rootView = content
        hostingView.layoutSubtreeIfNeeded()
        let fitted = hostingView.fittingSize
        let cardWidth = min(Self.maxCardWidth, max(Self.minCardWidth, ceil(fitted.width - Self.shadowInset * 2)))
        let cardHeight = min(Self.maxCardHeight, max(40, ceil(fitted.height - Self.shadowInset * 2)))

        let screenFrame = parentWindow.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = Self.panelFrame(
            relativeTo: anchorScreenRect,
            visibleScreenFrame: screenFrame,
            cardSize: CGSize(width: cardWidth, height: cardHeight)
        )
        panel.setFrame(frame, display: true)

        observeWindow(parentWindow)
        if panel.parent !== parentWindow {
            panel.parent?.removeChildWindow(panel)
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        visibleContextID = context.id
    }

    private static func measureBodyHeight(_ text: String, width: CGFloat, monospaced: Bool) -> CGFloat {
        let font: NSFont = monospaced
            ? .monospacedSystemFont(ofSize: 11.5, weight: .regular)
            : .systemFont(ofSize: 12.5, weight: .regular)
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 3.5
        paragraph.lineBreakMode = .byWordWrapping
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .paragraphStyle: paragraph
        ]
        let rect = (text as NSString).boundingRect(
            with: NSSize(width: width, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: attrs
        )
        return ceil(rect.height) + 4
    }

    private func reposition(
        context: PromptContext,
        anchorScreenRect: NSRect,
        parentWindow: NSWindow
    ) {
        present(context: context, anchorScreenRect: anchorScreenRect, parentWindow: parentWindow)
    }

    private func ensurePanel(content: ComposerContextHoverCardContainer) {
        if panel != nil { return }
        let newPanel = NonKeyContextPreviewPanel(
            contentRect: NSRect(x: 0, y: 0, width: 360, height: 140),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .popUpMenu
        newPanel.hidesOnDeactivate = true
        newPanel.isReleasedWhenClosed = false
        newPanel.isOpaque = false
        newPanel.backgroundColor = .clear
        newPanel.hasShadow = false
        newPanel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let host = NSHostingView(rootView: content)
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]
        newPanel.contentView = host

        self.panel = newPanel
        self.hostingView = host
    }

    private func observeWindow(_ window: NSWindow) {
        if observedWindow === window { return }
        stopObservingWindow()
        observedWindow = window

        let names: [NSNotification.Name] = [
            NSWindow.willCloseNotification,
            NSWindow.didResignKeyNotification,
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: window,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.hideImmediately()
                }
            }
            windowObservers.append(token)
        }
    }

    private func stopObservingWindow() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        observedWindow = nil
    }
}

private final class NonKeyContextPreviewPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct ComposerContextHoverCardContainer: View {
    var context: PromptContext
    var cardWidth: CGFloat
    var maxBodyHeight: CGFloat
    var needsScroll: Bool
    var shadowInset: CGFloat
    var onHoverChanged: (Bool) -> Void

    private var showsHeader: Bool {
        !(context.kind == .quote && context.sourceLabel == nil)
    }

    private var bodyFont: Font {
        context.prefersMonospacePreview
            ? .system(size: 11.5, design: .monospaced)
            : .system(size: 12.5)
    }

    private var bodyTextView: some View {
        Text(verbatim: context.readableBody)
            .font(bodyFont)
            .foregroundStyle(.primary.opacity(0.88))
            .lineSpacing(3.5)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 14)
            .padding(.vertical, showsHeader ? 10 : 11)
    }

    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = appearanceRevision
        VStack(alignment: .leading, spacing: 0) {
            if showsHeader {
                HStack(spacing: 6) {
                    ComposerContextLeadingIcon(kind: context.kind, isLinkedStyle: context.kind == .sidecarLinked)
                    Text(verbatim: context.inspectorHeading)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 13)
                .padding(.top, 9)
                .padding(.bottom, 7)

                Rectangle()
                    .fill(Color.primary.opacity(0.07))
                    .frame(height: 0.5)
                    .padding(.horizontal, 10)
            }

            if needsScroll {
                ScrollView(.vertical, showsIndicators: true) {
                    bodyTextView
                }
                .frame(height: maxBodyHeight)
            } else {
                bodyTextView
            }
        }
        .frame(width: cardWidth, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.composerFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 0.75)
        )
        .shadow(color: Color.black.opacity(0.11), radius: 12, y: 4)
        .padding(shadowInset)
        .onHover(perform: onHoverChanged)
    }
}

// MARK: - Composer Context Pills Bar

struct ComposerContextChipsBar: View {
    var linkedContext: PromptContext?
    var contexts: [PromptContext]
    var onRemoveContext: (UUID) -> Void
    var onDismissLinked: () -> Void
    var onExpandIntoEditor: (UUID) -> Void
    var onTapBackground: () -> Void

    @State private var previewPanel = ComposerContextPreviewPanelController()

    private var totalCount: Int {
        (linkedContext == nil ? 0 : 1) + contexts.count
    }

    var body: some View {
        let stack = VStack(alignment: .leading, spacing: 5) {
            if let linkedContext {
                ComposerContextPillRow(
                    context: linkedContext,
                    isLinkedStyle: true,
                    previewPanel: previewPanel,
                    onRemove: {
                        previewPanel.hideImmediately()
                        onDismissLinked()
                    },
                    onExpandIntoEditor: nil
                )
            }

            ForEach(contexts) { context in
                ComposerContextPillRow(
                    context: context,
                    isLinkedStyle: false,
                    previewPanel: previewPanel,
                    onRemove: {
                        previewPanel.hideImmediately()
                        onRemoveContext(context.id)
                    },
                    onExpandIntoEditor: {
                        previewPanel.hideImmediately()
                        onExpandIntoEditor(context.id)
                    }
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture(perform: onTapBackground)
        }

        Group {
            if totalCount > 3 {
                ScrollView(.vertical, showsIndicators: false) {
                    stack
                }
                .frame(maxHeight: 102)
            } else {
                stack
            }
        }
        .onDisappear {
            previewPanel.hideImmediately()
        }
    }
}

// MARK: - Individual Pill Row (Local Hover State -> Zero ComposerView Churn)

private struct ComposerContextPillRow: View {
    var context: PromptContext
    var isLinkedStyle: Bool
    var previewPanel: ComposerContextPreviewPanelController
    var onRemove: () -> Void
    var onExpandIntoEditor: (() -> Void)?

    @State private var isHovered = false
    @State private var isInspectorPresented = false
    @State private var anchorProbe = PillAnchorProbeBox()

    private var accentTint: Color {
        isLinkedStyle ? .secondary : AppTheme.promptContextQuoteTint
    }

    private var pillBackground: Color {
        isHovered ? AppTheme.promptContextPillHoverFill : AppTheme.promptContextPillFill
    }

    var body: some View {
        HStack(spacing: 5) {
            Button {
                previewPanel.hideImmediately()
                isInspectorPresented.toggle()
            } label: {
                HStack(spacing: 5.5) {
                    ComposerContextLeadingIcon(kind: context.kind, isLinkedStyle: isLinkedStyle)

                    pillTextContent
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .popover(isPresented: $isInspectorPresented, arrowEdge: .top) {
                inspectorPopover
            }

            Button(action: onRemove) {
                Image(systemName: "xmark")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(isLinkedStyle ? Color.secondary : accentTint.opacity(isHovered ? 0.85 : 0.5))
                    .frame(width: 16, height: 16)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(isLinkedStyle ? LocalizedStringKey("Dismiss linked context") : LocalizedStringKey("Remove context"))
            .accessibilityLabel(isLinkedStyle ? "Dismiss linked context" : "Remove context")
        }
        .padding(.leading, 8)
        .padding(.trailing, 5)
        .padding(.vertical, 4.5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(pillBackground)
        )
        .background(PillScreenAnchorView(probe: anchorProbe))
        .frame(maxWidth: .infinity, alignment: .leading)
        .onHover { hovering in
            isHovered = hovering
            guard !isInspectorPresented else { return }
            let resolved = anchorProbe.currentScreenRectAndWindow()
            previewPanel.pillHoverChanged(
                isHovering: hovering,
                context: context,
                anchorScreenRect: resolved.rect,
                parentWindow: resolved.window
            )
        }
        .onChange(of: isInspectorPresented) { _, presented in
            if presented {
                previewPanel.hideImmediately()
            }
        }
    }

    @ViewBuilder
    private var pillTextContent: some View {
        if isLinkedStyle {
            HStack(spacing: 4) {
                Text(verbatim: context.pillPrefixText ?? L10n.string("Started from"))
                    .font(.system(size: 12, weight: .regular))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: true, vertical: false)
                Text(verbatim: "“\(context.preview)”")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary.opacity(0.84))
            }
        } else if let prefix = context.pillPrefixText, !prefix.isEmpty {
            HStack(spacing: 4) {
                Text(verbatim: prefix)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(accentTint.opacity(0.82))
                    .fixedSize(horizontal: true, vertical: false)
                if !context.preview.isEmpty && context.preview != prefix {
                    Text(verbatim: "·")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(accentTint.opacity(0.55))
                        .fixedSize(horizontal: true, vertical: false)
                    Text(verbatim: context.preview)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(accentTint)
                }
            }
        } else {
            Text(verbatim: context.preview)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(accentTint)
        }
    }

    private var inspectorPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                ComposerContextLeadingIcon(kind: context.kind, isLinkedStyle: isLinkedStyle)
                Text(verbatim: context.inspectorHeading)
                    .font(.headline)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 12)
                Button("Copy") {
                    WorkspaceLauncher.copyToPasteboard(context.readableBody)
                }
                if let onExpandIntoEditor {
                    Button("Expand into editor") {
                        isInspectorPresented = false
                        onExpandIntoEditor()
                    }
                }
                Button("Remove") {
                    isInspectorPresented = false
                    onRemove()
                }
            }

            Divider()

            ScrollView([.vertical]) {
                Text(verbatim: context.readableBody)
                    .font(context.prefersMonospacePreview ? .system(size: 12, design: .monospaced) : .system(size: 12.5))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
                    .padding(10)
            }
            .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .padding(12)
        .frame(minWidth: 360, idealWidth: 460, maxWidth: 600, minHeight: 140, idealHeight: 260, maxHeight: 420)
    }
}

private struct ComposerContextLeadingIcon: View {
    var kind: PromptContext.Kind
    var isLinkedStyle: Bool

    var body: some View {
        switch kind {
        case .sidecarLinked:
            Image(systemName: "arrow.turn.up.left")
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(.secondary)
                .fixedSize()
        case .quote, .annotations:
            Image(systemName: "quote.opening")
                .font(.system(size: 10.5, weight: .bold))
                .foregroundStyle(isLinkedStyle ? Color.secondary : AppTheme.promptContextQuoteTint)
                .fixedSize()
        case .sidecarConclusion:
            HugeIcon(name: "message-multiple-01", size: 12)
                .foregroundStyle(AppTheme.promptContextQuoteTint)
                .fixedSize()
        case .subagentReport:
            HugeIcon(name: "user-multiple", size: 12)
                .foregroundStyle(AppTheme.promptContextQuoteTint)
                .fixedSize()
        case .browserContext:
            HugeIcon(name: "globe", size: 12)
                .foregroundStyle(AppTheme.promptContextQuoteTint)
                .fixedSize()
        }
    }
}

// MARK: - Zero-Overhead Screen Rect Anchor Probe

@MainActor
private final class PillAnchorProbeBox {
    weak var view: NSView?

    func currentScreenRectAndWindow() -> (rect: NSRect, window: NSWindow?) {
        guard let view, let window = view.window else {
            return (.zero, nil)
        }
        let rectInWindow = view.convert(view.bounds, to: nil)
        return (window.convertToScreen(rectInWindow), window)
    }
}

private struct PillScreenAnchorView: NSViewRepresentable {
    var probe: PillAnchorProbeBox

    func makeNSView(context: Context) -> NSView {
        let view = NSView(frame: .zero)
        view.translatesAutoresizingMaskIntoConstraints = true
        probe.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        probe.view = nsView
    }
}
