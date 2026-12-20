//
//  ShortcutsSettingsView.swift
//  PiCode
//
//  Settings tab for user-customizable global hotkeys (isolated to
//  `Features/Shortcuts/` to keep `SettingsView` free of `KeyboardShortcuts`)
//  plus a live in-app keyboard shortcut reference derived from `PaletteCommand`.
//

import KeyboardShortcuts
import SwiftUI

struct ShortcutsSettingsView: View {
    static var inAppShortcutCommands: [PaletteCommand] {
        PaletteCommand.allCases.filter { $0.shortcutHint != nil }
    }

    var body: some View {
        SettingsPage {
            SettingsSection(
                "Global Shortcuts",
                caption: "Optional system-wide shortcuts that work from any app. Unset by default so they never conflict with your existing tools."
            ) {
                SettingsRow(
                    "Toggle PiCode Window",
                    detail: "Show or hide the PiCode window from anywhere."
                ) {
                    KeyboardShortcuts.Recorder(for: .toggleMainWindow)
                }

                SettingsRow(
                    "Quick New Chat",
                    detail: "Bring PiCode to the front, start a new chat, and focus the composer."
                ) {
                    KeyboardShortcuts.Recorder(for: .quickNewChat)
                }
            }

            SettingsSection("In-App Shortcuts") {
                ForEach(Self.inAppShortcutCommands) { command in
                    SettingsRow(verbatim: command.title) {
                        if let hint = command.shortcutHint {
                            Text(verbatim: hint)
                                .font(.system(size: 12, weight: .medium, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .piGlassSurface(
                                    in: RoundedRectangle(cornerRadius: 7, style: .continuous),
                                    interactive: false,
                                    fallbackFill: AppTheme.sidebarRowHighlight,
                                    fallbackStroke: AppTheme.cardStroke.opacity(0.65)
                                )
                        }
                    }
                }
            }
        }
    }
}
