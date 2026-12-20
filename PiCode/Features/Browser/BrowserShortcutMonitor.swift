//
//  BrowserShortcutMonitor.swift
//  PiCode
//
//  Focus-scoped keyboard shortcut arbitrator for embedded browser views.
//  Intercepts browser-standard shortcuts (⌘R, ⇧⌘R, ⌘L, ⌘F, ⌘[, ⌘], ⌘+, ⌘-, ⌘0,
//  ⇧⌘C) ONLY when keyboard focus or the last pointer interaction is inside the
//  hosting browser pane, leaving global shortcuts (⌘R Reload Sessions, ⌘L Focus
//  Composer / Annotate) untouched everywhere else.
//

import AppKit
import SwiftUI

struct BrowserShortcutHandlers {
    var onFocusAddressBar: () -> Void
    var onReload: (_ fromOrigin: Bool) -> Void
    var onToggleFind: () -> Void
    var onBack: () -> Void
    var onForward: () -> Void
    var onZoomIn: () -> Void
    var onZoomOut: () -> Void
    var onZoomReset: () -> Void
    var onToggleElementPicker: () -> Void
}

struct BrowserShortcutMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var handlers: BrowserShortcutHandlers

    func makeNSView(context: Context) -> BrowserShortcutMonitorNSView {
        let view = BrowserShortcutMonitorNSView()
        view.isEnabled = isEnabled
        view.handlers = handlers
        return view
    }

    func updateNSView(_ nsView: BrowserShortcutMonitorNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.handlers = handlers
    }

    static func dismantleNSView(_ nsView: BrowserShortcutMonitorNSView, coordinator: ()) {
        nsView.tearDownMonitors()
    }
}

final class BrowserShortcutMonitorNSView: NSView {
    var isEnabled = true
    var handlers: BrowserShortcutHandlers?

    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var lastClickInside = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorsIfNeeded()
        } else {
            removeMonitors()
            lastClickInside = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeMonitors()
            lastClickInside = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installMonitorsIfNeeded() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let rectInWindow = self.convert(self.bounds, to: nil)
                self.lastClickInside = rectInWindow.contains(event.locationInWindow)
                return event
            }
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self,
                      self.isEnabled,
                      let window = self.window,
                      event.window === window,
                      let handlers = self.handlers,
                      self.isFocusInsideBrowser(in: window) else {
                    return event
                }
                return self.handleKeyDown(event, handlers: handlers) ? nil : event
            }
        }
    }

    func tearDownMonitors() {
        removeMonitors()
        handlers = nil
        lastClickInside = false
    }

    isolated deinit {
        removeMonitors()
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    private func isFocusInsideBrowser(in window: NSWindow) -> Bool {
        let browserRect = convert(bounds, to: nil)
        guard !browserRect.isEmpty else { return false }

        if let responderView = window.firstResponder as? NSView {
            // Check direct ancestry first (covers PiWebView and embedded text fields).
            var cursor: NSView? = responderView
            while let current = cursor {
                if current is PiWebView {
                    let rect = current.convert(current.bounds, to: nil)
                    if browserRect.intersects(rect) {
                        return true
                    }
                }
                cursor = current.superview
            }
            let responderRect = responderView.convert(responderView.bounds, to: nil)
            let spansWholeWindow = responderRect.width >= window.frame.width * 0.9
            if !spansWholeWindow && !responderRect.isEmpty {
                return browserRect.intersects(responderRect)
            }
        }
        return lastClickInside
    }

    private func handleKeyDown(_ event: NSEvent, handlers: BrowserShortcutHandlers) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        if flags == .command {
            switch key {
            case "l":
                handlers.onFocusAddressBar()
                return true
            case "r":
                handlers.onReload(false)
                return true
            case "f":
                handlers.onToggleFind()
                return true
            case "[":
                handlers.onBack()
                return true
            case "]":
                handlers.onForward()
                return true
            case "=", "+":
                handlers.onZoomIn()
                return true
            case "-":
                handlers.onZoomOut()
                return true
            case "0":
                handlers.onZoomReset()
                return true
            default:
                return false
            }
        }

        if flags == [.command, .shift] {
            switch key {
            case "r":
                handlers.onReload(true)
                return true
            case "c":
                handlers.onToggleElementPicker()
                return true
            case "=":
                handlers.onZoomIn()
                return true
            default:
                return false
            }
        }

        return false
    }
}
