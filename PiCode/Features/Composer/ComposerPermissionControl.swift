//
//  ComposerPermissionControl.swift
//  PiCode
//
//  Risk-calibrated permission / Plan Mode pill in the composer control row and
//  its macOS 27 Liquid Glass popover ordered strictly from read-only / locked
//  down to unprompted local bypass. Hidden automatically when connected to an
//  older `pi` binary that does not advertise `capabilities.permissions`.
//

import SwiftUI

struct ComposerPermissionControl: View {
    @Bindable var controller: PiSessionController
    var onOpenPermissionsSettings: (() -> Void)? = nil

    @State private var isShowingPopover = false
    @State private var isHovered = false
    @Environment(\.locale) private var locale
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    /// Popover display order: safest / read-only at top, escalating cleanly to
    /// highest autonomy / operational risk at the bottom.
    static let popoverRiskOrder: [PiPermissionMode] = [
        .plan,
        .dontAsk,
        .default,
        .acceptEdits,
        .auto,
        .bypass
    ]

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
        if controller.supportsPermissions {
            let mode = controller.permissionMode
            let isActive = isHovered || isShowingPopover
            let tint = Self.riskTint(for: mode)
            let pendingCount = controller.pendingPermissionRequests.count

            Button {
                isShowingPopover.toggle()
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: mode.systemImage, size: 13.5)
                        .foregroundStyle(tint)
                    if pendingCount > 0 {
                        Text("\(pendingCount)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.orange))
                    }
                }
                .padding(.horizontal, pendingCount > 0 ? 7 : 0)
                .frame(minWidth: 28)
                .frame(height: 28)
                .background(
                    Capsule()
                        .fill(Self.pillBackground(for: mode, active: isActive))
                )
                .overlay(
                    Capsule()
                        .strokeBorder(
                            Self.pillBorderStyle(for: mode, active: isActive, isPresented: isShowingPopover),
                            lineWidth: isShowingPopover ? 0.9 : 0.6
                        )
                )
                .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .onHover { isHovered = $0 }
            .pointerStyle(.link)
            .animation(.easeOut(duration: 0.14), value: isActive)
            .animation(.easeOut(duration: 0.16), value: isShowingPopover)
            .help(L10n.string("Permission mode: \(mode.title) (⇧⌘A)"))
            .accessibilityLabel(L10n.string("Permission mode: \(mode.title) (⇧⌘A)"))
            .popover(isPresented: $isShowingPopover, arrowEdge: .bottom) {
                ComposerPermissionPopover(
                    controller: controller,
                    onSelectMode: { mode in
                        isShowingPopover = false
                        Task { await controller.setPermissionMode(mode) }
                    },
                    onOpenPermissionsSettings: onOpenPermissionsSettings.map { action in
                        {
                            isShowingPopover = false
                            action()
                        }
                    }
                )
            }
        }
    }

    // MARK: - Risk Spectrum Mapping

    /// Operational risk scale from 0 (read-only / fail-closed) to 4 (unprompted local bypass).
    static func riskLevel(for mode: PiPermissionMode) -> Int {
        switch mode {
        case .plan: return 0
        case .dontAsk: return 0
        case .default: return 1
        case .acceptEdits: return 2
        case .auto: return 3
        case .bypass: return 4
        }
    }

    static func riskTint(for mode: PiPermissionMode) -> Color {
        switch mode {
        case .plan: return AppTheme.composerPermissionPlanTint
        case .dontAsk: return AppTheme.composerPermissionDontAskTint
        case .default: return AppTheme.composerPermissionAskTint
        case .acceptEdits: return AppTheme.composerPermissionAcceptEditsTint
        case .auto: return AppTheme.composerPermissionAutoTint
        case .bypass: return AppTheme.composerPermissionBypassTint
        }
    }

    private static func pillBackground(for mode: PiPermissionMode, active: Bool) -> Color {
        let tint = riskTint(for: mode)
        switch mode {
        case .bypass:
            return tint.opacity(active ? 0.15 : 0.085)
        case .auto:
            return tint.opacity(active ? 0.15 : 0.085)
        case .plan, .dontAsk, .default, .acceptEdits:
            return tint.opacity(active ? 0.15 : 0.08)
        }
    }

    private static func pillBorderStyle(for mode: PiPermissionMode, active: Bool, isPresented: Bool) -> AnyShapeStyle {
        let tint = riskTint(for: mode)
        let topAlpha: Double = isPresented ? 0.44 : (active ? 0.30 : (mode == .bypass ? 0.22 : 0.17))
        let bottomAlpha: Double = isPresented ? 0.32 : (active ? 0.22 : (mode == .bypass ? 0.15 : 0.12))
        return AnyShapeStyle(
            LinearGradient(
                colors: [tint.opacity(topAlpha), tint.opacity(bottomAlpha)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

struct ComposerPermissionPopover: View {
    @Bindable var controller: PiSessionController
    var onSelectMode: (PiPermissionMode) -> Void
    var onOpenPermissionsSettings: (() -> Void)? = nil

    @State private var isTrustExpanded = false
    @Environment(\.locale) private var locale
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
        let activeTint = ComposerPermissionControl.riskTint(for: controller.permissionMode)

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                HugeIcon(name: "shield-01", size: 13)
                    .foregroundStyle(activeTint)
                    .frame(width: 24, height: 24)
                    .background(Circle().fill(activeTint.opacity(0.13)))

                Text("Permission Mode")
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 8)

                Text(verbatim: "⇧⌘A")
                    .font(.system(size: 11, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2.5)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(AppTheme.popoverControlFill)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(AppTheme.popoverCardStroke, lineWidth: 0.5)
                    )
            }

            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(ComposerPermissionControl.popoverRiskOrder.enumerated()), id: \.element.id) { index, mode in
                    if index > 0 {
                        Rectangle()
                            .fill(AppTheme.popoverDivider)
                            .frame(height: 0.5)
                            .padding(.leading, 46)
                            .padding(.trailing, 10)
                    }
                    PermissionModeOptionRow(
                        mode: mode,
                        tint: ComposerPermissionControl.riskTint(for: mode),
                        riskLevel: ComposerPermissionControl.riskLevel(for: mode),
                        isSelected: controller.permissionMode == mode,
                        onSelect: { onSelectMode(mode) }
                    )
                }
            }
            .padding(4)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(AppTheme.popoverCardFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(AppTheme.popoverCardStroke, lineWidth: 0.5)
            )

            projectTrustCard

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
                        onOpenPermissionsSettings()
                    }
                    .buttonStyle(.settingsPill)
                }
            }
            .padding(.horizontal, 2)
        }
        .padding(14)
        .frame(width: 364)
        .animation(.easeOut(duration: 0.18), value: isTrustExpanded)
    }

    private var trustStatusSymbol: String {
        switch controller.trustState {
        case .trusted, .notRequired: return "checkmark.shield"
        case .asked, .untrusted: return "exclamationmark.shield"
        case .unknown: return "shield"
        }
    }

    private var trustStatusTint: Color {
        switch controller.trustState {
        case .trusted, .notRequired: return AppTheme.composerTrustTint
        case .asked, .untrusted: return AppTheme.composerPermissionAutoTint
        case .unknown: return .secondary
        }
    }

    private var trustStatusLabel: String {
        switch controller.trustState {
        case .trusted, .notRequired, .unknown: return L10n.string("Full access")
        case .asked: return L10n.string("Trust project?")
        case .untrusted: return L10n.string("Not trusted")
        }
    }

    private var projectTrustCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button {
                isTrustExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: trustStatusSymbol)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(trustStatusTint)
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(trustStatusTint.opacity(0.13)))

                    Text("Project access")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 6)

                    Text(verbatim: trustStatusLabel)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(trustStatusTint)

                    HugeIcon(name: "arrow-down-01", size: 9.5)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isTrustExpanded ? 180 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)

            if isTrustExpanded {
                Text("Pi runs as you — the current macOS user — so it can read and write the files your account can, and run shell commands with your permissions. Trusting a project does not change any of that: it only decides whether Pi loads that project's own settings, extensions, skills, prompts, themes, and system prompts.")
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(spacing: 6) {
                    Button("Trust & Remember") {
                        isTrustExpanded = false
                        controller.setTrust(true, remember: true)
                    }
                    .buttonStyle(.settingsPillProminent)
                    .controlSize(.small)

                    Button("This Session") {
                        isTrustExpanded = false
                        controller.setTrust(true, remember: false)
                    }
                    .buttonStyle(.settingsPill)
                    .controlSize(.small)

                    Button("Don't Trust") {
                        isTrustExpanded = false
                        controller.setTrust(false, remember: false)
                    }
                    .buttonStyle(.settingsPill)
                    .controlSize(.small)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .fill(AppTheme.popoverCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 11, style: .continuous)
                .strokeBorder(AppTheme.popoverCardStroke, lineWidth: 0.5)
        )
    }
}

private struct PermissionModeOptionRow: View {
    var mode: PiPermissionMode
    var tint: Color
    var riskLevel: Int
    var isSelected: Bool
    var onSelect: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            HStack(alignment: .top, spacing: 10) {
                HugeIcon(name: mode.systemImage, size: 13.5)
                    .foregroundStyle(tint)
                    .frame(width: 28, height: 28)
                    .background(
                        Circle()
                            .fill(tint.opacity(isSelected ? 0.18 : (isHovered ? 0.15 : 0.11)))
                    )
                    .overlay(
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: [tint.opacity(isSelected ? 0.36 : 0.20), tint.opacity(0.08)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.5
                            )
                    )
                    .padding(.top, 1)

                VStack(alignment: .leading, spacing: 2.5) {
                    HStack(spacing: 7) {
                        Text(verbatim: mode.title)
                            .font(.system(size: 13, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        PermissionRiskMeter(level: riskLevel, tint: tint)

                        Spacer(minLength: 4)

                        if isSelected {
                            Image(systemName: "checkmark.circle.fill")
                                .font(.system(size: 13.5, weight: .semibold))
                                .foregroundStyle(tint)
                        }
                    }

                    Text(verbatim: mode.summary)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineSpacing(1.5)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 7.5)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(
                        isSelected
                            ? tint.opacity(isHovered ? 0.14 : 0.10)
                            : (isHovered ? AppTheme.popoverRowHover : .clear)
                    )
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

/// Four-pip operational risk gauge visualizing a mode's write/execution autonomy
/// from 0 (strictly read-only / fail-closed) up to 4 (unprompted local bypass).
private struct PermissionRiskMeter: View {
    var level: Int
    var tint: Color

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<4, id: \.self) { index in
                let isLit = index < level
                Capsule()
                    .fill(isLit ? tint.opacity(0.88) : tint.opacity(0.18))
                    .frame(width: 6.5, height: 3)
            }
        }
        .accessibilityHidden(true)
    }
}
