//
//  TrustViews.swift
//  PiCode
//
//  Project trust UI. PiCode shows exactly what Pi will and will not load, and
//  writes decisions only through Pi's own trust store (`~/.pi/agent/trust.json`),
//  which is also what Pi's `/trust` command writes.
//

import SwiftUI

struct ProjectTrustPrompt: View {
    @Bindable var controller: PiSessionController

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("This project can change how Pi behaves", huge: "shield-01")
                .font(Typography.noticeSemibold)

            Text("\(controller.projectPath.abbreviatingHomeDirectory) contains project resources Pi can load: settings, extensions, skills, prompts, themes, or system prompts. Pi will not load them unless you trust this project.")
                .font(Typography.notice)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                Button("Trust & Remember") {
                    controller.setTrust(true, remember: true)
                }
                .buttonStyle(.settingsPillProminent)

                Button("Trust for This Session") {
                    controller.setTrust(true, remember: false)
                }
                .buttonStyle(.settingsPill)

                Button("Don't Trust") {
                    controller.setTrust(false, remember: false)
                }
                .buttonStyle(.settingsPill)

                Spacer(minLength: 0)

                Button("Trust Parent Folder Instead") {
                    controller.trustParentFolder()
                }
                .buttonStyle(.settingsPill)
                .help("Writes a trust decision for the parent directory, which Pi applies to this project by nearest-ancestor lookup.")
            }
        }
        // Drawn in the composer's tray, which supplies the fill and the shape.
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }
}

struct UntrustedProjectNotice: View {
    @Bindable var controller: PiSessionController

    var body: some View {
        HStack(spacing: 8) {
            HugeIcon(name: "lock")
                .foregroundStyle(.secondary)
            Text("Project resources are not trusted, so Pi is running without them.")
                .font(Typography.notice)
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button("Trust…") {
                controller.setTrust(true, remember: true)
            }
        }
        // Drawn in the composer's tray, which supplies the fill and the shape.
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }
}

/// The composer's access control: one icon beside the paperclip that says what
/// Pi is allowed to load, and a popover that explains the part people get wrong
/// — Pi always runs with the user's own permissions, so this decision is about
/// *project resources*, not about sandboxing the agent.
struct ComposerAccessControl: View {
    @Bindable var controller: PiSessionController
    @State private var isShowingPopover = false
    @State private var isHovered = false
    @Environment(\.locale) private var locale
    @Environment(\.composerLayoutTier) private var layoutTier

    var body: some View {
        let _ = locale
        let isCompact = layoutTier != .regular
        let isActive = isHovered || isShowingPopover

        return Button {
            isShowingPopover = true
        } label: {
            HStack(spacing: 4.5) {
                Image(systemName: controlSFSymbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(controlIconForeground(active: isActive))
                if !isCompact {
                    Text(accessLabel)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(controlTextForeground(active: isActive))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, isCompact ? 0 : 9)
            .frame(minWidth: isCompact ? 28 : nil)
            .frame(height: 28)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                fallbackFill: pillBackground(active: isActive),
                fallbackStroke: hasWarningOrError
                    ? tint.opacity(0.40)
                    : (isActive ? AppTheme.composerControlHoverStroke : AppTheme.composerControlStroke)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: isActive)
        .help("Access: \(shortLabel)")
        .popover(isPresented: $isShowingPopover, arrowEdge: .bottom) { popover }
    }

    private var popover: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(verbatim: title, huge: symbol)
                .font(.callout.weight(.semibold))
                .foregroundStyle(tint)

            Text("Pi runs as you — the current macOS user — so it can read and write the files your account can, and run shell commands with your permissions. Trusting a project does not change any of that: it only decides whether Pi loads that project's own settings, extensions, skills, prompts, themes, and system prompts.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 340, alignment: .leading)

            if let detail = stateDetail {
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 340, alignment: .leading)
            }

            HStack(spacing: 8) {
                Button("Trust & Remember") { decide(true, remember: true) }
                    .buttonStyle(.settingsPillProminent)
                Button("This Session") { decide(true, remember: false) }
                    .buttonStyle(.settingsPill)
                Button("Don't Trust") { decide(false, remember: false) }
                    .buttonStyle(.settingsPill)
            }

            Text("Changing this restarts Pi for this session. Decisions are written to Pi's own trust store, the same file `/trust` writes.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 340, alignment: .leading)
        }
        .padding(14)
    }

    private func decide(_ trusted: Bool, remember: Bool) {
        isShowingPopover = false
        controller.setTrust(trusted, remember: remember)
    }

    private var title: String {
        switch controller.trustState {
        case .trusted: return L10n.string("This project is trusted")
        case .notRequired: return L10n.string("This project has nothing to load")
        case .asked: return L10n.string("Waiting for your decision")
        case .untrusted: return L10n.string("This project is not trusted")
        case .unknown: return L10n.string("Trust state unknown")
        }
    }

    /// What the composer says about access. Pi always runs with the user's
    /// own permissions, so a trusted project is plainly "Full access"; the other
    /// states name what is still pending.
    private var accessLabel: String {
        switch controller.trustState {
        case .trusted, .notRequired, .unknown: return L10n.string("Full access")
        case .asked: return L10n.string("Trust project?")
        case .untrusted: return L10n.string("Not trusted")
        }
    }

    private var shortLabel: String {
        switch controller.trustState {
        case .trusted: return L10n.string("trusted")
        case .notRequired: return L10n.string("no project resources")
        case .asked: return L10n.string("waiting for you")
        case .untrusted: return L10n.string("not trusted")
        case .unknown: return L10n.string("unknown")
        }
    }

    private var symbol: String {
        switch controller.trustState {
        case .trusted: return "lock-open"
        case .notRequired: return "lock"
        case .asked: return "lock-key"
        case .untrusted: return "lock"
        case .unknown: return "lock"
        }
    }

    private var hasProblem: Bool {
        controller.connection.isProblem
    }

    private var hasWarning: Bool {
        if controller.trustState == .asked || controller.trustState == .untrusted {
            return true
        }
        if case .retrying = controller.runtime {
            return true
        }
        return false
    }

    private var hasWarningOrError: Bool {
        hasProblem || hasWarning
    }

    private var controlSFSymbol: String {
        if hasProblem {
            return "exclamationmark.triangle"
        }
        if hasWarning {
            return "exclamationmark.shield"
        }
        switch controller.trustState {
        case .trusted, .notRequired: return "checkmark.shield"
        case .unknown: return "shield"
        case .asked, .untrusted: return "exclamationmark.shield"
        }
    }

    private func controlIconForeground(active: Bool) -> Color {
        if hasProblem { return .red }
        if hasWarning { return .orange }
        if controller.trustState == .trusted || controller.trustState == .notRequired {
            return AppTheme.composerTrustTint
        }
        return active ? AppTheme.composerControlText : AppTheme.composerControlIcon
    }

    private func controlTextForeground(active: Bool) -> Color {
        if hasProblem { return .red }
        if hasWarning { return .orange }
        return active ? AppTheme.composerControlText : AppTheme.composerControlTextSecondary
    }

    private func pillBackground(active: Bool) -> Color {
        if hasProblem {
            return AppTheme.composerPermissionBypassTint.opacity(active ? 0.17 : 0.10)
        }
        if hasWarning {
            return AppTheme.composerPermissionAutoTint.opacity(active ? 0.17 : 0.10)
        }
        return active ? AppTheme.composerGhostHoverFill : .clear
    }

    private func pillBorderStyle(active: Bool) -> AnyShapeStyle {
        if hasProblem {
            let tint = AppTheme.composerPermissionBypassTint
            return AnyShapeStyle(
                LinearGradient(
                    colors: [tint.opacity(active ? 0.42 : 0.28), tint.opacity(active ? 0.28 : 0.18)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        if hasWarning {
            let tint = AppTheme.composerPermissionAutoTint
            return AnyShapeStyle(
                LinearGradient(
                    colors: [tint.opacity(active ? 0.42 : 0.28), tint.opacity(active ? 0.28 : 0.18)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        return AnyShapeStyle(Color.clear)
    }

    private var tint: Color {
        switch controller.trustState {
        case .trusted: return .green
        case .asked, .untrusted: return .orange
        case .notRequired, .unknown: return .secondary
        }
    }

    private var stateDetail: String? {
        switch controller.trustState {
        case .trusted, .notRequired, .unknown:
            return nil
        case .asked:
            return L10n.string("PiCode asked Pi for the resources this project declares and has not had an answer yet.")
        case .untrusted:
            return L10n.string("Pi is running with `--no-approve`, so this project's resources are ignored.")
        }
    }
}
