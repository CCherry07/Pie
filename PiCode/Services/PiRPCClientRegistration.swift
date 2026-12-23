//
//  PiRPCClientRegistration.swift
//  PiCode
//
//  Registers the macOS local `PiRPCClient` builder for `.pi` inside
//  `PieCore.AgentRuntimeFactory` so PieCore itself stays free of `Process`.
//

import Foundation
import PieCore

enum LocalMacRuntimeBootstrap {
    private static let registered: Bool = {
        AgentRuntimeFactory.register(.pi) { context in
            let arguments = HarnessLaunch.piFamilyArguments(
                for: context.descriptor,
                sessionFile: context.sessionFile,
                sessionDirectory: context.sessionDirectory,
                workspacePreset: context.workspacePreset,
                additionalDirectories: context.additionalDirectories,
                workingDirectoryOverride: context.workingDirectoryOverride,
                systemPrompt: context.systemPrompt,
                model: context.model,
                trustArguments: context.trustArguments,
                extra: context.extraArguments
            )
            let client = PiRPCClient(
                executableURL: context.installation.executableURL,
                workingDirectory: URL(fileURLWithPath: context.projectPath),
                arguments: arguments,
                environment: context.environment
            )
            client.descriptor = context.descriptor
            return client
        }
        VisualReplyPalette.registerThemeProvider { isDark in
            VisualReplyPalette.from(AppTheme.resolved(isDark: isDark))
        }
        return true
    }()

    static func ensureRegistered() {
        _ = registered
    }
}
