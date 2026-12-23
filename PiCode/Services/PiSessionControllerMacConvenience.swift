//
//  PiSessionControllerMacConvenience.swift
//  PiCode
//
//  macOS host-only conveniences attached to `PieCore.PiSessionController`:
//  - weak-keyed `TranscriptWebRowCache` storage & `PiSessionRenderHooks` clearing,
//  - `browserMCPToolExecutor` pass-through to `LocalMacRuntimeFactory`,
//  - convenience initializer for existing macOS previews and unit tests.
//

import Foundation
import PieCore

@MainActor
enum MacSessionWebCacheRegistry {
    private static var cachesByID: [ObjectIdentifier: TranscriptWebRowCache] = [:]

    static func cache(for controller: PiSessionController) -> TranscriptWebRowCache {
        let key = ObjectIdentifier(controller)
        if let existing = cachesByID[key] {
            return existing
        }
        let created = TranscriptWebRowCache()
        cachesByID[key] = created
        return created
    }

    static func clear(for controllerID: ObjectIdentifier) {
        cachesByID[controllerID]?.clear()
    }

    static func evict(for controllerID: ObjectIdentifier) {
        cachesByID[controllerID]?.clear()
        cachesByID.removeValue(forKey: controllerID)
    }
}

extension PiSessionController {
    /// Per-session `TranscriptWebRowCache` retained across session switches on macOS.
    var webRowCache: TranscriptWebRowCache {
        MacSessionWebCacheRegistry.cache(for: self)
    }

    /// Pass-through for attaching macOS loopback `BrowserMCPToolExecutor` to local runtimes.
    var browserMCPToolExecutor: (any BrowserMCPToolExecutor)? {
        get { (runtimeFactory as? LocalMacRuntimeFactory)?.browserMCPToolExecutor }
        set { (runtimeFactory as? LocalMacRuntimeFactory)?.browserMCPToolExecutor = newValue }
    }

    /// macOS convenience initializer preserving legacy call sites (tests & previews).
    convenience init(
        projectPath: String,
        sessionFile: String?,
        sessionDirectory: String? = nil,
        workspacePresetName: String? = nil,
        workspaceRoots: [WorkspaceRootDescriptor] = [],
        workspaceConfineToRoots: Bool = false,
        additionalDirectories: [String] = [],
        workingDirectoryOverride: String? = nil,
        isSidecar: Bool = false,
        sidecarThreadID: UUID? = nil,
        isReadOnlySubagent: Bool = false,
        readOnlySubagentID: String? = nil,
        remoteTarget: RemoteSessionTarget? = nil,
        installation: PiInstallation,
        preferences: PreferencesStore,
        drafts: DraftStore,
        sharedDocuments: SharedDocumentStore? = nil,
        systemPrompt: String? = nil,
        modelOverride: String? = nil,
        initialTrustState: ProjectTrustState = .unknown,
        harness: HarnessDescriptor = HarnessDescriptor.descriptor(for: .pi)
    ) {
        let factory: any SessionRuntimeFactory
        let backend: any WorkspaceBackend
        if let remoteTarget {
            factory = RemoteRuntimeFactory(target: remoteTarget)
            if remoteTarget.isLocalManagedDaemon {
                backend = LocalMacWorkspaceBackend(
                    projectPath: projectPath,
                    workspaceRoots: workspaceRoots,
                    preferences: preferences,
                    sharedDocuments: sharedDocuments,
                    remoteTarget: remoteTarget
                )
            } else {
                backend = RemoteWorkspaceBackend(target: remoteTarget)
            }
        } else {
            factory = LocalMacRuntimeFactory()
            backend = LocalMacWorkspaceBackend(
                projectPath: projectPath,
                workspaceRoots: workspaceRoots,
                preferences: preferences,
                sharedDocuments: sharedDocuments,
                remoteTarget: nil
            )
        }
        self.init(
            projectPath: projectPath,
            sessionFile: sessionFile,
            sessionDirectory: sessionDirectory,
            workspacePresetName: workspacePresetName,
            workspaceRoots: workspaceRoots,
            workspaceConfineToRoots: workspaceConfineToRoots,
            additionalDirectories: additionalDirectories,
            workingDirectoryOverride: workingDirectoryOverride,
            isSidecar: isSidecar,
            sidecarThreadID: sidecarThreadID,
            isReadOnlySubagent: isReadOnlySubagent,
            readOnlySubagentID: readOnlySubagentID,
            runtimeFactory: factory,
            workspaceBackend: backend,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            systemPrompt: systemPrompt,
            modelOverride: modelOverride,
            initialTrustState: initialTrustState,
            harness: harness
        )
    }
}
