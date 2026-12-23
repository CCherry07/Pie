//
//  IOSAppModel.swift
//  PiCodeIOS
//
//  Central @Observable coordinator for the iOS / iPadOS Pie client: manages
//  paired hosts, per-host dashboards, cached live session stores, deep-link
//  `pie-pair://v1` onboarding, and scene-phase zombie-socket probing.
//

import Foundation
import Observation
import PieCore
import SwiftUI

struct ActiveRemoteSessionRoute: Identifiable, Hashable, Sendable {
    var hostID: String
    var sessionID: String
    var cwd: String
    var profile: RemoteSessionProfile
    var title: String?

    var id: String { "\(hostID)::\(sessionID)" }
}

@Observable
@MainActor
final class IOSAppModel {
    let remoteHosts: RemoteHostStore
    let speechDictation = IOSSpeechDictationController()

    var selectedHostID: String?
    var activeSessionRoute: ActiveRemoteSessionRoute?
    var pendingPairingURI: String?
    var isPairSheetPresented = false
    var isSettingsSheetPresented = false

    var language: IOSAppLanguage {
        didSet {
            IOSLocalization.saveLanguage(language, to: defaults)
        }
    }

    var appearance: IOSAppAppearance {
        didSet {
            IOSLocalization.saveAppearance(appearance, to: defaults)
        }
    }

    var thinkingDisplayMode: RemoteThinkingDisplayMode {
        didSet {
            IOSLocalization.saveThinkingDisplayMode(thinkingDisplayMode, to: defaults)
        }
    }

    var dictationLocale: IOSSpeechLocaleOption {
        didSet {
            IOSLocalization.saveDictationLocale(dictationLocale, to: defaults)
        }
    }

    var dictationPreferOnDevice: Bool {
        didSet {
            IOSLocalization.saveDictationPreferOnDevice(dictationPreferOnDevice, to: defaults)
        }
    }

    private let defaults: UserDefaults
    private var dashboardsByHostID: [String: RemoteHostDashboardStore] = [:]
    private var sessionStoresByKey: [String: RemoteSessionStore] = [:]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedLanguage = IOSLocalization.loadLanguage(from: defaults)
        IOSLocalization.setLanguage(storedLanguage)
        self.language = storedLanguage
        self.appearance = IOSLocalization.loadAppearance(from: defaults)
        self.thinkingDisplayMode = IOSLocalization.loadThinkingDisplayMode(from: defaults)
        self.dictationLocale = IOSLocalization.loadDictationLocale(from: defaults)
        self.dictationPreferOnDevice = IOSLocalization.loadDictationPreferOnDevice(from: defaults)

        let appSupport = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first
            ?? FileManager.default.temporaryDirectory
        let storageURL = appSupport
            .appendingPathComponent("PieIOS", isDirectory: true)
            .appendingPathComponent("remote-hosts.json")
        self.remoteHosts = RemoteHostStore(storageURL: storageURL)
        self.selectedHostID = remoteHosts.hosts.first?.id
    }

    var effectiveLocale: Locale {
        let _ = language
        return IOSLocalization.effectiveLocale
    }

    var resolvedColorScheme: ColorScheme? {
        appearance.colorScheme
    }

    var selectedHost: HostDescriptor? {
        if let id = selectedHostID, let match = remoteHosts.hosts.first(where: { $0.id == id }) {
            return match
        }
        return remoteHosts.hosts.first
    }

    var totalPendingApprovals: Int {
        dashboardsByHostID.values.reduce(0) { $0 + $1.approvals.count }
    }

    func bootstrap() async {
        if selectedHostID == nil {
            selectedHostID = remoteHosts.hosts.first?.id
        }
        for host in remoteHosts.hosts {
            if let sup = remoteHosts.supervisor(for: host.id) {
                await sup.start()
            }
        }
        if let selected = selectedHost {
            await dashboard(for: selected)?.refreshAll()
        }
    }

    func dashboard(for host: HostDescriptor) -> RemoteHostDashboardStore? {
        guard let supervisor = remoteHosts.supervisor(for: host.id) else {
            return nil
        }
        if let existing = dashboardsByHostID[host.id], existing.supervisor === supervisor {
            return existing
        }
        let store = RemoteHostDashboardStore(host: host, supervisor: supervisor)
        dashboardsByHostID[host.id] = store
        return store
    }

    func sessionStore(for route: ActiveRemoteSessionRoute) -> RemoteSessionStore? {
        guard let host = remoteHosts.hosts.first(where: { $0.id == route.hostID }),
              let supervisor = remoteHosts.supervisor(for: host.id) else {
            return nil
        }
        if let existing = sessionStoresByKey[route.id], existing.supervisor === supervisor {
            return existing
        }
        let store = RemoteSessionStore(
            host: host,
            sessionID: route.sessionID,
            cwd: route.cwd,
            profile: route.profile,
            title: route.title,
            supervisor: supervisor
        )
        sessionStoresByKey[route.id] = store
        return store
    }

    func openSession(_ summary: RemoteUnifiedSessionSummary, on host: HostDescriptor) {
        selectedHostID = host.id
        activeSessionRoute = ActiveRemoteSessionRoute(
            hostID: host.id,
            sessionID: summary.sessionId,
            cwd: summary.cwd,
            profile: summary.profile,
            title: summary.resolvedTitle
        )
    }

    func createAndOpenSession(
        on host: HostDescriptor,
        cwd: String,
        permissionMode: String? = nil,
        model: String? = nil
    ) async throws {
        guard let dash = dashboard(for: host) else {
            throw RemoteSupervisorError.notConnected
        }
        let created = try await dash.createSession(
            cwd: cwd,
            permissionMode: permissionMode,
            model: model
        )
        selectedHostID = host.id
        activeSessionRoute = ActiveRemoteSessionRoute(
            hostID: host.id,
            sessionID: created.sessionId,
            cwd: created.snapshot.cwd,
            profile: created.snapshot.profile,
            title: nil
        )
    }

    func removeHost(id: String, revokeRemotely: Bool = true) async {
        for key in sessionStoresByKey.keys where key.hasPrefix("\(id)::") {
            if let store = sessionStoresByKey.removeValue(forKey: key) {
                await store.disconnect()
            }
        }
        dashboardsByHostID.removeValue(forKey: id)
        if activeSessionRoute?.hostID == id {
            activeSessionRoute = nil
        }
        await remoteHosts.removeHost(id: id, revokeRemotely: revokeRemotely)
        if selectedHostID == id {
            selectedHostID = remoteHosts.hosts.first?.id
        }
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "pie-pair" else { return }
        pendingPairingURI = url.absoluteString
        isPairSheetPresented = true
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        if phase == .background && speechDictation.state.isListening {
            speechDictation.stop()
        }
        if phase == .active {
            // 1.5s foreground ping probe recycles silently dead sockets after iOS suspension.
            remoteHosts.notifyApplicationDidBecomeActive()
            if let selected = selectedHost, let dash = dashboard(for: selected) {
                Task { await dash.refreshApprovals() }
            }
        }
    }
}
