//
//  SidebarHeader.swift
//  PiCode
//
//  The sidebar's title line: the harness new chats run on, as a menu, then
//  search on the trailing edge.
//

import SwiftUI

struct SidebarHeader: View {
    @Bindable var state: AppState
    var onOpenPalette: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            harnessMenu
            Spacer(minLength: 0)
            headerButton("search-01", help: "Search sessions and commands (⇧⌘P)", action: onOpenPalette)
        }
        .padding(.leading, SidebarStyle.sidebarMargin + SidebarStyle.projectIconRightShift - 2)
        .padding(.trailing, SidebarStyle.sidebarMargin)
        .padding(.top, 4)
        .padding(.bottom, 6)
    }

    /// The default harness's name as the sidebar's title. With multiple usable
    /// runtimes, shows a switcher menu for what *new* chats run on; with a single
    /// runtime, displays a clean static title with a context-menu shortcut to Pi settings.
    @ViewBuilder
    private var harnessMenu: some View {
        if state.harnesses.usableHarnesses.count > 1 {
            Menu {
                ForEach(state.harnesses.usableHarnesses, id: \.id) { harness in
                    Button {
                        state.preferences.defaultHarnessID = harness.id
                        state.preferences.persist()
                    } label: {
                        if harness.id == currentHarness.id {
                            Label(verbatim: harness.displayName, huge: "checkmark-circle-01")
                        } else {
                            Text(harness.displayName)
                        }
                    }
                }
                Divider()
                Button("Manage Harnesses…") {
                    state.openSettings(tab: .pi)
                }
            } label: {
                // One `Text`, because a borderless menu snapshots its label and lays
                // an `HStack`'s parts out in its own order.
                let nameText = Text(verbatim: currentHarness.displayName)
                    .font(.system(size: 17, weight: .semibold))
                let chevronText = Text(hugeIconImage("arrow-down-01"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(.secondary)
                Text("\(nameText)  \(chevronText)")
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            // Not `fixedSize()`: a long harness name ends in an ellipsis inside the
            // room the buttons leave, instead of pushing them (and the list's
            // geometry) around. Capped so it never crowds the trailing buttons.
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: 160, alignment: .leading)
            .pointerStyle(.link)
            .help("\(currentHarness.displayName) — the harness new chats run on")
        } else {
            Text(verbatim: currentHarness.displayName)
                .font(.system(size: 17, weight: .semibold))
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: 160, alignment: .leading)
                .contentShape(Rectangle())
                .contextMenu {
                    Button("Pi Settings…") {
                        state.openSettings(tab: .pi)
                    }
                }
                .help("\(currentHarness.displayName) — right-click to open Pi settings")
        }
    }

    private var currentHarness: HarnessDescriptor {
        state.harnesses.usableHarnesses.first { $0.id == state.preferences.defaultHarnessID }
            ?? state.activeHarness
    }

    private func headerButton(_ systemImage: String, help: LocalizedStringKey, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HugeIcon(name: systemImage)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .pointerStyle(.link)
        .help(help)
        .accessibilityLabel(help)
    }
}
