//
//  ProviderRegistry.swift
//  PiCode
//
//  Single-source-of-truth provider catalog backed directly by Pi's `models.json`
//  (one-time migration from legacy `Application Support/PiCode/providers.json`).
//

import Foundation

enum ProviderRegistry {
    static var fileURL: URL { PiPaths.modelsFile }

    private static var legacyFileURL: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("PiCode", isDirectory: true)
            .appendingPathComponent("providers.json")
    }

    static func providers() -> [ProviderConfiguration] {
        let current = ProviderConfigurationStore.load(from: fileURL)
        if !current.isEmpty || FileManager.default.fileExists(atPath: fileURL.path) {
            return current
        }
        // One-time migration if an older build wrote providers only to providers.json.
        guard FileManager.default.fileExists(atPath: legacyFileURL.path) else { return [] }
        let legacy = ProviderConfigurationStore.load(from: legacyFileURL)
        if !legacy.isEmpty { try? save(legacy) }
        return legacy
    }

    static func save(_ providers: [ProviderConfiguration]) throws {
        try PiProviderService.saveCustomProviders(ProviderModelCapabilities.normalized(providers))
    }

    static func synchronize(_ providers: [ProviderConfiguration],
                            with harnesses: Set<HarnessID>) throws {
        guard harnesses.contains(.pi), !providers.isEmpty else { return }
        try PiProviderService.saveCustomProviders(ProviderModelCapabilities.normalized(providers))
    }
}
