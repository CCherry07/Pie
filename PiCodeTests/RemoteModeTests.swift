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

    func testExternalRemoteSessionNeverTouchesMatchingLocalDirectory() async throws {
        // Create a REAL local directory with a local-only file and a local git repo
        // whose path matches the remote session's `cwd` verbatim (Review Focus #3).
        let trapDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-remote-trap-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: trapDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: trapDir) }

        let localTrapFile = trapDir.appendingPathComponent("LOCAL_ONLY_TRAP.txt")
        try "SECRET_LOCAL_DISK_CONTENT".write(to: localTrapFile, atomically: true, encoding: .utf8)

        let gitInit = Process()
        gitInit.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        gitInit.arguments = ["init", "-q", "-b", "local-trap-branch"]
        gitInit.currentDirectoryURL = trapDir
        try gitInit.run()
        gitInit.waitUntilExit()
        XCTAssertEqual(gitInit.terminationStatus, 0)

        let host = makeTestExternalHost()
        let supervisor = RemoteConnectionSupervisor(host: host, tokenStore: InMemoryTokenStore())
        let remoteTarget = RemoteSessionTarget(
            hostID: host.id,
            hostDisplayName: host.displayName,
            sessionID: "sess_remote_trap",
            workspaceID: "ws_remote",
            cwd: trapDir.path,
            initialProfile: .interactive,
            isLocalManagedDaemon: false,
            grantedScopes: Set(host.scopes),
            hostCapabilities: host.capabilities,
            supervisor: supervisor
        )
        let stubRuntime = StubMacAgentRuntime(sessionID: "sess_remote_trap")
        let stubFactory = StubMacRuntimeFactory(remoteTarget: remoteTarget, runtime: stubRuntime)
        let stubBackend = StubMacWorkspaceBackend(
            remoteTarget: remoteTarget,
            capabilities: [.gitStatusAndDiff, .gitBranchReview, .gitHunkWrite, .gitCommit, .fileTreeAndRead, .fileSearch, .blobAttachments, .isolatedSidecar]
        )

        let suiteName = "RemoteModeTests-Trap-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let controller = PiSessionController(
            projectPath: trapDir.path,
            sessionFile: nil,
            runtimeFactory: stubFactory,
            workspaceBackend: stubBackend,
            installation: nil,
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore(),
            harness: .descriptor(for: .pi)
        )

        // 1. Git refresh must hit stub backend and never read the local git repo (`local-trap-branch`).
        await controller.refreshGit()
        XCTAssertEqual(stubBackend.fetchGitStateCalls, 1)
        XCTAssertEqual(controller.git.branch, "remote-stub-branch")
        XCTAssertNotEqual(controller.git.branch, "local-trap-branch")
        XCTAssertFalse(controller.git.changes.contains(where: { $0.path.contains("LOCAL_ONLY_TRAP") }))

        // 2. File search must hit stub backend and never discover `LOCAL_ONLY_TRAP.txt`.
        let searchMatches = await controller.searchWorkspaceFiles(query: "LOCAL", limit: 20)
        XCTAssertEqual(stubBackend.searchFilesCalls, ["LOCAL"])
        XCTAssertEqual(searchMatches.map(\.relativePath), ["REMOTE_ONLY.swift"])
        XCTAssertFalse(searchMatches.contains(where: { $0.relativePath.contains("LOCAL_ONLY_TRAP") }))

        // 3. File tree must hit stub backend and never enumerate local disk entries.
        let tree = try await controller.listFileTree(relativePath: nil, depth: 2)
        XCTAssertEqual(stubBackend.listFileTreeCalls, 1)
        XCTAssertEqual(tree.entries.map(\.path), ["REMOTE_ONLY.swift"])
        XCTAssertFalse(tree.entries.contains(where: { $0.path.contains("LOCAL_ONLY_TRAP") }))

        // 4. File read must hit stub backend and never read local disk file content.
        let file = try await controller.readFileContent(relativePath: "LOCAL_ONLY_TRAP.txt")
        XCTAssertEqual(stubBackend.readFileCalls, ["LOCAL_ONLY_TRAP.txt"])
        XCTAssertEqual(file.content, "REMOTE_STUB_FILE_BODY")
        XCTAssertNotEqual(file.content, "SECRET_LOCAL_DISK_CONTENT")
    }

    func testRemoteSidecarCreationUsesSidecarSessionKindAndSkipsLocalProcess() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-remote-sidecar-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let host = makeTestExternalHost()
        let remoteHosts = RemoteHostStore(
            storageURL: tempDir.appendingPathComponent("hosts.json"),
            tokenStore: InMemoryTokenStore()
        )
        remoteHosts.upsertHost(host)

        let suiteName = "RemoteModeTests-Sidecar-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let sidecarStore = SidecarSessionStore(
            storageURL: tempDir.appendingPathComponent("sidecar-bindings.json")
        )
        let appState = AppState(
            preferences: PreferencesStore(defaults: defaults),
            sidecarStore: sidecarStore,
            remoteHosts: remoteHosts
        )
        // Confirm NO local `pi` installation is available in `appState.harnesses`.
        XCTAssertNil(appState.installation)

        let supervisor = remoteHosts.supervisor(for: host.id)!
        let ownerTarget = RemoteSessionTarget(
            hostID: host.id,
            hostDisplayName: host.displayName,
            sessionID: "sess_main_remote_1",
            workspaceID: "ws_remote",
            cwd: "/srv/remote/repo",
            initialProfile: .interactive,
            isLocalManagedDaemon: false,
            grantedScopes: [.sessionRead, .sessionWrite, .filesRead, .gitRead],
            hostCapabilities: host.capabilities,
            supervisor: supervisor
        )
        let mainBackend = StubMacWorkspaceBackend(
            remoteTarget: ownerTarget,
            capabilities: [.gitStatusAndDiff, .gitBranchReview, .fileTreeAndRead, .fileSearch, .isolatedSidecar]
        )
        let mainController = PiSessionController(
            projectPath: ownerTarget.cwd,
            sessionFile: nil,
            runtimeFactory: StubMacRuntimeFactory(remoteTarget: ownerTarget, runtime: StubMacAgentRuntime(sessionID: ownerTarget.sessionID)),
            workspaceBackend: mainBackend,
            installation: nil,
            preferences: appState.preferences,
            drafts: appState.drafts,
            harness: .descriptor(for: .pi)
        )

        let mainKey = "remote:\(host.id):\(ownerTarget.sessionID)"
        appState.configureForPreview(
            phase: .ready,
            projects: [],
            expandedProjects: [],
            selectedProjectPath: ownerTarget.cwd,
            selectedSessionKey: mainKey,
            controllers: [mainKey: mainController]
        )

        var createdSidecarTargets: [RemoteSessionTarget] = []
        var sidecarBackendByID: [String: StubMacWorkspaceBackend] = [:]
        appState.sidecar.remoteSidecarBackendsForTesting = { target in
            createdSidecarTargets.append(target)
            let backend = StubMacWorkspaceBackend(
                remoteTarget: target,
                capabilities: [.gitStatusAndDiff, .gitBranchReview, .fileTreeAndRead, .fileSearch, .isolatedSidecar]
            )
            sidecarBackendByID[target.sessionID] = backend
            let factory = StubMacRuntimeFactory(
                remoteTarget: target,
                runtime: StubMacAgentRuntime(sessionID: target.sessionID)
            )
            return (factory, backend)
        }

        // Launch remote Sidecar without any local `pi` binary installed.
        let sidecarController = await appState.sidecar.startNewThread(
            title: "Remote Help",
            preferredPresentation: .dockedFloating,
            focusComposer: false
        )
        XCTAssertNotNil(sidecarController, "Remote Sidecar must launch via isolated remote session without requiring local pi")
        XCTAssertEqual(mainBackend.createdSidecarParentIDs, ["sess_main_remote_1"])
        XCTAssertEqual(createdSidecarTargets.map(\.sessionID), ["sidecar_sess_1"])
        XCTAssertEqual(sidecarController?.isSidecar, true)
        XCTAssertEqual(sidecarController?.isExternalRemoteWorkspace, true)
        XCTAssertEqual(sidecarStore.binding(for: mainKey)?.remoteHostID, host.id)
        XCTAssertEqual(sidecarStore.binding(for: mainKey)?.remoteSidecarSessionID, "sidecar_sess_1")

        // Promoting remote Sidecar must call promoteSidecarSession, NOT local file move,
        // and navigate to the newly promoted remote session.
        let threadID = try XCTUnwrap(appState.sidecar.activeID)
        XCTAssertTrue(appState.sidecar.canPromote(for: threadID))
        await appState.sidecar.promoteActiveToMainSession(threadID: threadID)
        XCTAssertEqual(sidecarBackendByID["sidecar_sess_1"]?.promotedSessionIDs, ["sidecar_sess_1"])
        XCTAssertNil(sidecarStore.binding(for: mainKey))
        XCTAssertEqual(appState.selectedSessionKey, "remote:\(host.id):sidecar_sess_1")
        appState.closeSession(key: "remote:\(host.id):sidecar_sess_1")

        // Restore stub-backed main session before testing disposable Sidecar deletion.
        appState.configureForPreview(
            phase: .ready,
            projects: [],
            expandedProjects: [],
            selectedProjectPath: ownerTarget.cwd,
            selectedSessionKey: mainKey,
            controllers: [mainKey: mainController]
        )

        // Deleting a remote Sidecar thread must call deleteRemoteSession.
        let secondSidecar = await appState.sidecar.startNewThread(
            title: "Disposable Remote Sidecar",
            preferredPresentation: .dockedFloating,
            focusComposer: false
        )
        let secondID = try XCTUnwrap(secondSidecar?.sidecarThreadID)
        appState.sidecar.teardownThread(id: secondID, in: mainKey, deleteFile: true)
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(sidecarBackendByID["sidecar_sess_2"]?.deletedSessionIDs, ["sidecar_sess_2"])

        // Observer scope (`canWriteSession == false`) must be blocked from launching Sidecar.
        let observerTarget = RemoteSessionTarget(
            hostID: host.id,
            hostDisplayName: host.displayName,
            sessionID: "sess_observer_1",
            workspaceID: "ws_remote",
            cwd: "/srv/remote/repo",
            initialProfile: .interactive,
            isLocalManagedDaemon: false,
            grantedScopes: [.sessionRead, .filesRead, .gitRead],
            hostCapabilities: host.capabilities,
            supervisor: supervisor
        )
        let observerBackend = StubMacWorkspaceBackend(
            remoteTarget: observerTarget,
            capabilities: [.gitStatusAndDiff, .fileTreeAndRead]
        )
        let observerController = PiSessionController(
            projectPath: observerTarget.cwd,
            sessionFile: nil,
            runtimeFactory: StubMacRuntimeFactory(remoteTarget: observerTarget, runtime: StubMacAgentRuntime(sessionID: observerTarget.sessionID)),
            workspaceBackend: observerBackend,
            installation: nil,
            preferences: appState.preferences,
            drafts: appState.drafts,
            harness: .descriptor(for: .pi)
        )
        let observerKey = "remote:\(host.id):\(observerTarget.sessionID)"
        appState.configureForPreview(
            phase: .ready,
            projects: [],
            expandedProjects: [],
            selectedProjectPath: observerTarget.cwd,
            selectedSessionKey: observerKey,
            controllers: [observerKey: observerController]
        )
        XCTAssertFalse(appState.canOpenSidecarForActiveSession)
        let blockedSidecar = await appState.sidecar.startNewThread(
            title: "Blocked",
            preferredPresentation: .dockedFloating,
            focusComposer: false
        )
        XCTAssertNil(blockedSidecar)
        XCTAssertTrue(observerBackend.createdSidecarParentIDs.isEmpty)
    }

    func testLocalManagedDaemonSidecarStaysLocal() async throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-local-daemon-sidecar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let localHost = HostDescriptor(
            id: "host-local",
            displayName: "This Mac (Managed Daemon)",
            hostname: "my-mac",
            os: "macos",
            arch: "arm64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .lanDirect, baseURL: URL(string: "https://127.0.0.1:7432")!, priority: 10)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs, .isolatedSidecar],
            deviceId: "dev_local",
            deviceName: "My Mac (Local Pie)",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite, .approvalDecide, .gitRead, .gitWrite, .filesRead, .permissionMode]
        )
        let remoteHosts = RemoteHostStore(
            storageURL: tempDir.appendingPathComponent("hosts.json"),
            tokenStore: InMemoryTokenStore()
        )
        remoteHosts.upsertHost(localHost)

        let suiteName = "RemoteModeTests-LocalManagedSidecar-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState(
            preferences: PreferencesStore(defaults: defaults),
            remoteHosts: remoteHosts
        )
        let backends = appState.resolveSessionBackends(
            for: localHost,
            cwd: tempDir.path,
            sessionID: "sess_local_managed_1",
            initialProfile: .interactive
        )
        let mainController = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            runtimeFactory: backends.runtimeFactory,
            workspaceBackend: backends.workspaceBackend,
            installation: nil,
            preferences: appState.preferences,
            drafts: appState.drafts,
            harness: .descriptor(for: .pi)
        )
        // Local Managed Daemon session keeps `.localFilesystem`, so `isExternalRemoteWorkspace == false`,
        // and SidecarCoordinator stays on the local Sidecar path (never calling remote sidecar creation).
        XCTAssertTrue(mainController.workspaceCapabilities.contains(.localFilesystem))
        XCTAssertFalse(mainController.isExternalRemoteWorkspace)
        XCTAssertTrue(appState.sidecar.canOpenSidecar(for: mainController))

        let mainKey = "remote:\(localHost.id):sess_local_managed_1"
        appState.configureForPreview(
            phase: .ready,
            projects: [],
            expandedProjects: [],
            selectedProjectPath: tempDir.path,
            selectedSessionKey: mainKey,
            controllers: [mainKey: mainController]
        )
        var remoteSidecarHookCalled = false
        appState.sidecar.remoteSidecarBackendsForTesting = { _ in
            remoteSidecarHookCalled = true
            fatalError("Local Managed Daemon Sidecar must stay local, never enter remote sidecar branch")
        }
        // With no local `pi` installed in test harness, attempting to start Sidecar on a local-managed-daemon
        // main session takes the local path (which checks local installation) and never invokes remote sidecar creation.
        _ = await appState.sidecar.startNewThread(preferredPresentation: .dockedFloating, focusComposer: false)
        XCTAssertFalse(remoteSidecarHookCalled)
    }

    func testSSHTunneledLoopbackExternalHostIsNotMisclassifiedAsLocalManagedDaemon() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-ssh-tunnel-test-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = RemoteHostStore(
            storageURL: tempDir.appendingPathComponent("hosts.json"),
            tokenStore: InMemoryTokenStore()
        )
        // External Linux host accessed via SSH local port forwarding (`127.0.0.1:17432`).
        let tunneledHost = HostDescriptor(
            id: "host-remote-ssh-tunnel",
            displayName: "Prod GPU Box (SSH Tunnel)",
            hostname: "gpu-box-01",
            os: "linux",
            arch: "x86_64",
            serverVersion: "1.0.6",
            routes: [HostRoute(kind: .lanDirect, baseURL: URL(string: "https://127.0.0.1:17432")!, priority: 10)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs],
            deviceId: "dev_tunnel",
            deviceName: "My Mac",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite, .gitRead, .gitWrite, .filesRead]
        )
        store.upsertHost(tunneledHost)

        let suiteName = "RemoteModeTests-SSHTunnel-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let appState = AppState(
            preferences: PreferencesStore(defaults: defaults),
            remoteHosts: store
        )

        XCTAssertNil(appState.localManagedDaemonHost)
        XCTAssertFalse(appState.isLocalManagedHost(tunneledHost))
        XCTAssertEqual(appState.externalRemoteHosts.map(\.id), ["host-remote-ssh-tunnel"])

        let backends = appState.resolveSessionBackends(
            for: tunneledHost,
            cwd: tempDir.path,
            sessionID: "sess_tunnel_1",
            initialProfile: .interactive
        )
        XCTAssertTrue(backends.workspaceBackend is RemoteWorkspaceBackend)
        XCTAssertFalse(backends.workspaceBackend.capabilities.contains(.localFilesystem))
        XCTAssertEqual(backends.runtimeFactory.remoteTarget?.isLocalManagedDaemon, false)
    }

    private func makeTestExternalHost() -> HostDescriptor {
        HostDescriptor(
            id: "host-linux",
            displayName: "Build Server",
            hostname: "build-01",
            os: "linux",
            arch: "x86_64",
            serverVersion: "1.0.5",
            routes: [HostRoute(kind: .tailscale, baseURL: URL(string: "https://100.64.0.9:7432")!, priority: 20)],
            capabilities: [.remoteTransport, .interactiveRPC, .gitRead, .gitWrite, .filesRead, .blobs, .gitBranchReview, .isolatedSidecar],
            deviceId: "dev_remote",
            deviceName: "My Mac",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite, .approvalDecide, .gitRead, .gitWrite, .filesRead, .permissionMode]
        )
    }
}

// MARK: - Task 10 Test Doubles

private final class StubMacAgentRuntime: AgentRuntime, @unchecked Sendable {
    let descriptor: HarnessDescriptor = .descriptor(for: .pi)
    var recordsPayloads: Bool = false
    private let sessionID: String
    private let lock = NSLock()
    private var _onEvent: ((PiEvent, JSONValue) -> Void)?
    private var _onDisconnect: ((RuntimeDisconnectReason) -> Void)?
    private var _onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
    private var _onStderr: ((String) -> Void)?
    private var _onProtocolError: ((String) -> Void)?
    private var _onResponseWithoutID: ((RPCResponse) -> Void)?
    private var _onPayloadRecord: ((String) -> Void)?
    private var _onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)?
    private var _onDaemonEvent: ((JSONValue) -> Void)?

    init(sessionID: String) {
        self.sessionID = sessionID
    }

    var onEvent: ((PiEvent, JSONValue) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }
    var onDisconnect: ((RuntimeDisconnectReason) -> Void)? {
        get { lock.withLock { _onDisconnect } }
        set { lock.withLock { _onDisconnect = newValue } }
    }
    var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)? {
        get { lock.withLock { _onConnectionStateChanged } }
        set { lock.withLock { _onConnectionStateChanged = newValue } }
    }
    var onStderr: ((String) -> Void)? {
        get { lock.withLock { _onStderr } }
        set { lock.withLock { _onStderr = newValue } }
    }
    var onProtocolError: ((String) -> Void)? {
        get { lock.withLock { _onProtocolError } }
        set { lock.withLock { _onProtocolError = newValue } }
    }
    var onResponseWithoutID: ((RPCResponse) -> Void)? {
        get { lock.withLock { _onResponseWithoutID } }
        set { lock.withLock { _onResponseWithoutID = newValue } }
    }
    var onPayloadRecord: ((String) -> Void)? {
        get { lock.withLock { _onPayloadRecord } }
        set { lock.withLock { _onPayloadRecord = newValue } }
    }
    var onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)? {
        get { lock.withLock { _onSnapshotSynced } }
        set { lock.withLock { _onSnapshotSynced = newValue } }
    }
    var onDaemonEvent: ((JSONValue) -> Void)? {
        get { lock.withLock { _onDaemonEvent } }
        set { lock.withLock { _onDaemonEvent = newValue } }
    }

    func start() throws {}
    func stop() {}

    func send(_ command: RPCCommand, timeout: TimeInterval) async throws -> RPCResponse {
        switch command {
        case .getState:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string("get_state"),
                "success": .bool(true),
                "data": .object([
                    "sessionId": .string(sessionID),
                    "isStreaming": .bool(false),
                ]),
            ]))
        case .getMessages:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string("get_messages"),
                "success": .bool(true),
                "data": .object(["messages": .array([])]),
            ]))
        default:
            return RPCResponse(json: .object([
                "type": .string("response"),
                "command": .string(command.name),
                "success": .bool(true),
                "data": .object([:]),
            ]))
        }
    }

    func sendRaw(_ payload: JSONValue) {}
}

private final class StubMacRuntimeFactory: SessionRuntimeFactory, @unchecked Sendable {
    let remoteTarget: RemoteSessionTarget?
    let runtime: StubMacAgentRuntime

    init(remoteTarget: RemoteSessionTarget?, runtime: StubMacAgentRuntime) {
        self.remoteTarget = remoteTarget
        self.runtime = runtime
    }

    @MainActor
    func makeRuntime(context: SessionRuntimeLaunchContext) throws -> any AgentRuntime {
        runtime
    }
}

private final class StubMacWorkspaceBackend: WorkspaceBackend, @unchecked Sendable {
    let capabilities: WorkspaceCapabilities
    let remoteTarget: RemoteSessionTarget?
    private let lock = NSLock()

    private var _fetchGitStateCalls = 0
    private var _searchFilesCalls: [String] = []
    private var _listFileTreeCalls = 0
    private var _readFileCalls: [String] = []
    private var _createdSidecarParentIDs: [String?] = []
    private var _promotedSessionIDs: [String] = []
    private var _deletedSessionIDs: [String] = []
    private var sidecarCounter = 0

    var fetchGitStateCalls: Int { lock.withLock { _fetchGitStateCalls } }
    var searchFilesCalls: [String] { lock.withLock { _searchFilesCalls } }
    var listFileTreeCalls: Int { lock.withLock { _listFileTreeCalls } }
    var readFileCalls: [String] { lock.withLock { _readFileCalls } }
    var createdSidecarParentIDs: [String?] { lock.withLock { _createdSidecarParentIDs } }
    var promotedSessionIDs: [String] { lock.withLock { _promotedSessionIDs } }
    var deletedSessionIDs: [String] { lock.withLock { _deletedSessionIDs } }

    init(remoteTarget: RemoteSessionTarget?, capabilities: WorkspaceCapabilities) {
        self.remoteTarget = remoteTarget
        self.capabilities = capabilities
    }

    func fetchWorkspaceGitState(
        projectPath: String,
        workspaceRoots: [WorkspaceRootDescriptor],
        previousSelectedRoot: String?
    ) async -> GitWorkspaceState {
        lock.withLock { _fetchGitStateCalls += 1 }
        let repoRoot = remoteTarget?.cwd ?? projectPath
        return GitWorkspaceState(
            repositories: [
                GitRepositoryEntry(
                    rootPath: repoRoot,
                    displayName: (repoRoot as NSString).lastPathComponent,
                    state: GitRepositoryState(
                        isRepository: true,
                        root: repoRoot,
                        branch: "remote-stub-branch",
                        changes: [
                            GitFileChange(
                                path: "REMOTE_ONLY.swift",
                                repositoryRoot: repoRoot,
                                status: .modified,
                                hasStagedChanges: false,
                                hasUnstagedChanges: true,
                                additions: 4,
                                deletions: 1
                            )
                        ],
                        error: nil,
                        lastUpdated: Date()
                    )
                )
            ],
            selectedRepositoryRoot: repoRoot,
            lastUpdated: Date()
        )
    }

    func branches(directory: String) async -> (branches: [String], defaultBaseRef: String?) {
        (["main", "remote-stub-branch"], "main")
    }

    func resolveDefaultBaseRef(directory: String) async -> String? { "main" }

    func diff(directory: String, path: String, source: DiffSource, status: GitFileChange.Status, ignoreWhitespace: Bool) async -> String { "" }
    func fullDiff(directory: String) async -> String { "" }
    func branchChanges(directory: String, baseRef: String) async -> [GitFileChange] { [] }
    func branchDiff(directory: String, path: String, baseRef: String, ignoreWhitespace: Bool) async -> String { "" }
    func applyHunk(directory: String, patch: String, cached: Bool, reverse: Bool) async -> String? { nil }
    func commitChanges(directory: String, message: String, stageAll: Bool, amend: Bool) async -> GitWriteResult {
        GitWriteResult(success: true, output: "ok", errorMessage: nil, commitSHA: "abc1234")
    }

    func listFileTree(path: String?, maxDepth: Int?, maxEntries: Int?) async throws -> RemoteFileTreeResponse {
        lock.withLock { _listFileTreeCalls += 1 }
        return RemoteFileTreeResponse(
            workspaceId: remoteTarget?.workspaceID ?? "ws_remote",
            basePath: path ?? "",
            entries: [
                RemoteFileEntry(path: "REMOTE_ONLY.swift", name: "REMOTE_ONLY.swift", isDir: false, sizeBytes: 42)
            ],
            truncated: false
        )
    }

    func readFileContent(path: String, startLine: Int?, endLine: Int?, maxBytes: Int?) async throws -> RemoteFileContentResponse {
        lock.withLock { _readFileCalls.append(path) }
        return RemoteFileContentResponse(
            workspaceId: remoteTarget?.workspaceID ?? "ws_remote",
            path: path,
            content: "REMOTE_STUB_FILE_BODY",
            totalLines: 1,
            startLine: 1,
            endLine: 1,
            truncated: false
        )
    }

    func searchFiles(query: String, limit: Int) async throws -> [WorkspaceFileSearchMatch] {
        lock.withLock { _searchFilesCalls.append(query) }
        return [WorkspaceFileSearchMatch(relativePath: "REMOTE_ONLY.swift")]
    }

    func preparePromptImages(_ attachments: [Attachment]) async throws -> PreparedPromptImages {
        PreparedPromptImages()
    }

    func createIsolatedSidecarSession(
        parentSessionID: String?,
        model: String?,
        permissionMode: String?
    ) async throws -> OpenRemoteSessionResponse {
        let nextID = lock.withLock { () -> String in
            _createdSidecarParentIDs.append(parentSessionID)
            sidecarCounter += 1
            return "sidecar_sess_\(sidecarCounter)"
        }
        return OpenRemoteSessionResponse(
            sessionId: nextID,
            epoch: 1,
            seq: 1,
            snapshot: RemoteInteractiveSnapshot(
                sessionId: nextID,
                profile: .interactive,
                sessionKind: .sidecar,
                parentSessionId: parentSessionID,
                cwd: remoteTarget?.cwd ?? "/srv/remote/repo"
            )
        )
    }

    func promoteSidecarSession(_ sessionID: String) async throws -> RemotePromoteSessionResponse {
        lock.withLock { _promotedSessionIDs.append(sessionID) }
        return RemotePromoteSessionResponse(
            sessionId: sessionID,
            sessionKind: .main,
            jsonlPath: nil
        )
    }

    func deleteRemoteSession(_ sessionID: String) async throws -> DeleteRemoteSessionResponse {
        lock.withLock { _deletedSessionIDs.append(sessionID) }
        return DeleteRemoteSessionResponse(sessionId: sessionID, deleted: true)
    }
}
