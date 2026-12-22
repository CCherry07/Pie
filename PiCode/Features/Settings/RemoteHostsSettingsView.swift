//
//  RemoteHostsSettingsView.swift
//  PiCode
//
//  Pair, inspect, and open remote `pi-daemon` sessions (LAN / Tailscale / HTTPS)
//  directly from macOS Pie via `PieCore`.
//

import PieCore
import SwiftUI

struct RemoteHostsSettingsView: View {
    @Bindable var state: AppState

    @State private var pairingURIInput = ""
    @State private var manualURLInput = ""
    @State private var manualCodeInput = ""
    @State private var displayNameInput = ""
    @State private var isPairing = false
    @State private var pairError: String?

    @State private var projectsByHost: [String: [RemoteProjectSummary]] = [:]
    @State private var sessionsByHost: [String: [RemoteUnifiedSessionSummary]] = [:]
    @State private var approvalsByHost: [String: [RemoteUnifiedApprovalItem]] = [:]
    @State private var loadingHosts: Set<String> = []
    @State private var hostErrors: [String: String] = [:]

    @State private var localDaemon = LocalDaemonBridge()
    @State private var lanBrowser = RemoteBonjourBrowser()
    @State private var selectedPairRole: RemoteDeviceRole = .owner
    @State private var manualCertPin: String?

    var body: some View {
        SettingsPage {
            SettingsSection("This Mac · Managed Local Daemon & Mobile Pairing") {
                localDaemonHostSection
            }

            SettingsSection("Pair Remote Host") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Run `pi daemon start --direct --remote-addr 0.0.0.0:7432 --remote-tls-auto` then `pi daemon pair --device` on your remote Mac or Linux machine and paste the `pie-pair://v1` URI below.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

                    if !lanBrowser.discoveredHosts.isEmpty {
                        VStack(alignment: .leading, spacing: 6) {
                            Text("Nearby on Local Network")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            ForEach(lanBrowser.discoveredHosts) { candidate in
                                HStack {
                                    Image(systemName: "bonjour")
                                        .foregroundStyle(.blue)
                                    Text(candidate.serviceName)
                                        .font(.callout.weight(.medium))
                                    Text(candidate.baseURL?.absoluteString ?? candidate.scheme)
                                        .font(.caption.monospaced())
                                        .foregroundStyle(.secondary)
                                    Spacer()
                                    Button("Use") {
                                        if let url = candidate.baseURL {
                                            manualURLInput = url.absoluteString
                                            manualCertPin = candidate.certPin
                                            if displayNameInput.isEmpty {
                                                displayNameInput = candidate.serviceName
                                            }
                                        }
                                    }
                                    .buttonStyle(.settingsPill)
                                }
                            }
                        }
                        .padding(8)
                        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }

                    TextField("pie-pair://v1?host=...&code=...&route=...", text: $pairingURIInput)
                        .textFieldStyle(.roundedBorder)

                    HStack(spacing: 8) {
                        TextField("Or Host URL (http(s)://...)", text: $manualURLInput)
                            .textFieldStyle(.roundedBorder)
                        TextField("6-digit code", text: $manualCodeInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 110)
                        TextField("Label (optional)", text: $displayNameInput)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 150)
                    }

                    HStack {
                        Button(isPairing ? "Pairing…" : "Pair Host") {
                            Task { await performPairing() }
                        }
                        .buttonStyle(.settingsPill)
                        .disabled(isPairing || !canSubmitPairing)

                        if let pairError {
                            Text(pairError)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .lineLimit(2)
                        }
                    }
                }
                .padding(.vertical, 6)
            }

            SettingsSection("Paired Hosts") {
                if state.remoteHosts.hosts.isEmpty {
                    Text("No remote hosts paired yet.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                } else {
                    ForEach(state.remoteHosts.hosts) { host in
                        hostCard(host)
                    }
                }
            }
        }
        .task {
            lanBrowser.start()
            await localDaemon.refreshStatus(installation: state.installation)
            for host in state.remoteHosts.hosts {
                if let sup = state.remoteHosts.supervisor(for: host.id) {
                    await sup.start()
                }
                await refreshHost(host)
            }
        }
        .onDisappear {
            lanBrowser.stop()
        }
    }

    @ViewBuilder
    private var localDaemonHostSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Circle()
                    .fill(localDaemon.status?.remoteGateway != nil ? Color.green : (localDaemon.status?.running == true ? Color.orange : Color.secondary))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    if let gw = localDaemon.status?.remoteGateway {
                        Text("Local Remote Gateway Running (\(gw.scheme)://\(gw.listenAddr))")
                            .font(.headline)
                        Text("Routes: \(gw.routes.joined(separator: ", "))")
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                    } else if localDaemon.status?.running == true {
                        Text("Local pi-daemon is running without Remote Gateway")
                            .font(.headline)
                        Text("Stop and restart with Remote Gateway enabled to pair iPhone/iPad.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Local pi-daemon Remote Gateway is Stopped")
                            .font(.headline)
                        Text("Start with zero-config Auto-TLS (ECDSA P-256 + QR Pinning) and LAN Bonjour so Pie iOS can connect and hand off sessions seamlessly.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if localDaemon.status?.running == true {
                    Button("Stop") {
                        Task { await localDaemon.stopLocalDaemon(installation: state.installation) }
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(localDaemon.isBusy)
                } else {
                    Button(localDaemon.isBusy ? "Starting…" : "Start Gateway") {
                        Task { await localDaemon.startLocalGateway(installation: state.installation) }
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(localDaemon.isBusy || state.installation == nil)
                }
            }

            if localDaemon.status?.running != true {
                HStack(spacing: 14) {
                    Toggle("Auto Self-Signed HTTPS (QR Pinning)", isOn: $localDaemon.useAutoTLS)
                        .toggleStyle(.checkbox)
                    HStack(spacing: 4) {
                        Text("Port:")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        TextField("7432", value: $localDaemon.preferredPort, format: .number)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 72)
                    }
                }
            }

            if localDaemon.status?.remoteGateway != nil {
                HStack(spacing: 8) {
                    Picker("Role", selection: $selectedPairRole) {
                        Text("Owner").tag(RemoteDeviceRole.owner)
                        Text("Approver").tag(RemoteDeviceRole.approver)
                        Text("Observer").tag(RemoteDeviceRole.observer)
                    }
                    .frame(width: 150)

                    Button("Show Pairing QR for iPhone / iPad") {
                        Task {
                            await localDaemon.issuePairingCode(
                                installation: state.installation,
                                role: selectedPairRole
                            )
                        }
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(localDaemon.isBusy)

                    Button("Attach This Mac (Managed Daemon)") {
                        Task {
                            if let host = await localDaemon.attachThisMac(
                                installation: state.installation,
                                remoteHosts: state.remoteHosts
                            ) {
                                await refreshHost(host)
                            }
                        }
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(localDaemon.isBusy)
                }
            }

            if let report = localDaemon.activePairReport {
                HStack(alignment: .top, spacing: 14) {
                    if let qrImage = localDaemon.activeQRImage {
                        Image(nsImage: qrImage)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 156, height: 156)
                            .padding(8)
                            .background(.white, in: RoundedRectangle(cornerRadius: 10))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Scan with Pie on iPhone / iPad")
                            .font(.subheadline.weight(.semibold))
                        Text("6-digit code: \(report.code)")
                            .font(.title3.monospaced().weight(.bold))
                            .textSelection(.enabled)
                        Text(report.pairingUri)
                            .font(.caption2.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(3)
                        HStack(spacing: 8) {
                            Button("Copy Pairing URI") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(report.pairingUri, forType: .string)
                            }
                            .buttonStyle(.settingsPill)
                            Button("Refresh Devices") {
                                Task { await localDaemon.refreshDevices(installation: state.installation) }
                            }
                            .buttonStyle(.settingsPill)
                        }
                    }
                }
                .padding(10)
                .background(Color.secondary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10))
            }

            if !localDaemon.devices.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Paired Devices (\(localDaemon.devices.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(localDaemon.devices) { device in
                        HStack {
                            Text(device.deviceName)
                                .font(.callout)
                            Text("(\(device.platform) · \(device.role.rawValue))")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button("Revoke") {
                                Task {
                                    await localDaemon.revokeDevice(
                                        id: device.deviceId,
                                        installation: state.installation
                                    )
                                }
                            }
                            .buttonStyle(.settingsPill)
                        }
                    }
                }
            }

            if let err = localDaemon.lastError {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(.vertical, 6)
    }

    private var canSubmitPairing: Bool {
        if !pairingURIInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return !manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && manualCodeInput.trimmingCharacters(in: .whitespacesAndNewlines).count == 6
    }

    private func performPairing() async {
        pairError = nil
        isPairing = true
        defer { isPairing = false }

        let deviceName = Host.current().localizedName ?? "Pie macOS"
        let overrideName = displayNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let descriptor: HostDescriptor
            let uri = pairingURIInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !uri.isEmpty {
                descriptor = try await state.remoteHosts.pair(
                    pairingURI: uri,
                    deviceName: deviceName,
                    displayNameOverride: overrideName.isEmpty ? nil : overrideName
                )
            } else {
                guard let url = URL(string: manualURLInput.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    pairError = "Enter a valid http:// or https:// URL."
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
            await refreshHost(descriptor)
        } catch {
            pairError = error.localizedDescription
        }
    }

    @ViewBuilder
    private func hostCard(_ host: HostDescriptor) -> some View {
        let diag = state.remoteHosts.diagnosis(for: host.id)
        let projects = projectsByHost[host.id] ?? []
        let sessions = sessionsByHost[host.id] ?? []
        let approvals = approvalsByHost[host.id] ?? []

        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Circle()
                    .fill(statusColor(for: diag))
                    .frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(host.displayName)
                        .font(.headline)
                    Text("\(host.hostname) · \(host.os)/\(host.arch) · role: \(host.role.rawValue) · \(statusLabel(for: diag))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button(loadingHosts.contains(host.id) ? "Refreshing…" : "Refresh") {
                    Task { await refreshHost(host) }
                }
                .buttonStyle(.settingsPill)
                .disabled(loadingHosts.contains(host.id))

                Button("Reconnect") {
                    Task {
                        if let sup = state.remoteHosts.supervisor(for: host.id) {
                            await sup.start()
                            await sup.retryNow()
                        }
                    }
                }
                .buttonStyle(.settingsPill)

                Button("Remove", role: .destructive) {
                    Task {
                        await state.remoteHosts.removeHost(id: host.id, revokeRemotely: true)
                    }
                }
                .buttonStyle(.settingsPill)
            }

            if let err = hostErrors[host.id] {
                Text(err)
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            if !approvals.isEmpty {
                Text("Pending Approvals (\(approvals.count))")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.orange)
            }

            if !projects.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Projects")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(projects.prefix(6)) { project in
                        HStack {
                            Text(project.name)
                                .font(.callout)
                            Text(project.rootPath)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Spacer()
                            if host.hasScope(.sessionWrite) {
                                Button("New Chat") {
                                    Task {
                                        do {
                                            try await state.createAndOpenRemoteSession(host: host, cwd: project.rootPath)
                                        } catch {
                                            hostErrors[host.id] = error.localizedDescription
                                        }
                                    }
                                }
                                .buttonStyle(.settingsPill)
                            }
                        }
                    }
                }
            }

            if !sessions.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Sessions (\(sessions.count))")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    ForEach(sessions.prefix(8)) { session in
                        HStack {
                            Text(session.profile == .background ? "[BG]" : "[INT]")
                                .font(.caption2.monospaced())
                                .foregroundStyle(session.profile == .background ? .orange : .secondary)
                            Text(session.sessionId)
                                .font(.caption.monospaced())
                                .lineLimit(1)
                                .truncationMode(.middle)
                            if session.isRunning {
                                Text("running")
                                    .font(.caption2)
                                    .foregroundStyle(.green)
                            }
                            Spacer()
                            Button("Open") {
                                Task {
                                    await state.openRemoteSession(
                                        host: host,
                                        sessionID: session.sessionId,
                                        cwd: session.cwd
                                    )
                                }
                            }
                            .buttonStyle(.settingsPill)
                        }
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }

    private func refreshHost(_ host: HostDescriptor) async {
        loadingHosts.insert(host.id)
        hostErrors[host.id] = nil
        defer { loadingHosts.remove(host.id) }

        guard let sup = state.remoteHosts.supervisor(for: host.id) else { return }
        await sup.start()
        do {
            let client = try await sup.makeRestClient()
            async let projects = client.listProjects()
            async let sessions = client.listSessions()
            async let approvals = client.listApprovals()
            projectsByHost[host.id] = try await projects
            sessionsByHost[host.id] = try await sessions
            approvalsByHost[host.id] = try await approvals
        } catch {
            hostErrors[host.id] = error.localizedDescription
        }
    }

    private func statusColor(for diagnosis: ConnectionDiagnosis) -> Color {
        switch diagnosis {
        case .live: return .green
        case .connecting, .probing, .reconnecting: return .orange
        case .authRevoked, .unreachable: return .red
        case .idle: return .secondary
        }
    }

    private func statusLabel(for diagnosis: ConnectionDiagnosis) -> String {
        switch diagnosis {
        case .idle: return "idle"
        case .connecting: return "connecting…"
        case .live(let url): return "connected (\(url.host ?? url.absoluteString))"
        case .probing: return "checking connection…"
        case .reconnecting(let attempt, _): return "reconnecting (#\(attempt))"
        case .authRevoked: return "revoked — re-pair required"
        case .unreachable(_, let err): return "unreachable (\(err))"
        }
    }
}
