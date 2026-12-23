//
//  MobilePairingPopoverView.swift
//  PiCode
//
//  Quick macOS popover for multi-device sharing ("This Mac" local Auto-TLS
//  gateway + QR/URI pairing + authorized devices) and connecting to paired
//  remote computers ("Remote Hosts").
//

import AppKit
import PieCore
import SwiftUI

struct MobilePairingPopoverView: View {
    enum Tab: String, CaseIterable, Identifiable {
        case thisMac
        case remoteHosts

        var id: String { rawValue }
    }

    @Bindable var state: AppState
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    @State private var activeTab: Tab = .thisMac
    @State private var selectedRole: RemoteDeviceRole = .owner
    @State private var copiedURI = false
    @State private var approvalsPopoverHostID: String?

    private var isGatewayRunning: Bool {
        state.localDaemon.status?.remoteGateway != nil
    }

    private var externalHosts: [HostDescriptor] {
        state.externalRemoteHosts
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 12) {
            topBar

            Picker("", selection: $activeTab) {
                Text(L10n.string("This Mac")).tag(Tab.thisMac)
                Text(remoteHostsTabLabel).tag(Tab.remoteHosts)
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            if activeTab == .thisMac {
                thisMacContent
            } else {
                remoteHostsContent
            }

            Divider()

            footerBar
        }
        .padding(14)
        .frame(width: 348)
        .task {
            await state.localDaemon.refreshStatus(installation: state.installation)
            if state.localDaemon.status?.remoteGateway != nil,
               state.localDaemon.activePairReport == nil {
                await state.localDaemon.issuePairingCode(
                    installation: state.installation,
                    role: selectedRole
                )
            }
            if !externalHosts.isEmpty {
                await state.remoteCatalog.refreshAll(hosts: externalHosts, remoteHosts: state.remoteHosts)
            }
        }
    }

    private var remoteHostsTabLabel: String {
        let count = externalHosts.count
        if count > 0 {
            return L10n.string("Remote Hosts (\(count))")
        }
        return L10n.string("Remote Hosts")
    }

    // MARK: - Top Bar

    private var topBar: some View {
        HStack(spacing: 8) {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.secondary)

            Text(L10n.string("Devices & Remote"))
                .font(.headline)

            Spacer()

            if activeTab == .thisMac {
                if state.localDaemon.status?.running == true {
                    Button(L10n.string("Stop")) {
                        Task { await state.localDaemon.stopLocalDaemon(installation: state.installation) }
                    }
                    .controlSize(.small)
                    .disabled(state.localDaemon.isBusy)
                } else {
                    Button(state.localDaemon.isBusy ? L10n.string("Starting…") : L10n.string("Start")) {
                        Task {
                            await state.localDaemon.startLocalGateway(installation: state.installation)
                            if state.localDaemon.status?.remoteGateway != nil {
                                await state.localDaemon.issuePairingCode(
                                    installation: state.installation,
                                    role: selectedRole
                                )
                            }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(state.localDaemon.isBusy || state.installation == nil)
                }
            } else {
                Button {
                    dismiss()
                    state.openRemoteHostsSettings(section: .remoteHosts)
                } label: {
                    Label(L10n.string("Add Host"), systemImage: "plus")
                }
                .controlSize(.small)
            }
        }
    }

    // MARK: - Tab 1: This Mac Sharing

    @ViewBuilder
    private var thisMacContent: some View {
        gatewayStatusStrip

        if isGatewayRunning {
            qrPairingSection
        } else {
            stoppedGatewaySection
        }

        Divider()

        syncToggleSection

        let activeDevices = state.localDaemon.activeDevices
        if !activeDevices.isEmpty {
            Divider()
            devicesSection(activeDevices)
        }

        if let error = state.localDaemon.lastError {
            Text(error)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var gatewayStatusStrip: some View {
        HStack(spacing: 7) {
            Circle()
                .fill(isGatewayRunning ? Color.green : Color.secondary.opacity(0.45))
                .frame(width: 7, height: 7)

            if let gw = state.localDaemon.status?.remoteGateway {
                let primary = gw.routes.first ?? "\(gw.scheme)://\(gw.listenAddr)"
                Text(primary)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if gw.routes.count > 1 {
                    Text("+\(gw.routes.count - 1)")
                        .font(.system(size: 10, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                }
            } else {
                Text(L10n.string("Local Remote Gateway stopped"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 0)
        }
    }

    private var stoppedGatewaySection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.string("Start the local Auto-TLS gateway to pair Pie on iPhone, iPad, or another Mac over LAN / Tailscale."))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 10) {
                Toggle(L10n.string("Auto HTTPS"), isOn: Bindable(state.localDaemon).useAutoTLS)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                Spacer()
                HStack(spacing: 4) {
                    Text(L10n.string("Port:"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField(
                        "7432",
                        value: Bindable(state.localDaemon).preferredPort,
                        format: .number.grouping(.never)
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(size: 12.5, design: .monospaced))
                    .frame(width: 64)
                    .controlSize(.small)
                }
            }
        }
    }

    private var qrPairingSection: some View {
        VStack(spacing: 10) {
            if let report = state.localDaemon.activePairReport,
               let qrImage = state.localDaemon.activeQRImage {
                HStack(alignment: .top, spacing: 12) {
                    Image(nsImage: qrImage)
                        .interpolation(.none)
                        .resizable()
                        .frame(width: 130, height: 130)
                        .padding(6)
                        .background(.white, in: RoundedRectangle(cornerRadius: 8))

                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.string("Scan on iOS or copy URI for Mac"))
                            .font(.caption.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Text(report.code)
                            .font(.title2.monospaced().weight(.bold))
                            .textSelection(.enabled)
                        Picker("", selection: $selectedRole) {
                            Text(L10n.string("Owner")).tag(RemoteDeviceRole.owner)
                            Text(L10n.string("Approver")).tag(RemoteDeviceRole.approver)
                            Text(L10n.string("Observer")).tag(RemoteDeviceRole.observer)
                        }
                        .labelsHidden()
                        .controlSize(.small)
                        .onChange(of: selectedRole) { _, nextRole in
                            Task {
                                await state.localDaemon.issuePairingCode(
                                    installation: state.installation,
                                    role: nextRole
                                )
                            }
                        }

                        HStack(spacing: 6) {
                            Button(copiedURI ? L10n.string("Copied") : L10n.string("Copy URI")) {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(report.pairingUri, forType: .string)
                                copiedURI = true
                                Task {
                                    try? await Task.sleep(for: .seconds(1.5))
                                    copiedURI = false
                                }
                            }
                            .controlSize(.small)

                            Button {
                                Task {
                                    await state.localDaemon.issuePairingCode(
                                        installation: state.installation,
                                        role: selectedRole
                                    )
                                }
                            } label: {
                                Image(systemName: "arrow.trianglehead.2.clockwise")
                            }
                            .controlSize(.small)
                            .help(L10n.string("Generate a new pairing code"))
                        }
                    }
                }
            } else {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(L10n.string("Generating pairing QR…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    Spacer()
                }
            }
        }
    }

    private var syncToggleSection: some View {
        Toggle(isOn: Binding(
            get: { state.preferences.syncNewSessionsViaLocalDaemon },
            set: { enabled in
                state.preferences.syncNewSessionsViaLocalDaemon = enabled
                state.preferences.persist()
                if enabled {
                    Task {
                        _ = await state.ensureLocalDaemonAttachedForSync()
                    }
                }
            }
        )) {
            VStack(alignment: .leading, spacing: 2) {
                Text(L10n.string("Sync New Sessions Across Devices"))
                    .font(.callout.weight(.medium))
                Text(L10n.string("Host new macOS Pi chats in local pi-daemon for live iPhone, iPad, and remote Mac handoff."))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .toggleStyle(.switch)
        .controlSize(.small)
    }

    private func devicesSection(_ devices: [RemoteDeviceRecord]) -> some View {
        let localDeviceId = state.localManagedDaemonHost?.deviceId
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(L10n.string("Paired Devices (\(devices.count))"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                if devices.count > 4 {
                    Button(L10n.string("View all…")) {
                        dismiss()
                        state.openRemoteHostsSettings(section: .thisMac)
                    }
                    .buttonStyle(.plain)
                    .font(.caption2)
                    .foregroundStyle(Color.accentColor)
                }
            }

            ForEach(devices.prefix(4)) { device in
                HStack(spacing: 6) {
                    Image(systemName: RemoteUIStyle.platformSymbol(device.platform))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 14)

                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) {
                            Text(device.deviceName)
                                .font(.caption.weight(.medium))
                                .lineLimit(1)
                            Text("#\(device.shortId)")
                                .font(.system(size: 10, design: .monospaced))
                                .foregroundStyle(.tertiary)
                            if device.deviceId == localDeviceId {
                                Text(L10n.string("This Mac"))
                                    .font(.system(size: 9.5, weight: .medium))
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 4)
                                    .padding(.vertical, 0.5)
                                    .background(Color.blue.opacity(0.12), in: Capsule())
                            }
                        }

                        HStack(spacing: 4) {
                            Text(RemoteUIStyle.roleLabel(device.role))
                            if let seen = RemoteUIStyle.relativeDateString(device.lastUsedDate ?? device.createdDate) {
                                Text("·")
                                Text(seen)
                            }
                        }
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                    }

                    Spacer(minLength: 4)

                    Button(L10n.string("Revoke")) {
                        Task {
                            await state.localDaemon.revokeDevice(
                                id: device.deviceId,
                                installation: state.installation
                            )
                        }
                    }
                    .controlSize(.mini)
                }
            }
        }
    }

    // MARK: - Tab 2: Remote Hosts

    @ViewBuilder
    private var remoteHostsContent: some View {
        if externalHosts.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "desktopcomputer")
                        .font(.system(size: 20))
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(L10n.string("No remote computers paired"))
                            .font(.callout.weight(.semibold))
                        Text(L10n.string("Connect to another Mac or Linux server running pi-daemon to browse workspaces and continue sessions from here."))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                Button(L10n.string("Pair Another Computer…")) {
                    dismiss()
                    state.openRemoteHostsSettings(section: .remoteHosts)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
            }
            .padding(.vertical, 6)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(externalHosts) { host in
                        remoteHostRow(host)
                    }
                }
            }
            .frame(maxHeight: 280)
        }
    }

    private func remoteHostRow(_ host: HostDescriptor) -> some View {
        let diag = state.remoteHosts.diagnosis(for: host.id)
        let sessions = state.remoteCatalog.sessions(for: host.id)
        let approvals = state.remoteCatalog.approvals(for: host.id)
        let error = state.remoteCatalog.error(for: host.id)

        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 7) {
                Circle()
                    .fill(RemoteUIStyle.statusColor(for: diag))
                    .frame(width: 7, height: 7)

                Image(systemName: RemoteUIStyle.hostSymbol(os: host.os))
                    .font(.caption)
                    .foregroundStyle(.secondary)

                VStack(alignment: .leading, spacing: 1) {
                    Text(host.displayName)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                    Text("\(host.hostname) · \(RemoteUIStyle.statusLabel(for: diag))")
                        .font(.system(size: 10.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if !approvals.isEmpty {
                    Button {
                        approvalsPopoverHostID = host.id
                    } label: {
                        Text("\(approvals.count)")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1.5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .pointerStyle(.link)
                    .help(L10n.string("\(approvals.count) pending approval(s)"))
                    .popover(
                        isPresented: Binding(
                            get: { approvalsPopoverHostID == host.id },
                            set: { if !$0 && approvalsPopoverHostID == host.id { approvalsPopoverHostID = nil } }
                        ),
                        arrowEdge: .trailing
                    ) {
                        RemoteApprovalsPopoverView(state: state, host: host)
                    }
                }

                if state.remoteCatalog.isLoading(host.id) {
                    ProgressView().controlSize(.mini)
                } else {
                    Button {
                        Task {
                            await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                        }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .help(L10n.string("Refresh host"))
                }
            }

            if let error {
                HStack(spacing: 6) {
                    Text(error)
                        .font(.caption2)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                    Spacer()
                    Button(L10n.string("Reconnect")) {
                        Task {
                            if let sup = state.remoteHosts.supervisor(for: host.id) {
                                await sup.start()
                                await sup.retryNow()
                            }
                            await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                        }
                    }
                    .controlSize(.mini)
                }
            } else if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(sessions.prefix(3)) { session in
                        Button {
                            dismiss()
                            Task {
                                await state.openRemoteSession(
                                    host: host,
                                    sessionID: session.sessionId,
                                    cwd: session.cwd
                                )
                            }
                        } label: {
                            HStack(spacing: 6) {
                                Circle()
                                    .fill(session.isRunning ? Color.green : Color.secondary.opacity(0.35))
                                    .frame(width: 5, height: 5)
                                Text(session.resolvedTitle ?? session.projectDisplayName)
                                    .font(.caption)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Spacer(minLength: 4)
                                Text(session.projectDisplayName)
                                    .font(.caption2)
                                    .foregroundStyle(.tertiary)
                                    .lineLimit(1)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 3.5)
                            .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            } else {
                Text(L10n.string("No active sessions on this host yet."))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(9)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
    }

    // MARK: - Footer Bar

    private var footerBar: some View {
        HStack {
            Button {
                dismiss()
                state.openRemoteHostsSettings(
                    section: activeTab == .thisMac ? .thisMac : .remoteHosts
                )
            } label: {
                Label(L10n.string("Manage Devices & Hosts…"), systemImage: "gearshape")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)

            Spacer()

            Button {
                Task {
                    if activeTab == .thisMac {
                        await state.localDaemon.refreshStatus(installation: state.installation)
                    } else {
                        await state.remoteCatalog.refreshAll(hosts: externalHosts, remoteHosts: state.remoteHosts)
                    }
                }
            } label: {
                Image(systemName: "arrow.clockwise")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L10n.string("Refresh"))
        }
    }
}
