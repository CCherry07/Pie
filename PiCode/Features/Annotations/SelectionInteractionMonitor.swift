//
//  SelectionInteractionMonitor.swift
//  PiCode
//
//  Window-scoped AppKit interaction monitor that detects completed text
//  selections (drag-release or multi-click) across any readable Pie surface,
//  waits a 150ms dwell before presenting the non-activating Liquid Glass
//  selection pill, and dismisses immediately on any key press or scroll so
//  normal ⌘C copying and reading are never obstructed.
//

import AppKit
import SwiftUI

struct SelectionInteractionMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var registry: AnnotationSurfaceRegistry
    var onAnnotate: (TextSelectionSnapshot) -> Void
    var onAskSidecar: (TextSelectionSnapshot) -> Void
    var onSendToMain: (TextSelectionSnapshot) -> Void

    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride
    @Environment(\.piAppearanceRevision) private var appearanceRevision
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale

    func makeNSView(context: Context) -> SelectionMonitorNSView {
        let view = SelectionMonitorNSView()
        view.isEnabled = isEnabled
        view.registry = registry
        view.reduceTransparencyOverride = reduceTransparencyOverride
        view.appearanceRevision = appearanceRevision
        view.colorScheme = colorScheme
        view.locale = locale
        view.onAnnotate = onAnnotate
        view.onAskSidecar = onAskSidecar
        view.onSendToMain = onSendToMain
        return view
    }

    func updateNSView(_ nsView: SelectionMonitorNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.registry = registry
        nsView.reduceTransparencyOverride = reduceTransparencyOverride
        nsView.appearanceRevision = appearanceRevision
        nsView.colorScheme = colorScheme
        nsView.locale = locale
        nsView.onAnnotate = onAnnotate
        nsView.onAskSidecar = onAskSidecar
        nsView.onSendToMain = onSendToMain
        if !isEnabled {
            nsView.dismissSelectionPill()
        }
    }
}

@MainActor
final class SelectionMonitorNSView: NSView {
    private static let dwellDuration: TimeInterval = 0.15
    private static let minimumDragDistance: CGFloat = 4

    var isEnabled = true
    weak var registry: AnnotationSurfaceRegistry?
    var onAnnotate: ((TextSelectionSnapshot) -> Void)?
    var onAskSidecar: ((TextSelectionSnapshot) -> Void)?
    var onSendToMain: ((TextSelectionSnapshot) -> Void)?

    private let panelController = SelectionActionPanelController()
    var reduceTransparencyOverride = false {
        didSet { panelController.reduceTransparencyOverride = reduceTransparencyOverride }
    }
    var appearanceRevision = 0 {
        didSet { panelController.appearanceRevision = appearanceRevision }
    }
    var colorScheme: ColorScheme? = nil {
        didSet { panelController.colorScheme = colorScheme }
    }
    var locale: Locale = .autoupdatingCurrent {
        didSet { panelController.locale = locale }
    }
    private var mouseDownScreenPoint: CGPoint?
    private var mouseDownHitChromeControl = false
    private var dwellWorkItem: DispatchWorkItem?
    private var eventMonitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorIfNeeded()
        } else {
            teardown()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            teardown()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func dismissSelectionPill() {
        dwellWorkItem?.cancel()
        dwellWorkItem = nil
        panelController.hide()
    }

    private func teardown() {
        dismissSelectionPill()
        if let eventMonitor {
            NSEvent.removeMonitor(eventMonitor)
            self.eventMonitor = nil
        }
    }

    private func installMonitorIfNeeded() {
        guard eventMonitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [
            .leftMouseDown,
            .leftMouseUp,
            .rightMouseDown,
            .scrollWheel,
            .keyDown
        ]
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            self?.handleEvent(event)
            return event
        }
    }

    private func handleEvent(_ event: NSEvent) {
        guard let hostWindow = window else { return }

        switch event.type {
        case .keyDown, .scrollWheel, .rightMouseDown:
            dismissSelectionPill()

        case .leftMouseDown:
            if event.window !== hostWindow {
                return
            }
            // Allow clicks inside the in-window floating pill itself to execute their button actions.
            if panelController.containsWindowPoint(event.locationInWindow, in: hostWindow) {
                mouseDownScreenPoint = nil
                mouseDownHitChromeControl = false
                return
            }
            dismissSelectionPill()
            mouseDownHitChromeControl = Self.isNonSelectableChromeView(
                hostWindow.contentView?.hitTest(event.locationInWindow)
            )
            mouseDownScreenPoint = hostWindow.convertPoint(toScreen: event.locationInWindow)

        case .leftMouseUp:
            guard isEnabled, event.window === hostWindow else {
                mouseDownScreenPoint = nil
                mouseDownHitChromeControl = false
                return
            }
            if panelController.containsWindowPoint(event.locationInWindow, in: hostWindow) {
                mouseDownScreenPoint = nil
                mouseDownHitChromeControl = false
                return
            }
            let upPoint = hostWindow.convertPoint(toScreen: event.locationInWindow)
            let dragDistance: CGFloat = {
                guard let down = mouseDownScreenPoint else { return 0 }
                return hypot(upPoint.x - down.x, upPoint.y - down.y)
            }()
            let startedOnChrome = mouseDownHitChromeControl
            mouseDownScreenPoint = nil
            mouseDownHitChromeControl = false

            // Dragging split dividers, scrollbars, buttons, sliders, or sidebar items
            // must never trigger a clipboard-preserving selection probe.
            let endedOnChrome = Self.isNonSelectableChromeView(
                hostWindow.contentView?.hitTest(event.locationInWindow)
            )
            let allowClipboard = !startedOnChrome && !endedOnChrome

            let didLikelySelect = dragDistance >= Self.minimumDragDistance || event.clickCount >= 2
            guard didLikelySelect else { return }

            scheduleSelectionProbe(
                in: hostWindow,
                pointerScreenPoint: upPoint,
                allowClipboardProbe: allowClipboard
            )

        default:
            break
        }
    }

    private static func isNonSelectableChromeView(_ view: NSView?) -> Bool {
        var cursor = view
        while let current = cursor {
            if current is NSScroller || current is NSControl || current is NSTableView || current is NSOutlineView {
                return true
            }
            // Directly hitting an NSSplitView (not a subview inside a pane) means a divider drag.
            if current === view && current is NSSplitView {
                return true
            }
            cursor = current.superview
        }
        return false
    }

    private func scheduleSelectionProbe(
        in window: NSWindow,
        pointerScreenPoint: CGPoint,
        allowClipboardProbe: Bool
    ) {
        dwellWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self, weak window] in
            MainActor.assumeIsolated {
                guard let self, let window, self.isEnabled, window.isKeyWindow else { return }
                guard let registry = self.registry else { return }
                // Only touch the pasteboard probe when the responder chain actually has
                // a copy target (avoids snapshotting NSPasteboard on arbitrary UI drags).
                let canCopy = allowClipboardProbe
                    && window.firstResponder !== window
                    && NSApp.target(forAction: #selector(NSText.copy(_:))) != nil
                guard let snapshot = registry.captureCurrentSelection(
                    in: window,
                    pointerScreenPoint: pointerScreenPoint,
                    allowClipboardProbe: canCopy
                ) else {
                    return
                }
                // DiffReviewView already opens its own inline composer on selection;
                // skip the floating pill when Diff owns the active inline anchor.
                if snapshot.source.isDiff {
                    return
                }
                self.panelController.show(
                    snapshot: snapshot,
                    in: window,
                    onAnnotate: { [weak self] snap in self?.onAnnotate?(snap) },
                    onAskSidecar: { [weak self] snap in self?.onAskSidecar?(snap) },
                    onSendToMain: { [weak self] snap in self?.onSendToMain?(snap) }
                )
            }
        }
        dwellWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dwellDuration, execute: work)
    }
}
