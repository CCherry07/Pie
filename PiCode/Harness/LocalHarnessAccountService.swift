//
//  LocalHarnessAccountService.swift
//  PiCode
//
//  Reads each CLI's own authentication status. PiCode never opens, copies, or
//  translates token files; the harness remains responsible for refresh/logout.
//

import Foundation

enum LocalHarnessAccountService {
    static func status(for descriptor: HarnessDescriptor,
                       installation: HarnessInstallation) async -> LocalHarnessAccountStatus {
        let arguments: [String]
        switch descriptor.id {
        case .codex:
            arguments = ["login", "status"]
        case .claudeCode:
            arguments = ["auth", "status", "--json"]
        case .opencode:
            arguments = ["auth", "list", "--format", "json"]
        default:
            return LocalHarnessAccountStatus(
                kind: .unavailable,
                title: L10n.string("Managed by \(descriptor.displayName)"),
                detail: L10n.string("This harness does not expose a local account-status command.")
            )
        }

        let environment = HarnessDiscoveryService.launchEnvironment(
            executable: installation.executableURL,
            shellPath: installation.shellPath
        )
        let runner = HarnessDiscoveryService(descriptor: descriptor)
        var result = await runner.run(
            executable: installation.executableURL,
            arguments: arguments,
            directory: URL(fileURLWithPath: NSHomeDirectory()),
            environment: environment
        )
        // Older OpenCode releases expose the same safe summary without the JSON
        // flag. Keep subscription reuse working while users roll forward.
        if descriptor.id == .opencode, result.exitCode != 0 {
            result = await runner.run(
                executable: installation.executableURL,
                arguments: ["auth", "list"],
                directory: URL(fileURLWithPath: NSHomeDirectory()),
                environment: environment
            )
        }
        let output = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        guard result.exitCode == 0 else {
            return LocalHarnessAccountStatus(
                kind: .signedOut,
                title: L10n.string("Not signed in"),
                detail: result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    .nonEmpty ?? L10n.string("Sign in with \(descriptor.displayName) to use a local subscription.")
            )
        }

        switch descriptor.id {
        case .codex:
            let usesSubscription = output.localizedCaseInsensitiveContains("chatgpt")
            return LocalHarnessAccountStatus(
                kind: usesSubscription ? .subscription : .apiKey,
                title: usesSubscription ? L10n.string("ChatGPT subscription") : L10n.string("Local Codex credentials"),
                detail: output.nonEmpty ?? L10n.string("Codex is signed in.")
            )

        case .claudeCode:
            let json = try? JSONCoding.decode(Data(output.utf8))
            let loggedIn = json?.bool("loggedIn") == true
            let method = json?.string("authMethod") ?? ""
            guard loggedIn else {
                return LocalHarnessAccountStatus(
                    kind: .signedOut,
                    title: L10n.string("Not signed in"),
                    detail: L10n.string("Run `claude auth login` and choose your Claude subscription.")
                )
            }
            let usesSubscription = method.localizedCaseInsensitiveContains("oauth")
            return LocalHarnessAccountStatus(
                kind: usesSubscription ? .subscription : .apiKey,
                title: usesSubscription ? L10n.string("Claude subscription") : L10n.string("Local Claude credentials"),
                detail: usesSubscription ? L10n.string("Claude Code OAuth is ready.") : L10n.string("Claude Code is using its saved account.")
            )

        case .opencode:
            let normalized = output.lowercased()
            let hasCredentials = !output.isEmpty
                && output != "[]"
                && output != "{}"
                && !normalized.contains("no credentials")
                && !normalized.contains("not logged in")
            return LocalHarnessAccountStatus(
                kind: hasCredentials ? .localCredentials : .signedOut,
                title: hasCredentials ? L10n.string("Local accounts ready") : L10n.string("No local accounts"),
                detail: hasCredentials
                    ? L10n.string("OpenCode will use the providers and subscriptions in its local credential store.")
                    : L10n.string("Run `opencode auth login` to connect an OpenCode or supported provider subscription.")
            )

        default:
            return LocalHarnessAccountStatus(kind: .unavailable,
                                             title: L10n.string("Unavailable"),
                                             detail: L10n.string("Account status is unavailable."))
        }
    }

    static func loginCommand(for id: HarnessID) -> String {
        switch id {
        case .codex: return "codex login"
        case .claudeCode: return "claude auth login"
        case .opencode: return "opencode auth login"
        default: return id.commandName
        }
    }
}

private extension String {
    var nonEmpty: String? { isEmpty ? nil : self }
}
