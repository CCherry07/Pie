//
//  PathUtilities.swift
//  PieCore
//
//  Cross-platform path helpers, Pi agent directory layout (`PiPaths`),
//  session bucket decoding, file classification, and cached `CanonicalPath`.
//

import Foundation
import Synchronization

public extension String {
    /// Replaces the home directory prefix with `~` for display.
    var abbreviatingHomeDirectory: String {
        let home = NSHomeDirectory()
        guard hasPrefix(home) else { return self }
        return "~" + dropFirst(home.count)
    }

    var expandedTildePath: String {
        (self as NSString).expandingTildeInPath
    }

    var fileURL: URL {
        URL(fileURLWithPath: self)
    }

    var isAbsolutePath: Bool {
        hasPrefix("/")
    }

    var pathExtensionLowercased: String {
        (self as NSString).pathExtension.lowercased()
    }
}

public enum FileClassification {
    /// Extensions treated as images that Pi can forward to a vision model.
    public static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "bmp", "heic", "heif", "tiff"
    ]

    /// Extensions read as text and inlined into the prompt.
    public static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "json", "jsonl", "ndjson", "geojson", "yaml", "yml", "toml", "xml", "svg", "csv", "tsv",
        "swift", "ts", "tsx", "js", "jsx", "mjs", "cjs", "py", "rb", "go", "rs", "java", "kt",
        "c", "h", "cc", "cpp", "hpp", "cs", "php", "sh", "bash", "zsh", "fish", "sql", "graphql",
        "html", "htm", "xhtml", "css", "scss", "sass", "less", "vue", "svelte", "env", "ini", "cfg", "conf",
        "diff", "patch", "log", "plist", "pbxproj", "gradle", "dockerfile", "makefile", "gitignore"
    ]

    public static func isImage(path: String) -> Bool {
        imageExtensions.contains(path.pathExtensionLowercased)
    }

    public static func isTextLike(path: String) -> Bool {
        let ext = path.pathExtensionLowercased
        if textExtensions.contains(ext) { return true }
        let name = (path as NSString).lastPathComponent.lowercased()
        return name == "dockerfile" || name == "makefile" || name == "license" || name.hasPrefix(".")
    }

    public static func mimeType(for path: String) -> String {
        switch path.pathExtensionLowercased {
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "gif": return "image/gif"
        case "webp": return "image/webp"
        case "bmp": return "image/bmp"
        case "heic": return "image/heic"
        case "heif": return "image/heif"
        case "tiff", "tif": return "image/tiff"
        case "json": return "application/json"
        case "md", "markdown": return "text/markdown"
        case "txt": return "text/plain"
        default: return "text/plain"
        }
    }
}

public enum PiSessionPathCodec {
    /// Reconstructs an absolute path from Pi's session directory naming scheme
    /// (`--Users-name-project--`). Lossy when the path contains `-`, so it is
    /// only used when the session header is unavailable.
    public static func decodeDirectoryName(_ name: String) -> String {
        var trimmed = name
        if trimmed.hasPrefix("--") { trimmed.removeFirst(2) }
        if trimmed.hasSuffix("--") { trimmed.removeLast(2) }
        guard !trimmed.isEmpty else { return "/" }
        return "/" + trimmed.replacingOccurrences(of: "-", with: "/")
    }
}

public enum PiPaths {
    public static var home: URL { URL(fileURLWithPath: NSHomeDirectory()) }

    public static var agentDirectory: URL {
        if let override = directory(fromEnvironment: "PI_AGENT_DIR") { return override }
        return home.appendingPathComponent(".pi/agent")
    }

    public static var sessionsDirectory: URL {
        if let configured = configuredSessionDirectory { return configured }
        return agentDirectory.appendingPathComponent("sessions")
    }

    public static var sidecarSessionsDirectory: URL {
        agentDirectory.appendingPathComponent("sidecar-sessions")
    }

    public static var worktreesDirectory: URL {
        agentDirectory.appendingPathComponent("worktrees", isDirectory: true)
    }

    public static func workspaceBucketName(for projectPath: String) -> String {
        let canonical = CanonicalPath.of(projectPath)
        let stripped = canonical.trimmingCharacters(in: CharacterSet(charactersIn: "/\\"))
        let sanitized = stripped.map { ch -> Character in
            switch ch {
            case "/", "\\", ":": return "-"
            default: return ch
            }
        }
        let body = String(sanitized)
        return "--\(body.isEmpty ? "root" : body)--"
    }

    public static func sidecarSessionDirectory(for projectPath: String) -> URL {
        sidecarSessionsDirectory.appendingPathComponent(
            workspaceBucketName(for: projectPath),
            isDirectory: true
        )
    }

    public static func sessionBucketDirectory(for mainProjectPath: String) -> URL {
        sessionsDirectory.appendingPathComponent(
            workspaceBucketName(for: mainProjectPath),
            isDirectory: true
        )
    }

    public static func workspacePresetBucketName(for presetName: String) -> String {
        ProjectIdentity.workspaceSessionBucketName(for: presetName)
    }

    public static func workspacePresetSessionBucketDirectory(for presetName: String) -> URL {
        sessionsDirectory.appendingPathComponent(
            workspacePresetBucketName(for: presetName),
            isDirectory: true
        )
    }

    public static var settingsFile: URL { agentDirectory.appendingPathComponent("settings.json") }
    public static var workspacesFile: URL { agentDirectory.appendingPathComponent("workspaces.json") }
    public static var mcpFile: URL { agentDirectory.appendingPathComponent("mcp.json") }
    public static var skillsDirectory: URL { agentDirectory.appendingPathComponent("skills") }
    public static var userAgentsSkillsDirectory: URL { home.appendingPathComponent(".agents/skills") }
    public static var trustFile: URL { agentDirectory.appendingPathComponent("trust.json") }
    public static var authFile: URL { agentDirectory.appendingPathComponent("auth.json") }
    public static var modelsFile: URL { agentDirectory.appendingPathComponent("models.json") }
    public static var budgetConfigFile: URL { agentDirectory.appendingPathComponent("budget.json") }
    public static var budgetDatabaseFile: URL { agentDirectory.appendingPathComponent("budget.db") }
    public static var modelsStoreFile: URL { agentDirectory.appendingPathComponent("models-store.json") }

    private static let configuredSessionDirectory: URL? = {
        guard let data = try? Data(contentsOf: settingsFile),
              let root = try? JSONCoding.decode(data),
              let raw = root["sessionDir"]?.stringValue
        else { return nil }
        return directory(fromUserPath: raw)
    }()

    private static func directory(fromEnvironment key: String) -> URL? {
        guard let raw = ProcessInfo.processInfo.environment[key], !raw.isEmpty else { return nil }
        return directory(fromUserPath: raw)
    }

    private static func directory(fromUserPath raw: String) -> URL? {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !path.isEmpty else { return nil }
        if path.hasPrefix("file://"), let url = URL(string: path) { return url.standardizedFileURL }
        path = (path as NSString).expandingTildeInPath
        guard path.isAbsolutePath else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}

/// Canonical path helper. Uses `resolvingSymlinksInPath` so a project reached
/// through a symlink groups with the same sessions Pi recorded.
public enum CanonicalPath {
    private struct CacheState: Sendable {
        var entries: [String: (resolved: String, expiresAt: Double)] = [:]
    }

    private static let cache = Mutex<CacheState>(CacheState())
    private static let ttlSeconds: Double = 5.0
    private static let maxEntries = 4_096

    public static func of(_ path: String) -> String {
        guard !path.isEmpty else { return path }
        let now = CFAbsoluteTimeGetCurrent()
        if let hit = cache.withLock({ state -> String? in
            guard let entry = state.entries[path], entry.expiresAt > now else { return nil }
            return entry.resolved
        }) {
            return hit
        }

        let resolved = URL(fileURLWithPath: path)
            .resolvingSymlinksInPath()
            .standardizedFileURL
            .path

        cache.withLock { state in
            if state.entries.count >= maxEntries {
                state.entries.removeAll(keepingCapacity: true)
            }
            state.entries[path] = (resolved, now + ttlSeconds)
        }
        return resolved
    }

    public static func invalidateCache() {
        cache.withLock { $0.entries.removeAll(keepingCapacity: true) }
    }
}
