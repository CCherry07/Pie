//
//  ComposerPermissionControl.swift
//  PiCode
//
//  Compact permission / Plan Mode pill in the composer control row. Hidden
//  automatically when connected to an older `pi` binary that does not advertise
//  `capabilities.permissions`.
//

import SwiftUI

struct ComposerPermissionControl: View {
    @Bindable var controller: PiSessionController
    var onOpenPermissionsSettings: (() -> Void)? = nil

    @State private var isShowingPopover = false
    @State private var isHovered = false
    @Environment(\.locale) private var locale
    @Environment(\.composerLayoutTier) private var layoutTier

    var body: some View {
        let _ = locale
        if controller.supportsPermissions {
            let isCompact = layoutTier == .tight
            let mode = controller.permissionMode
            let isHighlighted = isHovered || isShowingPopover || mode != .bypass

            Button {
                isShowingPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: mode.systemImage)
                        .font(.system(size: 12.5, weight: .medium))
                    if !isCompact {
                        Text(verbatim: mode.shortLabel)
                            .font(.system(size: 12.5, weight: mode == .plan ? .semibold : .medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    if controller.pendingPermissionRequests.count > 0 {
                        Text("\(controller.pendingPermissionRequests.count)")
                            .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange))
                    }
                }
                .foregroundStyle(foregroundTint(for: mode))
                .padding(.horizontal, isCompact ? 5 : 8)
                .frame(minWidth: isCompact ? 24 : nil)
                .frame(height: 24)
                .background(
                    Capsule(style: .continuous)
                        .fill(backgroundTint(for: mode, highlighted: isHighlighted))
                )
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(borderTint(for: mode), lineWidth: mode == .bypass ? 0 : 0.75)
                )
                .contentShape(Capsule(style: .continuous))
            }
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.12), value: isHighlighted)
            .help(L10n.string("Permission mode: \(mode.title) (⇧⌘A)"))
            .popover(isPresented: $isShowingPopover, arrowEdge: .bottom) {
                permissionPopover
            }
        }
    }

    private var permissionPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Label("Permission Mode", huge: "shield-01")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 8)
                Text(verbatim: "⇧⌘A")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(AppTheme.sidebarRowHighlight)
                    )
            }

            VStack(alignment: .leading, spacing: 4) {
                ForEach(PiPermissionMode.allCases) { mode in
                    modeOptionRow(mode)
                }
            }

            Divider()

            HStack(spacing: 8) {
                let ruleCount = controller.permissionRules.totalCount
                Text(
                    ruleCount == 0
                        ? L10n.string("No declarative rules configured")
                        : L10n.string("\(ruleCount) declarative rule(s) active")
                )
                .font(.caption)
                .foregroundStyle(.secondary)

                Spacer(minLength: 8)

                if let onOpenPermissionsSettings {
                    Button("Manage Rules…") {
                        isShowingPopover = false
                        onOpenPermissionsSettings()
                    }
                    .buttonStyle(.settingsPill)
                }
            }
        }
        .padding(14)
        .frame(width: 348)
    }

    private func modeOptionRow(_ mode: PiPermissionMode) -> some View {
        let isSelected = controller.permissionMode == mode
        return Button {
            isShowingPopover = false
            Task { await controller.setPermissionMode(mode) }
        } label: {
            HStack(alignment: .top, spacing: 9) {
                HugeIcon(name: mode.systemImage)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(foregroundTint(for: mode))
                    .frame(width: 18, height: 18)
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: mode.title)
                        .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                    Text(verbatim: mode.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                Spacer(minLength: 6)

                if isSelected {
                    HugeIcon(name: "checkmark-circle-01")
                        .font(.system(size: 13.5))
                        .foregroundStyle(Color.accentColor)
                        .padding(.top, 2)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func foregroundTint(for mode: PiPermissionMode) -> Color {
        switch mode {
        case .plan: return .indigo
        case .default: return .orange
        case .acceptEdits: return .teal
        case .auto: return .green
        case .dontAsk: return .red
        case .bypass: return .secondary
        }
    }

    private func backgroundTint(for mode: PiPermissionMode, highlighted: Bool) -> Color {
        switch mode {
        case .plan: return Color.indigo.opacity(0.14)
        case .default: return Color.orange.opacity(0.12)
        case .acceptEdits: return Color.teal.opacity(0.12)
        case .auto: return Color.green.opacity(0.11)
        case .dontAsk: return Color.red.opacity(0.11)
        case .bypass: return highlighted ? AppTheme.sidebarRowHighlight : .clear
        }
    }

    private func borderTint(for mode: PiPermissionMode) -> Color {
        switch mode {
        case .plan: return Color.indigo.opacity(0.32)
        case .default: return Color.orange.opacity(0.30)
        case .acceptEdits: return Color.teal.opacity(0.28)
        case .auto: return Color.green.opacity(0.26)
        case .dontAsk: return Color.red.opacity(0.28)
        case .bypass: return .clear
        }
    }
}
