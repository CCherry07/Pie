//
//  SelectionActionPanelController.swift
//  PiCode
//
//  Non-activating macOS 27 Liquid Glass floating capsule shown briefly near a
//  completed text selection across any readable Pie surface. Clicking actions
//  routes the selection to Quick Annotation, Sidecar Chat, or Main Chat without
//  ever stealing focus while hovering or interrupting normal ⌘C copy workflows.
//

import AppKit
import SwiftUI

@MainActor
final class SelectionActionPanelController {
    enum BackdropKind: Equatable, Sendable {
        case glass
        case solidFallback
    }

    nonisolated static let anchorGap: CGFloat = 8
    private static let cornerRadius: CGFloat = 18

    nonisolated static func usesGlassEffect(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }

    nonisolated static func backdropKind(reduceTransparency: Bool) -> BackdropKind {
        usesGlassEffect(reduceTransparency: reduceTransparency) ? .glass : .solidFallback
    }

    /// Computes screen frame centered above `anchorScreenRect`, flipping below
    /// when near the top of `visibleScreenFrame`, and clamping inside visible bounds.
    nonisolated static func panelFrame(
        relativeTo anchorScreenRect: NSRect,
        visibleScreenFrame: NSRect,
        panelSize: CGSize
    ) -> NSRect {
        let aboveY = anchorScreenRect.maxY + anchorGap
        let belowY = anchorScreenRect.minY - anchorGap - panelSize.height

        let originY: CGFloat
        if aboveY + panelSize.height <= visibleScreenFrame.maxY - 6 {
            originY = aboveY
        } else if belowY >= visibleScreenFrame.minY + 6 {
            originY = belowY
        } else {
            let maxY = max(visibleScreenFrame.minY, visibleScreenFrame.maxY - panelSize.height)
            originY = min(max(aboveY, visibleScreenFrame.minY), maxY)
        }

        let desiredX = anchorScreenRect.midX - panelSize.width / 2
        let maxX = max(visibleScreenFrame.minX + 6, visibleScreenFrame.maxX - panelSize.width - 6)
        let originX = min(max(desiredX, visibleScreenFrame.minX + 6), maxX)

        return NSRect(x: originX, y: originY, width: panelSize.width, height: panelSize.height)
    }

    var isVisible: Bool { isPresented }
    private(set) var currentSnapshot: TextSelectionSnapshot?

    private var isPresented = false
    private var panel: NonActivatingSelectionPanel?
    private var glassView: NSGlassEffectView?
    private var hostingView: NSHostingView<SelectionActionPillContent>?
    private var appliedBackdropKind: BackdropKind?
    private weak var observedWindow: NSWindow?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var accessibilityObserver: NSObjectProtocol?

    private var lastOnAnnotate: ((TextSelectionSnapshot) -> Void)?
    private var lastOnAskSidecar: ((TextSelectionSnapshot) -> Void)?
    private var lastOnSendToMain: ((TextSelectionSnapshot) -> Void)?

    init() {
        accessibilityObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleAccessibilityOptionsDidChange()
            }
        }
    }

    deinit {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        if let accessibilityObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(accessibilityObserver)
        }
    }

    func show(
        snapshot: TextSelectionSnapshot,
        in parentWindow: NSWindow,
        onAnnotate: @escaping (TextSelectionSnapshot) -> Void,
        onAskSidecar: @escaping (TextSelectionSnapshot) -> Void,
        onSendToMain: @escaping (TextSelectionSnapshot) -> Void
    ) {
        guard parentWindow.isKeyWindow || parentWindow.isMainWindow, !snapshot.isEmpty else {
            hide()
            return
        }

        currentSnapshot = snapshot
        lastOnAnnotate = onAnnotate
        lastOnAskSidecar = onAskSidecar
        lastOnSendToMain = onSendToMain

        let backdrop = Self.backdropKind(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
        let content = makeContent(snapshot: snapshot, backdrop: backdrop)

        ensurePanel(backdrop: backdrop, content: content)
        guard let panel, let hostingView else { return }

        if appliedBackdropKind != backdrop {
            rebuildPanelBackdrop(panel: panel, backdrop: backdrop, content: content)
        } else {
            hostingView.rootView = content
        }

        let fittingSize = hostingView.fittingSize
        let size = CGSize(
            width: max(220, ceil(fittingSize.width)),
            height: max(32, ceil(fittingSize.height))
        )
        let screenFrame = parentWindow.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let frame = Self.panelFrame(
            relativeTo: snapshot.screenRect,
            visibleScreenFrame: screenFrame,
            panelSize: size
        )
        panel.setFrame(frame, display: true)
        glassView?.cornerRadius = size.height / 2

        observeWindow(parentWindow)
        if panel.parent !== parentWindow {
            panel.parent?.removeChildWindow(panel)
            parentWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        isPresented = true
    }

    func hide() {
        guard isPresented || currentSnapshot != nil || panel?.isVisible == true else { return }
        isPresented = false
        currentSnapshot = nil
        lastOnAnnotate = nil
        lastOnAskSidecar = nil
        lastOnSendToMain = nil
        stopObservingWindow()
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
    }

    // MARK: - Panel construction

    private func makeContent(
        snapshot: TextSelectionSnapshot,
        backdrop: BackdropKind
    ) -> SelectionActionPillContent {
        SelectionActionPillContent(
            usesSolidFallback: backdrop == .solidFallback,
            onAnnotate: { [weak self] in
                guard let self else { return }
                let action = self.lastOnAnnotate
                self.hide()
                action?(snapshot)
            },
            onAskSidecar: { [weak self] in
                guard let self else { return }
                let action = self.lastOnAskSidecar
                self.hide()
                action?(snapshot)
            },
            onSendToMain: { [weak self] in
                guard let self else { return }
                let action = self.lastOnSendToMain
                self.hide()
                action?(snapshot)
            }
        )
    }

    private func ensurePanel(backdrop: BackdropKind, content: SelectionActionPillContent) {
        if panel != nil { return }
        let newPanel = NonActivatingSelectionPanel(
            contentRect: NSRect(x: 0, y: 0, width: 250, height: 34),
            styleMask: [.nonactivatingPanel, .borderless],
            backing: .buffered,
            defer: false
        )
        newPanel.isFloatingPanel = true
        newPanel.level = .floating
        newPanel.backgroundColor = .clear
        newPanel.isOpaque = false
        newPanel.hasShadow = true
        newPanel.hidesOnDeactivate = true
        newPanel.collectionBehavior = [.moveToActiveSpace, .transient]
        panel = newPanel
        rebuildPanelBackdrop(panel: newPanel, backdrop: backdrop, content: content)
    }

    private func rebuildPanelBackdrop(
        panel: NonActivatingSelectionPanel,
        backdrop: BackdropKind,
        content: SelectionActionPillContent
    ) {
        let host = NSHostingView(rootView: content)
        host.translatesAutoresizingMaskIntoConstraints = true
        host.autoresizingMask = [.width, .height]

        switch backdrop {
        case .glass:
            let glass = NSGlassEffectView(frame: panel.contentView?.bounds ?? .zero)
            glass.style = .regular
            glass.cornerRadius = Self.cornerRadius
            glass.effectIsInteractive = true
            glass.contentView = host
            panel.contentView = glass
            glassView = glass
        case .solidFallback:
            panel.contentView = host
            glassView = nil
        }

        hostingView = host
        appliedBackdropKind = backdrop
    }

    private func handleAccessibilityOptionsDidChange() {
        guard isPresented, let panel, let snapshot = currentSnapshot else { return }
        let backdrop = Self.backdropKind(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
        guard backdrop != appliedBackdropKind else { return }
        let content = makeContent(snapshot: snapshot, backdrop: backdrop)
        rebuildPanelBackdrop(panel: panel, backdrop: backdrop, content: content)
    }

    private func observeWindow(_ window: NSWindow) {
        if observedWindow === window { return }
        stopObservingWindow()
        observedWindow = window
        let names: [Notification.Name] = [
            NSWindow.didResignKeyNotification,
            NSWindow.willCloseNotification,
            NSWindow.didResizeNotification,
            NSWindow.didMoveNotification
        ]
        for name in names {
            let token = NotificationCenter.default.addObserver(
                forName: name,
                object: window,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.hide()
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

private final class NonActivatingSelectionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct SelectionActionPillContent: View {
    var usesSolidFallback: Bool
    var onAnnotate: () -> Void
    var onAskSidecar: () -> Void
    var onSendToMain: () -> Void

    var body: some View {
        HStack(spacing: 2) {
            SelectionPillButton(
                icon: "edit-02",
                title: "Annotate",
                action: onAnnotate
            )

            pillDivider

            SelectionPillButton(
                icon: "message-multiple-01",
                title: "Ask Sidecar",
                emphasize: true,
                action: onAskSidecar
            )

            pillDivider

            SelectionPillButton(
                icon: "arrow-up-right-01",
                title: "Main",
                action: onSendToMain
            )
        }
        .padding(.horizontal, 5)
        .padding(.vertical, 4)
        .background {
            if usesSolidFallback {
                Capsule()
                    .fill(AppTheme.elevated)
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.cardStroke, lineWidth: 1)
                    )
            }
        }
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.10))
            .frame(width: 0.5, height: 14)
    }
}

private struct SelectionPillButton: View {
    var icon: String
    var title: LocalizedStringKey
    var emphasize: Bool = false
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                HugeIcon(name: icon, size: 12)
                Text(title)
                    .font(.system(size: 11.5, weight: emphasize ? .semibold : .medium))
                    .lineLimit(1)
            }
            .foregroundStyle(emphasize ? Color.accentColor : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isHovered ? AppTheme.sidebarRowHighlight.opacity(0.9) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovered)
    }
}
