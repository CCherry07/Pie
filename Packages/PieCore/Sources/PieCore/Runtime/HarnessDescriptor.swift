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
public struct HarnessInstallMethod: Identifiable, Hashable, Sendable {
    public enum Kind: String, Sendable {
        case npm
        case bun
        case pnpm
        case pip
        case brew
        case script
    }

    public var id: String { "\(kind.rawValue):\(command)" }
    public var kind: Kind
    /// Short label shown next to the install button, e.g. "npm".
    public var label: String
    /// Human-readable command, shown and copied to the pasteboard.
    public var command: String
    /// The script handed to the login shell. Usually equal to `command`.
    public var shellScript: String

    public init(kind: Kind, label: String, command: String, shellScript: String? = nil) {
        self.kind = kind
        self.label = label
        self.command = command
        self.shellScript = shellScript ?? command
    }
}

/// Everything PiCode knows about one harness without launching it.
public struct HarnessDescriptor: Identifiable, Sendable, Hashable {
    public var id: HarnessID
    public var displayName: String
    public var tagline: String
    /// Binary looked up on the login-shell PATH.
    public var binaryName: String
    /// Arguments that print a version, if the harness supports one.
    public var versionArguments: [String]
    public var installMethods: [HarnessInstallMethod]
    public var capabilities: HarnessCapabilities
    public var documentationURL: URL?
    /// Extra candidate paths tried when the login shell cannot answer.
    public var fallbackBinaries: [String]
    /// Whether a session can be started with this harness today.
    public var hasAdapter: Bool
    /// Honest note shown in Settings when support is partial or planned.
    public var supportNote: String? = nil

    public init(
        id: HarnessID,
        displayName: String,
        tagline: String,
        binaryName: String,
        versionArguments: [String],
        installMethods: [HarnessInstallMethod],
        capabilities: HarnessCapabilities,
        documentationURL: URL? = nil,
        fallbackBinaries: [String],
        hasAdapter: Bool,
        supportNote: String? = nil
    ) {
        self.id = id
        self.displayName = displayName
        self.tagline = tagline
        self.binaryName = binaryName
        self.versionArguments = versionArguments
        self.installMethods = installMethods
        self.capabilities = capabilities
        self.documentationURL = documentationURL
        self.fallbackBinaries = fallbackBinaries
        self.hasAdapter = hasAdapter
        self.supportNote = supportNote
    }

    public var isBuiltIn: Bool { id == .pi }

    public static let all: [HarnessDescriptor] = [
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

    public static func descriptor(for id: HarnessID) -> HarnessDescriptor {
        all.first { $0.id == id } ?? all[0]
    }

    public var localizedTagline: String {
        if id == .pi {
            return PieCoreL10n.string("The agent runtime PiCode was built around.")
        }
        return PieCoreL10n.dynamicString(tagline)
    }

    public var localizedSupportNote: String? {
        if id == .pi {
            return nil
        }
        return supportNote.map { PieCoreL10n.dynamicString($0) }
    }
}
