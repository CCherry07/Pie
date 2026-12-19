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
import SwiftUI

enum MainWindowScene {
    static let id = "main"
}

enum SettingsWindowScene {
    static let id = "settings"
}

@MainActor
final class AppSceneRouter {
    private var openWindowHandler: ((String) -> Void)?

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

    /// Brings the existing main window to front, deminiaturizing if needed, or
    /// recreates the single-instance main window via SwiftUI `openWindow`.
    func showMainWindow() {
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

    func findMainWindow() -> NSWindow? {
        if let exact = NSApp.windows.first(where: { $0.identifier?.rawValue == MainWindowScene.id }) {
            return exact
        }
        return NSApp.windows.first(where: { window in
            !(window is NSPanel)
                && window.identifier?.rawValue != SettingsWindowScene.id
                && window.canBecomeMain
        })
    }

    func findSettingsWindow() -> NSWindow? {
        NSApp.windows.first(where: { $0.identifier?.rawValue == SettingsWindowScene.id })
    }
}
