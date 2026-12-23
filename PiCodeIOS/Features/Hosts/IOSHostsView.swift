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
    @Environment(\.locale) private var locale
    @State private var inspectingHost: HostDescriptor?

    var body: some View {
        let _ = locale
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

            Section("Preferences") {
                Picker("Language", selection: $model.language) {
                    ForEach(IOSAppLanguage.allCases) { option in
                        Text(verbatim: option.displayName).tag(option)
                    }
                }
                Picker("Appearance", selection: $model.appearance) {
                    ForEach(IOSAppAppearance.allCases) { option in
                        Text(verbatim: option.label).tag(option)
                    }
                }
            }

            Section("Quick CLI Guide") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("On your Mac or Linux host:")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(verbatim: "pi daemon start --remote-addr 0.0.0.0:7432")
                        .font(.system(.caption, design: .monospaced))
                        .textSelection(.enabled)
                    Text(verbatim: "pi daemon pair --device --role owner")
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
                Text(verbatim: "\(host.hostname) · \(IOSL10n.roleLabel(host.role)) · \(diagLabel(diag))")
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
        case .idle: return IOSL10n.string("Idle")
        case .connecting: return IOSL10n.string("Connecting…")
        case .live(let url):
            let endpoint = url.host ?? url.absoluteString
            return IOSL10n.string("Live (\(endpoint))")
        case .probing: return IOSL10n.string("Checking link…")
        case .reconnecting(let attempt, _): return IOSL10n.string("Reconnecting (#\(attempt))")
        case .authRevoked: return IOSL10n.string("Revoked — re-pair")
        case .unreachable: return IOSL10n.string("Unreachable")
        }
    }
}

struct IOSHostDetailSheet: View {
    @Bindable var model: IOSAppModel
    let host: HostDescriptor
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let diag = model.remoteHosts.diagnosis(for: host.id)
        let dash = model.dashboard(for: host)
        return NavigationStack {
            List {
                Section("Connection") {
                    LabeledContent("Status", value: diagnosisSummary(diag))
                    LabeledContent("Role", value: IOSL10n.roleLabel(host.role))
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
                            Text(verbatim: route.baseURL.absoluteString)
                                .font(.system(.footnote, design: .monospaced))
                            Text(IOSL10n.string("\(IOSL10n.routeKindLabel(route.kind)) · priority \(route.priority)"))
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
                                    Text(verbatim: device.deviceName)
                                        .font(.subheadline.weight(.medium))
                                    Text(verbatim: "\(IOSL10n.platformLabel(device.platform)) · \(IOSL10n.roleLabel(device.role))")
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
        case .idle: return IOSL10n.string("Idle")
        case .connecting(let url):
            let hostText = url?.host ?? ""
            return hostText.isEmpty ? IOSL10n.string("Connecting…") : IOSL10n.string("Connecting \(hostText)")
        case .live(let url):
            let endpoint = url.host ?? url.absoluteString
            return IOSL10n.string("Live via \(endpoint)")
        case .probing: return IOSL10n.string("Probing connection…")
        case .reconnecting(let attempt, let reason):
            return IOSL10n.string("Reconnecting (#\(attempt)): \(IOSL10n.localizeActionMessage(reason))")
        case .authRevoked(let message):
            return IOSL10n.string("Revoked: \(IOSL10n.localizeActionMessage(message))")
        case .unreachable(_, let error):
            return IOSL10n.string("Unreachable: \(IOSL10n.localizeActionMessage(error))")
        }
    }
}

struct IOSPairHostSheet: View {
    enum Mode: String, CaseIterable, Identifiable {
        case uri
        case manual
        var id: String { rawValue }

        var title: String {
            switch self {
            case .uri: return IOSL10n.string("Pairing URI / QR")
            case .manual: return IOSL10n.string("URL & 6-Digit Code")
            }
        }
    }

    @Bindable var model: IOSAppModel
    var prefilledURI: String?
    var onPaired: (HostDescriptor) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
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
        let _ = locale
        NavigationStack {
            Form {
                Section {
                    Picker("Pairing Method", selection: $mode) {
                        ForEach(Mode.allCases) { m in
                            Text(verbatim: m.title).tag(m)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                if mode == .uri {
                    Section("Pairing URI") {
                        TextField("", text: $pairingURI, prompt: Text(verbatim: "pie-pair://v1?host=...&code=..."), axis: .vertical)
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
                        TextField("", text: $manualURL, prompt: Text(verbatim: "https://macbook.tailnet.ts.net:7432"))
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
                                        Text(verbatim: candidate.serviceName)
                                            .font(.subheadline.weight(.medium))
                                            .foregroundStyle(.primary)
                                        Text(verbatim: candidate.baseURL?.absoluteString ?? candidate.scheme)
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
                        Text(verbatim: errorMessage)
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
                    Button(isPairing ? IOSL10n.string("Pairing…") : IOSL10n.string("Pair")) {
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
                    errorMessage = IOSL10n.string("Enter a valid http:// or https:// host URL.")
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
            errorMessage = IOSL10n.localizeError(error)
        }
    }
}
