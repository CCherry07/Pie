//
//  SessionPreferencesPort.swift
//  PieCore
//
//  Minimal preference interface consumed by `PiSessionController` so both macOS
//  (`PreferencesStore`) and iOS (`IOSSessionPreferences`) share one session engine.
//

import Foundation

@MainActor
public protocol SessionPreferencesPort: AnyObject {
    var defaultModelByHarness: [String: String] { get set }
    var defaultModelQualifiedID: String? { get set }
    var defaultThinkingLevel: String? { get set }
    var extraLaunchArguments: String { get }
    var browserAgentAutomationEnabled: Bool { get }
    var visualRepliesPromptHintEnabled: Bool { get }
    var recordRPCPayloads: Bool { get }
    var checkpointEnabled: Bool { get }
    func persist()
}
