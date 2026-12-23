//
//  MenuBarPopoverView.swift
//  PiCode
//
//  Pure native SwiftUI `MenuBarExtra` (`.menuBarExtraStyle(.window)`) popover
//  and monochrome menu bar status label for monitoring background Pi sessions.
//

import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
    @Bindable var state: AppState

    var body: some View {
        let indicator = state.menuBarStatusIndicator
        let symbol = (indicator.hasAttention || indicator.hasRunning) ? "terminal.fill" : "terminal"
        HStack(spacing: 4) {
            Image(systemName: symbol)
                .imageScale(.medium)
            if let badge = indicator.badgeText {
                Text(verbatim: badge)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
            }
        }
        .accessibilityLabel(accessibilityTitle(indicator))
    }

    private func accessibilityTitle(_ indicator: AppState.MenuBarStatusIndicator) -> String {
        if indicator.attentionCount > 0 {
            return L10n.string("PiCode, \(indicator.attentionCount) session(s) need attention")
        }
        if indicator.runningCount > 0 {
            return L10n.string("PiCode, \(indicator.runningCount) running")
        }
        return "PiCode"
    }
}

struct MenuBarPopoverView: View {
    @Bindable var state: AppState

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let summary = state.menuBarSummary

        VStack(alignment: .leading, spacing: 0) {
            header(summary: summary)
            Divider()
            sessionList(summary: summary)
            Divider()
            footer
        }
        .frame(width: 348)
        .onAppear {
            state.sceneRouter.registerOpenWindow(openWindow)
        }
    }

    // MARK: - Header

    private func header(summary: MenuBarSummary) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: "PiCode")
                .font(.system(size: 13, weight: .semibold))
            Spacer(minLength: 8)
            if summary.attentionCount > 0 {
                Text("\(summary.attentionCount) need attention")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            } else if summary.runningCount > 0 {
                Text("\(summary.runningCount) running")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    // MARK: - Sessions

    @ViewBuilder
    private func sessionList(summary: MenuBarSummary) -> some View {
        if summary.isEmpty {
            VStack(spacing: 8) {
                Text("No sessions yet")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Button("Open PiCode") {
                    dismiss()
                    state.sceneRouter.showMainWindow()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 24)
            .padding(.horizontal, 14)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if !summary.attentionItems.isEmpty {
                        section("Needs Attention", items: summary.attentionItems)
                    }
                    if !summary.runningItems.isEmpty {
                        section("Running", items: summary.runningItems)
                    }
                    if !summary.recentItems.isEmpty {
                        section("Recent", items: summary.recentItems)
                    }
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 8)
            }
            .frame(maxHeight: 340)
        }
    }

    private func section(_ title: LocalizedStringKey, items: [MenuBarSessionItem]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.bottom, 2)

            ForEach(items) { item in
                MenuBarSessionRow(
                    item: item,
                    onSelect: {
                        dismiss()
                        state.openSessionFromExternalTrigger(controllerKey: item.controllerKey)
                    },
                    onPermissionDecision: { requestID, decision in
                        state.respondToPermissionFromExternalTrigger(
                            controllerKey: item.controllerKey,
                            requestID: requestID,
                            decision: decision
                        )
                    }
                )
            }
        }
    }

    // MARK: - Footer

    private var footer: some View {
        let isMainVisible = state.sceneRouter.isMainWindowVisible && NSApp.isActive
        return VStack(spacing: 8) {
            HStack(spacing: 8) {
                Button {
                    dismiss()
                    state.startNewChatFromExternalTrigger()
                } label: {
                    Label("New Chat", huge: "add-01")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button {
                    dismiss()
                    state.sceneRouter.toggleMainWindow()
                } label: {
                    Text(isMainVisible ? LocalizedStringKey("Hide PiCode") : LocalizedStringKey("Show PiCode"))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }

            HStack {
                Button("Settings…") {
                    dismiss()
                    state.openSettings(tab: state.settingsTab)
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)

                Spacer(minLength: 0)

                Button("Quit PiCode") {
                    NSApp.terminate(nil)
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

/// Isolated row view so mouse hover does not invalidate `MenuBarPopoverView`
/// and recompute `state.menuBarSummary`.
private struct MenuBarSessionRow: View {
    let item: MenuBarSessionItem
    let onSelect: () -> Void
    let onPermissionDecision: (_ requestID: String, _ decision: PiPermissionDecision) -> Void

    @State private var isHovered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button(action: onSelect) {
                HStack(spacing: 8) {
                    leadingIndicator
                        .frame(width: 14, height: 14, alignment: .center)

                    Text(verbatim: item.title)
                        .font(.system(size: 13))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Text(verbatim: item.projectName)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .frame(maxWidth: 96, alignment: .trailing)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let permission = item.pendingPermission {
                HStack(spacing: 6) {
                    Text(verbatim: permission.toolName)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(permission.risk == .high ? Color.red : Color.orange)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule(style: .continuous)
                                .fill((permission.risk == .high ? Color.red : Color.orange).opacity(0.14))
                        )

                    Text(verbatim: permission.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button("Allow") {
                        onPermissionDecision(permission.requestID, .allowOnce)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.mini)

                    Button("Deny") {
                        onPermissionDecision(permission.requestID, .reject(reason: nil))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isHovered ? AppTheme.sidebarRowHighlight : .clear)
        )
        .onHover { hovering in
            if isHovered != hovering {
                isHovered = hovering
            }
        }
    }

    @ViewBuilder
    private var leadingIndicator: some View {
        switch item.attention {
        case .needsInput:
            Circle()
                .fill(Color.orange)
                .frame(width: 7, height: 7)
                .accessibilityLabel("Waiting for input")
        case .failed:
            Circle()
                .fill(Color.red)
                .frame(width: 7, height: 7)
                .accessibilityLabel("Failed")
        case .unreadDone:
            Circle()
                .fill(AppTheme.accent)
                .frame(width: 7, height: 7)
                .accessibilityLabel("Completed")
        case .none:
            if item.isRunning {
                ProgressView()
                    .controlSize(.mini)
                    .accessibilityLabel("Working")
            } else {
                Color.clear
            }
        }
    }
}
