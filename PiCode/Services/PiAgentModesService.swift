//
//  PiAgentModesService.swift
//  PiCode
//
//  Reads and atomically updates Pi's agent execution mode defaults inside
//  `<agentDir>/settings.json` (`steeringMode`, `followUpMode`,
//  `compaction.enabled`, `retry.enabled`), keeping Settings → Sessions in sync
//  even when no active session is running.
//

import Foundation

enum PiAgentModesService {
    struct Modes: Equatable, Sendable {
        var steeringMode: String = "one-at-a-time"
        var followUpMode: String = "one-at-a-time"
        var autoCompactionEnabled: Bool = true
        var autoRetryEnabled: Bool = true
    }

    static func load(agentDirectory: URL = PiPaths.agentDirectory) -> Modes {
        let url = agentDirectory.appendingPathComponent("settings.json")
        guard let data = try? Data(contentsOf: url),
              let root = try? JSONCoding.decode(data) else {
            return Modes()
        }
        let steering = normalizedQueueMode(root["steeringMode"]?.stringValue)
        let followUp = normalizedQueueMode(root["followUpMode"]?.stringValue)
        let autoCompact = root["compaction"]?["enabled"]?.boolValue ?? true
        let autoRetry = root["retry"]?["enabled"]?.boolValue ?? true
        return Modes(
            steeringMode: steering,
            followUpMode: followUp,
            autoCompactionEnabled: autoCompact,
            autoRetryEnabled: autoRetry
        )
    }

    static func save(_ modes: Modes, agentDirectory: URL = PiPaths.agentDirectory) throws {
        let url = agentDirectory.appendingPathComponent("settings.json")
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        try PiFileLock.withExclusiveLock(lockURL: lockURL, domain: "PiCode.Settings") {
            var root: [String: Any] = [:]
            if FileManager.default.fileExists(atPath: url.path) {
                let data = try Data(contentsOf: url)
                guard let parsed = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                    throw NSError(
                        domain: "PiCode.Settings",
                        code: 1,
                        userInfo: [NSLocalizedDescriptionKey: L10n.string("Could not parse settings.json.")]
                    )
                }
                root = parsed
            }

            root["steeringMode"] = normalizedQueueMode(modes.steeringMode)
            root["followUpMode"] = normalizedQueueMode(modes.followUpMode)

            var compaction = (root["compaction"] as? [String: Any]) ?? [:]
            compaction["enabled"] = modes.autoCompactionEnabled
            root["compaction"] = compaction

            var retry = (root["retry"] as? [String: Any]) ?? [:]
            retry["enabled"] = modes.autoRetryEnabled
            root["retry"] = retry

            let encoded = try JSONSerialization.data(
                withJSONObject: root,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            var withNewline = encoded
            withNewline.append(0x0A)
            try PiFileLock.writeAtomically(withNewline, to: url, permissions: 0o644, fsync: true)
        }
    }

    private static func normalizedQueueMode(_ raw: String?) -> String {
        raw == "all" ? "all" : "one-at-a-time"
    }
}
