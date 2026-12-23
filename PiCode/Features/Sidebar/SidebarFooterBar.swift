//
//  SidebarFooterBar.swift
//  PiCode
//
//  Compact sidebar bottom bar hosting app-level destinations:
//  Settings and the self-updater indicator.
//

import SwiftUI

struct SidebarFooterBar: View {
    @Bindable var state: AppState
    var onOpenSettings: () -> Void

    @Environment(\.locale) private var locale
    @State private var isSettingsHovering = false
    @State private var isMobileHovering = false
    @State private var isMobilePopoverPresented = false

    private static let buttonSize: CGFloat = 28
    private static let iconSize: CGFloat = 15

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let isGatewayLive = state.localDaemon.status?.remoteGateway != nil
        let externalHosts = state.externalRemoteHosts
        let liveRemoteCount = externalHosts.filter {
            if case .live = state.remoteHosts.diagnosis(for: $0.id) { return true }
            return false
        }.count
        let connectingRemoteCount = externalHosts.filter {
            switch state.remoteHosts.diagnosis(for: $0.id) {
            case .connecting, .probing, .reconnecting: return true
            default: return false
            }
        }.count
        let indicatorColor: Color? = {
            if isGatewayLive || liveRemoteCount > 0 { return .green }
            if connectingRemoteCount > 0 { return .orange }
            return nil
        }()

        HStack(spacing: 4) {
            footerButton(
                systemImage: "settings-02",
                help: state.isUpdatingAnything ? "Settings — updating…" : "Settings (⌘,)",
                isLoading: state.isUpdatingAnything,
                isHovering: $isSettingsHovering,
                action: onOpenSettings
            )

            Button {
                isMobilePopoverPresented.toggle()
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: "laptopcomputer.and.iphone")
                        .font(.system(size: 13.5, weight: .medium))
                        .foregroundStyle(isMobileHovering || isMobilePopoverPresented ? Color.primary : Color.secondary)
                        .frame(width: Self.buttonSize, height: Self.buttonSize)
                        .background(
                            RoundedRectangle(cornerRadius: 7, style: .continuous)
                                .fill((isMobileHovering || isMobilePopoverPresented) ? AppTheme.sidebarRowHighlight : .clear)
                        )
                    if let indicatorColor {
                        Circle()
                            .fill(indicatorColor)
                            .frame(width: 6, height: 6)
                            .offset(x: -2.5, y: 4)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { isMobileHovering = $0 }
            .pointerStyle(.link)
            .help(devicesTooltip(
                isGatewayLive: isGatewayLive,
                liveRemoteCount: liveRemoteCount,
                totalRemoteCount: externalHosts.count
            ))
            .accessibilityLabel(L10n.string("Devices & Remote"))
            .popover(isPresented: $isMobilePopoverPresented, arrowEdge: .top) {
                MobilePairingPopoverView(state: state)
            }

            UpdateButton(updater: state.updater)

            Spacer(minLength: 0)
        }
        .padding(.horizontal, SidebarStyle.sidebarMargin)
        .padding(.vertical, 6)
        .frame(maxWidth: .infinity)
        .task {
            await state.localDaemon.refreshStatus(installation: state.installation)
        }
    }

    private func devicesTooltip(
        isGatewayLive: Bool,
        liveRemoteCount: Int,
        totalRemoteCount: Int
    ) -> String {
        if isGatewayLive && totalRemoteCount > 0 {
            return L10n.string("Devices & Remote — Gateway live · \(liveRemoteCount)/\(totalRemoteCount) remote online")
        }
        if isGatewayLive {
            return L10n.string("Devices & Remote — This Mac gateway live")
        }
        if totalRemoteCount > 0 {
            return L10n.string("Devices & Remote — \(liveRemoteCount)/\(totalRemoteCount) remote online")
        }
        return L10n.string("Devices & Remote — Share this Mac or connect to remote computers")
    }

    private func footerButton(
        systemImage: String,
        help: LocalizedStringKey,
        isLoading: Bool = false,
        isHovering: Binding<Bool>,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Group {
                if isLoading {
                    ProgressView().controlSize(.small)
                } else {
                    HugeIcon(name: systemImage, size: Self.iconSize)
                }
            }
            .foregroundStyle(isHovering.wrappedValue ? Color.primary : Color.secondary)
            .frame(width: Self.buttonSize, height: Self.buttonSize)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isHovering.wrappedValue ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering.wrappedValue = $0 }
        .pointerStyle(.link)
        .help(help)
        .accessibilityLabel(help)
    }
}

/// Shown beside Settings in the sidebar footer when a newer PiCode release exists:
/// a compact blue circle with download progress or install glyph.
struct UpdateButton: View {
    var updater: AppUpdater

    private static let buttonSize: CGFloat = 26
    private static let iconSize: CGFloat = 14

    var body: some View {
        if let release = updater.release {
            Button(action: updater.install) {
                ZStack {
                    Circle().fill(Color.blue)
                    switch updater.state {
                    case .downloading(_, let progress):
                        Circle()
                            .trim(from: 0, to: max(progress, 0.03))
                            .stroke(Color.white, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                            .frame(width: 15, height: 15)
                    case .installing:
                        ProgressView().controlSize(.mini).colorScheme(.dark)
                    default:
                        HugeIcon(name: "arrow-down-01", size: Self.iconSize)
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: Self.buttonSize, height: Self.buttonSize)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .disabled(updater.isBusy)
            .pointerStyle(updater.isBusy ? .default : .link)
            .help(helpText(release))
            .accessibilityLabel("Update to \(release.version)")
        }
    }

    private func helpText(_ release: AppUpdater.Release) -> String {
        switch updater.state {
        case .downloading(_, let p): L10n.string("Downloading \(release.version)… \(Int(p * 100))%")
        case .installing: L10n.string("Installing \(release.version)…")
        case .failed(_, let message): L10n.string("Update failed: \(message). Click to retry.")
        default: L10n.string("Update to \(release.version) — click to install and restart")
        }
    }
}
