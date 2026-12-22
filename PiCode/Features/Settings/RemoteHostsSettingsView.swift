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

    var body: some View {
        SettingsPage {
            SettingsSection("Pair Remote Host") {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Run `pi daemon start --direct --remote-addr <addr>` then `pi daemon pair --device` on your remote Mac or Linux machine and paste the `pie-pair://v1` URI below.")
                        .font(.callout)
                        .foregroundStyle(.secondary)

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
            for host in state.remoteHosts.hosts {
                if let sup = state.remoteHosts.supervisor(for: host.id) {
                    await sup.start()
                }
                await refreshHost(host)
            }
        }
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
                    deviceName: deviceName,
                    displayNameOverride: overrideName.isEmpty ? nil : overrideName
                )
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
