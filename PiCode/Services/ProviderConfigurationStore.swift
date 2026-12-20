//
//  ProviderConfigurationStore.swift
//  PiCode
//
//  Lossless JSON-backed storage shared by the neutral registry and exporters.
//

import Foundation

enum ProviderConfigurationStore {
    static func load(from url: URL) -> [ProviderConfiguration] {
        guard let root = try? readObject(at: url),
              let providers = root["providers"]?.objectValue else { return [] }
        return providers.keys.sorted().compactMap { id in
            guard let entry = providers[id]?.objectValue else { return nil }
            var extra = entry
            for key in ["baseUrl", "api", "apiKey", "models"] { extra.removeValue(forKey: key) }
            let models = (entry["models"]?.arrayValue ?? []).compactMap { value -> ProviderModelConfiguration? in
                guard let object = value.objectValue, let modelID = object["id"]?.stringValue else { return nil }
                return ProviderModelConfiguration(
                    id: modelID,
                    name: object["name"]?.stringValue,
                    reasoning: object["reasoning"]?.boolValue ?? false,
                    acceptsImages: (object["input"]?.arrayValue ?? []).contains(.string("image")),
                    contextWindow: object["contextWindow"]?.doubleValue.map { Int($0) },
                    maxTokens: object["maxTokens"]?.doubleValue.map { Int($0) }
                )
            }
            return ProviderConfiguration(
                id: id,
                baseURL: entry["baseUrl"]?.stringValue,
                api: entry["api"]?.stringValue,
                apiKey: entry["apiKey"]?.stringValue,
                models: models,
                extra: extra
            )
        }
    }

    static func save(
        _ providers: [ProviderConfiguration],
        to url: URL,
        modelTransform: ((ProviderModelConfiguration, inout [String: JSONValue]) -> Void)? = nil
    ) throws {
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.ProviderStore") {
            var root: [String: JSONValue] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                // Fail closed if the existing file is unreadable or malformed so we never
                // silently wipe providers or JSONC-configured overrides.
                root = try readObject(at: url)
            }
            let previous = root["providers"]?.objectValue ?? [:]
            var encoded: [String: JSONValue] = [:]
            for provider in providers {
                var entry = provider.extra
                set(provider.baseURL, key: "baseUrl", in: &entry)
                set(provider.api, key: "api", in: &entry)
                set(provider.apiKey, key: "apiKey", in: &entry)
                let oldProvider = previous[provider.id]?.objectValue
                let oldModels = (oldProvider?["models"]?.arrayValue ?? [])
                    .compactMap(\.objectValue)
                    .reduce(into: [String: [String: JSONValue]]()) { result, object in
                        if let id = object["id"]?.stringValue { result[id] = object }
                    }
                if provider.models.isEmpty && oldProvider?["models"] == nil && !provider.extra.isEmpty {
                    entry.removeValue(forKey: "models")
                } else {
                    entry["models"] = .array(provider.models.map { model in
                        var object = oldModels[model.id] ?? [:]
                        object["id"] = .string(model.id)
                        set(model.name == model.id ? nil : model.name, key: "name", in: &object)
                        object["reasoning"] = .bool(model.reasoning)
                        object["input"] = .array(model.acceptsImages
                            ? [.string("text"), .string("image")]
                            : [.string("text")])
                        set(model.contextWindow, key: "contextWindow", in: &object)
                        set(model.maxTokens, key: "maxTokens", in: &object)
                        modelTransform?(model, &object)
                        return .object(object)
                    })
                }
                encoded[provider.id] = .object(entry)
            }
            // Pi rejects a models.json without `providers`, even when empty.
            root["providers"] = .object(encoded)
            try write(.object(root), to: url)
        }
    }

    private static func set(_ value: String?, key: String, in object: inout [String: JSONValue]) {
        if let value, !value.isEmpty { object[key] = .string(value) }
        else { object.removeValue(forKey: key) }
    }

    private static func set(_ value: Int?, key: String, in object: inout [String: JSONValue]) {
        if let value { object[key] = .number(Double(value)) }
        else { object.removeValue(forKey: key) }
    }

    static func readObject(at url: URL) throws -> [String: JSONValue] {
        let rawData = try Data(contentsOf: url)
        let data = JSONCStripper.strip(rawData)
        guard let object = try JSONCoding.decode(data).objectValue else {
            throw NSError(domain: "PiCode.ProviderStore", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Expected a JSON object at \(url.path)."])
        }
        return object
    }

    /// Atomically writes `0600` JSON via a sibling temporary file created directly
    /// with mode `0600` inside a `0700` directory (no `0644` TOCTOU window).
    /// Skips writing when on-disk bytes already match identically.
    static func write(_ value: JSONValue, to url: URL) throws {
        let newData = Data(JSONScanner.serialize(value, pretty: true).utf8)
        if let existing = try? Data(contentsOf: url), existing == newData {
            return
        }
        try PiFileLock.writeAtomically(
            newData,
            to: url,
            permissions: 0o600,
            directoryPermissions: 0o700,
            fsync: true
        )
    }
}
