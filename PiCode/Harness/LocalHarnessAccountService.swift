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
        LocalHarnessAccountStatus(
            kind: .unavailable,
            title: L10n.string("Managed by \(descriptor.displayName)"),
            detail: L10n.string("This harness does not expose a local account-status command.")
        )
    }

    static func loginCommand(for id: HarnessID) -> String {
        id.commandName
    }
}
