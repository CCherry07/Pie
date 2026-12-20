//
//  AppSceneRouter.swift
//  PiCode
//
//  Single-channel scene router for macOS 27 single-instance `Window` scenes
//  (Main workspace and standalone Settings). Captures SwiftUI's `OpenWindowAction`
//  so MenuBarExtra, GlobalShortcutsManager, and notification clicks can reliably
//  reopen or toggle windows even after the main window has been closed.
//

import AppKit
import QuartzCore
import SwiftUI

enum MainWindowScene {
    static let id = "main"
}

enum SettingsWindowScene {
    static let id = "settings"
}

enum SidecarWindowScene {
    static let id = "sidecar"
}

enum BrowserWindowScene {
    static let id = "browser"
}

@MainActor
final class AppSceneRouter {
    private var openWindowHandler: ((String) -> Void)?
    private let windowsProvider: () -> [NSWindow]
    private let isHiddenProvider: () -> Bool
    private let unhideHandler: () -> Void
    private var sidecarCloseGeneration = 0
    private var isFadingOutSidecarWindow = false

    private static let isRunningUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init(
        windowsProvider: @escaping () -> [NSWindow] = { NSApp.windows },
        isHiddenProvider: @escaping () -> Bool = { NSApp.isHidden },
        unhideHandler: @escaping () -> Void = { NSApp.unhide(nil) }
    ) {
        self.windowsProvider = windowsProvider
        self.isHiddenProvider = isHiddenProvider
        self.unhideHandler = unhideHandler
    }

    /// Registers SwiftUI's `@Environment(\.openWindow)` value action.
    /// `OpenWindowAction` is an app-scoped closure safe to call even after
    /// the originating window closes.
    func registerOpenWindow(_ action: OpenWindowAction) {
        openWindowHandler = { id in
            action(id: id)
        }
    }

    /// Testable injection hook for exercising window routing without live SwiftUI scenes.
    func registerOpenWindowHandler(_ handler: @escaping (String) -> Void) {
        openWindowHandler = handler
    }

    var isMainWindowVisible: Bool {
        guard let window = findMainWindow() else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    /// Brings the existing open/miniaturized main window to front, or asks SwiftUI
    /// `openWindow` to reopen the single-instance main window when closed.
    func showMainWindow() {
        if isHiddenProvider() {
            unhideHandler()
        }
        NSApp.activate()
        if let window = findMainWindow() {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }
        openWindowHandler?(MainWindowScene.id)
    }

    /// Hides the app when PiCode is active with its main window visible, returning
    /// focus to the previous app; otherwise brings or reopens the main window.
    func toggleMainWindow() {
        if NSApp.isActive, let window = findMainWindow(), window.isVisible, !window.isMiniaturized {
            NSApp.hide(nil)
            return
        }
        showMainWindow()
    }

    /// Brings the standalone Settings window to front, or opens it via `openWindow`.
    func openSettings() {
        if isHiddenProvider() {
            unhideHandler()
        }
        NSApp.activate()
        if let window = findSettingsWindow() {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }
        openWindowHandler?(SettingsWindowScene.id)
    }

    var isSidecarWindowVisible: Bool {
        guard !isFadingOutSidecarWindow, let window = findSidecarWindow() else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    /// Brings the standalone popped-out Sidecar window to front, or opens it via `openWindow`.
    func openSidecarWindow() {
        sidecarCloseGeneration += 1
        isFadingOutSidecarWindow = false
        if isHiddenProvider() {
            unhideHandler()
        }
        NSApp.activate()
        if let window = findSidecarWindow() {
            window.ignoresMouseEvents = false
            if window.alphaValue < 0.99 {
                if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion || Self.isRunningUnitTests {
                    window.alphaValue = 1
                } else {
                    NSAnimationContext.runAnimationGroup { context in
                        context.duration = 0.16
                        context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                        window.animator().alphaValue = 1
                    }
                }
            }
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }
        openWindowHandler?(SidecarWindowScene.id)
    }

    /// Closes the standalone Sidecar companion window (without stopping the underlying session),
    /// fading smoothly out when visible and Reduce Motion is disabled.
    func closeSidecarWindow() {
        guard let window = findSidecarWindow() else { return }
        sidecarCloseGeneration += 1
        let generation = sidecarCloseGeneration
        let shouldAnimate = window.isVisible
            && !window.isMiniaturized
            && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            && !Self.isRunningUnitTests
        guard shouldAnimate else {
            isFadingOutSidecarWindow = false
            window.ignoresMouseEvents = false
            window.alphaValue = 1
            window.close()
            return
        }
        isFadingOutSidecarWindow = true
        window.ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            window.animator().alphaValue = 0
        }, completionHandler: { [weak self, weak window] in
            Task { @MainActor [weak self, weak window] in
                guard let self, self.sidecarCloseGeneration == generation else { return }
                self.isFadingOutSidecarWindow = false
                guard let window else { return }
                window.close()
                window.alphaValue = 1
                window.ignoresMouseEvents = false
            }
        })
    }

    var isBrowserWindowVisible: Bool {
        guard let window = findBrowserWindow() else { return false }
        return window.isVisible && !window.isMiniaturized
    }

    /// Brings the standalone popped-out Browser window to front, or opens it via `openWindow`.
    func openBrowserWindow() {
        if isHiddenProvider() {
            unhideHandler()
        }
        NSApp.activate()
        if let window = findBrowserWindow() {
            if window.isMiniaturized {
                window.deminiaturize(nil)
            }
            window.makeKeyAndOrderFront(nil)
            return
        }
        openWindowHandler?(BrowserWindowScene.id)
    }

    /// Closes the standalone Browser companion window (without destroying underlying `WKWebView` tabs).
    func closeBrowserWindow() {
        guard let window = findBrowserWindow() else { return }
        window.close()
    }

    /// Matches only live (visible or miniaturized) windows so a closed `NSWindow`
    /// retained by AppKit never short-circuits SwiftUI's `openWindow(id:)` reopen path.
    func findMainWindow() -> NSWindow? {
        let liveWindows = windowsProvider().filter { $0.isVisible || $0.isMiniaturized }
        if let exact = liveWindows.first(where: { $0.identifier?.rawValue == MainWindowScene.id }) {
            return exact
        }
        return liveWindows.first(where: { window in
            !(window is NSPanel)
                && window.identifier?.rawValue != SettingsWindowScene.id
                && window.identifier?.rawValue != SidecarWindowScene.id
                && window.identifier?.rawValue != BrowserWindowScene.id
                && window.canBecomeMain
        })
    }

    func findSettingsWindow() -> NSWindow? {
        let liveWindows = windowsProvider().filter { $0.isVisible || $0.isMiniaturized }
        return liveWindows.first(where: { $0.identifier?.rawValue == SettingsWindowScene.id })
    }

    func findSidecarWindow() -> NSWindow? {
        let liveWindows = windowsProvider().filter { $0.isVisible || $0.isMiniaturized }
        return liveWindows.first(where: { $0.identifier?.rawValue == SidecarWindowScene.id })
    }

    func findBrowserWindow() -> NSWindow? {
        let liveWindows = windowsProvider().filter { $0.isVisible || $0.isMiniaturized }
        return liveWindows.first(where: { $0.identifier?.rawValue == BrowserWindowScene.id })
    }
}
