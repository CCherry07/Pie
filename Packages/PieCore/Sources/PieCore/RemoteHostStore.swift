//
//  RemoteHostStore.swift
//  PieCore
//
//  Observable multi-host registry persisting paired `HostDescriptor`s (metadata
//  in JSON, secret device tokens in `RemoteTokenStore`) and managing active
//  `RemoteConnectionSupervisor` instances for both macOS and iOS apps.
//

import Foundation
import Observation

public enum ActiveHostSelection: Equatable, Hashable, Sendable {
    case local
    case remote(hostID: String)

    public var remoteHostID: String? {
        if case .remote(let id) = self { return id }
        return nil
    }
}

@Observable
@MainActor
public final class RemoteHostStore {
    public private(set) var hosts: [HostDescriptor] = []
    public var activeSelection: ActiveHostSelection = .local
    public private(set) var diagnosesByHostID: [String: ConnectionDiagnosis] = [:]

    private let storageURL: URL?
    private let tokenStore: any RemoteTokenStore
    private var supervisors: [String: RemoteConnectionSupervisor] = [:]

    public init(
        storageURL: URL? = nil,
        tokenStore: any RemoteTokenStore = KeychainTokenStore()
    ) {
        self.storageURL = storageURL
        self.tokenStore = tokenStore
        loadFromDisk()
    }

    public var activeRemoteHost: HostDescriptor? {
        guard case .remote(let hostID) = activeSelection else { return nil }
        return hosts.first(where: { $0.id == hostID })
    }

    public func diagnosis(for hostID: String) -> ConnectionDiagnosis {
        diagnosesByHostID[hostID] ?? .idle
    }

    public func supervisor(for hostID: String) -> RemoteConnectionSupervisor? {
        if let existing = supervisors[hostID] {
            return existing
        }
        guard let host = hosts.first(where: { $0.id == hostID }) else {
            return nil
        }
        let sup = RemoteConnectionSupervisor(
            host: host,
            tokenStore: tokenStore,
            onDiagnosisChanged: { [weak self] next in
                Task { @MainActor [weak self] in
                    self?.diagnosesByHostID[hostID] = next
                }
            }
        )
        supervisors[hostID] = sup
        return sup
    }

    /// Pairs a new remote `pi-daemon` host using a `pie-pair://v1` URI (from QR scan or copy/paste).
    @discardableResult
    public func pair(
        pairingURI rawURI: String,
        deviceName: String,
        displayNameOverride: String? = nil,
        platform: RemoteDevicePlatform = .current
    ) async throws -> HostDescriptor {
        let parsed = try RemotePairingURI.parse(rawURI)
        return try await pair(
            routeURLs: parsed.routes,
            code: parsed.code,
            certPin: parsed.certPin,
            deviceName: deviceName,
            displayNameOverride: displayNameOverride,
            platform: platform
        )
    }

    /// Pairs a remote host given explicit route URLs and a 6-digit pairing code.
    @discardableResult
    public func pair(
        routeURLs: [URL],
        code: String,
        certPin: String? = nil,
        deviceName: String,
        displayNameOverride: String? = nil,
        platform: RemoteDevicePlatform = .current
    ) async throws -> HostDescriptor {
        guard !routeURLs.isEmpty else {
            throw RemotePairingURI.ParseError.missingRoutes
        }
        var lastError: Error = RemoteGatewayError.networkError("Could not reach any host route.")
        var redeemed: RedeemPairResponse?

        for url in routeURLs {
            let client = RemoteGatewayClient(
                baseURL: url,
                bearerToken: nil,
                certSPKIFingerprint: certPin,
                timeoutInterval: 10
            )
            do {
                redeemed = try await client.redeemPairingCode(
                    code: code,
                    deviceName: deviceName,
                    platform: platform
                )
                break
            } catch let err as RemoteGatewayError where err.isAuthFailure {
                throw err
            } catch {
                lastError = error
            }
        }

        guard let response = redeemed else {
            throw lastError
        }

        try tokenStore.saveToken(response.deviceToken, for: response.hostId)

        var mergedURLs: [URL] = routeURLs
        for raw in response.hostInfo.routes {
            if let url = URL(string: raw), !mergedURLs.contains(url) {
                mergedURLs.append(url)
            }
        }
        let routes = mergedURLs.enumerated().map { idx, url in
            HostRoute.inferred(from: url, index: idx)
        }
        let descriptor = HostDescriptor(
            id: response.hostId,
            displayName: displayNameOverride?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                ? displayNameOverride!.trimmingCharacters(in: .whitespacesAndNewlines)
                : response.hostInfo.hostname,
            hostname: response.hostInfo.hostname,
            os: response.hostInfo.os,
            arch: response.hostInfo.arch,
            serverVersion: response.hostInfo.serverVersion,
            certSPKIFingerprint: response.hostInfo.certSpkiFingerprint ?? certPin,
            routes: routes,
            capabilities: HostCapabilities(serverCapabilityNames: response.hostInfo.capabilities),
            deviceId: response.device.deviceId,
            deviceName: response.device.deviceName,
            role: response.device.role,
            scopes: response.device.scopes
        )

        upsertHost(descriptor)
        if let sup = supervisor(for: descriptor.id) {
            await sup.start()
        }
        return descriptor
    }

    public func upsertHost(_ host: HostDescriptor) {
        if let existing = supervisors.removeValue(forKey: host.id) {
            Task { await existing.stop() }
        }
        if let idx = hosts.firstIndex(where: { $0.id == host.id }) {
            hosts[idx] = host
        } else {
            hosts.append(host)
        }
        persistToDisk()
    }

    /// Updates a paired host's user-facing display name without interrupting its active connection supervisor.
    @discardableResult
    public func renameHost(id: String, displayName: String) -> Bool {
        let trimmed = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              let idx = hosts.firstIndex(where: { $0.id == id }) else {
            return false
        }
        guard hosts[idx].displayName != trimmed else { return true }
        hosts[idx].displayName = trimmed
        persistToDisk()
        return true
    }

    public func removeHost(id: String, revokeRemotely: Bool = true) async {
        if revokeRemotely,
           let host = hosts.first(where: { $0.id == id }),
           let sup = supervisors[id],
           let client = try? await sup.makeRestClient() {
            _ = try? await client.revokeDevice(host.deviceId)
        }
        if let sup = supervisors.removeValue(forKey: id) {
            await sup.stop()
        }
        tokenStore.deleteToken(for: id)
        hosts.removeAll { $0.id == id }
        diagnosesByHostID.removeValue(forKey: id)
        if activeSelection == .remote(hostID: id) {
            activeSelection = .local
        }
        persistToDisk()
    }

    public func notifyApplicationDidBecomeActive() {
        for sup in supervisors.values {
            Task { await sup.handleApplicationDidBecomeActive() }
        }
    }

    // MARK: - Persistence

    private func loadFromDisk() {
        guard let storageURL, let data = try? Data(contentsOf: storageURL) else { return }
        if let decoded = try? JSONDecoder().decode([HostDescriptor].self, from: data) {
            self.hosts = decoded
        }
    }

    private func persistToDisk() {
        guard let storageURL else { return }
        let dir = storageURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(hosts) {
            try? data.write(to: storageURL, options: .atomic)
        }
    }
}
