//
//  ComposerCompletionPanelController.swift
//  PiCode
//
//  Caret-anchored non-activating NSPanel controller hosting composer suggestions.
//
//  Using a borderless `.nonactivatingPanel` whose `canBecomeKey` / `canBecomeMain`
//  always return `false` ensures hovering, scrolling, and clicking rows never
//  steal focus or dismiss active input context from STTextView.
//
//  On macOS 27, the panel wraps its hosting view inside AppKit `NSGlassEffectView`
//  (single-layer Liquid Glass) and switches dynamically to a solid high-contrast
//  fallback when System Settings → Reduce Transparency is enabled.
//

import AppKit
import SwiftUI

@MainActor
final class ComposerCompletionPanelController {
    enum BackdropKind: Equatable, Sendable {
        case glass
        case solidFallback
    }

    nonisolated static let caretGap: CGFloat = 6
    static let preferredWidth: CGFloat = 380
    static let maxHeight: CGFloat = 280
    private static let cornerRadius: CGFloat = 12

    nonisolated static func usesGlassEffect(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }

    nonisolated static func backdropKind(reduceTransparency: Bool) -> BackdropKind {
        usesGlassEffect(reduceTransparency: reduceTransparency) ? .glass : .solidFallback
    }

    /// Called when the panel hides itself outside an explicit `hide()` call
    /// (e.g., parent window resigns key, resizes, closes, or is not key).
    var onDidHide: (() -> Void)?

    var isVisible: Bool {
        isPresented
    }

    private var isPresented = false
    private var panel: NonKeyCompletionPanel?
    private var glassView: NSGlassEffectView?
    private var hostingView: NSHostingView<ComposerCompletionPanelContent>?
    private var measureView: NSHostingView<ComposerSuggestionList>?
    private var appliedBackdropKind: BackdropKind?
    private weak var observedWindow: NSWindow?
    nonisolated(unsafe) private var windowObservers: [NSObjectProtocol] = []
    nonisolated(unsafe) private var accessibilityObserver: NSObjectProtocol?

    private var lastCaretScreenRect: NSRect = .zero
    private var lastWindowFrame: NSRect = .zero
    private var lastPanelSize: CGSize = .zero
    private var lastSuggestions: [ComposerSuggestion] = []
    private var lastSelectedIndex = 0
    private var lastOnSelect: ((ComposerSuggestion) -> Void)?
    private var lastOnHover: ((Int) -> Void)?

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

    /// Computes the panel screen frame relative to the caret, flipping below the
    /// caret when placing it 6pt above would overflow the window or screen top,
    /// and clamping horizontally within the visible window bounds.
    nonisolated static func panelFrame(
        relativeTo caretScreenRect: NSRect,
        windowFrame: NSRect,
        visibleScreenFrame: NSRect,
        panelSize: CGSize
    ) -> NSRect {
        let topBound = min(windowFrame.maxY, visibleScreenFrame.maxY)
        let bottomBound = max(windowFrame.minY, visibleScreenFrame.minY)

        let aboveY = caretScreenRect.maxY + caretGap
        let belowY = caretScreenRect.minY - caretGap - panelSize.height

        let originY: CGFloat
        if aboveY + panelSize.height <= topBound {
            originY = aboveY
        } else if belowY >= bottomBound {
            originY = belowY
        } else {
            let spaceAbove = topBound - aboveY
            let spaceBelow = (caretScreenRect.minY - caretGap) - bottomBound
            let preferredY = spaceBelow > spaceAbove ? belowY : aboveY
            let maxY = max(visibleScreenFrame.minY, visibleScreenFrame.maxY - panelSize.height)
            originY = min(max(preferredY, visibleScreenFrame.minY), maxY)
        }

        let leftBound = max(windowFrame.minX, visibleScreenFrame.minX)
        let rightBound = min(windowFrame.maxX, visibleScreenFrame.maxX)

        let originX: CGFloat
        if rightBound - leftBound >= panelSize.width {
            originX = min(max(caretScreenRect.minX, leftBound), rightBound - panelSize.width)
        } else if visibleScreenFrame.width >= panelSize.width {
            originX = min(max(caretScreenRect.minX, visibleScreenFrame.minX), visibleScreenFrame.maxX - panelSize.width)
        } else {
            originX = leftBound
        }

        return NSRect(origin: CGPoint(x: originX, y: originY), size: panelSize)
    }

    /// Convenience wrapper resolving the parent window's visible screen frame.
    static func position(
        relativeTo caretScreenRect: NSRect,
        in parentWindow: NSWindow,
        panelSize: CGSize
    ) -> NSRect {
        let visibleScreenFrame = parentWindow.screen?.visibleFrame
            ?? NSScreen.main?.visibleFrame
            ?? parentWindow.frame
        return panelFrame(
            relativeTo: caretScreenRect,
            windowFrame: parentWindow.frame,
            visibleScreenFrame: visibleScreenFrame,
            panelSize: panelSize
        )
    }

    func update(
        suggestions: [ComposerSuggestion],
        selectedIndex: Int,
        caretScreenRect: NSRect,
        parentWindow: NSWindow?,
        onSelect: @escaping (ComposerSuggestion) -> Void,
        onHover: @escaping (Int) -> Void
    ) {
        guard !suggestions.isEmpty,
              let parentWindow,
              caretScreenRect != .zero else {
            hide(notify: false)
            return
        }
        guard parentWindow.isKeyWindow else {
            hide(notify: true)
            return
        }

        let backdrop = Self.backdropKind(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        )
        let targetWidth = min(Self.preferredWidth, max(180, parentWindow.frame.width))
        let naturalHeight = measureNaturalHeight(
            suggestions: suggestions,
            selectedIndex: selectedIndex,
            width: targetWidth,
            appearance: parentWindow.effectiveAppearance
        )
        let targetHeight = min(max(naturalHeight, 1), Self.maxHeight)
        let panelSize = CGSize(width: targetWidth, height: targetHeight)
        let shouldScroll = naturalHeight > Self.maxHeight

        let content = ComposerCompletionPanelContent(
            suggestions: suggestions,
            selectedIndex: selectedIndex,
            width: targetWidth,
            height: targetHeight,
            shouldScroll: shouldScroll,
            drawsBackground: backdrop == .solidFallback,
            onSelect: onSelect,
            onHover: onHover
        )

        let panel = ensurePanel(backdrop: backdrop, initialContent: content, initialSize: panelSize)
        panel.appearance = parentWindow.effectiveAppearance
        attachObserversIfNeeded(to: parentWindow)

        if let hostingView {
            hostingView.rootView = content
            hostingView.layoutSubtreeIfNeeded()
        }
        if let glassView {
            glassView.frame = NSRect(origin: .zero, size: panelSize)
            glassView.layoutSubtreeIfNeeded()
        }

        lastSuggestions = suggestions
        lastSelectedIndex = selectedIndex
        lastOnSelect = onSelect
        lastOnHover = onHover
        lastCaretScreenRect = caretScreenRect
        lastWindowFrame = parentWindow.frame
        let previousSize = lastPanelSize
        lastPanelSize = panelSize

        let targetFrame = Self.position(relativeTo: caretScreenRect, in: parentWindow, panelSize: panelSize)
        panel.setFrame(targetFrame, display: true)
        if panel.frame.size != targetFrame.size {
            panel.setContentSize(targetFrame.size)
            panel.setFrame(targetFrame, display: true)
        }

        if panel.parent !== parentWindow {
            panel.parent?.removeChildWindow(panel)
            parentWindow.addChildWindow(panel, ordered: .above)
        }

        if !panel.isVisible {
            panel.orderFront(nil)
            panel.invalidateShadow()
        } else if previousSize != panelSize {
            panel.invalidateShadow()
        }
        isPresented = true
    }

    func hide(notify: Bool = false) {
        let wasVisible = isPresented
        isPresented = false
        if let panel {
            panel.parent?.removeChildWindow(panel)
            panel.orderOut(nil)
        }
        clearContentViews()
        lastCaretScreenRect = .zero
        lastPanelSize = .zero
        lastSuggestions = []
        lastOnSelect = nil
        lastOnHover = nil
        if notify && wasVisible {
            onDidHide?()
        }
    }

    private func handleAccessibilityOptionsDidChange() {
        guard isPresented,
              let window = observedWindow,
              let onSelect = lastOnSelect,
              let onHover = lastOnHover,
              !lastSuggestions.isEmpty else { return }
        update(
            suggestions: lastSuggestions,
            selectedIndex: lastSelectedIndex,
            caretScreenRect: lastCaretScreenRect,
            parentWindow: window,
            onSelect: onSelect,
            onHover: onHover
        )
    }

    private func clearContentViews() {
        if let hostingView {
            hostingView.rootView = ComposerCompletionPanelContent(
                suggestions: [],
                selectedIndex: 0,
                width: Self.preferredWidth,
                height: 1,
                shouldScroll: false,
                drawsBackground: false,
                onSelect: { _ in },
                onHover: { _ in }
            )
            hostingView.layoutSubtreeIfNeeded()
        }
        measureView?.rootView = ComposerSuggestionList(
            suggestions: [],
            selectedIndex: 0,
            drawsShadow: false,
            drawsBackground: false,
            onSelect: { _ in },
            onHover: { _ in }
        )
        glassView?.contentView = nil
        glassView = nil
        panel?.contentView = nil
        hostingView = nil
        measureView = nil
        appliedBackdropKind = nil
    }

    private func ensurePanel(
        backdrop: BackdropKind,
        initialContent: ComposerCompletionPanelContent,
        initialSize: CGSize
    ) -> NonKeyCompletionPanel {
        let panel: NonKeyCompletionPanel
        if let existing = self.panel {
            panel = existing
        } else {
            let created = NonKeyCompletionPanel(
                contentRect: NSRect(origin: .zero, size: initialSize),
                styleMask: [.borderless, .nonactivatingPanel],
                backing: .buffered,
                defer: false
            )
            created.isFloatingPanel = true
            created.hidesOnDeactivate = true
            created.backgroundColor = .clear
            created.isOpaque = false
            created.hasShadow = true
            created.isReleasedWhenClosed = false
            created.acceptsMouseMovedEvents = true
            created.becomesKeyOnlyIfNeeded = true
            created.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
            created.level = .floating
            self.panel = created
            panel = created
        }

        if hostingView == nil || appliedBackdropKind != backdrop {
            let hosting = hostingView ?? NSHostingView(rootView: initialContent)
            hosting.rootView = initialContent
            hosting.frame = NSRect(origin: .zero, size: initialSize)
            hosting.wantsLayer = true
            hosting.layer?.backgroundColor = NSColor.clear.cgColor

            switch backdrop {
            case .glass:
                hosting.layer?.cornerRadius = 0
                hosting.layer?.masksToBounds = false
                let glass = NSGlassEffectView(frame: NSRect(origin: .zero, size: initialSize))
                glass.style = .regular
                glass.cornerRadius = Self.cornerRadius
                glass.effectIsInteractive = true
                glass.contentView = hosting
                panel.contentView = glass
                self.glassView = glass
            case .solidFallback:
                self.glassView?.contentView = nil
                self.glassView = nil
                hosting.layer?.cornerRadius = Self.cornerRadius
                hosting.layer?.masksToBounds = true
                panel.contentView = hosting
            }
            self.hostingView = hosting
            self.appliedBackdropKind = backdrop
            panel.layoutIfNeeded()
            panel.invalidateShadow()
        }
        return panel
    }

    private func measureNaturalHeight(
        suggestions: [ComposerSuggestion],
        selectedIndex: Int,
        width: CGFloat,
        appearance: NSAppearance
    ) -> CGFloat {
        let list = ComposerSuggestionList(
            suggestions: suggestions,
            selectedIndex: selectedIndex,
            drawsShadow: false,
            drawsBackground: false,
            onSelect: { _ in },
            onHover: { _ in }
        )
        let measurer: NSHostingView<ComposerSuggestionList>
        if let existing = measureView {
            existing.rootView = list
            measurer = existing
        } else {
            let created = NSHostingView(rootView: list)
            measureView = created
            measurer = created
        }
        measurer.appearance = appearance
        measurer.frame = NSRect(x: 0, y: 0, width: width, height: 0)
        measurer.layoutSubtreeIfNeeded()
        let fitted = measurer.fittingSize.height
        if fitted > 0 {
            return fitted
        }
        return CGFloat(suggestions.count) * 26 + 8
    }

    private func attachObserversIfNeeded(to window: NSWindow) {
        if observedWindow === window { return }
        detachObservers()
        observedWindow = window

        let center = NotificationCenter.default
        let resignObserver = center.addObserver(
            forName: NSWindow.didResignKeyNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hide(notify: true)
            }
        }
        let moveObserver = center.addObserver(
            forName: NSWindow.didMoveNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.handleWindowDidMove()
            }
        }
        let resizeObserver = center.addObserver(
            forName: NSWindow.didResizeNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                // Wrapping may move the caret on resize; hide until next caret emission.
                self?.hide(notify: true)
            }
        }
        let closeObserver = center.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.hide(notify: true)
                self?.detachObservers()
            }
        }

        windowObservers = [resignObserver, moveObserver, resizeObserver, closeObserver]
    }

    private func detachObservers() {
        for observer in windowObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        windowObservers.removeAll()
        if let panel {
            panel.parent?.removeChildWindow(panel)
        }
        observedWindow = nil
    }

    private func handleWindowDidMove() {
        guard let panel,
              isPresented,
              panel.isVisible,
              let window = observedWindow,
              lastCaretScreenRect != .zero,
              lastPanelSize != .zero else {
            return
        }

        let dx = window.frame.origin.x - lastWindowFrame.origin.x
        let dy = window.frame.origin.y - lastWindowFrame.origin.y
        lastWindowFrame = window.frame
        lastCaretScreenRect = lastCaretScreenRect.offsetBy(dx: dx, dy: dy)

        let targetFrame = Self.position(relativeTo: lastCaretScreenRect, in: window, panelSize: lastPanelSize)
        panel.setFrame(targetFrame, display: true)
    }
}

private final class NonKeyCompletionPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct ComposerCompletionPanelContent: View {
    var suggestions: [ComposerSuggestion]
    var selectedIndex: Int
    var width: CGFloat
    var height: CGFloat
    var shouldScroll: Bool
    var drawsBackground: Bool
    var onSelect: (ComposerSuggestion) -> Void
    var onHover: (Int) -> Void

    var body: some View {
        Group {
            if shouldScroll {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        suggestionList
                    }
                    .onChange(of: selectedIndex) { _, newIndex in
                        proxy.scrollTo(newIndex, anchor: .center)
                    }
                }
            } else {
                suggestionList
            }
        }
        .frame(width: width, height: height, alignment: .top)
    }

    private var suggestionList: some View {
        ComposerSuggestionList(
            suggestions: suggestions,
            selectedIndex: selectedIndex,
            drawsShadow: false,
            drawsBackground: drawsBackground,
            onSelect: onSelect,
            onHover: onHover
        )
        .frame(width: width)
    }
}
