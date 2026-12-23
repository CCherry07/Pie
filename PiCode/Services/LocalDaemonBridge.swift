//
//  LocalDaemonBridge.swift
//  PiCode
//
//  Controls this Mac's local `pi-daemon` Remote Gateway for Phase 4 Managed
//  Local Daemon Mode and seamless Mac <-> iPhone/iPad pairing via native
//  CoreImage QR codes.
//

import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import Darwin
import Foundation
import Observation
import PieCore

struct LocalDaemonRemoteGatewayStatus: Codable, Equatable, Sendable {
    var listenAddr: String
    var scheme: String
    var certSpkiFingerprint: String?
    var routes: [String]

    init(
        listenAddr: String,
        scheme: String,
        certSpkiFingerprint: String? = nil,
        routes: [String] = []
    ) {
        self.listenAddr = listenAddr
        self.scheme = scheme
        self.certSpkiFingerprint = certSpkiFingerprint
        self.routes = routes
    }

    enum CodingKeys: String, CodingKey {
        case listenAddr
        case scheme
        case certSpkiFingerprint
        case routes
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.listenAddr = try c.decode(String.self, forKey: .listenAddr)
        self.scheme = try c.decode(String.self, forKey: .scheme)
        self.certSpkiFingerprint = try c.decodeIfPresent(String.self, forKey: .certSpkiFingerprint)
        self.routes = try c.decodeIfPresent([String].self, forKey: .routes) ?? []
    }
}

struct LocalDaemonStatusReport: Codable, Equatable, Sendable {
    var running: Bool
    var pid: Int?
    var socketPath: String?
    var remoteGateway: LocalDaemonRemoteGatewayStatus?

    init(
        running: Bool,
        pid: Int? = nil,
        socketPath: String? = nil,
        remoteGateway: LocalDaemonRemoteGatewayStatus? = nil
    ) {
        self.running = running
        self.pid = pid
        self.socketPath = socketPath
        self.remoteGateway = remoteGateway
    }

    enum CodingKeys: String, CodingKey {
        case running
        case pid
        case socketPath
        case remoteGateway
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.pid = try c.decodeIfPresent(Int.self, forKey: .pid)
        self.socketPath = try c.decodeIfPresent(String.self, forKey: .socketPath)
        self.remoteGateway = try c.decodeIfPresent(LocalDaemonRemoteGatewayStatus.self, forKey: .remoteGateway)
        // `pi daemon status --json` omits `running` and returns `pid` when active.
        self.running = try c.decodeIfPresent(Bool.self, forKey: .running) ?? (self.pid != nil)
    }
}

struct LocalDaemonPairReport: Codable, Equatable, Sendable {
    var hostId: String
    var code: String
    var role: RemoteDeviceRole
    var issuedAtMs: Int64
    var expiresAtMs: Int64
    var remoteGateway: LocalDaemonRemoteGatewayStatus?
    var pairingUri: String
}

@Observable
@MainActor
final class LocalDaemonBridge {
    private(set) var status: LocalDaemonStatusReport?
    private(set) var devices: [RemoteDeviceRecord] = []
    private(set) var activePairReport: LocalDaemonPairReport?
    private(set) var activeQRImage: NSImage?
    private(set) var isBusy = false
    private(set) var lastError: String?

    var preferredPort: Int = 7432
    var useAutoTLS: Bool = true

    /// Active (non-revoked) devices sorted with the most recently used device first.
    var activeDevices: [RemoteDeviceRecord] {
        Self.sortedActiveDevices(from: devices)
    }

    static func sortedActiveDevices(from devices: [RemoteDeviceRecord]) -> [RemoteDeviceRecord] {
        devices
            .filter { !$0.isRevoked }
            .sorted { lhs, rhs in
                let lTime = max(lhs.lastUsedAtMs, lhs.createdAtMs)
                let rTime = max(rhs.lastUsedAtMs, rhs.createdAtMs)
                if lTime != rTime {
                    return lTime > rTime
                }
                return lhs.createdAtMs > rhs.createdAtMs
            }
    }

    func refreshStatus(installation: PiInstallation?) async {
        guard let installation else {
            status = nil
            return
        }
        lastError = nil
        let data: Data
        do {
            data = try await runPi(
                installation: installation,
                arguments: ["--no-extensions", "daemon", "status", "--json"]
            )
        } catch {
            // `daemon status` exits non-zero when stopped; report cleanly as not running.
            status = LocalDaemonStatusReport(running: false, pid: nil, remoteGateway: nil)
            devices = []
            return
        }

        do {
            let decoded = try JSONDecoder().decode(LocalDaemonStatusReport.self, from: data)
            status = decoded
            if decoded.running {
                await refreshDevices(installation: installation)
            } else {
                devices = []
            }
        } catch {
            lastError = "Failed to parse `pi daemon status --json`: \(error.localizedDescription)"
        }
    }

    func startLocalGateway(installation: PiInstallation?) async {
        guard let installation else {
            lastError = "Pi CLI is not installed on this Mac."
            return
        }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        let port = max(1024, min(65535, preferredPort))
        let scheme = useAutoTLS ? "https" : "http"
        var args = [
            "--no-extensions",
            "daemon", "start",
            "--direct",
            "--remote-addr", "0.0.0.0:\(port)",
            "--json",
        ]
        if useAutoTLS {
            args.append("--remote-tls-auto")
        }
        for ip in Self.advertisedIPv4Addresses() {
            args.append(contentsOf: ["--remote-route", "\(scheme)://\(ip):\(port)"])
        }
        args.append(contentsOf: ["--remote-route", "\(scheme)://127.0.0.1:\(port)"])

        do {
            _ = try await runPi(installation: installation, arguments: args)
            await refreshStatus(installation: installation)
        } catch {
            let message = error.localizedDescription
            await refreshStatus(installation: installation)
            if status?.remoteGateway == nil {
                lastError = message
            }
        }
    }

    func stopLocalDaemon(installation: PiInstallation?) async {
        guard let installation else { return }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        do {
            _ = try await runPi(
                installation: installation,
                arguments: ["--no-extensions", "daemon", "stop", "--json"]
            )
            activePairReport = nil
            activeQRImage = nil
            await refreshStatus(installation: installation)
        } catch {
            lastError = error.localizedDescription
        }
    }

    func issuePairingCode(
        installation: PiInstallation?,
        role: RemoteDeviceRole = .owner
    ) async {
        guard let installation else {
            lastError = "Pi CLI is not installed on this Mac."
            return
        }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        do {
            let data = try await runPi(
                installation: installation,
                arguments: [
                    "--no-extensions",
                    "daemon", "pair",
                    "--device",
                    "--role", role.rawValue,
                    "--json",
                ]
            )
            let report = try JSONDecoder().decode(LocalDaemonPairReport.self, from: data)
            activePairReport = report
            activeQRImage = Self.makeQRImage(from: report.pairingUri, size: 220)
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// Pairs macOS Pie itself with this Mac's local `pi-daemon` ("Managed Local
    /// Daemon Mode") so sessions created on Mac live in the same daemon and can
    /// be handed off live to iPhone / iPad.
    @discardableResult
    func attachThisMac(
        installation: PiInstallation?,
        remoteHosts: RemoteHostStore
    ) async -> HostDescriptor? {
        guard let installation else {
            lastError = "Pi CLI is not installed on this Mac."
            return nil
        }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        do {
            let data = try await runPi(
                installation: installation,
                arguments: [
                    "--no-extensions",
                    "daemon", "pair",
                    "--device",
                    "--role", "owner",
                    "--json",
                ]
            )
            let report = try JSONDecoder().decode(LocalDaemonPairReport.self, from: data)
            let deviceName = (Host.current().localizedName ?? "This Mac") + " (Local Pie)"
            let descriptor = try await remoteHosts.pair(
                pairingURI: report.pairingUri,
                deviceName: deviceName,
                displayNameOverride: "This Mac (Managed Daemon)",
                platform: .macos
            )
            await refreshDevices(installation: installation)
            return descriptor
        } catch {
            lastError = error.localizedDescription
            return nil
        }
    }

    func refreshDevices(installation: PiInstallation?) async {
        guard let installation else { return }
        do {
            let data = try await runPi(
                installation: installation,
                arguments: ["--no-extensions", "daemon", "devices", "list", "--json"]
            )
            let resp = try JSONDecoder().decode(RemoteDevicesListResponse.self, from: data)
            devices = resp.devices
        } catch {
            // Keep existing devices list if command fails transiently.
        }
    }

    func revokeDevice(id: String, installation: PiInstallation?) async {
        guard let installation else { return }
        do {
            _ = try await runPi(
                installation: installation,
                arguments: ["--no-extensions", "daemon", "devices", "revoke", id, "--json"]
            )
            devices.removeAll { $0.deviceId == id }
        } catch {
            lastError = error.localizedDescription
        }
    }

    func revokeDevices(ids: [String], installation: PiInstallation?) async {
        guard let installation, !ids.isEmpty else { return }
        isBusy = true
        lastError = nil
        defer { isBusy = false }

        var firstError: String?
        for id in ids {
            do {
                _ = try await runPi(
                    installation: installation,
                    arguments: ["--no-extensions", "daemon", "devices", "revoke", id, "--json"]
                )
                devices.removeAll { $0.deviceId == id }
            } catch {
                if firstError == nil {
                    firstError = error.localizedDescription
                }
            }
        }
        if let firstError {
            lastError = firstError
        }
        await refreshDevices(installation: installation)
    }

    // MARK: - Subprocess & Helpers

    private func runPi(installation: PiInstallation, arguments: [String]) async throws -> Data {
        let executableURL = installation.executableURL
        let shellPath = installation.shellPath

        return try await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = executableURL
            process.arguments = arguments
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            var env = ProcessInfo.processInfo.environment
            if let shellPath, !shellPath.isEmpty {
                env["PATH"] = shellPath
            }
            process.environment = env

            let stdout = Pipe()
            let stderr = Pipe()
            process.standardOutput = stdout
            process.standardError = stderr

            try process.run()
            let outData = stdout.fileHandleForReading.readDataToEndOfFile()
            let errData = stderr.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()

            guard process.terminationStatus == 0 else {
                let errText = String(data: errData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let fallback = String(data: outData, encoding: .utf8)?
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                let message = (errText?.isEmpty == false ? errText : fallback)
                    ?? "pi daemon command exited with status \(process.terminationStatus)"
                throw NSError(
                    domain: "LocalDaemonBridge",
                    code: Int(process.terminationStatus),
                    userInfo: [NSLocalizedDescriptionKey: message]
                )
            }
            return outData
        }.value
    }

    static func makeQRImage(from text: String, size: CGFloat) -> NSImage? {
        guard let data = text.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "M"
        guard let ciImage = filter.outputImage else { return nil }

        let scaleX = size / ciImage.extent.width
        let scaleY = size / ciImage.extent.height
        let scaled = ciImage.transformed(by: CGAffineTransform(scaleX: scaleX, y: scaleY))
        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: size, height: size))
    }

    static func primaryLANIPv4Address() -> String? {
        advertisedIPv4Addresses().first
    }

    /// Returns active non-loopback IPv4 addresses in client reachability order:
    /// primary Wi-Fi/Ethernet (`en0`/`en1`) first, followed by VPN/overlay tunnel
    /// interfaces (`utun*`, e.g., Tailscale or corporate VPN) and other non-link-local NICs.
    static func advertisedIPv4Addresses() -> [String] {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return [] }
        defer { freeifaddrs(ifaddr) }

        var primary: [String] = []
        var tunnels: [String] = []
        var others: [String] = []
        var seen: Set<String> = []

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let flags = Int32(current.pointee.ifa_flags)
            let isUp = (flags & IFF_UP) != 0
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = current.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: current.pointee.ifa_name)
                var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(
                    addr,
                    socklen_t(addr.pointee.sa_len),
                    &hostname,
                    socklen_t(hostname.count),
                    nil,
                    0,
                    NI_NUMERICHOST
                ) == 0 {
                    let ip = String(cString: hostname)
                    if !ip.hasPrefix("169.254."), seen.insert(ip).inserted {
                        if name == "en0" || name == "en1" {
                            primary.append(ip)
                        } else if name.hasPrefix("utun") {
                            tunnels.append(ip)
                        } else {
                            others.append(ip)
                        }
                    }
                }
            }
            ptr = current.pointee.ifa_next
        }
        return primary + tunnels + others
    }
}
