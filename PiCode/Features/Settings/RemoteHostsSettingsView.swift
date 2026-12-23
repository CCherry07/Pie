//
//  RemoteHostsSettingsView.swift
//  PiCode
//
//  Native Pie Settings console split into two clear responsibilities:
//  1. "This Mac & Devices" (Sharing & Access) — local Auto-TLS pi-daemon gateway,
//     reachable routes, QR/URI pairing, and authorized client devices.
//  2. "Remote Hosts" (Environments) — paired Macs/Linux servers, inline rename,
//     workspaces/sessions launcher, Bonjour LAN discovery, and pairing form.
//

import AppKit
import PieCore
import SwiftUI

struct RemoteHostsSettingsView: View {
    enum PairInputMode: String, CaseIterable, Identifiable {
        case uri
        case manual

        var id: String { rawValue }

        var label: String {
            switch self {
            case .uri: return L10n.string("Pairing URI")
            case .manual: return L10n.string("URL & 6-Digit Code")
            }
        }
    }

    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    @State private var pairMode: PairInputMode = .uri
    @State private var pairingURIInput = ""
    @State private var manualURLInput = ""
    @State private var manualCodeInput = ""
    @State private var displayNameInput = ""
    @State private var manualCertPin: String?
    @State private var isPairing = false
    @State private var pairError: String?

    @State private var lanBrowser = RemoteBonjourBrowser()
    @State private var selectedPairRole: RemoteDeviceRole = .owner
    @State private var copiedURI = false
    @State private var copiedCLIHint = false
    @State private var copiedRoute: String?
    @State private var isQRCardVisible = true
    @State private var isConfirmingRevokeOthers = false

    @State private var renamingHostID: String?
    @State private var renameDraft = ""
    @State private var approvalsPopoverHostID: String?

    private var localDaemon: LocalDaemonBridge { state.localDaemon }

    private var isLocalGatewayRunning: Bool {
        localDaemon.status?.remoteGateway != nil
    }

    private var activeDevices: [RemoteDeviceRecord] {
        localDaemon.activeDevices
    }

    private var localAttachedDeviceID: String? {
        state.localManagedDaemonHost?.deviceId
    }

    private var revocableOtherDeviceIDs: [String] {
        activeDevices
            .filter { $0.deviceId != localAttachedDeviceID }
            .map(\.deviceId)
    }

    private var orderedPairedHosts: [HostDescriptor] {
        let external = state.externalRemoteHosts
        if let local = state.localManagedDaemonHost {
            return external + [local]
        }
        return state.remoteHosts.hosts
    }

    private static let remoteCLISetupCommand =
        "pi daemon start --direct --remote-addr 0.0.0.0:7432 --remote-tls-auto && pi daemon pair --device"

    var body: some View {
        let _ = locale

        SettingsPage {
            sectionSwitcherHeader

            if state.settingsRemoteSection == .thisMac {
                localGatewaySection
                if isLocalGatewayRunning {
                    pairDeviceSection
                }
                authorizedDevicesSection
            } else {
                pairedHostsSection
                addRemoteHostSection
            }
        }
        .task {
            lanBrowser.start()
            await localDaemon.refreshStatus(installation: state.installation)
            if !state.remoteHosts.hosts.isEmpty {
                await state.remoteCatalog.refreshAll(
                    hosts: state.remoteHosts.hosts,
                    remoteHosts: state.remoteHosts
                )
            }
        }
        .onDisappear {
            lanBrowser.stop()
        }
        .alert(
            L10n.string("Revoke Other Paired Devices?"),
            isPresented: $isConfirmingRevokeOthers
        ) {
            Button(L10n.string("Cancel"), role: .cancel) {}
            Button(L10n.string("Revoke All Others"), role: .destructive) {
                let ids = revocableOtherDeviceIDs
                Task {
                    await localDaemon.revokeDevices(ids: ids, installation: state.installation)
                }
            }
        } message: {
            Text(L10n.string("This disconnects \(revocableOtherDeviceIDs.count) paired client device(s) immediately. They will need to scan a new QR code or pairing URI to reconnect."))
        }
    }

    // MARK: - Top Role Switcher

    private var sectionSwitcherHeader: some View {
        HStack(spacing: 12) {
            SettingsGlassSegmentedControl(
                selection: Bindable(state).settingsRemoteSection,
                options: RemoteSettingsSection.allCases,
                label: { sectionTitle($0) }
            )

            Spacer(minLength: 0)

            HStack(spacing: 8) {
                if isLocalGatewayRunning {
                    statusPill(
                        label: L10n.string("Gateway Online · \(activeDevices.count)"),
                        color: .green
                    )
                }
                if !state.externalRemoteHosts.isEmpty {
                    let liveCount = state.externalRemoteHosts.filter {
                        if case .live = state.remoteHosts.diagnosis(for: $0.id) { return true }
                        return false
                    }.count
                    statusPill(
                        label: L10n.string("\(liveCount)/\(state.externalRemoteHosts.count) Remote Live"),
                        color: liveCount > 0 ? .blue : .secondary
                    )
                }
            }
        }
    }

    private func sectionTitle(_ section: RemoteSettingsSection) -> String {
        switch section {
        case .thisMac:
            return activeDevices.isEmpty
                ? L10n.string("This Mac & Devices")
                : L10n.string("This Mac & Devices (\(activeDevices.count))")
        case .remoteHosts:
            let count = state.externalRemoteHosts.count
            return count == 0
                ? L10n.string("Remote Hosts")
                : L10n.string("Remote Hosts (\(count))")
        }
    }

    // MARK: - Tab 1: This Mac & Authorized Devices

    private var localGatewaySection: some View {
        SettingsSection(
            "This Mac Sharing",
            caption: "Run an encrypted Auto-TLS gateway on this Mac so Pie on iPhone, iPad, or another computer can securely access and continue sessions."
        ) {
            SettingsRow(
                "Local Remote Gateway",
                verbatimDetail: localGatewaySubtitle
            ) {
                HStack(spacing: 8) {
                    statusPill(
                        label: isLocalGatewayRunning
                            ? L10n.string("Online")
                            : (localDaemon.status?.running == true ? L10n.string("Local Only") : L10n.string("Stopped")),
                        color: isLocalGatewayRunning
                            ? .green
                            : (localDaemon.status?.running == true ? .orange : .secondary)
                    )

                    if localDaemon.status?.running == true {
                        Button(L10n.string("Stop")) {
                            Task { await localDaemon.stopLocalDaemon(installation: state.installation) }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(localDaemon.isBusy)
                    } else {
                        Button(localDaemon.isBusy ? L10n.string("Starting…") : L10n.string("Start Gateway")) {
                            Task { await localDaemon.startLocalGateway(installation: state.installation) }
                        }
                        .buttonStyle(.settingsPillProminent)
                        .disabled(localDaemon.isBusy || state.installation == nil)
                    }
                }
            }

            if localDaemon.status?.running != true {
                SettingsRow(
                    "Auto Self-Signed HTTPS",
                    detail: "Generate a persistent ECDSA certificate and pin its fingerprint in the pairing QR code."
                ) {
                    HStack(spacing: 12) {
                        HStack(spacing: 6) {
                            Text(L10n.string("Port"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                            TextField(
                                "7432",
                                value: Bindable(state.localDaemon).preferredPort,
                                format: .number.grouping(.never)
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 13, design: .monospaced))
                            .frame(width: 72)
                        }

                        Toggle("", isOn: Bindable(state.localDaemon).useAutoTLS)
                            .labelsHidden()
                            .toggleStyle(.switch)
                    }
                }
            }

            if let routes = localDaemon.status?.remoteGateway?.routes, !routes.isEmpty {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("Reachable Addresses"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        SettingsFlowLayout(spacing: 6, rowSpacing: 6) {
                            ForEach(routes, id: \.self) { route in
                                Button {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(route, forType: .string)
                                    copiedRoute = route
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        if copiedRoute == route { copiedRoute = nil }
                                    }
                                } label: {
                                    HStack(spacing: 5) {
                                        Image(systemName: copiedRoute == route ? "checkmark" : "doc.on.doc")
                                            .font(.system(size: 10.5))
                                        Text(route)
                                            .font(.system(size: 11.5, design: .monospaced))
                                    }
                                }
                                .buttonStyle(.settingsRowPill)
                                .help(L10n.string("Click to copy address"))
                            }
                        }
                    }
                }
            }

            SettingsRow(
                "Sync new sessions across devices",
                detail: "Host new macOS Pi chats in this Mac's local pi-daemon so iPhone, iPad, and other computers can watch, approve, and continue live."
            ) {
                Toggle("", isOn: Binding(
                    get: { state.preferences.syncNewSessionsViaLocalDaemon },
                    set: { enabled in
                        state.preferences.syncNewSessionsViaLocalDaemon = enabled
                        state.preferences.persist()
                        if enabled {
                            Task { _ = await state.ensureLocalDaemonAttachedForSync() }
                        }
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            if let err = localDaemon.lastError {
                SettingsBlock {
                    SettingsGlassBar(tint: .orange.opacity(0.14)) {
                        HStack(alignment: .top, spacing: 10) {
                            HugeIcon(name: "alert-01")
                                .foregroundStyle(.orange)
                            Text(verbatim: err)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.primary)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                }
            }
        }
    }

    private var pairDeviceSection: some View {
        SettingsSection(
            "Pair a New Device",
            caption: "Generate a one-time QR code or pairing URI (valid for 10 minutes) for Pie on iPhone, iPad, or another Mac."
        ) {
            SettingsRow(
                "Pairing Role & Code",
                detail: "Choose what the paired device can do: Owner (full control), Approver (approve tools), or Observer (read-only)."
            ) {
                HStack(spacing: 8) {
                    Dropdown(
                        selection: $selectedPairRole,
                        values: RemoteDeviceRole.allCases,
                        label: { RemoteUIStyle.roleLabel($0) }
                    )

                    Button(L10n.string("Show QR Code")) {
                        isQRCardVisible = true
                        Task {
                            await localDaemon.issuePairingCode(
                                installation: state.installation,
                                role: selectedPairRole
                            )
                        }
                    }
                    .buttonStyle(.settingsPillProminent)
                    .disabled(localDaemon.isBusy)

                    if state.localManagedDaemonHost == nil {
                        Button(L10n.string("Attach This Mac")) {
                            Task {
                                if let host = await localDaemon.attachThisMac(
                                    installation: state.installation,
                                    remoteHosts: state.remoteHosts
                                ) {
                                    await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                                }
                            }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(localDaemon.isBusy)
                    } else {
                        statusPill(label: L10n.string("This Mac Attached"), color: .blue)
                    }
                }
            }

            if isQRCardVisible, let report = localDaemon.activePairReport {
                SettingsBlock {
                    HStack(alignment: .center, spacing: 18) {
                        if let qrImage = localDaemon.activeQRImage {
                            Image(nsImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 144, height: 144)
                                .padding(8)
                                .background(.white, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                                        .stroke(AppTheme.cardStroke.opacity(0.6), lineWidth: 1)
                                )
                        }

                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 8) {
                                Text(L10n.string("Scan with Pie iOS or paste URI on another Mac"))
                                    .font(.system(size: 14, weight: .semibold))
                                statusPill(label: RemoteUIStyle.roleLabel(report.role), color: .blue)
                            }

                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(L10n.string("6-digit code:"))
                                    .font(.system(size: 13))
                                    .foregroundStyle(.secondary)
                                Text(report.code)
                                    .font(.system(size: 22, weight: .bold, design: .monospaced))
                                    .textSelection(.enabled)
                            }

                            Text(report.pairingUri)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)

                            HStack(spacing: 8) {
                                Button(copiedURI ? L10n.string("Copied") : L10n.string("Copy Pairing URI")) {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(report.pairingUri, forType: .string)
                                    copiedURI = true
                                    Task {
                                        try? await Task.sleep(for: .seconds(1.5))
                                        copiedURI = false
                                    }
                                }
                                .buttonStyle(.settingsRowPill)

                                Button(L10n.string("Refresh Code")) {
                                    Task {
                                        await localDaemon.issuePairingCode(
                                            installation: state.installation,
                                            role: selectedPairRole
                                        )
                                    }
                                }
                                .buttonStyle(.settingsRowPill)

                                Button(L10n.string("Hide")) {
                                    isQRCardVisible = false
                                }
                                .buttonStyle(.settingsRowPill)
                            }
                        }

                        Spacer(minLength: 0)
                    }
                    .padding(14)
                    .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .stroke(AppTheme.cardStroke.opacity(0.65), lineWidth: 1)
                    )
                }
            }
        }
    }

    private var authorizedDevicesSection: some View {
        SettingsSection(
            "Authorized Devices",
            caption: "Phones, tablets, and other computers currently allowed to connect to this Mac's pi-daemon."
        ) {
            SettingsBlock {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        Text(L10n.string("Paired Devices (\(activeDevices.count))"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.secondary)

                        Spacer()

                        if !revocableOtherDeviceIDs.isEmpty {
                            Button(L10n.string("Revoke Other Devices…")) {
                                isConfirmingRevokeOthers = true
                            }
                            .buttonStyle(.settingsRowPill)
                            .disabled(localDaemon.isBusy)
                        }

                        Button(L10n.string("Refresh")) {
                            Task { await localDaemon.refreshDevices(installation: state.installation) }
                        }
                        .buttonStyle(.settingsRowPill)
                        .disabled(localDaemon.isBusy)
                    }

                    if activeDevices.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "laptopcomputer.and.iphone")
                                .font(.system(size: 17))
                                .foregroundStyle(.secondary)
                            Text(
                                isLocalGatewayRunning
                                    ? L10n.string("No devices authorized yet. Generate a QR code above to connect an iPhone, iPad, or another Mac.")
                                    : L10n.string("Start the local gateway above to view and manage paired client devices.")
                            )
                            .font(.system(size: 12.5))
                            .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                        }
                        .padding(.vertical, 6)
                    } else {
                        VStack(spacing: 8) {
                            ForEach(activeDevices) { device in
                                authorizedDeviceRow(device)
                            }
                        }
                    }
                }
            }
        }
    }

    private func authorizedDeviceRow(_ device: RemoteDeviceRecord) -> some View {
        let isLocalSyncDevice = device.deviceId == localAttachedDeviceID
        return HStack(spacing: 12) {
            Image(systemName: RemoteUIStyle.platformSymbol(device.platform))
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(isLocalSyncDevice ? .blue : .secondary)
                .frame(width: 28, height: 28)
                .background(
                    (isLocalSyncDevice ? Color.blue.opacity(0.12) : AppTheme.elevated),
                    in: RoundedRectangle(cornerRadius: 7, style: .continuous)
                )

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 7) {
                    Text(device.deviceName)
                        .font(.system(size: 13.5, weight: .medium))
                        .lineLimit(1)

                    Text("#\(device.shortId)")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1.5)
                        .background(Color.secondary.opacity(0.11), in: Capsule())

                    statusPill(label: RemoteUIStyle.roleLabel(device.role), color: .secondary)

                    if isLocalSyncDevice {
                        statusPill(label: L10n.string("This Mac"), color: .blue)
                    }
                }

                HStack(spacing: 6) {
                    if let lastUsed = RemoteUIStyle.relativeDateString(device.lastUsedDate ?? device.createdDate) {
                        Text(L10n.string("Last active \(lastUsed)"))
                    }
                    if let created = device.createdDate {
                        Text("·")
                        Text(L10n.string("Paired \(created.formatted(date: .abbreviated, time: .shortened))"))
                    }
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Button(L10n.string("Revoke")) {
                Task {
                    await localDaemon.revokeDevice(
                        id: device.deviceId,
                        installation: state.installation
                    )
                }
            }
            .buttonStyle(.settingsRowPill)
            .disabled(localDaemon.isBusy)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 1)
        )
    }

    private var localGatewaySubtitle: String {
        if let gw = localDaemon.status?.remoteGateway {
            let routeText = gw.routes.first ?? "\(gw.scheme)://\(gw.listenAddr)"
            let extra = gw.routes.count > 1 ? " (+\(gw.routes.count - 1))" : ""
            return "\(routeText)\(extra) · \(L10n.string("Bonjour active"))"
        }
        if localDaemon.status?.running == true {
            return L10n.string("Daemon is running locally without a Remote Gateway listener.")
        }
        return L10n.string("Start an encrypted Auto-TLS gateway on this Mac for iPhone, iPad, and remote handoff.")
    }

    // MARK: - Tab 2: Remote Hosts (Environments)

    private var pairedHostsSection: some View {
        SettingsSection(
            "Paired Remote Hosts",
            caption: "Other Macs and Linux servers whose workspaces and sessions you can control directly from Pie."
        ) {
            if orderedPairedHosts.isEmpty {
                SettingsBlock {
                    HStack(spacing: 12) {
                        Image(systemName: "desktopcomputer")
                            .font(.system(size: 18))
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.string("No remote hosts paired yet"))
                                .font(.system(size: 13.5, weight: .medium))
                            Text(L10n.string("Pair another Mac or Linux server below to browse its workspaces and continue sessions from Pie."))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                ForEach(orderedPairedHosts) { host in
                    SettingsBlock {
                        hostCard(host)
                    }
                }
            }
        }
    }

    private var addRemoteHostSection: some View {
        SettingsSection(
            "Add Remote Host",
            caption: "Start a remote gateway on another Mac or Linux server, then pick it via Bonjour or paste its pairing URI."
        ) {
            SettingsBlock {
                HStack(spacing: 10) {
                    Text(Self.remoteCLISetupCommand)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .textSelection(.enabled)
                    Spacer(minLength: 8)
                    Button(copiedCLIHint ? L10n.string("Copied") : L10n.string("Copy Command")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Self.remoteCLISetupCommand, forType: .string)
                        copiedCLIHint = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedCLIHint = false
                        }
                    }
                    .buttonStyle(.settingsRowPill)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 1)
                )
            }

            if !lanBrowser.discoveredHosts.isEmpty {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(L10n.string("Nearby on Local Network"))
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundStyle(.secondary)

                        ForEach(lanBrowser.discoveredHosts) { candidate in
                            HStack(spacing: 10) {
                                Image(systemName: "bonjour")
                                    .font(.system(size: 13.5, weight: .medium))
                                    .foregroundStyle(.blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(candidate.serviceName)
                                        .font(.system(size: 13.5, weight: .medium))
                                    Text(candidate.baseURL?.absoluteString ?? candidate.scheme)
                                        .font(.system(size: 12, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button(L10n.string("Use")) {
                                    if let url = candidate.baseURL {
                                        manualURLInput = url.absoluteString
                                        manualCertPin = candidate.certPin
                                        if displayNameInput.isEmpty {
                                            displayNameInput = candidate.serviceName
                                        }
                                        pairMode = .manual
                                    }
                                }
                                .buttonStyle(.settingsRowPill)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 9)
                            .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 1)
                            )
                        }
                    }
                }
            }

            SettingsBlock {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        SettingsGlassSegmentedControl(
                            selection: $pairMode,
                            options: PairInputMode.allCases,
                            label: { $0.label }
                        )
                        Spacer()
                        if pairMode == .uri {
                            Button(L10n.string("Paste")) {
                                if let clip = NSPasteboard.general.string(forType: .string) {
                                    pairingURIInput = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            }
                            .buttonStyle(.settingsRowPill)
                        }
                    }

                    if pairMode == .uri {
                        TextField("pie-pair://v1?host=...&code=...&route=...", text: $pairingURIInput)
                            .textFieldStyle(.roundedBorder)
                            .font(.system(size: 12.5, design: .monospaced))
                    } else {
                        HStack(spacing: 8) {
                            TextField(L10n.string("Host URL (https://192.168.1.9:7432)"), text: $manualURLInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5, design: .monospaced))
                            TextField(L10n.string("6-digit code"), text: $manualCodeInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 12.5, design: .monospaced))
                                .frame(width: 116)
                        }
                    }

                    HStack(spacing: 10) {
                        TextField(L10n.string("Nickname (optional)"), text: $displayNameInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(maxWidth: 220)

                        Spacer()

                        Button(isPairing ? L10n.string("Pairing…") : L10n.string("Pair Host")) {
                            Task { await performPairing() }
                        }
                        .buttonStyle(.settingsPillProminent)
                        .disabled(isPairing || !canSubmitPairing)
                    }

                    if let pairError {
                        SettingsGlassBar(tint: .red.opacity(0.12)) {
                            HStack(spacing: 8) {
                                HugeIcon(name: "alert-01")
                                    .foregroundStyle(.red)
                                Text(verbatim: pairError)
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.red)
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Host Card

    @ViewBuilder
    private func hostCard(_ host: HostDescriptor) -> some View {
        let diag = state.remoteHosts.diagnosis(for: host.id)
        let projects = state.remoteCatalog.projects(for: host.id)
        let sessions = state.remoteCatalog.sessions(for: host.id)
        let approvals = state.remoteCatalog.approvals(for: host.id)
        let isLocalManaged = state.isLocalManagedHost(host)
        let isRenaming = renamingHostID == host.id

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: RemoteUIStyle.hostSymbol(os: host.os))
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(isLocalManaged ? .blue : .secondary)
                    .frame(width: 30, height: 30)
                    .background(
                        (isLocalManaged ? Color.blue.opacity(0.12) : AppTheme.elevated),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                    .overlay(alignment: .topTrailing) {
                        Circle()
                            .fill(RemoteUIStyle.statusColor(for: diag))
                            .frame(width: 8, height: 8)
                            .offset(x: 2, y: -2)
                    }

                VStack(alignment: .leading, spacing: 3) {
                    if isRenaming {
                        HStack(spacing: 6) {
                            TextField(L10n.string("Host nickname"), text: $renameDraft)
                                .textFieldStyle(.roundedBorder)
                                .frame(maxWidth: 220)
                                .onSubmit { commitRename(host) }
                            Button(L10n.string("Save")) {
                                commitRename(host)
                            }
                            .buttonStyle(.settingsRowPill)
                            Button(L10n.string("Cancel")) {
                                renamingHostID = nil
                            }
                            .buttonStyle(.settingsRowPill)
                        }
                    } else {
                        HStack(spacing: 7) {
                            Text(host.displayName)
                                .font(.system(size: 14, weight: .semibold))
                            if isLocalManaged {
                                statusPill(label: L10n.string("This Mac"), color: .blue)
                            }
                            statusPill(label: RemoteUIStyle.roleLabel(host.role), color: .secondary)
                            statusPill(
                                label: RemoteUIStyle.statusLabel(for: diag),
                                color: RemoteUIStyle.statusColor(for: diag)
                            )
                        }
                    }
                    Text("\(host.hostname) · \(host.os)/\(host.arch) · v\(host.serverVersion)")
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                Spacer()

                HStack(spacing: 6) {
                    if !isRenaming {
                        Button(L10n.string("Rename")) {
                            renameDraft = host.displayName
                            renamingHostID = host.id
                        }
                        .buttonStyle(.settingsRowPill)
                    }

                    Button(state.remoteCatalog.isLoading(host.id) ? L10n.string("Refreshing…") : L10n.string("Refresh")) {
                        Task { await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts) }
                    }
                    .buttonStyle(.settingsRowPill)

                    Button(L10n.string("Reconnect")) {
                        Task {
                            if let sup = state.remoteHosts.supervisor(for: host.id) {
                                await sup.start()
                                await sup.retryNow()
                            }
                            await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                        }
                    }
                    .buttonStyle(.settingsRowPill)

                    Button(L10n.string("Unpair")) {
                        Task { await state.unpairRemoteHost(host) }
                    }
                    .buttonStyle(.settingsRowPill)
                }
            }

            if !host.sortedRoutes.isEmpty {
                SettingsFlowLayout(spacing: 6, rowSpacing: 4) {
                    ForEach(host.sortedRoutes) { route in
                        Text("\(RemoteUIStyle.routeKindLabel(route.kind)) · \(route.baseURL.absoluteString)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(AppTheme.elevated, in: Capsule())
                    }
                }
            }

            if let err = state.remoteCatalog.error(for: host.id) {
                Text(err)
                    .font(.system(size: 12))
                    .foregroundStyle(.orange)
            }

            if !approvals.isEmpty {
                Button {
                    approvalsPopoverHostID = host.id
                } label: {
                    HStack(spacing: 6) {
                        HugeIcon(name: "shield-01", size: 13)
                            .foregroundStyle(.orange)
                        Text(L10n.string("\(approvals.count) pending approval(s)"))
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.orange)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(.orange.opacity(0.75))
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.orange.opacity(0.10), in: Capsule())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .popover(
                    isPresented: Binding(
                        get: { approvalsPopoverHostID == host.id },
                        set: { if !$0 && approvalsPopoverHostID == host.id { approvalsPopoverHostID = nil } }
                    ),
                    arrowEdge: .bottom
                ) {
                    RemoteApprovalsPopoverView(state: state, host: host)
                }
            }

            if !projects.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.string("Workspaces"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    SettingsFlowLayout(spacing: 6, rowSpacing: 6) {
                        ForEach(projects.prefix(8)) { project in
                            Button {
                                Task {
                                    do {
                                        try await state.createAndOpenRemoteSession(host: host, cwd: project.rootPath)
                                    } catch {
                                        await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                                    }
                                }
                            } label: {
                                Label(project.name, systemImage: "plus")
                            }
                            .buttonStyle(.settingsRowPill)
                            .help(project.rootPath)
                        }
                    }
                }
            }

            if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.string("Recent Sessions"))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(.secondary)
                    ForEach(sessions.prefix(6)) { session in
                        HStack(spacing: 8) {
                            Image(systemName: session.profile == .interactive ? "terminal" : "clock")
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text(session.resolvedTitle ?? session.projectDisplayName)
                                .font(.system(size: 12.5, weight: .medium))
                                .lineLimit(1)
                            if session.resolvedTitle != nil {
                                Text(session.projectDisplayName)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            } else {
                                Text(session.sessionId.prefix(12))
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            }
                            if session.isRunning {
                                statusPill(label: L10n.string("Running"), color: .green)
                            }
                            Spacer()
                            Button(L10n.string("Open")) {
                                Task {
                                    await state.openRemoteSession(
                                        host: host,
                                        sessionID: session.sessionId,
                                        cwd: session.cwd,
                                        initialProfile: session.profile
                                    )
                                }
                            }
                            .buttonStyle(.settingsRowPill)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
        }
    }

    // MARK: - Helpers & Actions

    private var canSubmitPairing: Bool {
        if pairMode == .uri {
            return !pairingURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        return !manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && manualCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count == 6
    }

    private func commitRename(_ host: HostDescriptor) {
        if state.remoteHosts.renameHost(id: host.id, displayName: renameDraft) {
            renamingHostID = nil
        }
    }

    private func performPairing() async {
        pairError = nil
        isPairing = true
        defer { isPairing = false }

        let deviceName = Host.current().localizedName ?? "Pie macOS"
        let overrideName = displayNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let descriptor: HostDescriptor
            if pairMode == .uri {
                let uri = pairingURIInput.trimmingCharacters(in: .whitespacesAndNewlines)
                descriptor = try await state.remoteHosts.pair(
                    pairingURI: uri,
                    deviceName: deviceName,
                    displayNameOverride: overrideName.isEmpty ? nil : overrideName
                )
            } else {
                guard let url = URL(string: manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    pairError = L10n.string("Enter a valid http:// or https:// URL.")
                    return
                }
                descriptor = try await state.remoteHosts.pair(
                    routeURLs: [url],
                    code: manualCodeInput.trimmingCharacters(in: .whitespacesAndNewlines),
                    certPin: manualCertPin,
                    deviceName: deviceName,
                    displayNameOverride: overrideName.isEmpty ? nil : overrideName
                )
                manualCertPin = nil
            }
            pairingURIInput = ""
            manualURLInput = ""
            manualCodeInput = ""
            displayNameInput = ""
            await state.remoteCatalog.refresh(host: descriptor, remoteHosts: state.remoteHosts)
        } catch {
            pairError = error.localizedDescription
        }
    }

    private func statusPill(label: String, color: Color) -> some View {
        Text(label)
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(color)
            .padding(.horizontal, 8)
            .padding(.vertical, 2.5)
            .background(color.opacity(0.12), in: Capsule())
    }
}
