//
//  MenuBarPopoverView.swift
//  PiCode
//
//  Native macOS `MenuBarExtra` (`.menuBarExtraStyle(.window)`) popover
//  and monochrome template Pie wordmark status item for monitoring background
//  sessions.
//

import AppKit
import SwiftUI

struct MenuBarStatusLabel: View {
    @Bindable var state: AppState

    var body: some View {
        let indicator = state.menuBarStatusIndicator
        HStack(spacing: 4) {
            Image("MenuBarIcon")
                .renderingMode(.template)
            if let badge = indicator.badgeText {
                Text(verbatim: badge)
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
            }
        }
        .accessibilityLabel(accessibilityTitle(indicator))
    }

    private func accessibilityTitle(_ indicator: AppState.MenuBarStatusIndicator) -> String {
        if indicator.attentionCount > 0 {
            return L10n.string("Pie, \(indicator.attentionCount) session(s) need attention")
        }
        if indicator.runningCount > 0 {
            return L10n.string("Pie, \(indicator.runningCount) running")
        }
        return "Pie"
    }
}

struct MenuBarPopoverView: View {
    @Bindable var state: AppState

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale

    @State private var measuredListHeight: CGFloat = 0

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let summary = state.menuBarSummary

        VStack(alignment: .leading, spacing: 0) {
            header(summary: summary)
            hairlineDivider
            sessionList(summary: summary)
            hairlineDivider
            footer
        }
        .frame(width: 344)
        .background(AppTheme.background.opacity(0.96))
        .onAppear {
            state.sceneRouter.registerOpenWindow(openWindow)
        }
    }

    private var hairlineDivider: some View {
        Rectangle()
            .fill(AppTheme.composerControlStroke.opacity(0.75))
            .frame(height: 0.75)
    }

    // MARK: - Header

    private func header(summary: MenuBarSummary) -> some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fit)
                .frame(width: 20, height: 20)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))

            Text(verbatim: "Pie")
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)

            Spacer(minLength: 8)

            statusPill(summary: summary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    @ViewBuilder
    private func statusPill(summary: MenuBarSummary) -> some View {
        if summary.attentionCount > 0 {
            HStack(spacing: 5) {
                Circle()
                    .fill(Color.orange)
                    .frame(width: 6, height: 6)
                Text("\(summary.attentionCount) need attention")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(Color.orange)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(Color.orange.opacity(0.14)))
        } else if summary.runningCount > 0 {
            HStack(spacing: 5) {
                Circle()
                    .fill(AppTheme.accent)
                    .frame(width: 6, height: 6)
                Text("\(summary.runningCount) running")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(AppTheme.accent)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(Capsule().fill(AppTheme.accent.opacity(0.14)))
        } else {
            Text("Idle")
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Capsule().fill(AppTheme.composerControlFill))
        }
    }

    // MARK: - Sessions

    private func estimatedSessionListHeight(for summary: MenuBarSummary) -> CGFloat {
        let sectionCount = [
            !summary.attentionItems.isEmpty,
            !summary.runningItems.isEmpty,
            !summary.recentItems.isEmpty,
        ].filter { $0 }.count
        let rowCount = summary.attentionItems.count + summary.runningItems.count + summary.recentItems.count
        let permissionExtras = summary.attentionItems.filter { $0.pendingPermission != nil }.count
        let raw = CGFloat(sectionCount) * 24
            + CGFloat(rowCount) * 44
            + CGFloat(permissionExtras) * 28
            + CGFloat(max(0, sectionCount - 1)) * 8
            + 16
        return min(max(raw, 64), 320)
    }

    @ViewBuilder
    private func sessionList(summary: MenuBarSummary) -> some View {
        if summary.isEmpty {
            VStack(spacing: 8) {
                HugeIcon(name: "message-01", size: 18)
                    .foregroundStyle(.tertiary)
                Text("No sessions yet")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 26)
            .padding(.horizontal, 14)
        } else {
            let targetHeight: CGFloat = measuredListHeight > 0
                ? min(measuredListHeight, 320)
                : estimatedSessionListHeight(for: summary)

            ScrollView(.vertical, showsIndicators: false) {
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
                .padding(.vertical, 8)
                .padding(.horizontal, 8)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.height
                } action: { newHeight in
                    if newHeight.isFinite, newHeight > 0, abs(newHeight - measuredListHeight) > 0.5 {
                        measuredListHeight = newHeight
                    }
                }
            }
            .frame(height: targetHeight)
        }
    }

    private func section(_ title: LocalizedStringKey, items: [MenuBarSessionItem]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 10.5, weight: .semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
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
        return VStack(spacing: 10) {
            HStack(spacing: 8) {
                MenuBarPrimaryButton(title: "New Chat", hugeIcon: "add-01") {
                    dismiss()
                    state.startNewChatFromExternalTrigger()
                }

                MenuBarSecondaryButton(
                    title: isMainVisible ? "Hide Pie" : "Show Pie"
                ) {
                    dismiss()
                    state.sceneRouter.toggleMainWindow()
                }
            }

            HStack(spacing: 0) {
                MenuBarUtilityButton(title: "Settings…", hugeIcon: "settings-02") {
                    dismiss()
                    state.openSettings(tab: state.settingsTab)
                }

                Spacer(minLength: 8)

                MenuBarUtilityButton(title: "Quit Pie") {
                    NSApp.terminate(nil)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }
}

// MARK: - Styled Controls

private struct MenuBarPrimaryButton: View {
    let title: LocalizedStringKey
    let hugeIcon: String
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = appearanceRevision
        Button(action: action) {
            HStack(spacing: 5) {
                HugeIcon(name: hugeIcon, size: 12.5)
                Text(title)
                    .font(.system(size: 12.5, weight: .semibold))
            }
            .foregroundStyle(AppTheme.composerSendActiveForeground)
            .frame(maxWidth: .infinity)
            .frame(height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isHovered ? AppTheme.composerSendActiveHoverFill : AppTheme.composerSendActiveFill)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
    }
}

private struct MenuBarSecondaryButton: View {
    let title: LocalizedStringKey
    let action: () -> Void

    @State private var isHovered = false
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = appearanceRevision
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity)
                .frame(height: 30)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovered ? AppTheme.composerControlHoverFill : AppTheme.composerControlFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(
                            isHovered ? AppTheme.composerControlHoverStroke : AppTheme.composerControlStroke,
                            lineWidth: 0.75
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
    }
}

private struct MenuBarUtilityButton: View {
    let title: LocalizedStringKey
    var hugeIcon: String? = nil
    let action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let hugeIcon {
                    HugeIcon(name: hugeIcon, size: 12.5)
                }
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(isHovered ? .primary : .secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 3.5)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(isHovered ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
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

                    VStack(alignment: .leading, spacing: 1.5) {
                        Text(verbatim: item.title)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)

                        Text(verbatim: item.projectName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if item.isPaused {
                        Text("Paused")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Color.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Capsule().fill(Color.orange.opacity(0.14)))
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)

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

                    Button {
                        onPermissionDecision(permission.requestID, .allowOnce)
                    } label: {
                        Text("Allow")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(AppTheme.composerSendActiveForeground)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.composerSendActiveFill))
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)

                    Button {
                        onPermissionDecision(permission.requestID, .reject(reason: nil))
                    } label: {
                        Text("Deny")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(AppTheme.composerControlFill))
                            .overlay(Capsule().strokeBorder(AppTheme.composerControlStroke, lineWidth: 0.6))
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                }
                .padding(.leading, 22)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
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
            } else if item.isPaused {
                Image(systemName: "pause.fill")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(Color.orange)
                    .accessibilityLabel("Paused")
            } else {
                Circle()
                    .fill(Color.secondary.opacity(0.32))
                    .frame(width: 5.5, height: 5.5)
            }
        }
    }
}
