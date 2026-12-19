//
//  GlobalShortcutsManager.swift
//  PiCode
//
//  Isolated wrapper around `sindresorhus/KeyboardShortcuts` (3.1.0+).
//  Global shortcuts default to unbound (`initial: nil`) so PiCode never hijacks
//  a user's existing macOS, launcher, or IDE hotkeys.
//

import KeyboardShortcuts

extension KeyboardShortcuts.Name {
    static let toggleMainWindow = Self("toggleMainWindow")
    static let quickNewChat = Self("quickNewChat")
}

@MainActor
final class GlobalShortcutsManager {
    private var isInstalled = false

    static var hasInitialShortcutBindings: Bool {
        KeyboardShortcuts.Name.toggleMainWindow.initialShortcut != nil
            || KeyboardShortcuts.Name.quickNewChat.initialShortcut != nil
    }

    static func dispatchToggleMainWindow(state: AppState) {
        state.sceneRouter.toggleMainWindow()
    }

    static func dispatchQuickNewChat(state: AppState) {
        state.startNewChatFromExternalTrigger()
    }

    /// Registers global hotkey listeners for the live app process.
    /// Never called during `XCTest` runs (guarded in `PiCodeApp.init`).
    func install(state: AppState) {
        guard !isInstalled else { return }
        isInstalled = true

        KeyboardShortcuts.onKeyUp(for: .toggleMainWindow) { [weak state] in
            guard let state else { return }
            Self.dispatchToggleMainWindow(state: state)
        }
        KeyboardShortcuts.onKeyUp(for: .quickNewChat) { [weak state] in
            guard let state else { return }
            Self.dispatchQuickNewChat(state: state)
        }
    }
}
