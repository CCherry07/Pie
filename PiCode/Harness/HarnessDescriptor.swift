//
//  HarnessDescriptor.swift
//  PiCode
//
//  The static catalog of coding-agent harnesses PiCode knows how to detect,
//  install, and (when an adapter exists) embed.
//

import Foundation

/// One way to install a harness. Commands run through the user's login shell so
/// `npm`, `bun`, `pnpm`, `pip`, or `brew` resolve exactly as they do in a
/// terminal, instead of whatever minimal PATH a GUI app inherits.
struct HarnessInstallMethod: Identifiable, Hashable, Sendable {
    enum Kind: String, Sendable {
        case npm
        case bun
        case pnpm
        case pip
        case brew
        case script
    }

    var id: String { "\(kind.rawValue):\(command)" }
    var kind: Kind
    /// Short label shown next to the install button, e.g. "npm".
    var label: String
    /// Human-readable command, shown and copied to the pasteboard.
    var command: String
    /// The script handed to the login shell. Usually equal to `command`.
    var shellScript: String

    init(kind: Kind, label: String, command: String, shellScript: String? = nil) {
        self.kind = kind
        self.label = label
        self.command = command
        self.shellScript = shellScript ?? command
    }
}

/// Everything PiCode knows about one harness without launching it.
struct HarnessDescriptor: Identifiable, Sendable, Hashable {
    var id: HarnessID
    var displayName: String
    var tagline: String
    /// Binary looked up on the login-shell PATH.
    var binaryName: String
    /// Arguments that print a version, if the harness supports one.
    var versionArguments: [String]
    var installMethods: [HarnessInstallMethod]
    var capabilities: HarnessCapabilities
    var documentationURL: URL?
    /// Extra candidate paths tried when the login shell cannot answer.
    var fallbackBinaries: [String]
    /// Whether a session can be started with this harness today.
    var hasAdapter: Bool
    /// Honest note shown in Settings when support is partial or planned.
    var supportNote: String? = nil

    var isBuiltIn: Bool { id == .pi }

    static let all: [HarnessDescriptor] = [
        HarnessDescriptor(
            id: .pi,
            displayName: HarnessID.pi.displayName,
            tagline: "The agent runtime PiCode was built around.",
            binaryName: "pi",
            versionArguments: ["--version"],
            installMethods: [
                HarnessInstallMethod(
                    kind: .npm,
                    label: "npm",
                    command: "npm install --global @pi-rs/cli"
                ),
                HarnessInstallMethod(
                    kind: .bun,
                    label: "bun",
                    command: "bun install -g @pi-rs/cli"
                )
            ],
            capabilities: .piFamily,
            documentationURL: URL(string: "https://pi.dev/docs/latest"),
            fallbackBinaries: [
                "/opt/homebrew/bin/pi",
                "/usr/local/bin/pi",
                "\(NSHomeDirectory())/.local/bin/pi",
                "\(NSHomeDirectory())/.local/bin/pi-rs",
                "\(NSHomeDirectory())/.cargo/bin/pi",
                "/usr/bin/pi"
            ],
            hasAdapter: true
        )
    ]

    static func descriptor(for id: HarnessID) -> HarnessDescriptor {
        all.first { $0.id == id } ?? all[0]
    }

    var localizedTagline: String {
        if id == .pi {
            return L10n.string("The agent runtime PiCode was built around.")
        }
        return L10n.string(LocalizedStringResource(stringLiteral: tagline))
    }

    var localizedSupportNote: String? {
        if id == .pi {
            return nil
        }
        return supportNote.map { L10n.string(LocalizedStringResource(stringLiteral: $0)) }
    }
}
