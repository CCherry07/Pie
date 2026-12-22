//
//  RuntimeContracts.swift
//  PieCore
//
//  Platform-independent runtime lifecycle types, Keychain token storage, and
//  TLS certificate fingerprint pinning delegate shared across macOS and iOS.
//

import CryptoKit
import Foundation
import Security

/// Platform-independent replacement for `Process.TerminationReason` in `AgentRuntime`.
public enum RuntimeDisconnectReason: Equatable, Hashable, Sendable {
    case normalExit(Int32)
    case uncaughtSignal(Int32)
    case hostStopped
    case networkLost(String)
    case authRevoked
    case leaseReleased
}

/// Live connectivity state for a remote (or local) runtime channel.
public enum RuntimeConnectionState: Equatable, Hashable, Sendable {
    case disconnected
    case connecting
    case syncingSnapshot
    case live(epoch: UInt64, seq: UInt64)
    case reconnecting(attempt: Int, reason: String)
}

/// User-facing structured diagnostics produced by `RemoteConnectionSupervisor`.
public enum ConnectionDiagnosis: Equatable, Sendable {
    case idle
    case connecting(routeURL: URL?)
    case live(routeURL: URL)
    case probing(routeURL: URL)
    case reconnecting(attempt: Int, reason: String)
    case authRevoked(message: String)
    case unreachable(attemptedRoutes: [URL], lastError: String)

    public var isHealthy: Bool {
        if case .live = self { return true }
        return false
    }
}

// MARK: - Token Storage

public protocol RemoteTokenStore: Sendable {
    func loadToken(for hostID: String) -> String?
    func saveToken(_ token: String, for hostID: String) throws
    func deleteToken(for hostID: String)
}

/// Cross-platform Apple Keychain token store (macOS & iOS).
public final class KeychainTokenStore: RemoteTokenStore, @unchecked Sendable {
    private let service: String

    public init(service: String = "com.pi-rs.pie.remote-device-token") {
        self.service = service
    }

    public func loadToken(for hostID: String) -> String? {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: hostID,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    public func saveToken(_ token: String, for hostID: String) throws {
        deleteToken(for: hostID)
        let data = Data(token.utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: hostID,
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw NSError(
                domain: NSOSStatusErrorDomain,
                code: Int(status),
                userInfo: [NSLocalizedDescriptionKey: "Keychain save failed (status \(status))."]
            )
        }
    }

    public func deleteToken(for hostID: String) {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: hostID,
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// Thread-safe in-memory token store for tests and previews.
public final class InMemoryTokenStore: RemoteTokenStore, @unchecked Sendable {
    private let lock = NSLock()
    private var tokens: [String: String] = [:]

    public init() {}

    public func loadToken(for hostID: String) -> String? {
        lock.withLock { tokens[hostID] }
    }

    public func saveToken(_ token: String, for hostID: String) throws {
        lock.withLock { tokens[hostID] = token }
    }

    public func deleteToken(for hostID: String) {
        _ = lock.withLock { tokens.removeValue(forKey: hostID) }
    }
}

// MARK: - TLS Certificate Fingerprint Pinning

/// `URLSessionDelegate` enforcing leaf certificate `sha256:<hex>` pinning when a host
/// uses a self-signed LAN certificate encoded in its `pie-pair://v1` QR payload.
public final class PinnedTLSSessionDelegate: NSObject, URLSessionDelegate, @unchecked Sendable {
    private let expectedFingerprint: String?

    public init(expectedFingerprint: String?) {
        self.expectedFingerprint = expectedFingerprint?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
    }

    public func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        guard let expected = expectedFingerprint, !expected.isEmpty else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate],
              let leaf = chain.first else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        let der = SecCertificateCopyData(leaf) as Data
        let digest = SHA256.hash(data: der)
        let actual = "sha256:" + digest.map { String(format: "%02x", $0) }.joined()
        if actual == expected {
            completionHandler(.useCredential, URLCredential(trust: serverTrust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
