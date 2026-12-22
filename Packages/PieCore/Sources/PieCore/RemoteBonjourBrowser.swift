//
//  RemoteBonjourBrowser.swift
//  PieCore
//
//  Cross-platform Apple Network.framework (`NWBrowser`) discovery for nearby
//  `pi-daemon` hosts advertising `_pie-daemon._tcp` on the local network.
//

import Foundation
import Network
import Observation

public struct DiscoveredLanHost: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var serviceName: String
    public var hostID: String?
    public var scheme: String
    public var resolvedHost: String?
    public var port: UInt16?
    public var certPin: String?

    public var baseURL: URL? {
        let host: String
        if let resolvedHost, !resolvedHost.isEmpty {
            host = resolvedHost.contains(":") && !resolvedHost.hasPrefix("[")
                ? "[\(resolvedHost)]"
                : resolvedHost
        } else {
            let sanitized = serviceName.replacingOccurrences(of: " ", with: "-")
            host = sanitized.hasSuffix(".local") ? sanitized : "\(sanitized).local"
        }
        if let port {
            return URL(string: "\(scheme)://\(host):\(port)")
        }
        return URL(string: "\(scheme)://\(host)")
    }

    public init(
        id: String,
        serviceName: String,
        hostID: String? = nil,
        scheme: String = "https",
        resolvedHost: String? = nil,
        port: UInt16? = nil,
        certPin: String? = nil
    ) {
        self.id = id
        self.serviceName = serviceName
        self.hostID = hostID
        self.scheme = scheme
        self.resolvedHost = resolvedHost
        self.port = port
        self.certPin = certPin
    }
}

/// Discovers nearby `pi-daemon` Remote Gateways over LAN Bonjour (`_pie-daemon._tcp`).
@Observable
@MainActor
public final class RemoteBonjourBrowser {
    public static let serviceType = "_pie-daemon._tcp"

    public private(set) var discoveredHosts: [DiscoveredLanHost] = []
    public private(set) var isSearching = false
    public private(set) var lastError: String?

    private var browser: NWBrowser?
    private let queue = DispatchQueue(label: "com.pi-rs.pie.bonjour-browser")
    private var activeProbes: [String: NWConnection] = [:]

    public init() {}

    public func start() {
        guard browser == nil else { return }
        lastError = nil

        let descriptor = NWBrowser.Descriptor.bonjourWithTXTRecord(
            type: Self.serviceType,
            domain: "local."
        )
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        let newBrowser = NWBrowser(for: descriptor, using: params)

        newBrowser.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self else { return }
                switch state {
                case .ready:
                    self.isSearching = true
                case .failed(let error):
                    self.isSearching = false
                    self.lastError = error.localizedDescription
                case .cancelled:
                    self.isSearching = false
                default:
                    break
                }
            }
        }

        newBrowser.browseResultsChangedHandler = { [weak self] results, _ in
            let parsed = results.compactMap { Self.parseResult($0) }
            Task { @MainActor [weak self] in
                self?.reconcile(parsed)
            }
        }

        self.browser = newBrowser
        newBrowser.start(queue: queue)
    }

    public func stop() {
        browser?.cancel()
        browser = nil
        for conn in activeProbes.values {
            conn.cancel()
        }
        activeProbes.removeAll()
        isSearching = false
    }

    private struct ParsedBrowseEntry: Sendable {
        var host: DiscoveredLanHost
        var endpoint: NWEndpoint
    }

    nonisolated private static func parseResult(_ result: NWBrowser.Result) -> ParsedBrowseEntry? {
        guard case .service(let name, let type, let domain, _) = result.endpoint else {
            return nil
        }
        var hostID: String?
        var scheme = "https"
        var certPin: String?

        if case .bonjour(let txt) = result.metadata {
            if let value = txt["host"], !value.isEmpty {
                hostID = value
            }
            if let value = txt["scheme"], (value == "http" || value == "https") {
                scheme = value
            }
            if let value = txt["pin"], !value.isEmpty {
                certPin = value
            }
        }

        let stableID = hostID ?? "\(name).\(type)\(domain)"
        let item = DiscoveredLanHost(
            id: stableID,
            serviceName: name,
            hostID: hostID,
            scheme: scheme,
            certPin: certPin
        )
        return ParsedBrowseEntry(host: item, endpoint: result.endpoint)
    }

    private func reconcile(_ entries: [ParsedBrowseEntry]) {
        let existingByID = Dictionary(uniqueKeysWithValues: discoveredHosts.map { ($0.id, $0) })
        var next: [DiscoveredLanHost] = []

        for entry in entries {
            var item = entry.host
            if let prev = existingByID[item.id] {
                item.resolvedHost = prev.resolvedHost
                item.port = prev.port
            }
            next.append(item)

            if item.resolvedHost == nil || item.port == nil {
                resolveEndpoint(id: item.id, endpoint: entry.endpoint)
            }
        }

        let validIDs = Set(next.map(\.id))
        for (id, conn) in activeProbes where !validIDs.contains(id) {
            conn.cancel()
            activeProbes.removeValue(forKey: id)
        }

        discoveredHosts = next.sorted {
            $0.serviceName.localizedCaseInsensitiveCompare($1.serviceName) == .orderedAscending
        }
    }

    private func resolveEndpoint(id: String, endpoint: NWEndpoint) {
        guard activeProbes[id] == nil else { return }
        let conn = NWConnection(to: endpoint, using: .tcp)
        activeProbes[id] = conn

        conn.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready:
                let resolved = conn.currentPath?.remoteEndpoint
                conn.cancel()
                Task { @MainActor [weak self] in
                    self?.applyResolvedEndpoint(id: id, remote: resolved)
                }
            case .failed, .cancelled:
                Task { @MainActor [weak self] in
                    self?.activeProbes.removeValue(forKey: id)
                }
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    private func applyResolvedEndpoint(id: String, remote: NWEndpoint?) {
        activeProbes.removeValue(forKey: id)
        guard case .hostPort(let host, let port) = remote else { return }

        let hostStr: String
        switch host {
        case .ipv4(let v4):
            hostStr = "\(v4)".split(separator: "%").first.map(String.init) ?? "\(v4)"
        case .ipv6(let v6):
            hostStr = "\(v6)".split(separator: "%").first.map(String.init) ?? "\(v6)"
        case .name(let name, _):
            hostStr = name
        @unknown default:
            return
        }

        if let idx = discoveredHosts.firstIndex(where: { $0.id == id }) {
            discoveredHosts[idx].resolvedHost = hostStr
            discoveredHosts[idx].port = port.rawValue
        }
    }
}
