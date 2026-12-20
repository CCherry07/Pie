//
//  HarnessProviderCatalog.swift
//  PiCode
//
//  Resolves harness provider support and literal/env API keys.
//

import Foundation

enum HarnessProviderCatalog {
    static func supports(providerID: String, on harness: HarnessID) -> Bool {
        harness == .pi
    }

    static func apiKey(_ provider: ProviderConfiguration) -> String? {
        guard let value = provider.apiKey, !value.isEmpty else { return nil }
        if value.hasPrefix("$") { return ProcessInfo.processInfo.environment[String(value.dropFirst())] }
        if value.hasPrefix("!") { return nil }
        return value
    }
}
