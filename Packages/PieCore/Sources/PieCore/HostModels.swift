//
//  HostModels.swift
//  PieCore
//
//  Multi-host descriptors, prioritized routes, capabilities, scopes, and
//  `pie-pair://v1` pairing URI parsing shared between macOS and iOS clients.
//

import Foundation

public enum RemoteDevicePlatform: String, Codable, Hashable, Sendable {
    case ios
    case ipados
    case macos
    case cli
    case other

    public static var current: RemoteDevicePlatform {
        #if os(macOS)
        return .macos
        #elseif os(iOS)
        return .ios
        #else
        return .other
        #endif
    }
}

public enum RemoteDeviceRole: String, Codable, Hashable, Sendable, CaseIterable {
    case owner
    case approver
    case observer
}

public enum RemoteScope: String, Codable, Hashable, Sendable {
    case hostRead = "host:read"
    case sessionRead = "session:read"
    case sessionWrite = "session:write"
    case approvalDecide = "approval:decide"
    case gitRead = "git:read"
    case gitWrite = "git:write"
    case filesRead = "files:read"
    case filesWrite = "files:write"
    case permissionMode = "permission:mode"
    case adminPair = "admin:pair"
}

public struct HostCapabilities: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }

    public static let localFilesystem      = HostCapabilities(rawValue: 1 << 0)
    public static let embeddedPTY          = HostCapabilities(rawValue: 1 << 1)
    public static let developerBrowser     = HostCapabilities(rawValue: 1 << 2)
    public static let remoteTransport      = HostCapabilities(rawValue: 1 << 3)
    public static let interactiveRPC       = HostCapabilities(rawValue: 1 << 4)
    public static let wsMultiplex          = HostCapabilities(rawValue: 1 << 5)
    public static let seqReplay            = HostCapabilities(rawValue: 1 << 6)
    public static let gitRead              = HostCapabilities(rawValue: 1 << 7)
    public static let gitWrite             = HostCapabilities(rawValue: 1 << 8)
    public static let filesRead            = HostCapabilities(rawValue: 1 << 9)
    public static let blobs                = HostCapabilities(rawValue: 1 << 10)
    public static let daemonBackgroundSync = HostCapabilities(rawValue: 1 << 11)
    public static let gitBranchReview      = HostCapabilities(rawValue: 1 << 12)
    public static let isolatedSidecar      = HostCapabilities(rawValue: 1 << 13)

    public static let localMacOS: HostCapabilities = [
        .localFilesystem, .embeddedPTY, .developerBrowser,
        .interactiveRPC, .gitRead, .gitWrite, .filesRead,
    ]

    public init(serverCapabilityNames: [String]) {
        var result: HostCapabilities = []
        for name in serverCapabilityNames {
            switch name {
            case "remote_transport": result.insert(.remoteTransport)
            case "interactive_rpc": result.insert(.interactiveRPC)
            case "ws_multiplex": result.insert(.wsMultiplex)
            case "seq_replay": result.insert(.seqReplay)
            case "git_read": result.insert(.gitRead)
            case "git_write": result.insert(.gitWrite)
            case "files_read": result.insert(.filesRead)
            case "blobs": result.insert(.blobs)
            case "daemon_background_sync": result.insert(.daemonBackgroundSync)
            case "git_branch_review": result.insert(.gitBranchReview)
            case "isolated_sidecar": result.insert(.isolatedSidecar)
            default: break
            }
        }
        self = result
    }
}

public struct HostRoute: Identifiable, Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case lanBonjour
        case lanDirect
        case tailscale
        case httpsCustom
        case relay
    }

    public var id: UUID
    public var kind: Kind
    public var baseURL: URL
    public var priority: Int

    public init(id: UUID = UUID(), kind: Kind, baseURL: URL, priority: Int) {
        self.id = id
        self.kind = kind
        self.baseURL = baseURL
        self.priority = priority
    }

    /// Infers route kind and sensible priority order from a URL advertised by `pi-daemon`.
    public static func inferred(from url: URL, index: Int = 0) -> HostRoute {
        let host = (url.host ?? "").lowercased()
        let kind: Kind
        let basePriority: Int
        if host.hasSuffix(".local") {
            kind = .lanBonjour
            basePriority = 10
        } else if host == "127.0.0.1" || host == "localhost"
            || host.hasPrefix("192.168.") || host.hasPrefix("10.")
            || host.hasPrefix("172.16.")
        {
            kind = .lanDirect
            basePriority = 20
        } else if host.hasSuffix(".ts.net") || host.hasPrefix("100.") {
            kind = .tailscale
            basePriority = 30
        } else {
            kind = .httpsCustom
            basePriority = 40
        }
        return HostRoute(kind: kind, baseURL: url, priority: basePriority + index)
    }
}

/// Durable identity and multi-route connectivity record for one paired remote `pi-daemon` host.
public struct HostDescriptor: Identifiable, Codable, Hashable, Sendable {
    public var id: String // hostId
    public var displayName: String
    public var hostname: String
    public var os: String
    public var arch: String
    public var serverVersion: String
    public var certSPKIFingerprint: String?
    public var routes: [HostRoute]
    public var capabilities: HostCapabilities
    public var deviceId: String
    public var deviceName: String
    public var role: RemoteDeviceRole
    public var scopes: [RemoteScope]
    public var pairedAt: Date

    public init(
        id: String,
        displayName: String,
        hostname: String,
        os: String,
        arch: String,
        serverVersion: String,
        certSPKIFingerprint: String? = nil,
        routes: [HostRoute],
        capabilities: HostCapabilities,
        deviceId: String,
        deviceName: String,
        role: RemoteDeviceRole,
        scopes: [RemoteScope],
        pairedAt: Date = Date()
    ) {
        self.id = id
        self.displayName = displayName
        self.hostname = hostname
        self.os = os
        self.arch = arch
        self.serverVersion = serverVersion
        self.certSPKIFingerprint = certSPKIFingerprint
        self.routes = routes.sorted { $0.priority < $1.priority }
        self.capabilities = capabilities
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.role = role
        self.scopes = scopes
        self.pairedAt = pairedAt
    }

    public var sortedRoutes: [HostRoute] {
        routes.sorted { $0.priority < $1.priority }
    }

    public func hasScope(_ scope: RemoteScope) -> Bool {
        scopes.contains(scope)
    }
}

/// Parsed `pie-pair://v1?host=...&code=...&exp=...&pin=...&route=...` pairing payload.
public struct RemotePairingURI: Equatable, Hashable, Sendable {
    public var hostID: String
    public var code: String
    public var expiresAtMs: Int64?
    public var certPin: String?
    public var routes: [URL]

    public init(
        hostID: String,
        code: String,
        expiresAtMs: Int64? = nil,
        certPin: String? = nil,
        routes: [URL]
    ) {
        self.hostID = hostID
        self.code = code
        self.expiresAtMs = expiresAtMs
        self.certPin = certPin
        self.routes = routes
    }

    public enum ParseError: LocalizedError, Equatable {
        case invalidScheme
        case missingHostID
        case invalidCode
        case missingRoutes

        public var errorDescription: String? {
            switch self {
            case .invalidScheme:
                return "Pairing URI must start with `pie-pair://v1`."
            case .missingHostID:
                return "Pairing URI is missing the `host` parameter."
            case .invalidCode:
                return "Pairing code must be a 6-digit number."
            case .missingRoutes:
                return "Pairing URI does not contain any valid host route URL."
            }
        }
    }

    public static func parse(_ raw: String) throws -> RemotePairingURI {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              components.scheme?.lowercased() == "pie-pair",
              (components.host?.lowercased() == "v1" || components.path == "/v1") else {
            throw ParseError.invalidScheme
        }
        let items = components.queryItems ?? []
        guard let hostID = items.first(where: { $0.name == "host" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              !hostID.isEmpty else {
            throw ParseError.missingHostID
        }
        guard let code = items.first(where: { $0.name == "code" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines),
              code.count == 6,
              code.allSatisfy(\.isASCII),
              code.allSatisfy(\.isNumber) else {
            throw ParseError.invalidCode
        }
        let exp = items.first(where: { $0.name == "exp" })?.value.flatMap(Int64.init)
        let pin = items.first(where: { $0.name == "pin" })?.value?.trimmingCharacters(in: .whitespacesAndNewlines)
        let routes: [URL] = items
            .filter { $0.name == "route" }
            .compactMap(\.value)
            .compactMap { URL(string: $0) }
            .filter { $0.scheme == "http" || $0.scheme == "https" }
        guard !routes.isEmpty else {
            throw ParseError.missingRoutes
        }
        return RemotePairingURI(
            hostID: hostID,
            code: code,
            expiresAtMs: exp,
            certPin: (pin?.isEmpty == false) ? pin : nil,
            routes: routes
        )
    }
}
