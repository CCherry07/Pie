//
//  IOSHostsView.swift
//  PiCodeIOS
//
//  Paired remote host management, live connection diagnostics, QR/URI/manual
//  pairing sheet, and paired-device inspection/revocation.
//

import PieCore
import SwiftUI
import UIKit

struct IOSHostsView: View {
    @Bindable var model: IOSAppModel
    @State private var inspectingHost: HostDescriptor?

    var body: some View {
        List {
            if model.remoteHosts.hosts.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("No Paired Hosts", systemImage: "server.rack")
                    } description: {
                        Text("Run `pi daemon start --remote-addr ...` and `pi daemon pair --device` on your Mac or Linux machine, then scan or paste the pairing URI.")
                    } actions: {
                        Button("Pair Remote Host") {
                            model.isPairSheetPresented = true
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section("Paired Hosts") {
                    ForEach(model.remoteHosts.hosts) { host in
                        Button {
                            inspectingHost = host
                        } label: {
                            hostRow(host)
                        }
                        .tint(.primary)
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                            Button(role: .destructive) {
                                Task { await model.removeHost(id: host.id, revokeRemotely: true) }
                            } label: {
                                Label("Unpair", systemImage: "trash")
                            }
                        }
                    }
                }
            }

            Section("Quick CLI Guide") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("On your Mac or Linux host:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text("pi daemon start --remote-addr 0.0.0.0:7432")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Text("pi daemon pair --device --role owner")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                }
                .padding(.vertical, 4)
            }
        }
        .navigationTitle("Hosts")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    model.isPairSheetPresented = true
                } label: {
                    Label("Pair Host", systemImage: "plus")
                }
            }
        }
        .sheet(item: $inspectingHost) { host in
            IOSHostDetailSheet(model: model, host: host)
        }
    }

    private func hostRow(_ host: HostDescriptor) -> some View {
        let diag = model.remoteHosts.diagnosis(for: host.id)
        return HStack(spacing: 12) {
            Circle()
                .fill(diagColor(diag))
                .frame(width: 10, height: 10)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(host.displayName)
                        .font(.headline)
                    if model.selectedHostID == host.id {
                        Text("Active")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.blue.opacity(0.15), in: Capsule())
                            .foregroundStyle(.blue)
                    }
                }
                Text("\(host.hostname) · \(host.role.rawValue) · \(diagLabel(diag))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer()

            Image(systemName: "chevron.right")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 2)
    }

    private func diagColor(_ diag: ConnectionDiagnosis) -> Color {
        switch diag {
        case .live: return .green
        case .connecting, .probing, .reconnecting: return .orange
        case .authRevoked, .unreachable: return .red
        case .idle: return .secondary
        }
    }

    private func diagLabel(_ diag: ConnectionDiagnosis) -> String {
        switch diag {
        case .idle: return "Idle"
        case .connecting: return "Connecting…"
        case .live(let url): return "Live (\(url.host ?? url.absoluteString))"
        case .probing: return "Checking link…"
        case .reconnecting(let attempt, _): return "Reconnecting (#\(attempt))"
        case .authRevoked: return "Revoked — re-pair"
        case .unreachable: return "Unreachable"
        }
    }
}

struct IOSHostDetailSheet: View {
    @Bindable var model: IOSAppModel
    let host: HostDescriptor
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let diag = model.remoteHosts.diagnosis(for: host.id)
        let dash = model.dashboard(for: host)
        return NavigationStack {
            List {
                Section("Connection") {
                    LabeledContent("Status", value: diagnosisSummary(diag))
                    LabeledContent("Role", value: host.role.rawValue)
                    LabeledContent("Platform", value: "\(host.os)/\(host.arch)")
                    LabeledContent("Server", value: host.serverVersion)
                    Button("Reconnect Now") {
                        Task {
                            if let sup = model.remoteHosts.supervisor(for: host.id) {
                                await sup.start()
                                await sup.retryNow()
                            }
                            await dash?.refreshAll()
                        }
                    }
                    if model.selectedHostID != host.id {
                        Button("Set as Active Host") {
                            model.selectedHostID = host.id
                            Task { await dash?.refreshAll() }
                            dismiss()
                        }
                    }
                }

                Section("Routes (Priority Order)") {
                    ForEach(host.sortedRoutes) { route in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(route.baseURL.absoluteString)
                                .font(.system(.footnote, design: .monospaced))
                            Text("\(route.kind.rawValue) · priority \(route.priority)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                if let dash, !dash.devices.isEmpty {
                    Section("Paired Devices on Host") {
                        ForEach(dash.devices) { device in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(device.deviceName)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(device.platform) · \(device.role.rawValue)")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if device.deviceId == host.deviceId {
                                    Text("This device")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                } else {
                                    Button("Revoke", role: .destructive) {
                                        Task { await dash.revokeDevice(id: device.deviceId) }
                                    }
                                    .buttonStyle(.bordered)
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }

                Section {
                    Button("Unpair and Revoke This Device", role: .destructive) {
                        Task {
                            await model.removeHost(id: host.id, revokeRemotely: true)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(host.displayName)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
            .task {
                await dash?.refreshAll()
            }
        }
    }

    private func diagnosisSummary(_ diag: ConnectionDiagnosis) -> String {
        switch diag {
        case .idle: return "Idle"
        case .connecting(let url): return "Connecting \(url?.host ?? "")"
        case .live(let url): return "Live via \(url.host ?? url.absoluteString)"
        case .probing: return "Probing connection…"
        case .reconnecting(let attempt, let reason): return "Reconnecting (#\(attempt)): \(reason)"
        case .authRevoked(let message): return "Revoked: \(message)"
        case .unreachable(_, let error): return "Unreachable: \(error)"
        }
    }
}

struct IOSPairHostSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case uri = "Pairing URI / QR"
        case manual = "URL & 6-Digit Code"
        var id: String { rawValue }
    }

    @Bindable var model: IOSAppModel
    var prefilledURI: String?
    var onPaired: (HostDescriptor) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var mode: Mode = .uri
    @State private var pairingURI: String = ""
    @State private var manualURL: String = ""
    @State private var manualCode: String = ""
    @State private var manualCertPin: String?
    @State private var displayName: String = ""
    @State private var deviceName: String = UIDevice.current.name
    @State private var isQRScannerPresented = false
    @State private var isPairing = false
    @State private var errorMessage: String?
    @State private var lanBrowser = RemoteBonjourBrowser()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Pairing Method", selection: $mode) {
                        ForEach(Mode.allCases) { m in
                            Text(m.rawValue).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if mode == .uri {
                    Section("Pairing URI") {
                        TextField("pie-pair://v1?host=...&code=...", text: $pairingURI, axis: .vertical)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .font(.system(.footnote, design: .monospaced))
                            .lineLimit(2...4)

                        HStack {
                            Button {
                                isQRScannerPresented = true
                            } label: {
                                Label("Scan QR Code", systemImage: "qrcode.viewfinder")
                            }
                            Spacer()
                            Button {
                                if let clip = UIPasteboard.general.string {
                                    pairingURI = clip.trimmingCharacters(in: .whitespacesAndNewlines)
                                }
                            } label: {
                                Label("Paste", systemImage: "doc.on.clipboard")
                            }
                        }
                    }
                } else {
                    Section("Host & Code") {
                        TextField("https://macbook.tailnet.ts.net:7432", text: $manualURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        TextField("6-digit pairing code", text: $manualCode)
                            .keyboardType(.numberPad)
                    }
                }

                if !lanBrowser.discoveredHosts.isEmpty {
                    Section("Nearby on Local Network") {
                        ForEach(lanBrowser.discoveredHosts) { candidate in
                            Button {
                                if let url = candidate.baseURL {
                                    manualURL = url.absoluteString
                                    manualCertPin = candidate.certPin
                                    if displayName.isEmpty {
                                        displayName = candidate.serviceName
                                    }
                                    mode = .manual
                                }
                            } label: {
                                HStack {
                                    Image(systemName: "bonjour")
                                        .foregroundStyle(.blue)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(candidate.serviceName)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(candidate.baseURL?.absoluteString ?? candidate.scheme)
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text("Select")
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                            }
                        }
                    }
                }

                Section("Device Identity") {
                    TextField("Device Name", text: $deviceName)
                    TextField("Host Nickname (optional)", text: $displayName)
                }

                if let errorMessage {
                    Section {
                        Text(errorMessage)
                            .font(.footnote)
                            .foregroundStyle(.red)
                    }
                }
            }
            .navigationTitle("Pair Remote Host")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isPairing ? "Pairing…" : "Pair") {
                        Task { await performPair() }
                    }
                    .disabled(isPairing || !canSubmit)
                }
            }
            .sheet(isPresented: $isQRScannerPresented) {
                QRCodeScannerView { scanned in
                    pairingURI = scanned.trimmingCharacters(in: .whitespacesAndNewlines)
                    mode = .uri
                }
            }
            .onAppear {
                if let prefilledURI, !prefilledURI.isEmpty {
                    pairingURI = prefilledURI
                    mode = .uri
                }
                lanBrowser.start()
            }
            .onDisappear {
                lanBrowser.stop()
            }
        }
    }

    private var canSubmit: Bool {
        let trimmedDevice = deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDevice.isEmpty else { return false }
        if mode == .uri {
            return !pairingURI.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        } else {
            return URL(string: manualURL.trimmingCharacters(in: .whitespacesAndNewlines)) != nil
                && manualCode.trimmingCharacters(in: .whitespacesAndNewlines).count == 6
        }
    }

    private func performPair() async {
        isPairing = true
        errorMessage = nil
        defer { isPairing = false }

        let platform: RemoteDevicePlatform = UIDevice.current.userInterfaceIdiom == .pad ? .ipados : .ios
        do {
            let host: HostDescriptor
            if mode == .uri {
                host = try await model.remoteHosts.pair(
                    pairingURI: pairingURI.trimmingCharacters(in: .whitespacesAndNewlines),
                    deviceName: deviceName,
                    displayNameOverride: displayName.isEmpty ? nil : displayName,
                    platform: platform
                )
            } else {
                guard let url = URL(string: manualURL.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    errorMessage = "Enter a valid http:// or https:// host URL."
                    return
                }
                host = try await model.remoteHosts.pair(
                    routeURLs: [url],
                    code: manualCode.trimmingCharacters(in: .whitespacesAndNewlines),
                    certPin: manualCertPin,
                    deviceName: deviceName,
                    displayNameOverride: displayName.isEmpty ? nil : displayName,
                    platform: platform
                )
            }
            onPaired(host)
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
