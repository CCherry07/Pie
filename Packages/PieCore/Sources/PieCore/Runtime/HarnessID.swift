//
//  HarnessID.swift
//  PiCode
//
//  Stable identifier for a coding-agent harness.
//
//  A *harness* is the runtime PiCode embeds: the agent loop, tools, providers,
//  and session store. PiCode talks to each harness over a documented headless
//  protocol and keeps harness-specific wire shapes inside that harness adapter.
//

import Foundation

public struct HarnessID: RawRepresentable, Codable, Hashable, Identifiable, Sendable {
    public let rawValue: String

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        rawValue = try container.decode(String.self)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public static let pi = HarnessID(rawValue: "pi")

    public var id: String { rawValue }

    public var displayName: String {
        if self == .pi { return "Pi" }
        return HarnessDescriptor.all.first { $0.id == self }?.displayName ?? rawValue
    }

    /// The command users type in a terminal, shown in setup text.
    public var commandName: String {
        if self == .pi { return "pi" }
        return HarnessDescriptor.all.first { $0.id == self }?.binaryName ?? rawValue
    }

    /// Whether the harness can be embedded over a structured stdio protocol
    /// today. Harnesses without an adapter are shown in Settings but cannot be
    /// selected for a session yet.
    public var hasAdapter: Bool {
        if self == .pi { return true }
        return AgentRuntimeFactory.hasAdapter(for: self)
    }

    /// Resolves a persisted harness identifier against the available runtimes,
    /// falling back to `.pi` (or the first available runtime) when removed or empty.
    public static func resolved(_ stored: HarnessID?, available: [HarnessID]) -> HarnessID {
        if let stored, !stored.rawValue.isEmpty, available.contains(stored) {
            return stored
        }
        if available.contains(.pi) { return .pi }
        return available.first ?? .pi
    }
}
