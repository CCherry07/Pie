//
//  LocalMacRuntimeFactory.swift
//  PiCode
//
//  `SessionRuntimeFactory` for local macOS child-process runtimes (`PiRPCClient`),
//  including optional session-scoped loopback `LocalBrowserMCPBridge` lifecycle.
//

import Foundation
import PieCore
import Synchronization

final class LocalMacRuntimeFactory: SessionRuntimeFactory, @unchecked Sendable {
    @MainActor var browserMCPToolExecutor: (any BrowserMCPToolExecutor)?
    private let bridgeLock = Mutex<LocalBrowserMCPBridge?>(nil)

    @MainActor
    init(
        browserMCPToolExecutor: (any BrowserMCPToolExecutor)? = nil
    ) {
        self.browserMCPToolExecutor = browserMCPToolExecutor
    }

    var remoteTarget: RemoteSessionTarget? { nil }

    @MainActor
    func prepareLaunchEnvironment(
        base: [String: String],
        descriptor: HarnessDescriptor,
        isReadOnlySubagent: Bool,
        browserAutomationEnabled: Bool
    ) async -> (environment: [String: String], warning: String?) {
        teardownRuntimeResources()
        var env = base
        guard descriptor.id == .pi,
              !isReadOnlySubagent,
              browserAutomationEnabled,
              let executor = browserMCPToolExecutor else {
            return (env, nil)
        }

        let bridge = LocalBrowserMCPBridge(executor: executor)
        do {
            let serverDescriptor = try await bridge.start()
            bridgeLock.withLock { $0 = bridge }
            env[BrowserMCPServerDescriptor.envVariableName] = serverDescriptor.mergedEphemeralEnvJSON(
                existingEnvJSON: env[BrowserMCPServerDescriptor.envVariableName]
            )
            return (env, nil)
        } catch {
            bridge.stop()
            return (env, error.localizedDescription)
        }
    }

    @MainActor
    func makeRuntime(context: SessionRuntimeLaunchContext) throws -> any AgentRuntime {
        LocalMacRuntimeBootstrap.ensureRegistered()
        guard let installation = context.installation else {
            throw AgentRuntimeError.failed(L10n.string("\(context.descriptor.displayName) is not installed."))
        }
        var launchEnv = HarnessDiscoveryService.launchEnvironment(
            executable: installation.executableURL,
            shellPath: installation.shellPath
        )
        for (key, value) in context.environment {
            launchEnv[key] = value
        }
        let runtime = AgentRuntimeFactory.make(
            descriptor: context.descriptor,
            installation: installation,
            projectPath: context.projectPath,
            sessionFile: context.sessionFile?.path,
            sessionDirectory: context.sessionDirectory?.path,
            workspacePreset: context.workspacePreset,
            additionalDirectories: context.additionalDirectories,
            workingDirectoryOverride: context.workingDirectoryOverride,
            systemPrompt: context.systemPrompt,
            model: context.model,
            trustArguments: context.trustArguments,
            extraArguments: context.extraArguments,
            environment: launchEnv
        )
        runtime.recordsPayloads = context.recordRPCPayloads
        return runtime
    }

    @MainActor
    func teardownRuntimeResources() {
        let existing = bridgeLock.withLock { current -> LocalBrowserMCPBridge? in
            let old = current
            current = nil
            return old
        }
        existing?.stop()
    }

    func generateSessionTitle(
        for prompt: String,
        installation: HarnessInstallation?,
        harness: HarnessDescriptor,
        directory: String,
        model: String?
    ) async -> String? {
        guard let installation else { return nil }
        return await SessionTitleService.generate(
            for: prompt,
            installation: installation,
            harness: harness,
            directory: directory,
            model: model
        )
    }
}
