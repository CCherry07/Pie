//
//  BrowserModels.swift
//  PiCode
//
//  Zero-dependency core models, URL normalization, link routing policy,
//  project-isolated profile UUIDv5 derivation, viewport zoom math, terminal
//  dev-server URL sniffing, JS bridge parsing, and AI context formatters for
//  the native macOS 27 embedded browser panel.
//

import CoreGraphics
import CryptoKit
import Foundation

// MARK: - Link routing & profile preferences

/// Controls which clicked http(s) links open inside Pie's embedded browser
/// panel versus handing off to the user's system default browser.
enum BrowserLinkRoutingPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    case localDevOnly
    case allInPanel
    case alwaysExternal

    var id: String { rawValue }

    var label: String {
        switch self {
        case .localDevOnly:
            return L10n.string("Local development URLs only")
        case .allInPanel:
            return L10n.string("All web links")
        case .alwaysExternal:
            return L10n.string("Always use default browser")
        }
    }

    func shouldOpenInBuiltInBrowser(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        switch self {
        case .localDevOnly:
            return BrowserURLNormalizer.isLocalDevelopmentURL(url)
        case .allInPanel:
            return true
        case .alwaysExternal:
            return false
        }
    }
}

/// Storage persistence mode for `WKWebsiteDataStore`.
enum BrowserProfileMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case projectIsolated
    case ephemeral

    var id: String { rawValue }

    var label: String {
        switch self {
        case .projectIsolated:
            return L10n.string("Isolated per project")
        case .ephemeral:
            return L10n.string("Temporary (ephemeral)")
        }
    }

    /// Fixed RFC 4122 namespace UUID dedicated to Pie per-project browser stores.
    private static let pieBrowserNamespace = UUID(uuidString: "7B8F6B20-4C6D-4F1E-9A83-3F29E51C7A01")!

    /// Derives a deterministic RFC 4122 UUIDv5 from a canonicalized project path
    /// so every session inside the same project shares login cookies while staying
    /// isolated from other projects.
    static func projectStoreIdentifier(for projectPath: String) -> UUID {
        let canonical = CanonicalPath.of(projectPath)
        var input = Data()
        withUnsafeBytes(of: pieBrowserNamespace.uuid) { bytes in
            input.append(contentsOf: bytes)
        }
        input.append(Data(canonical.utf8))

        let digest = Insecure.SHA1.hash(data: input)
        var bytes = Array(digest.prefix(16))
        // Set version to 5 (0101xxxx) and variant to RFC 4122 (10xxxxxx).
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80

        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

// MARK: - Viewport presets

enum BrowserViewportPreset: String, CaseIterable, Identifiable, Sendable {
    case responsive
    case desktop1280
    case tablet768
    case mobile390

    var id: String { rawValue }

    var label: String {
        switch self {
        case .responsive: return L10n.string("Responsive")
        case .desktop1280: return L10n.string("Desktop (1280)")
        case .tablet768: return L10n.string("Tablet (768)")
        case .mobile390: return L10n.string("Mobile (390)")
        }
    }

    var shortLabel: String {
        switch self {
        case .responsive: return L10n.string("Fit")
        case .desktop1280: return "1280"
        case .tablet768: return "768"
        case .mobile390: return "390"
        }
    }

    var logicalWidth: CGFloat? {
        switch self {
        case .responsive: return nil
        case .desktop1280: return 1280
        case .tablet768: return 768
        case .mobile390: return 390
        }
    }

    var logicalHeight: CGFloat? {
        switch self {
        case .mobile390: return 844
        default: return nil
        }
    }

    /// Computes a proportional zoom factor so fixed desktop/tablet viewports fit
    /// inside narrower inspector widths without horizontal clipping.
    func recommendedZoom(forAvailableWidth availableWidth: CGFloat) -> CGFloat {
        guard let targetWidth = logicalWidth, targetWidth > 0, availableWidth > 0 else {
            return 1.0
        }
        guard availableWidth < targetWidth else { return 1.0 }
        return max(0.35, min(1.0, availableWidth / targetWidth))
    }
}

// MARK: - URL normalization & classification

enum BrowserURLNormalizer {
    private static let allowedSchemes: Set<String> = ["http", "https", "about"]

    static func isAllowedScheme(_ scheme: String?) -> Bool {
        guard let scheme = scheme?.lowercased(), !scheme.isEmpty else { return false }
        return allowedSchemes.contains(scheme)
    }

    /// Normalizes free-form address-bar input into a safe `http`, `https`, or `about:blank` URL.
    /// Rejects dangerous schemes (`javascript:`, `file:`, `data:`, etc.) and arbitrary search text.
    static func normalizeUserInput(_ raw: String) -> URL? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil else {
            return nil
        }

        // Exact about:blank support.
        if trimmed.lowercased() == "about:blank" {
            return URL(string: "about:blank")
        }

        // Shorthand local port syntax: `:5173`, `:3000/dashboard?tab=1`.
        if trimmed.hasPrefix(":") {
            let afterColon = trimmed.dropFirst()
            let portDigits = afterColon.prefix { $0.isNumber }
            guard !portDigits.isEmpty,
                  let port = Int(portDigits),
                  (1...65535).contains(port) else {
                return nil
            }
            let remainder = afterColon.dropFirst(portDigits.count)
            guard remainder.isEmpty || remainder.hasPrefix("/") || remainder.hasPrefix("?") || remainder.hasPrefix("#") else {
                return nil
            }
            return URL(string: "http://localhost\(trimmed)")
        }

        // Explicit `scheme://...`.
        if let schemeRange = trimmed.range(of: "://") {
            let scheme = String(trimmed[..<schemeRange.lowerBound]).lowercased()
            guard scheme == "http" || scheme == "https" else { return nil }
            guard let url = URL(string: trimmed),
                  let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }

        // Bare bracketed IPv6 literal: `[::1]:3000` or `[::1]/path`.
        if trimmed.hasPrefix("[") {
            let candidate = "http://\(trimmed)"
            guard let url = URL(string: candidate),
                  let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }

        // Bare `host:port` vs disallowed custom scheme (`javascript:...`, `file:...`, `data:...`).
        let authorityEnd = trimmed.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? trimmed.endIndex
        let authority = String(trimmed[..<authorityEnd])

        if let colonIndex = authority.firstIndex(of: ":") {
            let hostPart = String(authority[..<colonIndex])
            let portPart = String(authority[authority.index(after: colonIndex)...])
            guard !hostPart.isEmpty,
                  !portPart.isEmpty,
                  portPart.allSatisfy(\.isNumber),
                  let port = Int(portPart),
                  (1...65535).contains(port),
                  isSyntacticallyValidHost(hostPart) else {
                return nil
            }
            let scheme = isLocalDevelopmentHost(hostPart) ? "http" : "https"
            guard let url = URL(string: "\(scheme)://\(trimmed)"),
                  let host = url.host, !host.isEmpty else {
                return nil
            }
            return url
        }

        // Bare hostname without port or scheme.
        guard isSyntacticallyValidHost(authority) else { return nil }
        let lowerHost = authority.lowercased()
        if isLocalDevelopmentHost(lowerHost) {
            return URL(string: "http://\(trimmed)")
        }
        guard lowerHost.contains("."), !lowerHost.hasPrefix("."), !lowerHost.hasSuffix(".") else {
            return nil
        }
        return URL(string: "https://\(trimmed)")
    }

    /// Returns true for local development URLs (`localhost`, `*.localhost`,
    /// `127.0.0.1`, `::1`, `0.0.0.0`, `*.local`).
    static func isLocalDevelopmentURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            return false
        }
        return isLocalDevelopmentHost(url.host)
    }

    static func isLocalDevelopmentHost(_ rawHost: String?) -> Bool {
        guard let rawHost else { return false }
        let host = normalizedHost(rawHost)
        guard !host.isEmpty else { return false }
        if host == "localhost"
            || host.hasSuffix(".localhost")
            || host == "127.0.0.1"
            || host == "::1"
            || host == "0.0.0.0"
            || host.hasSuffix(".local") {
            return true
        }
        return false
    }

    /// Strict loopback host check for session-scoped self-signed TLS confirmation.
    /// Deliberately excludes LAN IPs, `.local` mDNS names, and spoofed suffixes.
    static func isLoopbackHost(_ rawHost: String?) -> Bool {
        guard let rawHost else { return false }
        let host = normalizedHost(rawHost)
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }

    private static func normalizedHost(_ raw: String) -> String {
        var host = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        return host
    }

    private static func isSyntacticallyValidHost(_ host: String) -> Bool {
        guard !host.isEmpty else { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789.-")
        return host.unicodeScalars.allSatisfy { allowed.contains($0) }
    }
}

// MARK: - Terminal / bash local dev-server URL detection

enum LocalDevURLDetector {
    private static let ansiRegex = try? NSRegularExpression(
        pattern: #"\x1B(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1B]*(?:\x07|\x1B\\))"#,
        options: []
    )
    private static let localURLRegex = try? NSRegularExpression(
        pattern: #"https?://(?:localhost|[a-zA-Z0-9-]+\.localhost|127\.0\.0\.1|\[::1\]|0\.0\.0\.0|[a-zA-Z0-9-]+\.local)(?::\d{2,5})?(?:/[^\s"'<>)\]]*)?"#,
        options: [.caseInsensitive]
    )

    static func stripANSIEscapes(_ raw: String) -> String {
        guard raw.utf8.contains(0x1B), let regex = ansiRegex else { return raw }
        let range = NSRange(raw.startIndex..<raw.endIndex, in: raw)
        return regex.stringByReplacingMatches(in: raw, options: [], range: range, withTemplate: "")
    }

    static func extractURLs(from rawText: String) -> [URL] {
        guard rawText.utf8.contains(UInt8(ascii: ":")) else { return [] }
        let cleaned = stripANSIEscapes(rawText)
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
                  BrowserURLNormalizer.isLocalDevelopmentURL(url) else {
                continue
            }
            let key = originKey(for: url)
            if seenOrigins.insert(key).inserted {
                results.append(url)
            }
        }
        return results
    }

    /// Merges newly detected URLs into `existing`, promoting newer arrivals to the
    /// front, deduplicating by `(scheme, host, port)`, and capping to `limit`.
    static func merge(_ detected: [URL], into existing: [URL], limit: Int = 6) -> [URL] {
        guard limit > 0 else { return [] }
        var combined = existing
        for url in detected {
            let key = originKey(for: url)
            combined.removeAll { originKey(for: $0) == key }
            combined.insert(url, at: 0)
        }
        if combined.count > limit {
            combined = Array(combined.prefix(limit))
        }
        return combined
    }

    static func originKey(for url: URL) -> String {
        let scheme = (url.scheme ?? "http").lowercased()
        let host = (url.host ?? "").lowercased()
        let port = url.port ?? (scheme == "https" ? 443 : 80)
        return "\(scheme)://\(host):\(port)"
    }

    /// Concise display label like `localhost:5173`.
    static func compactLabel(for url: URL) -> String {
        let host = url.host ?? url.absoluteString
        if let port = url.port {
            return "\(host):\(port)"
        }
        return host
    }
}

// MARK: - Diagnostics & Element Picker models

struct BrowserConsoleEntry: Identifiable, Equatable, Sendable {
    enum Level: String, Codable, Equatable, Sendable {
        case log
        case info
        case warn
        case error
    }

    let id: UUID
    let timestamp: Date
    let level: Level
    let message: String
    let stack: String?
    let sourceURL: String?
    let lineNumber: Int?

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        level: Level,
        message: String,
        stack: String? = nil,
        sourceURL: String? = nil,
        lineNumber: Int? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.message = message
        self.stack = stack
        self.sourceURL = sourceURL
        self.lineNumber = lineNumber
    }
}

struct BrowserNetworkEntry: Identifiable, Equatable, Sendable {
    enum Kind: String, Codable, Equatable, Sendable {
        case fetch
        case xhr
    }

    let id: UUID
    let timestamp: Date
    let kind: Kind
    let method: String
    let url: String
    let status: Int?
    let durationMs: Int?
    let errorText: String?

    var isFailure: Bool {
        if let errorText, !errorText.isEmpty { return true }
        guard let status else { return true }
        return status >= 400
    }

    init(
        id: UUID = UUID(),
        timestamp: Date = Date(),
        kind: Kind,
        method: String,
        url: String,
        status: Int? = nil,
        durationMs: Int? = nil,
        errorText: String? = nil
    ) {
        self.id = id
        self.timestamp = timestamp
        self.kind = kind
        self.method = method
        self.url = url
        self.status = status
        self.durationMs = durationMs
        self.errorText = errorText
    }
}

struct BrowserPickedElement: Equatable, Sendable {
    let pageURL: String
    let pageTitle: String
    let selector: String
    let tagName: String
    let idAttribute: String?
    let classNames: [String]
    let textPreview: String
    let outerHTMLSnippet: String
    let boundingRect: CGRect
    let computedStyles: [String: String]
    var frameworkHint: String?
    let pickToken: String?

    var compactLabel: String {
        var label = tagName.lowercased()
        if let idAttribute, !idAttribute.isEmpty {
            label += "#\(idAttribute)"
        }
        let classes = classNames.prefix(2).filter { !$0.isEmpty }
        if !classes.isEmpty {
            label += "." + classes.joined(separator: ".")
        }
        return label
    }
}

enum BrowserBridgeEvent: Equatable, Sendable {
    case console(BrowserConsoleEntry)
    case network(BrowserNetworkEntry)
    case elementPicked(BrowserPickedElement)
    case pickerCancelled
    case selectionChanged(hasSelection: Bool)
}

enum BrowserBridgeMessageParser {
    static let maxConsoleMessageChars = 4_000
    static let maxStackChars = 2_000
    static let maxOuterHTMLChars = 1_500
    static let maxTextPreviewChars = 300

    static func parse(_ raw: Any) -> BrowserBridgeEvent? {
        guard let dict = raw as? [String: Any],
              let kind = dict["kind"] as? String else {
            return nil
        }

        switch kind {
        case "console", "pageError":
            let rawLevel = (dict["level"] as? String)?.lowercased() ?? (kind == "pageError" ? "error" : "log")
            let level = BrowserConsoleEntry.Level(rawValue: rawLevel) ?? .log
            let rawMessage = (dict["message"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawMessage.isEmpty else { return nil }
            let message = clip(rawMessage, limit: maxConsoleMessageChars)
            let stack = (dict["stack"] as? String).flatMap { rawStack -> String? in
                let trimmed = rawStack.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : clip(trimmed, limit: maxStackChars)
            }
            let sourceURL = (dict["sourceURL"] as? String).flatMap { $0.isEmpty ? nil : clip($0, limit: 500) }
            let lineNumber = intValue(dict["lineNumber"])
            return .console(BrowserConsoleEntry(
                level: level,
                message: message,
                stack: stack,
                sourceURL: sourceURL,
                lineNumber: lineNumber
            ))

        case "network":
            let rawTransport = (dict["transport"] as? String)?.lowercased() ?? "fetch"
            let transport = BrowserNetworkEntry.Kind(rawValue: rawTransport) ?? .fetch
            let method = ((dict["method"] as? String) ?? "GET").uppercased()
            let url = (dict["url"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !url.isEmpty else { return nil }
            let status = intValue(dict["status"])
            let durationMs = intValue(dict["durationMs"])
            let errorText = (dict["errorText"] as? String).flatMap { rawError -> String? in
                let trimmed = rawError.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : clip(trimmed, limit: 600)
            }
            return .network(BrowserNetworkEntry(
                kind: transport,
                method: method,
                url: clip(url, limit: 1_000),
                status: status,
                durationMs: durationMs,
                errorText: errorText
            ))

        case "elementPicked":
            let selector = (dict["selector"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let tagName = (dict["tagName"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !selector.isEmpty, !tagName.isEmpty else { return nil }
            let pageURL = clip((dict["pageURL"] as? String) ?? "", limit: 1_000)
            let pageTitle = clip((dict["pageTitle"] as? String) ?? "", limit: 240)
            let idAttr = (dict["idAttribute"] as? String).flatMap { $0.isEmpty ? nil : clip($0, limit: 120) }
            let classes = (dict["classNames"] as? [String] ?? [])
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .prefix(12)
            let textPreview = clip((dict["textPreview"] as? String) ?? "", limit: maxTextPreviewChars)
            let outerHTML = clip((dict["outerHTMLSnippet"] as? String) ?? "", limit: maxOuterHTMLChars)

            var rect = CGRect.zero
            if let rectDict = dict["rect"] as? [String: Any] {
                rect = CGRect(
                    x: doubleValue(rectDict["x"]) ?? 0,
                    y: doubleValue(rectDict["y"]) ?? 0,
                    width: max(0, doubleValue(rectDict["width"]) ?? 0),
                    height: max(0, doubleValue(rectDict["height"]) ?? 0)
                )
            }

            var styles: [String: String] = [:]
            if let rawStyles = dict["computedStyles"] as? [String: Any] {
                for (key, value) in rawStyles.prefix(20) {
                    if let stringValue = value as? String, !stringValue.isEmpty {
                        styles[clip(key, limit: 48)] = clip(stringValue, limit: 120)
                    }
                }
            }
            let frameworkHint = (dict["frameworkHint"] as? String).flatMap { rawHint -> String? in
                let trimmed = rawHint.trimmingCharacters(in: .whitespacesAndNewlines)
                return trimmed.isEmpty ? nil : clip(trimmed, limit: 300)
            }
            let pickToken = (dict["pickToken"] as? String).flatMap { $0.isEmpty ? nil : clip($0, limit: 64) }

            return .elementPicked(BrowserPickedElement(
                pageURL: pageURL,
                pageTitle: pageTitle,
                selector: clip(selector, limit: 500),
                tagName: tagName,
                idAttribute: idAttr,
                classNames: Array(classes),
                textPreview: textPreview,
                outerHTMLSnippet: outerHTML,
                boundingRect: rect,
                computedStyles: styles,
                frameworkHint: frameworkHint,
                pickToken: pickToken
            ))

        case "pickerCancelled":
            return .pickerCancelled

        case "selectionChanged":
            let hasSelection = (dict["hasSelection"] as? Bool) ?? false
            return .selectionChanged(hasSelection: hasSelection)

        default:
            return nil
        }
    }

    static func parseBatch(_ raw: Any) -> [BrowserBridgeEvent] {
        if let items = raw as? [Any] {
            return items.compactMap { parse($0) }
        }
        if let single = parse(raw) {
            return [single]
        }
        return []
    }

    private static func clip(_ text: String, limit: Int) -> String {
        guard text.count > limit else { return text }
        return String(text.prefix(max(1, limit - 1))) + "…"
    }

    private static func intValue(_ raw: Any?) -> Int? {
        if let int = raw as? Int { return int }
        if let num = raw as? NSNumber { return num.intValue }
        if let double = raw as? Double { return Int(double) }
        return nil
    }

    private static func doubleValue(_ raw: Any?) -> Double? {
        if let double = raw as? Double { return double }
        if let int = raw as? Int { return Double(int) }
        if let num = raw as? NSNumber { return num.doubleValue }
        return nil
    }
}

// MARK: - AI context formatting

enum BrowserContextFormatter {
    static func formatElement(_ element: BrowserPickedElement) -> String {
        var lines: [String] = []
        if !element.pageURL.isEmpty {
            lines.append("Browser element from `\(element.pageURL)`:")
        } else {
            lines.append("Browser element:")
        }
        lines.append("- Selector: `\(element.selector)`")
        if let hint = element.frameworkHint, !hint.isEmpty {
            lines.append("- Component: `\(hint)`")
        }
        if element.boundingRect.width > 0 || element.boundingRect.height > 0 {
            let w = Int(element.boundingRect.width.rounded())
            let h = Int(element.boundingRect.height.rounded())
            let x = Int(element.boundingRect.origin.x.rounded())
            let y = Int(element.boundingRect.origin.y.rounded())
            lines.append("- Rect: `\(w)×\(h)` at `(\(x), \(y))`")
        }
        if !element.textPreview.isEmpty {
            lines.append("- Text: \"\(element.textPreview.oneLinePreview(limit: 160))\"")
        }
        if !element.computedStyles.isEmpty {
            let summary = element.computedStyles
                .sorted { $0.key < $1.key }
                .map { "\($0.key): \($0.value)" }
                .joined(separator: "; ")
            lines.append("- Styles: `\(summary)`")
        }
        if !element.outerHTMLSnippet.isEmpty {
            lines.append("")
            lines.append("```html")
            lines.append(element.outerHTMLSnippet)
            lines.append("```")
        }
        return lines.joined(separator: "\n")
    }

    static func formatConsoleEntries(_ entries: [BrowserConsoleEntry], pageURL: String? = nil) -> String {
        guard !entries.isEmpty else { return "" }
        var lines: [String] = []
        if let pageURL, !pageURL.isEmpty {
            lines.append("Browser console logs from `\(pageURL)`:")
        } else {
            lines.append("Browser console logs:")
        }
        lines.append("```text")
        for entry in entries.prefix(20) {
            var location = ""
            if let sourceURL = entry.sourceURL, !sourceURL.isEmpty {
                let lineSuffix = entry.lineNumber.map { ":\($0)" } ?? ""
                location = " (\(sourceURL)\(lineSuffix))"
            }
            lines.append("[\(entry.level.rawValue.uppercased())]\(location) \(entry.message)")
            if let stack = entry.stack, !stack.isEmpty {
                lines.append(stack)
            }
        }
        lines.append("```")
        return lines.joined(separator: "\n")
    }

    static func formatNetworkEntries(_ entries: [BrowserNetworkEntry], pageURL: String? = nil) -> String {
        guard !entries.isEmpty else { return "" }
        var lines: [String] = []
        if let pageURL, !pageURL.isEmpty {
            lines.append("Browser network activity from `\(pageURL)`:")
        } else {
            lines.append("Browser network activity:")
        }
        lines.append("```text")
        for entry in entries.prefix(20) {
            let statusPart = entry.status.map(String.init) ?? "FAILED"
            let durationPart = entry.durationMs.map { " (\($0)ms)" } ?? ""
            let errorPart = entry.errorText.map { " — \($0)" } ?? ""
            lines.append("[\(entry.kind.rawValue.uppercased())] \(entry.method) \(statusPart) \(entry.url)\(durationPart)\(errorPart)")
        }
        lines.append("```")
        return lines.joined(separator: "\n")
    }
}
