//
//  SelectionActionPanelController.swift
//  PiCode
//
//  In-window macOS 27 Liquid Glass floating capsule shown briefly near a
//  completed text selection across any readable Pie surface. Hosted directly
//  inside the active key `NSWindow` so `.piGlassSurface` renders full active
//  refraction and specular rim highlights (avoiding non-key `NSPanel` inactive
//  material degradation) while never stealing `firstResponder` or interrupting
//  normal ⌘C copy workflows.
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

    nonisolated static func usesGlassEffect(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }

    nonisolated static func usesGlassEffect(
        reduceTransparency: Bool,
        reduceTransparencyOverride: Bool
    ) -> Bool {
        !reduceTransparency && !reduceTransparencyOverride
    }

    nonisolated static func backdropKind(reduceTransparency: Bool) -> BackdropKind {
        usesGlassEffect(reduceTransparency: reduceTransparency) ? .glass : .solidFallback
    }

    nonisolated static func backdropKind(
        reduceTransparency: Bool,
        reduceTransparencyOverride: Bool
    ) -> BackdropKind {
        usesGlassEffect(
            reduceTransparency: reduceTransparency,
            reduceTransparencyOverride: reduceTransparencyOverride
        ) ? .glass : .solidFallback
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
    private(set) var appliedBackdropKind: BackdropKind?

    var reduceTransparencyOverride = false {
        didSet {
            if reduceTransparencyOverride != oldValue {
                refreshActivePresentationIfNeeded()
            }
        }
    }

    var appearanceRevision = 0 {
        didSet {
            if appearanceRevision != oldValue {
                refreshActivePresentationIfNeeded()
            }
        }
    }

    var colorScheme: ColorScheme? = nil {
        didSet {
            if colorScheme != oldValue {
                refreshActivePresentationIfNeeded()
            }
        }
    }

    var locale: Locale = .autoupdatingCurrent {
        didSet {
            if locale != oldValue {
                refreshActivePresentationIfNeeded()
            }
        }
    }

    var pillView: NSView? { hostingView }

    private var isPresented = false
    private var hostingView: NonFocusableSelectionHostingView<SelectionActionPillRootView>?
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
        guard parentWindow.isKeyWindow || parentWindow.isMainWindow,
              !snapshot.isEmpty,
              let hostContainer = parentWindow.contentView else {
            hide()
            return
        }

        currentSnapshot = snapshot
        lastOnAnnotate = onAnnotate
        lastOnAskSidecar = onAskSidecar
        lastOnSendToMain = onSendToMain

        let backdrop = currentBackdropKind()
        let content = makeRootView(snapshot: snapshot, backdrop: backdrop)

        let host: NonFocusableSelectionHostingView<SelectionActionPillRootView>
        if let existing = hostingView {
            existing.rootView = content
            host = existing
        } else {
            let created = NonFocusableSelectionHostingView(rootView: content)
            created.translatesAutoresizingMaskIntoConstraints = true
            created.clipsToBounds = false
            hostingView = created
            host = created
        }
        appliedBackdropKind = backdrop

        if host.superview !== hostContainer || hostContainer.subviews.last !== host {
            host.removeFromSuperview()
            hostContainer.addSubview(host, positioned: .above, relativeTo: nil)
        }

        host.layoutSubtreeIfNeeded()
        let fittingSize = host.fittingSize
        let size = CGSize(
            width: max(220, ceil(fittingSize.width)),
            height: max(32, ceil(fittingSize.height))
        )

        let visibleFrame = Self.effectiveVisibleScreenFrame(for: parentWindow)
        let screenFrame = Self.panelFrame(
            relativeTo: snapshot.screenRect,
            visibleScreenFrame: visibleFrame,
            panelSize: size
        )
        let windowFrame = parentWindow.convertFromScreen(screenFrame)
        let localFrame = hostContainer.convert(windowFrame, from: nil)
        host.frame = localFrame
        host.isHidden = false

        observeWindow(parentWindow)
        isPresented = true
    }

    func hide() {
        guard isPresented || currentSnapshot != nil || hostingView?.superview != nil else { return }
        isPresented = false
        currentSnapshot = nil
        lastOnAnnotate = nil
        lastOnAskSidecar = nil
        lastOnSendToMain = nil
        stopObservingWindow()
        hostingView?.removeFromSuperview()
    }

    /// Returns true when `pointInWindow` (in `window` coordinates) hits inside
    /// the visible floating selection pill so `SelectionInteractionMonitor` lets
    /// pill button clicks pass through without premature dismissal.
    func containsWindowPoint(_ pointInWindow: NSPoint, in window: NSWindow) -> Bool {
        guard isPresented,
              let host = hostingView,
              host.window === window,
              let superview = host.superview,
              !host.isHiddenOrHasHiddenAncestor else {
            return false
        }
        let pointInSuperview = superview.convert(pointInWindow, from: nil)
        return host.frame.contains(pointInSuperview)
    }

    // MARK: - Overlay construction

    private func currentBackdropKind() -> BackdropKind {
        Self.backdropKind(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
            reduceTransparencyOverride: reduceTransparencyOverride
        )
    }

    private static func effectiveVisibleScreenFrame(for window: NSWindow) -> NSRect {
        let screenFrame = window.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let layoutRect = window.contentLayoutRect.isEmpty
            ? (window.contentView?.bounds ?? .zero)
            : window.contentLayoutRect
        let windowContentScreenRect = layoutRect.isEmpty
            ? window.frame
            : window.convertToScreen(layoutRect)
        guard !windowContentScreenRect.isEmpty else {
            return screenFrame
        }
        let intersected = screenFrame.intersection(windowContentScreenRect)
        return intersected.isNull || intersected.isEmpty ? windowContentScreenRect : intersected
    }

    private func makeRootView(
        snapshot: TextSelectionSnapshot,
        backdrop: BackdropKind
    ) -> SelectionActionPillRootView {
        SelectionActionPillRootView(
            usesSolidFallback: backdrop == .solidFallback,
            appearanceRevision: appearanceRevision,
            colorScheme: colorScheme,
            locale: locale,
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

    private func handleAccessibilityOptionsDidChange() {
        refreshActivePresentationIfNeeded()
    }

    private func refreshActivePresentationIfNeeded() {
        guard isPresented,
              let window = observedWindow,
              let snapshot = currentSnapshot,
              let host = hostingView else {
            return
        }
        let backdrop = currentBackdropKind()
        host.rootView = makeRootView(snapshot: snapshot, backdrop: backdrop)
        appliedBackdropKind = backdrop
        host.layoutSubtreeIfNeeded()
        if let hostContainer = window.contentView {
            let fittingSize = host.fittingSize
            let size = CGSize(
                width: max(220, ceil(fittingSize.width)),
                height: max(32, ceil(fittingSize.height))
            )
            let visibleFrame = Self.effectiveVisibleScreenFrame(for: window)
            let screenFrame = Self.panelFrame(
                relativeTo: snapshot.screenRect,
                visibleScreenFrame: visibleFrame,
                panelSize: size
            )
            host.frame = hostContainer.convert(window.convertFromScreen(screenFrame), from: nil)
        }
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

private final class NonFocusableSelectionHostingView<Content: View>: NSHostingView<Content> {
    override var acceptsFirstResponder: Bool { false }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool {
        true
    }
}

private struct SelectionActionPillRootView: View {
    var usesSolidFallback: Bool
    var appearanceRevision: Int
    var colorScheme: ColorScheme?
    var locale: Locale
    var onAnnotate: () -> Void
    var onAskSidecar: () -> Void
    var onSendToMain: () -> Void

    var body: some View {
        let _ = appearanceRevision
        SelectionActionPillContent(
            onAnnotate: onAnnotate,
            onAskSidecar: onAskSidecar,
            onSendToMain: onSendToMain
        )
        .tint(AppTheme.accent)
        .preferredColorScheme(colorScheme)
        .environment(\.piReduceTransparencyOverride, usesSolidFallback)
        .environment(\.piAppearanceRevision, appearanceRevision)
        .environment(\.locale, locale)
    }
}

private struct SelectionActionPillContent: View {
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
        .piGlassSurface(
            in: Capsule(),
            interactive: true,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }

    private var pillDivider: some View {
        Rectangle()
            .fill(AppTheme.popoverDivider)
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
            .foregroundStyle(emphasize ? AppTheme.accent : Color.primary)
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(isHovered ? AppTheme.popoverRowHover : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.1), value: isHovered)
    }
}
