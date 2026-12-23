//
//  RemoteHostsCatalog.swift
//  PiCode
//
//  Shared observable snapshot of remote hosts' workspaces, recent sessions,
//  and pending approvals so the sidebar, footer popover, and Settings console
//  stay in sync without duplicating network fetches.
//

import Foundation
import Observation
import PieCore
import SwiftUI

enum RemoteSettingsSection: String, CaseIterable, Identifiable, Sendable {
    case thisMac
    case remoteHosts

    var id: String { rawValue }

    var title: String {
        switch self {
        case .thisMac: return L10n.string("This Mac & Devices")
        case .remoteHosts: return L10n.string("Remote Hosts")
        }
    }
}

@Observable
@MainActor
final class RemoteHostsCatalog {
    private(set) var projectsByHost: [String: [RemoteProjectSummary]] = [:]
    private(set) var sessionsByHost: [String: [RemoteUnifiedSessionSummary]] = [:]
    private(set) var approvalsByHost: [String: [RemoteUnifiedApprovalItem]] = [:]
    private(set) var loadingHosts: Set<String> = []
    private(set) var hostErrors: [String: String] = [:]

    func projects(for hostID: String) -> [RemoteProjectSummary] {
        projectsByHost[hostID] ?? []
    }

    func sessions(for hostID: String) -> [RemoteUnifiedSessionSummary] {
        sessionsByHost[hostID] ?? []
    }

    func approvals(for hostID: String) -> [RemoteUnifiedApprovalItem] {
        approvalsByHost[hostID] ?? []
    }

    func isLoading(_ hostID: String) -> Bool {
        loadingHosts.contains(hostID)
    }

    func error(for hostID: String) -> String? {
        hostErrors[hostID]
    }

    func refresh(host: HostDescriptor, remoteHosts: RemoteHostStore) async {
        guard let sup = remoteHosts.supervisor(for: host.id) else { return }
        guard !loadingHosts.contains(host.id) else { return }
        loadingHosts.insert(host.id)
        hostErrors.removeValue(forKey: host.id)
        defer { loadingHosts.remove(host.id) }

        await sup.start()
        do {
            let client = try await sup.makeRestClient()
            async let projects = client.listProjects()
            async let sessions = client.listSessions()
            async let approvals = client.listApprovals()
            let (p, s, a) = try await (projects, sessions, approvals)
            projectsByHost[host.id] = p
            sessionsByHost[host.id] = s
            approvalsByHost[host.id] = a
        } catch {
            hostErrors[host.id] = error.localizedDescription
        }
    }

    func refreshAll(hosts: [HostDescriptor], remoteHosts: RemoteHostStore) async {
        let tasks = hosts.map { host in
            Task { @MainActor in
                await self.refresh(host: host, remoteHosts: remoteHosts)
            }
        }
        for task in tasks {
            await task.value
        }
    }

    func clear(hostID: String) {
        projectsByHost.removeValue(forKey: hostID)
        sessionsByHost.removeValue(forKey: hostID)
        approvalsByHost.removeValue(forKey: hostID)
        loadingHosts.remove(hostID)
        hostErrors.removeValue(forKey: hostID)
    }
}

// MARK: - Shared Remote UI Presentation Helpers

@MainActor
enum RemoteUIStyle {
    static func roleLabel(_ role: RemoteDeviceRole) -> String {
        switch role {
        case .owner: return L10n.string("Owner")
        case .approver: return L10n.string("Approver")
        case .observer: return L10n.string("Observer")
        }
    }

    static func platformSymbol(_ platform: RemoteDevicePlatform) -> String {
        switch platform {
        case .ios: return "iphone"
        case .ipados: return "ipad"
        case .macos: return "laptopcomputer"
        case .cli: return "terminal"
        case .other: return "desktopcomputer"
        }
    }

    static func hostSymbol(os: String) -> String {
        let lower = os.lowercased()
        if lower.contains("mac") || lower.contains("darwin") {
            return "laptopcomputer"
        }
        if lower.contains("linux") {
            return "server.rack"
        }
        return "desktopcomputer"
    }

    static func statusColor(for diagnosis: ConnectionDiagnosis) -> Color {
        switch diagnosis {
        case .live: return .green
        case .connecting, .probing, .reconnecting: return .orange
        case .authRevoked, .unreachable: return .red
        case .idle: return .secondary
        }
    }

    static func statusLabel(for diagnosis: ConnectionDiagnosis) -> String {
        switch diagnosis {
        case .idle: return L10n.string("Idle")
        case .connecting: return L10n.string("Connecting…")
        case .live: return L10n.string("Live")
        case .probing: return L10n.string("Checking…")
        case .reconnecting(let attempt, _): return L10n.string("Reconnecting (#\(attempt))")
        case .authRevoked: return L10n.string("Revoked")
        case .unreachable: return L10n.string("Unreachable")
        }
    }

    static func routeKindLabel(_ kind: HostRoute.Kind) -> String {
        switch kind {
        case .lanBonjour: return "Bonjour"
        case .lanDirect: return L10n.string("LAN")
        case .tailscale: return "Tailscale"
        case .httpsCustom: return "HTTPS"
        case .relay: return L10n.string("Relay")
        }
    }

    static func relativeDateString(_ date: Date?, now: Date = Date()) -> String? {
        guard let date else { return nil }
        let delta = now.timeIntervalSince(date)
        if delta >= -5 && delta < 45 {
            return L10n.string("Just now")
        }
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .abbreviated
        formatter.locale = AppLocalization.effectiveLocale
        return formatter.localizedString(for: date, relativeTo: now)
    }
}
