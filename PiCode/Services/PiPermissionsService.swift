//
//  PiPermissionsService.swift
//  PiCode
//
//  Reads and atomically updates Pi's global `permissions` configuration inside
//  `<agentDir>/settings.json` (`defaultMode`, `allow`, `ask`, `deny`) using
//  the same exclusive `.lock` protocol as `pi-rs` `SettingsManager`.
//

import Foundation

enum PiPermissionsService {
    struct StoredConfig: Equatable, Sendable {
        /// Explicit default mode configured in `settings.json`, or `nil` when unset.
        var defaultMode: PiPermissionMode?
        var rules: PiPermissionRuleSet = PiPermissionRuleSet()
    }

    static func load(agentDirectory: URL = PiPaths.agentDirectory) -> StoredConfig {
        let url = agentDirectory.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONCoding.decode(data),
              let permissions = root.object("permissions") else {
            return StoredConfig()
        }
        let defaultMode = permissions.string("defaultMode").flatMap(PiPermissionMode.init(wireValue:))
        let rules = PiPermissionRuleSet(json: permissions)
        return StoredConfig(defaultMode: defaultMode, rules: rules)
    }

    static func setDefaultMode(
        _ mode: PiPermissionMode?,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> StoredConfig {
        try updatePermissions(agentDirectory: agentDirectory) { permissions in
            if let mode {
                permissions["defaultMode"] = mode.rawValue
            } else {
                permissions.removeValue(forKey: "defaultMode")
            }
        }
    }

    @discardableResult
    static func addRule(
        _ rule: String,
        to bucket: PiPermissionRuleBucket,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> (config: StoredConfig, added: Bool) {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (load(agentDirectory: agentDirectory), false)
        }
        var didAdd = false
        let config = try updatePermissions(agentDirectory: agentDirectory) { permissions in
            var list = (permissions[bucket.rawValue] as? [String]) ?? []
            if !list.contains(trimmed) {
                list.append(trimmed)
                permissions[bucket.rawValue] = list
                didAdd = true
            }
        }
        return (config, didAdd)
    }

    @discardableResult
    static func removeRule(
        _ rule: String,
        from bucket: PiPermissionRuleBucket,
        agentDirectory: URL = PiPaths.agentDirectory
    ) throws -> (config: StoredConfig, removed: Bool) {
        let trimmed = rule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return (load(agentDirectory: agentDirectory), false)
        }
        var didRemove = false
        let config = try updatePermissions(agentDirectory: agentDirectory) { permissions in
            var list = (permissions[bucket.rawValue] as? [String]) ?? []
            let before = list.count
            list.removeAll { $0 == trimmed }
            if list.count != before {
                didRemove = true
                if list.isEmpty {
                    permissions.removeValue(forKey: bucket.rawValue)
                } else {
                    permissions[bucket.rawValue] = list
                }
            }
        }
        return (config, didRemove)
    }

    private static func updatePermissions(
        agentDirectory: URL,
        mutate: (inout [String: Any]) -> Void
    ) throws -> StoredConfig {
        let url = agentDirectory.appendingPathComponent("settings.json")
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        return try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Permissions") {
            var root: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw NSError(
                        domain: "PiCode.Permissions",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: L10n.string("Could not parse settings.json.")]
                    )
                }
                root = parsed
            }

            var permissions = (root["permissions"] as? [String: Any]) ?? [:]
            mutate(&permissions)
            if permissions.isEmpty {
                root.removeValue(forKey: "permissions")
            } else {
                root["permissions"] = permissions
            }

            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            var withNewline = encoded
            withNewline.append(0x0A)
            try PiFileLock.writeAtomically(withNewline, to: url, permissions: 0o644, fsync: true)

            return parseStoredConfig(from: permissions)
        }
    }

    private static func parseStoredConfig(from permissions: [String: Any]) -> StoredConfig {
        let mode = (permissions["defaultMode"] as? String).flatMap(PiPermissionMode.init(wireValue:))
        let allow = (permissions["allow"] as? [String]) ?? []
        let ask = (permissions["ask"] as? [String]) ?? []
        let deny = (permissions["deny"] as? [String]) ?? []
        return StoredConfig(
            defaultMode: mode,
            rules: PiPermissionRuleSet(allow: allow, ask: ask, deny: deny)
        )
    }
}
