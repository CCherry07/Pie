//
//  RemoteModeTests.swift
//  PiCodeTests
//
//  Verifies PieCore integration inside macOS PiCode: JSONValue <-> RemoteJSONValue
//  lossless bridging, platform-independent RuntimeDisconnectReason, and
//  SettingsTab.remoteHosts registration.
//

import Foundation
import PieCore
import XCTest
@testable import Pie

@MainActor
final class RemoteModeTests: XCTestCase {
    func testJSONValueRoundTripsWithRemoteJSONValue() throws {
        let original: JSONValue = .object([
            "type": .string("permission_request"),
            "id": .string("perm-42"),
            "isSubagent": .bool(false),
            "count": .number(3),
            "nested": .array([.null, .string("ok")]),
        ])
        let remote: RemoteJSONValue = original
        let encoded = try remote.encodedData()
        let restored = try JSONValue.decode(from: encoded)
        XCTAssertEqual(restored, original)
    }

    func testSettingsTabIncludesRemoteHostsInIntegrationsGroup() {
        XCTAssertTrue(SettingsTab.allCases.contains(.remoteHosts))
        XCTAssertEqual(SettingsTab.remoteHosts.group, .integrations)
        XCTAssertEqual(SettingsTab.remoteHosts.systemImage, "globe")
    }

    func testPreferencesStorePersistsSyncNewSessionsViaLocalDaemon() {
        let suiteName = "RemoteModeTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let store = PreferencesStore(defaults: defaults)
        XCTAssertFalse(store.syncNewSessionsViaLocalDaemon)
        store.syncNewSessionsViaLocalDaemon = true
        store.persist()

        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.syncNewSessionsViaLocalDaemon)
    }

    func testLocalDaemonStatusReportDecodesLiveDaemonStatusPayloadWithoutRunningKey() throws {
        let json = """
        {
          "pid": 23700,
          "startedAtMs": 1797964322899,
          "uptimeMs": 58256,
          "socketPath": "/Users/bytedance/.pi/agent/daemon/daemon.sock",
          "remoteGateway": {
            "listenAddr": "0.0.0.0:7432",
            "scheme": "https",
            "certSpkiFingerprint": "sha256:52987a440f26c526108be7f0b58c2c55eeab8da74e2f02312bfa9c18086dd027",
            "routes": [
              "https://192.168.1.9:7432",
              "https://127.0.0.1:7432"
            ]
          }
        }
        """
        let report = try JSONDecoder().decode(LocalDaemonStatusReport.self, from: Data(json.utf8))
        XCTAssertTrue(report.running)
        XCTAssertEqual(report.pid, 23700)
        XCTAssertEqual(report.socketPath, "/Users/bytedance/.pi/agent/daemon/daemon.sock")
        XCTAssertEqual(report.remoteGateway?.scheme, "https")
        XCTAssertEqual(report.remoteGateway?.routes, ["https://192.168.1.9:7432", "https://127.0.0.1:7432"])
    }

    func testSortedActiveDevicesFiltersRevokedAndOrdersMostRecentFirst() {
        let older = RemoteDeviceRecord(
            deviceId: "dev_aaaaaa",
            deviceName: "iPhone",
            platform: .ios,
            role: .owner,
            createdAtMs: 1_000,
            lastUsedAtMs: 2_000
        )
        let revoked = RemoteDeviceRecord(
            deviceId: "dev_bbbbbb",
            deviceName: "iPhone",
            platform: .ios,
            role: .owner,
            createdAtMs: 3_000,
            lastUsedAtMs: 9_000,
            revokedAtMs: 9_500
        )
        let newest = RemoteDeviceRecord(
            deviceId: "dev_cccccc",
            deviceName: "iPhone",
            platform: .ios,
            role: .owner,
            createdAtMs: 1_500,
            lastUsedAtMs: 8_000
        )

        let sorted = LocalDaemonBridge.sortedActiveDevices(from: [older, revoked, newest])
        XCTAssertEqual(sorted.map(\.deviceId), ["dev_cccccc", "dev_aaaaaa"])
    }

    func testRemoteHostsSettingsSectionRoutingAndExternalHostsFiltering() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-remote-test-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("hosts.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RemoteHostStore(storageURL: storeURL, tokenStore: InMemoryTokenStore())
        let localHost = HostDescriptor(
            id: "host-local",
            displayName: "This Mac (Managed Daemon)",
            hostname: "my-mac",
            os: "macos",
            arch: "arm64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .lanDirect, baseURL: URL(string: "https://127.0.0.1:7432")!, priority: 10)],
            capabilities: HostCapabilities(serverCapabilityNames: []),
            deviceId: "dev_local",
            deviceName: "My Mac (Local Pie)",
            role: .owner,
            scopes: [.sessionRead, .sessionWrite]
        )
        let linuxHost = HostDescriptor(
            id: "host-linux",
            displayName: "Build Server",
            hostname: "build-01",
            os: "linux",
            arch: "x86_64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .tailscale, baseURL: URL(string: "https://100.64.0.9:7432")!, priority: 20)],
            capabilities: HostCapabilities(serverCapabilityNames: []),
            deviceId: "dev_remote",
            deviceName: "My Mac",
            role: .owner,
            scopes: [.sessionRead, .sessionWrite]
        )
        store.upsertHost(localHost)
        store.upsertHost(linuxHost)

        let suiteName = "RemoteModeTests-AppState-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState(
            preferences: PreferencesStore(defaults: defaults),
            remoteHosts: store
        )

        XCTAssertEqual(appState.localManagedDaemonHost?.id, "host-local")
        XCTAssertTrue(appState.isLocalManagedHost(localHost))
        XCTAssertFalse(appState.isLocalManagedHost(linuxHost))
        XCTAssertEqual(appState.externalRemoteHosts.map(\.id), ["host-linux"])

        appState.openRemoteHostsSettings(section: .remoteHosts)
        XCTAssertEqual(appState.settingsTab, .remoteHosts)
        XCTAssertEqual(appState.settingsRemoteSection, .remoteHosts)
    }

    func testLocalManagedDaemonSessionComposesRemoteRuntimeWithLocalWorkspaceBackend() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-topology-test-\(UUID().uuidString)", isDirectory: true)
        let storeURL = tempDir.appendingPathComponent("hosts.json")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RemoteHostStore(storageURL: storeURL, tokenStore: InMemoryTokenStore())
        let localHost = HostDescriptor(
            id: "host-local",
            displayName: "This Mac (Managed Daemon)",
            hostname: "my-mac",
            os: "macos",
            arch: "arm64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .lanDirect, baseURL: URL(string: "https://127.0.0.1:7432")!, priority: 10)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs],
            deviceId: "dev_local",
            deviceName: "My Mac (Local Pie)",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite, .approvalDecide, .gitRead, .gitWrite, .filesRead, .permissionMode]
        )
        let externalHost = HostDescriptor(
            id: "host-linux",
            displayName: "Build Server",
            hostname: "build-01",
            os: "linux",
            arch: "x86_64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .tailscale, baseURL: URL(string: "https://100.64.0.9:7432")!, priority: 20)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs],
            deviceId: "dev_remote",
            deviceName: "My Mac",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite, .approvalDecide, .gitRead, .gitWrite, .filesRead, .permissionMode]
        )
        store.upsertHost(localHost)
        store.upsertHost(externalHost)

        let suiteName = "RemoteModeTests-Topology-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState(
            preferences: PreferencesStore(defaults: defaults),
            remoteHosts: store
        )

        // 1. Pure local session: LocalMacRuntimeFactory + LocalMacWorkspaceBackend
        let pureLocal = appState.resolveSessionBackends(
            for: nil,
            cwd: tempDir.path,
            sessionID: nil,
            initialProfile: .interactive
        )
        XCTAssertTrue(pureLocal.runtimeFactory is LocalMacRuntimeFactory)
        XCTAssertTrue(pureLocal.workspaceBackend is LocalMacWorkspaceBackend)
        XCTAssertNil(pureLocal.runtimeFactory.remoteTarget)
        XCTAssertTrue(pureLocal.workspaceBackend.capabilities.contains(.localFilesystem))
        XCTAssertTrue(pureLocal.workspaceBackend.capabilities.contains(.turnCheckpoints))
        XCTAssertTrue(pureLocal.workspaceBackend.capabilities.contains(.gitBranchSwitchAndCommits))

        // 2. Local Managed Daemon sync session: RemoteRuntimeFactory (isLocalManagedDaemon == true) + LocalMacWorkspaceBackend
        let localDaemon = appState.resolveSessionBackends(
            for: localHost,
            cwd: tempDir.path,
            sessionID: "sess_local_sync",
            initialProfile: .interactive
        )
        XCTAssertTrue(localDaemon.runtimeFactory is RemoteRuntimeFactory)
        XCTAssertEqual(localDaemon.runtimeFactory.remoteTarget?.isLocalManagedDaemon, true)
        XCTAssertTrue(localDaemon.workspaceBackend is LocalMacWorkspaceBackend)
        XCTAssertTrue(localDaemon.workspaceBackend.capabilities.contains(.localFilesystem))
        XCTAssertTrue(localDaemon.workspaceBackend.capabilities.contains(.turnCheckpoints))
        XCTAssertTrue(localDaemon.workspaceBackend.capabilities.contains(.gitBranchSwitchAndCommits))

        // 3. External remote host session: RemoteRuntimeFactory (isLocalManagedDaemon == false) + RemoteWorkspaceBackend
        let externalRemote = appState.resolveSessionBackends(
            for: externalHost,
            cwd: "/srv/workspace/app",
            sessionID: "sess_ext_1",
            initialProfile: .interactive
        )
        XCTAssertTrue(externalRemote.runtimeFactory is RemoteRuntimeFactory)
        XCTAssertEqual(externalRemote.runtimeFactory.remoteTarget?.isLocalManagedDaemon, false)
        XCTAssertTrue(externalRemote.workspaceBackend is RemoteWorkspaceBackend)
        XCTAssertFalse(externalRemote.workspaceBackend.capabilities.contains(.localFilesystem))
        XCTAssertFalse(externalRemote.workspaceBackend.capabilities.contains(.turnCheckpoints))
        XCTAssertFalse(externalRemote.workspaceBackend.capabilities.contains(.gitBranchSwitchAndCommits))
        XCTAssertTrue(externalRemote.workspaceBackend.capabilities.contains(.gitStatusAndDiff))
        XCTAssertTrue(externalRemote.workspaceBackend.capabilities.contains(.gitBranchReview))
        XCTAssertTrue(externalRemote.workspaceBackend.capabilities.contains(.isolatedSidecar))
    }
}
