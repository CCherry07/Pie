//
//  HarnessInstallation.swift
//  PiCode
//
//  A harness executable PiCode found on this Mac and verified with
//  `--version`. Nothing here is harness-specific beyond the id.
//

import Foundation

public struct HarnessInstallation: Equatable, Codable, Sendable {
    public enum InstallSource: String, Equatable, Codable, Sendable {
        case npm
        case bun
        case localBinary
    }

    public var harnessID: HarnessID
    public var executableURL: URL
    public var resolvedExecutableURL: URL
    public var installSource: InstallSource
    public var version: String
    /// PATH from the login shell, forwarded to the child process so the harness
    /// can resolve its own runtime (Node, Bun) and dependencies.
    public var shellPath: String?
    public var shell: String?
    /// How the executable was located, for diagnostics.
    public var origin: String

    public init(harnessID: HarnessID = .pi,
         executableURL: URL,
         resolvedExecutableURL: URL? = nil,
         installSource: InstallSource? = nil,
         version: String,
         shellPath: String? = nil,
         shell: String? = nil,
         origin: String) {
        let resolved = resolvedExecutableURL ?? executableURL.resolvingSymlinksInPath()
        self.harnessID = harnessID
        self.executableURL = executableURL
        self.resolvedExecutableURL = resolved
        self.installSource = installSource ?? Self.classifyInstallSource(
            executableURL: executableURL,
            resolvedURL: resolved
        )
        self.version = version
        self.shellPath = shellPath
        self.shell = shell
        self.origin = origin
    }

    public var supportsInAppUpdate: Bool { installSource != .localBinary }

    public var displayPath: String { executableURL.path.abbreviatingHomeDirectory }

    /// Classifies how a harness executable was installed so in-app update
    /// checks only run against package-manager installs (`npm` or `bun`).
    public static func classifyInstallSource(executableURL: URL, resolvedURL: URL) -> InstallSource {
        let candidates = [resolvedURL.path, executableURL.path]
        if candidates.contains(where: { $0.contains("/.bun/") }) {
            return .bun
        }
        if candidates.contains(where: {
            $0.contains("/node_modules/")
                || $0.contains("/.npm-global/")
                || $0.contains("/.nvm/")
                || $0.contains("/.volta/")
                || $0.contains("/fnm/")
                || $0.contains("/.yarn/")
                || $0.contains("/pnpm/")
                || $0.contains("/Library/pnpm/")
        }) {
            return .npm
        }
        return .localBinary
    }
}

/// Pi is the original harness, so the existing `PiInstallation` name keeps
/// working while the rest of the app migrates to `HarnessInstallation`.
public typealias PiInstallation = HarnessInstallation
