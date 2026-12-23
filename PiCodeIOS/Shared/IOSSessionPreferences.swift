//
//  IOSSessionPreferences.swift
//  PiCodeIOS
//
//  iOS/iPadOS adapter conforming to `PieCore.SessionPreferencesPort` backed by
//  `UserDefaults`, plus the iOS thinking-process display mode preference.
//

import Foundation
import Observation
import PieCore

/// User preference controlling how reasoning / thinking blocks render on iOS.
enum RemoteThinkingDisplayMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// Folded minimalist summary rail (default, matching desktop Pie).
    case summary
    /// Expanded by default for users who want live reasoning visible inline.
    case expanded
    /// Hide pure thinking blocks while keeping tool calls visible.
    case hidden

    var id: String { rawValue }
}

@Observable
@MainActor
final class IOSSessionPreferences: SessionPreferencesPort {
    private let defaults: UserDefaults

    private static let defaultModelByHarnessKey = "pieios.session.defaultModelByHarness"
    private static let defaultModelQualifiedIDKey = "pieios.session.defaultModelQualifiedID"
    private static let defaultThinkingLevelKey = "pieios.session.defaultThinkingLevel"
    private static let recordRPCPayloadsKey = "pieios.session.recordRPCPayloads"

    var defaultModelByHarness: [String: String]
    var defaultModelQualifiedID: String?
    var defaultThinkingLevel: String?
    var extraLaunchArguments: String = ""
    var browserAgentAutomationEnabled: Bool = false
    var visualRepliesPromptHintEnabled: Bool = false
    var recordRPCPayloads: Bool
    var checkpointEnabled: Bool = false

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.defaultModelByHarness = (defaults.dictionary(forKey: Self.defaultModelByHarnessKey) as? [String: String]) ?? [:]
        self.defaultModelQualifiedID = defaults.string(forKey: Self.defaultModelQualifiedIDKey)
        self.defaultThinkingLevel = defaults.string(forKey: Self.defaultThinkingLevelKey)
        self.recordRPCPayloads = defaults.bool(forKey: Self.recordRPCPayloadsKey)
    }

    func persist() {
        defaults.set(defaultModelByHarness, forKey: Self.defaultModelByHarnessKey)
        if let defaultModelQualifiedID {
            defaults.set(defaultModelQualifiedID, forKey: Self.defaultModelQualifiedIDKey)
        } else {
            defaults.removeObject(forKey: Self.defaultModelQualifiedIDKey)
        }
        if let defaultThinkingLevel {
            defaults.set(defaultThinkingLevel, forKey: Self.defaultThinkingLevelKey)
        } else {
            defaults.removeObject(forKey: Self.defaultThinkingLevelKey)
        }
        defaults.set(recordRPCPayloads, forKey: Self.recordRPCPayloadsKey)
    }
}
