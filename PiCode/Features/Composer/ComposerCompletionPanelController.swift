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
import Observation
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
    /// Minimum suggestion count guaranteed to exceed `maxHeight` even without
    /// section headers (each row is ≥ 26pt, so 14 rows ≥ 364pt > 280pt).
    /// Short-circuiting offscreen measurement avoids synchronously laying out
    /// 100+ SwiftUI rows on the main thread just to clamp to `maxHeight`.
    static let scrollShortCircuitRowThreshold = 14

    nonisolated static func usesGlassEffect(reduceTransparency: Bool) -> Bool {
        !reduceTransparency
    }

    nonisolated static func backdropKind(reduceTransparency: Bool) -> BackdropKind {
        usesGlassEffect(reduceTransparency: reduceTransparency) ? .glass : .solidFallback
    }

    var reduceTransparencyOverride: Bool = false

    /// Called when the panel hides itself outside an explicit `hide()` call
    /// (e.g., parent window resigns key, resizes, closes, or is not key).
    var onDidHide: (() -> Void)?

    var isVisible: Bool {
        isPresented
    }

    var selectedIndex: Int {
        model.selectedIndex
    }

    var suggestionCount: Int {
        lastSuggestions.count
    }

    var selectedSuggestion: ComposerSuggestion? {
        guard !lastSuggestions.isEmpty else { return nil }
        let clamped = min(max(model.selectedIndex, 0), lastSuggestions.count - 1)
        return lastSuggestions[clamped]
    }

    /// Exposed for unit tests to verify hover/selection updates don't re-trigger
    /// offscreen measurement or fight manual scrolling.
    private(set) var scrollRequestCount: Int = 0
    private(set) var measurementPassCount: Int = 0

    private struct MeasurementCacheKey: Equatable {
        var suggestions: [ComposerSuggestion]
        var width: CGFloat
        var appearanceName: NSAppearance.Name
        var localeIdentifier: String
    }

    private let model = ComposerCompletionPanelModel()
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
    private var cachedMeasurementKey: MeasurementCacheKey?
    private var cachedNaturalHeight: CGFloat = 0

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

    /// Fast O(1) selection update that bypasses height measurement, AppKit frame
    /// changes, and `ComposerView` re-evaluation. Pass `scrollIntoView: true`
    /// only for keyboard navigation so mouse hover never fights trackpad scroll.
    func select(index: Int, scrollIntoView: Bool) {
        guard isPresented, !lastSuggestions.isEmpty else { return }
        let clamped = min(max(index, 0), lastSuggestions.count - 1)
        lastSelectedIndex = clamped
        if model.selectedIndex != clamped {
            model.selectedIndex = clamped
        }
        if scrollIntoView {
            model.scrollTarget = clamped
            model.scrollRequestID &+= 1
            scrollRequestCount += 1
        }
    }

    func update(
        suggestions: [ComposerSuggestion],
        selectedIndex: Int,
        caretScreenRect: NSRect,
        parentWindow: NSWindow?,
        scrollSelectionIntoView: Bool = false,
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

        let clampedIndex = min(max(selectedIndex, 0), suggestions.count - 1)
        let suggestionsChanged = suggestions != lastSuggestions
        let backdrop = Self.backdropKind(
            reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency || reduceTransparencyOverride
        )
        let activeLocale = AppLocalization.effectiveLocale
        let targetWidth = min(Self.preferredWidth, max(180, parentWindow.frame.width))

        let sections: [ComposerSuggestionSection]
        if suggestionsChanged || model.sections.isEmpty {
            sections = ComposerSuggestionSection.build(from: suggestions)
        } else {
            sections = model.sections
        }

        let naturalHeight = resolvedNaturalHeight(
            suggestions: suggestions,
            sections: sections,
            width: targetWidth,
            appearance: parentWindow.effectiveAppearance,
            locale: activeLocale
        )
        let targetHeight = min(max(naturalHeight, 1), Self.maxHeight)
        let panelSize = CGSize(width: targetWidth, height: targetHeight)
        let shouldScroll = naturalHeight > Self.maxHeight

        // Update the observable model in place; SwiftUI diffs only changed properties
        // without tearing down the ScrollView or swapping NSHostingView.rootView.
        if suggestionsChanged || model.sections.isEmpty {
            model.sections = sections
            model.contentVersion &+= 1
        }
        if model.selectedIndex != clampedIndex {
            model.selectedIndex = clampedIndex
        }
        if scrollSelectionIntoView {
            model.scrollTarget = clampedIndex
            model.scrollRequestID &+= 1
            scrollRequestCount += 1
        }
        if model.width != targetWidth {
            model.width = targetWidth
        }
        if model.height != targetHeight {
            model.height = targetHeight
        }
        if model.shouldScroll != shouldScroll {
            model.shouldScroll = shouldScroll
        }
        let drawsBackground = backdrop == .solidFallback
        if model.drawsBackground != drawsBackground {
            model.drawsBackground = drawsBackground
        }
        if model.locale != activeLocale {
            model.locale = activeLocale
        }
        model.onSelect = onSelect
        model.onHover = onHover

        let previousSize = lastPanelSize
        let needsBackdropRebuild = hostingView == nil || appliedBackdropKind != backdrop
        let panel = ensurePanel(backdrop: backdrop, initialSize: panelSize)
        if panel.appearance?.name != parentWindow.effectiveAppearance.name {
            panel.appearance = parentWindow.effectiveAppearance
        }
        attachObserversIfNeeded(to: parentWindow)

        if needsBackdropRebuild || previousSize != panelSize {
            hostingView?.frame = NSRect(origin: .zero, size: panelSize)
            if let glassView {
                glassView.frame = NSRect(origin: .zero, size: panelSize)
                glassView.layoutSubtreeIfNeeded()
            }
        }

        lastSuggestions = suggestions
        lastSelectedIndex = clampedIndex
        lastOnSelect = onSelect
        lastOnHover = onHover
        lastCaretScreenRect = caretScreenRect
        lastWindowFrame = parentWindow.frame
        lastPanelSize = panelSize

        let targetFrame = Self.position(relativeTo: caretScreenRect, in: parentWindow, panelSize: panelSize)
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
            if panel.frame.size != targetFrame.size {
                panel.setContentSize(targetFrame.size)
                panel.setFrame(targetFrame, display: true)
            }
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
        lastSelectedIndex = 0
        lastOnSelect = nil
        lastOnHover = nil
        cachedMeasurementKey = nil
        cachedNaturalHeight = 0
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
        model.sections = []
        model.selectedIndex = 0
        model.scrollTarget = nil
        model.onSelect = nil
        model.onHover = nil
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
            let hosting = hostingView ?? NSHostingView(rootView: ComposerCompletionPanelContent(model: model))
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

    private func resolvedNaturalHeight(
        suggestions: [ComposerSuggestion],
        sections: [ComposerSuggestionSection],
        width: CGFloat,
        appearance: NSAppearance,
        locale: Locale
    ) -> CGFloat {
        // Any list above the threshold is guaranteed to overflow `maxHeight` and scroll;
        // avoid spinning up a full offscreen SwiftUI layout pass for 100+ items.
        if suggestions.count >= Self.scrollShortCircuitRowThreshold {
            cachedMeasurementKey = nil
            cachedNaturalHeight = Self.maxHeight + 1
            return Self.maxHeight + 1
        }

        let key = MeasurementCacheKey(
            suggestions: suggestions,
            width: width,
            appearanceName: appearance.name,
            localeIdentifier: locale.identifier
        )
        if cachedMeasurementKey == key, cachedNaturalHeight > 0 {
            return cachedNaturalHeight
        }

        measurementPassCount += 1
        let list = ComposerSuggestionList(
            sections: sections,
            selectedIndex: 0,
            isLazy: false,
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
        let resolved: CGFloat
        if fitted > 0 {
            resolved = fitted
        } else {
            let sectionCount = sections.filter { $0.group != nil }.count
            resolved = CGFloat(suggestions.count) * 26 + CGFloat(sectionCount) * 22 + 8
        }
        cachedMeasurementKey = key
        cachedNaturalHeight = resolved
        return resolved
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

@Observable
@MainActor
private final class ComposerCompletionPanelModel {
    var sections: [ComposerSuggestionSection] = []
    var selectedIndex: Int = 0
    var scrollTarget: Int? = nil
    var scrollRequestID: Int = 0
    var contentVersion: Int = 0
    var width: CGFloat = ComposerCompletionPanelController.preferredWidth
    var height: CGFloat = 1
    var shouldScroll: Bool = false
    var drawsBackground: Bool = false
    var locale: Locale = AppLocalization.effectiveLocale

    @ObservationIgnored var onSelect: ((ComposerSuggestion) -> Void)?
    @ObservationIgnored var onHover: ((Int) -> Void)?
}

private struct ComposerCompletionPanelContent: View {
    var model: ComposerCompletionPanelModel

    var body: some View {
        Group {
            if model.shouldScroll {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: true) {
                        ComposerSuggestionList(
                            sections: model.sections,
                            selectedIndex: model.selectedIndex,
                            isLazy: true,
                            drawsShadow: false,
                            drawsBackground: false,
                            onSelect: { model.onSelect?($0) },
                            onHover: { model.onHover?($0) }
                        )
                        .frame(width: model.width)
                    }
                    .onChange(of: model.scrollRequestID) { _, _ in
                        if let target = model.scrollTarget {
                            proxy.scrollTo(target)
                        }
                    }
                    .onChange(of: model.contentVersion) { _, _ in
                        proxy.scrollTo(0, anchor: .top)
                    }
                }
            } else {
                ComposerSuggestionList(
                    sections: model.sections,
                    selectedIndex: model.selectedIndex,
                    isLazy: false,
                    drawsShadow: false,
                    drawsBackground: false,
                    onSelect: { model.onSelect?($0) },
                    onHover: { model.onHover?($0) }
                )
                .frame(width: model.width)
            }
        }
        .environment(\.locale, model.locale)
        .frame(width: model.width, height: model.height, alignment: .top)
        .background {
            if model.drawsBackground {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.elevated)
            }
        }
        .overlay {
            if model.drawsBackground {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(AppTheme.cardStroke, lineWidth: 1)
            }
        }
    }
}
