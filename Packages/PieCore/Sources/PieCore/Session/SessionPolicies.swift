//
//  SessionPolicies.swift
//  PieCore
//
//  Pure-Foundation session policies shared between macOS and iOS:
//  Plan → Execute transition rules, offline title fallback, and local dev-server URL scanning.
//

import Foundation

// MARK: - Plan Mode → Execute Transition

public enum PlanExecutePolicy {
    /// Standard instruction sent when the user approves executing the plan produced
    /// in read-only Plan mode.
    public static let defaultExecutionPrompt = "Proceed with implementing the plan above."

    /// Returns true when a completed turn in Plan mode should surface the one-click
    /// "Execute Plan" confirmation bar.
    public static func shouldOfferExecutionAfterTurn(
        isSidecar: Bool,
        isReadOnlySubagent: Bool,
        supportsPermissions: Bool,
        permissionMode: PiPermissionMode,
        willRetry: Bool,
        endedWithAssistantMessage: Bool
    ) -> Bool {
        guard !isSidecar, !isReadOnlySubagent else { return false }
        guard supportsPermissions, permissionMode == .plan else { return false }
        guard !willRetry, endedWithAssistantMessage else { return false }
        return true
    }

    /// Whether the Plan Execute bar should currently remain visible in the tray.
    public static func shouldDisplayBanner(
        hasCompletedPlanTurn: Bool,
        isMainRole: Bool,
        supportsPermissions: Bool,
        permissionMode: PiPermissionMode,
        hasPendingWork: Bool,
        hasPendingPermissionRequest: Bool
    ) -> Bool {
        hasCompletedPlanTurn
            && isMainRole
            && supportsPermissions
            && permissionMode == .plan
            && !hasPendingWork
            && !hasPendingPermissionRequest
    }
}

// MARK: - Offline Session Title Fallback

public enum SessionTitleFallback {
    public static func fallback(for prompt: String) -> String? {
        let message = prompt
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\n", with: " ")
        let withoutCommand = message.hasPrefix("/")
            ? String(message.dropFirst())
            : message
        let source = withoutCommand.trimmingCharacters(in: .whitespaces).isEmpty
            ? message
            : withoutCommand
        let words = source
            .split(whereSeparator: \.isWhitespace)
            .prefix(6)
            .joined(separator: " ")
        let clipped = String(words.prefix(48)).trimmingCharacters(in: .whitespaces)
        return clipped.isEmpty ? nil : clipped
    }
}

// MARK: - Local Dev-Server URL Scanner

public enum PieCoreLocalDevURLScanner {
    private static let ansiRegex = try? NSRegularExpression(
        pattern: #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"#,
        options: []
    )
    private static let localURLRegex = try? NSRegularExpression(
        pattern: #"https?://(?:localhost|[a-zA-Z0-9-]+\.localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0|[a-zA-Z0-9-]+\.local)(?::\d{2,5})?(?:/[^\s"'<>)\]]*)?"#,
        options: [.caseInsensitive]
    )

    public static func extractURLs(from rawText: String) -> [URL] {
        guard rawText.utf8.contains(UInt8(ascii: ":")) else { return [] }
        let cleaned: String
        if rawText.utf8.contains(0x1B), let ansiRegex {
            let range = NSRange(rawText.startIndex..<rawText.endIndex, in: rawText)
            cleaned = ansiRegex.stringByReplacingMatches(in: rawText, options: [], range: range, withTemplate: "")
        } else {
            cleaned = rawText
        }
        guard let regex = localURLRegex else { return [] }
        let nsRange = NSRange(cleaned.startIndex..<cleaned.endIndex, in: cleaned)
        let matches = regex.matches(in: cleaned, options: [], range: nsRange)
        guard !matches.isEmpty else { return [] }

        var results: [URL] = []
        var seenOrigins: Set<String> = []
        for match in matches {
            guard let swiftRange = Range(match.range, in: cleaned) else { continue }
            var candidate = String(cleaned[swiftRange])
            while let last = candidate.last, ".,;:!?)".contains(last) {
                candidate.removeLast()
            }
            guard var components = URLComponents(string: candidate) else { continue }
            if components.host == "0.0.0.0" {
                components.host = "localhost"
            }
            guard let url = components.url,
                  let host = url.host?.lowercased(),
                  !host.isEmpty else {
                continue
            }
            let scheme = (url.scheme ?? "http").lowercased()
            let port = url.port ?? (scheme == "https" ? 443 : 80)
            let key = "\(scheme)://\(host):\(port)"
            if seenOrigins.insert(key).inserted {
                results.append(url)
            }
        }
        return results
    }
}
