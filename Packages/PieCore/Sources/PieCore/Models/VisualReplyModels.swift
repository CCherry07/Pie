//
//  VisualReplyModels.swift
//  PiCode
//
//  Zero-dependency pure Swift specification, classifier, and sandboxed HTML
//  document builder for Stage 8B Visual Replies rendered inside
//  `TranscriptWebView`.
//
//  Security invariants:
//   - Transcript outer CSP permits `frame-src blob:` only (never remote origins).
//   - Every visual `<iframe>` uses `sandbox="allow-scripts"` ONLY (explicitly
//     never `allow-same-origin`, `allow-top-navigation`, or `allow-popups`).
//   - Inner Blob HTML injects its own strict CSP (`default-src 'none';
//     connect-src 'none'; ...`) preventing data exfiltration.
//   - Live iframes mount in persistent ID-anchored DOM slots outside `innerHTML`
//     re-renders so surrounding streaming updates never reload or wipe widget state.
//

import Foundation
import Synchronization

public enum VisualReplyDisplayMode: String, Codable, Equatable, Sendable {
    case preview
    case code
}

public struct VisualReplyArtifact: Identifiable, Equatable, Sendable {
    public var id: String
    public var language: String
    public var code: String
    public var title: String

    public init(id: String, language: String, code: String, title: String? = nil) {
        self.id = id
        self.language = language
        self.code = code
        let cleaned = title?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.title = cleaned.isEmpty
            ? VisualReplyClassifier.inferredTitle(from: code, language: language)
            : cleaned
    }

    public var normalizedLanguage: String {
        VisualReplyClassifier.normalizedLanguage(language)
    }

    public var badgeLabel: String {
        VisualReplyClassifier.badgeLabel(for: language)
    }

    public var suggestedFileExtension: String {
        normalizedLanguage == "svg" ? "svg" : "html"
    }

    public var suggestedFilename: String {
        VisualReplyClassifier.suggestedFilename(title: title, language: language)
    }
}

public struct VisualReplyPalette: Equatable, Sendable {
    public var isDark: Bool
    public var background: String
    public var surface: String
    public var foreground: String
    public var secondaryForeground: String
    public var border: String
    public var accent: String

    public init(
        isDark: Bool,
        background: String,
        surface: String,
        foreground: String,
        secondaryForeground: String,
        border: String,
        accent: String
    ) {
        self.isDark = isDark
        self.background = background
        self.surface = surface
        self.foreground = foreground
        self.secondaryForeground = secondaryForeground
        self.border = border
        self.accent = accent
    }

    public static let defaultLight = VisualReplyPalette(
        isDark: false,
        background: "#ffffff",
        surface: "#f7f7f8",
        foreground: "#171717",
        secondaryForeground: "rgba(23, 23, 23, 0.64)",
        border: "rgba(23, 23, 23, 0.12)",
        accent: "#2563eb"
    )

    public static let defaultDark = VisualReplyPalette(
        isDark: true,
        background: "#18181b",
        surface: "#202024",
        foreground: "rgba(244, 244, 245, 0.92)",
        secondaryForeground: "rgba(244, 244, 245, 0.62)",
        border: "rgba(255, 255, 255, 0.12)",
        accent: "#60a5fa"
    )

    private static let themeProvider = Mutex<(@Sendable (Bool) -> VisualReplyPalette)?>(nil)

    public static func registerThemeProvider(_ provider: @escaping @Sendable (Bool) -> VisualReplyPalette) {
        themeProvider.withLock { $0 = provider }
    }

    public static func current(isDark: Bool) -> VisualReplyPalette {
        if let provider = themeProvider.withLock({ $0 }) {
            return provider(isDark)
        }
        return isDark ? .defaultDark : .defaultLight
    }
}

public enum VisualReplyClassifier {
    /// Outer CSP for `TranscriptWebTemplate.html`. Allows Blob iframes only;
    /// keeps `default-src 'none'` so no remote frame/fetch/script is permitted.
    public static let transcriptContentSecurityPolicy =
        "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src pie-asset: data: blob:; frame-src blob:;"

    /// Inner CSP injected into every visual reply Blob document.
    public static let sandboxInnerContentSecurityPolicy =
        "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data: blob:; font-src data:; connect-src 'none';"

    /// Mandatory `<iframe>` sandbox attribute (strictly opaque origin).
    public static let iframeSandboxAttribute = "allow-scripts"

    /// Explicit visual languages that always default to interactive Preview mode.
    public static let explicitPreviewLanguages: Set<String> = [
        "visual", "preview", "html-preview", "pie-visual", "widget"
    ]

    /// All fenced code languages eligible for a Visual Reply card with Preview/Code toggle.
    public static let supportedLanguages: Set<String> = explicitPreviewLanguages.union([
        "html", "htm", "svg"
    ])

    public static func normalizedLanguage(_ rawInfoString: String) -> String {
        let token = rawInfoString
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: { $0.isWhitespace })
            .first
            .map(String.init) ?? ""
        return token.lowercased()
    }

    public static func isSupportedVisualLanguage(_ rawInfoString: String) -> Bool {
        supportedLanguages.contains(normalizedLanguage(rawInfoString))
    }

    public static func badgeLabel(for rawInfoString: String) -> String {
        let lang = normalizedLanguage(rawInfoString)
        switch lang {
        case "svg":
            return "SVG"
        case "html", "htm", "html-preview":
            return "HTML"
        case "widget":
            return "Widget"
        default:
            return "Visual"
        }
    }

    /// Decides whether a supported visual fence defaults to live Preview or Code.
    /// Explicit visual tags and `<svg>` payloads open in Preview automatically;
    /// plain `html`/`htm` opens in Preview when it looks like a real visual widget
    /// (document, styles, script, canvas/svg, or >= 2 structural elements), while
    /// tiny one-line HTML snippets stay in Code mode with a 1-click Preview toggle.
    public static func defaultDisplayMode(language rawInfoString: String, code: String) -> VisualReplyDisplayMode {
        let lang = normalizedLanguage(rawInfoString)
        guard supportedLanguages.contains(lang) else { return .code }
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .code }

        if explicitPreviewLanguages.contains(lang) {
            return .preview
        }

        let lower = trimmed.lowercased()
        if lang == "svg" {
            return lower.contains("<svg") ? .preview : .code
        }

        // Plain `html` / `htm` heuristics:
        let richMarkers = ["<!doctype", "<html", "<style", "<script", "<svg", "<canvas"]
        if richMarkers.contains(where: { lower.contains($0) }) {
            return .preview
        }

        let structuralTagCount = countStructuralOpenTags(in: lower)
        return structuralTagCount >= 2 ? .preview : .code
    }

    /// Stable FNV-1a 32-bit hex digest matching the JS slot hash so identical
    /// payloads keep their mounted `<iframe>` instance across DOM patches.
    public static func stableHash(_ text: String) -> String {
        var hash: UInt32 = 2_166_136_261
        for byte in text.utf8 {
            hash ^= UInt32(byte)
            hash = hash &* 16_777_619
        }
        return String(hash, radix: 16)
    }

    /// Wraps raw HTML or SVG source into a self-contained sandboxed document with
    /// Pie theme tokens, inner CSP, and a strictly scoped `ResizeObserver` bridge.
    public static func buildSandboxedDocument(
        code: String,
        language rawInfoString: String,
        slotID: String,
        palette: VisualReplyPalette
    ) -> String {
        let lang = normalizedLanguage(rawInfoString)
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        let isFullDocument = lower.contains("<!doctype") || lower.contains("<html")
        let bodyHTML: String
        if lang == "svg", !isFullDocument {
            bodyHTML = "<div class=\"pie-svg-stage\">\(trimmed)</div>"
        } else {
            bodyHTML = trimmed
        }

        let escapedSlotID = slotID
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\r", with: "")
        let colorScheme = palette.isDark ? "dark" : "light"

        let headInjection = """
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="\(sandboxInnerContentSecurityPolicy)">
        <style id="pie-visual-host-style">
        :root {
          color-scheme: \(colorScheme);
          --pie-bg: \(palette.background);
          --pie-surface: \(palette.surface);
          --pie-fg: \(palette.foreground);
          --pie-fg-2: \(palette.secondaryForeground);
          --pie-border: \(palette.border);
          --pie-accent: \(palette.accent);
        }
        html, body {
          margin: 0;
          padding: 0;
          background: var(--pie-bg);
          color: var(--pie-fg);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", system-ui, sans-serif;
          -webkit-font-smoothing: \(palette.isDark ? "antialiased" : "auto");
        }
        body {
          padding: 14px 16px;
          overflow-x: auto;
        }
        .pie-svg-stage {
          display: flex;
          align-items: center;
          justify-content: center;
          width: 100%;
        }
        .pie-svg-stage svg {
          max-width: 100%;
          height: auto;
        }
        </style>
        """

        let bridgeScript = """
        <script>
        (function(){
          var SLOT_ID = '\(escapedSlotID)';
          function postHeight() {
            var b = document.body;
            var d = document.documentElement;
            if (!b || !d) return;
            var h = Math.ceil(Math.max(b.scrollHeight, b.offsetHeight, d.scrollHeight));
            if (isFinite(h) && h > 0) {
              try { window.parent.postMessage({ type: 'pie-visual-resize', slotId: SLOT_ID, height: h }, '*'); } catch (_) {}
            }
          }
          window.addEventListener('message', function(ev) {
            var data = ev && ev.data;
            if (!data || data.type !== 'pie-visual-theme') return;
            var root = document.documentElement;
            root.style.colorScheme = data.isDark ? 'dark' : 'light';
            if (data.vars) {
              Object.keys(data.vars).forEach(function(k) {
                root.style.setProperty(k, data.vars[k]);
              });
            }
          });
          if (typeof ResizeObserver !== 'undefined') {
            var ro = new ResizeObserver(function(){ postHeight(); });
            if (document.body) ro.observe(document.body);
            ro.observe(document.documentElement);
          }
          window.addEventListener('load', postHeight);
          setTimeout(postHeight, 30);
          setTimeout(postHeight, 180);
        })();
        </script>
        """

        if isFullDocument {
            var doc = trimmed
            if let headRange = doc.range(of: "<head", options: .caseInsensitive),
               let closeBracket = doc[headRange.upperBound...].firstIndex(of: ">") {
                let insertIdx = doc.index(after: closeBracket)
                doc.insert(contentsOf: "\n" + headInjection + "\n", at: insertIdx)
            } else if let htmlRange = doc.range(of: "<html", options: .caseInsensitive),
                      let closeBracket = doc[htmlRange.upperBound...].firstIndex(of: ">") {
                let insertIdx = doc.index(after: closeBracket)
                doc.insert(contentsOf: "\n<head>\n\(headInjection)\n</head>\n", at: insertIdx)
            } else {
                doc = headInjection + "\n" + doc
            }
            if let bodyEnd = doc.range(of: "</body>", options: [.caseInsensitive, .backwards]) {
                doc.insert(contentsOf: "\n" + bridgeScript + "\n", at: bodyEnd.lowerBound)
            } else {
                doc.append("\n" + bridgeScript)
            }
            return doc
        }

        return """
        <!DOCTYPE html>
        <html>
        <head>
        \(headInjection)
        </head>
        <body>
        \(bodyHTML)
        \(bridgeScript)
        </body>
        </html>
        """
    }

    /// Optional system prompt hint appended to new sessions when the user opts
    /// in so the assistant knows it can reply directly with interactive demos.
    public static let assistantPromptHint = """
    When the user asks for a UI prototype, interactive demo, layout comparison, diagram, or visual verification that does not require modifying project files, you may reply directly with a self-contained single-file HTML/CSS/JS snippet inside a ```visual fenced code block (or ```svg for vector diagrams). Pie renders ```visual and ```svg blocks live inside an offline sandboxed preview (no external CDN requests). Prefer CSS variables var(--pie-bg), var(--pie-surface), var(--pie-fg), var(--pie-fg-2), var(--pie-border), and var(--pie-accent) so the preview adapts automatically to light and dark mode.
    """

    /// Composes a session's effective `--append-system-prompt`, appending
    /// `assistantPromptHint` only when opted in and not already present.
    public static func composeSystemPrompt(base: String?, includeVisualHint: Bool) -> String? {
        let trimmedBase = base?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard includeVisualHint else {
            return trimmedBase.isEmpty ? nil : trimmedBase
        }
        if trimmedBase.isEmpty {
            return assistantPromptHint
        }
        if trimmedBase.contains("```visual") && trimmedBase.contains("--pie-bg") {
            return trimmedBase
        }
        return "\(trimmedBase)\n\n\(assistantPromptHint)"
    }

    /// Infers a clean human-readable title from `<title>` or the first `<h1>`
    /// inside an HTML/SVG snippet, falling back to a concise default label.
    public static func inferredTitle(from code: String, language rawInfoString: String) -> String {
        if let extracted = extractTagText(tag: "title", from: code)
            ?? extractTagText(tag: "h1", from: code),
           !extracted.isEmpty {
            return extracted.count > 48 ? String(extracted.prefix(47)) + "…" : extracted
        }
        let lang = normalizedLanguage(rawInfoString)
        if lang == "svg" {
            return "SVG Preview"
        }
        return "Visual Demo"
    }

    public static func suggestedFilename(title: String, language rawInfoString: String) -> String {
        let ext = normalizedLanguage(rawInfoString) == "svg" ? "svg" : "html"
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_ "))
        var slug = ""
        var previousDash = false
        for scalar in trimmed.unicodeScalars {
            if allowed.contains(scalar) {
                if scalar == " " || scalar == "-" {
                    if !slug.isEmpty && !previousDash {
                        slug.append("-")
                        previousDash = true
                    }
                } else {
                    slug.unicodeScalars.append(scalar)
                    previousDash = false
                }
            }
            if slug.count >= 40 { break }
        }
        while slug.hasSuffix("-") { slug.removeLast() }
        if slug.isEmpty {
            slug = ext == "svg" ? "pie-diagram" : "pie-demo"
        }
        return "\(slug).\(ext)"
    }

    /// Produces a standalone UTF-8 `.svg` or `.html` document suitable for saving
    /// to disk and opening in an external browser or design tool.
    public static func exportableDocument(code: String, language rawInfoString: String) -> String {
        let lang = normalizedLanguage(rawInfoString)
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        if lang == "svg" {
            return trimmed + "\n"
        }

        let lightPalette = VisualReplyPalette.current(isDark: false)
        let darkPalette = VisualReplyPalette.current(isDark: true)
        let themeStyle = """
        <style id="pie-visual-export-theme">
        :root {
          color-scheme: light dark;
          --pie-bg: \(lightPalette.background);
          --pie-surface: \(lightPalette.surface);
          --pie-fg: \(lightPalette.foreground);
          --pie-fg-2: \(lightPalette.secondaryForeground);
          --pie-border: \(lightPalette.border);
          --pie-accent: \(lightPalette.accent);
        }
        @media (prefers-color-scheme: dark) {
          :root {
            --pie-bg: \(darkPalette.background);
            --pie-surface: \(darkPalette.surface);
            --pie-fg: \(darkPalette.foreground);
            --pie-fg-2: \(darkPalette.secondaryForeground);
            --pie-border: \(darkPalette.border);
            --pie-accent: \(darkPalette.accent);
          }
        }
        html, body {
          margin: 0;
          padding: 0;
          background: var(--pie-bg);
          color: var(--pie-fg);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", system-ui, sans-serif;
          -webkit-font-smoothing: auto;
        }
        @media (prefers-color-scheme: dark) {
          html, body { -webkit-font-smoothing: antialiased; }
        }
        body {
          padding: 20px 24px;
        }
        </style>
        """

        let lower = trimmed.lowercased()
        let isFullDocument = lower.contains("<!doctype") || lower.contains("<html")
        if isFullDocument {
            var doc = trimmed
            if doc.contains("--pie-"), !doc.contains("pie-visual-export-theme") {
                if let headRange = doc.range(of: "<head", options: .caseInsensitive),
                   let closeBracket = doc[headRange.upperBound...].firstIndex(of: ">") {
                    doc.insert(contentsOf: "\n" + themeStyle + "\n", at: doc.index(after: closeBracket))
                } else if let htmlRange = doc.range(of: "<html", options: .caseInsensitive),
                          let closeBracket = doc[htmlRange.upperBound...].firstIndex(of: ">") {
                    doc.insert(contentsOf: "\n<head>\n<meta charset=\"utf-8\">\n\(themeStyle)\n</head>\n", at: doc.index(after: closeBracket))
                }
            }
            return doc + "\n"
        }

        let safeTitle = inferredTitle(from: trimmed, language: rawInfoString)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(safeTitle)</title>
        \(themeStyle)
        </head>
        <body>
        \(trimmed)
        </body>
        </html>
        """
    }

    /// Builds the full-viewport outer host HTML for `VisualPreviewInspectorView`,
    /// preserving the exact same `frame-src blob:` outer CSP, `sandbox="allow-scripts"`
    /// opaque iframe, and inner `connect-src 'none'` CSP used in inline replies.
    public static func buildInspectorHostHTML(
        code: String,
        language rawInfoString: String,
        slotID: String,
        palette: VisualReplyPalette
    ) -> String {
        let innerDocument = buildSandboxedDocument(
            code: code,
            language: rawInfoString,
            slotID: slotID,
            palette: palette
        )
        let innerBase64 = Data(innerDocument.utf8).base64EncodedString()
        let colorScheme = palette.isDark ? "dark" : "light"
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(transcriptContentSecurityPolicy)">
        <style>
        :root { color-scheme: \(colorScheme); }
        html, body {
          margin: 0;
          padding: 0;
          width: 100%;
          height: 100%;
          overflow: hidden;
          background: \(palette.background);
        }
        #pie-wide-frame {
          display: block;
          width: 100%;
          height: 100%;
          border: 0;
          background: \(palette.background);
        }
        </style>
        </head>
        <body>
        <iframe id="pie-wide-frame" sandbox="\(iframeSandboxAttribute)"></iframe>
        <script>
        (function(){
          var BASE64_HTML = "\(innerBase64)";
          var frame = document.getElementById('pie-wide-frame');
          var currentBlobUrl = null;
          function decodeUTF8Base64(b64) {
            var bin = atob(b64);
            var bytes = new Uint8Array(bin.length);
            for (var i = 0; i < bin.length; i++) bytes[i] = bin.charCodeAt(i);
            return new TextDecoder('utf-8').decode(bytes);
          }
          function mount() {
            var html = decodeUTF8Base64(BASE64_HTML);
            var blob = new Blob([html], { type: 'text/html;charset=utf-8' });
            var nextUrl = URL.createObjectURL(blob);
            if (currentBlobUrl) {
              try { URL.revokeObjectURL(currentBlobUrl); } catch (_) {}
            }
            currentBlobUrl = nextUrl;
            frame.src = nextUrl;
          }
          window.__pieReloadInspectorVisual = function() {
            mount();
          };
          window.__pieSetInspectorVisualTheme = function(payload) {
            if (!payload) return;
            document.documentElement.style.colorScheme = payload.isDark ? 'dark' : 'light';
            if (payload.vars && payload.vars['--pie-bg']) {
              document.documentElement.style.background = payload.vars['--pie-bg'];
              document.body.style.background = payload.vars['--pie-bg'];
              frame.style.background = payload.vars['--pie-bg'];
            }
            try {
              if (frame.contentWindow) {
                frame.contentWindow.postMessage({
                  type: 'pie-visual-theme',
                  isDark: !!payload.isDark,
                  vars: payload.vars || {}
                }, '*');
              }
            } catch (_) {}
          };
          window.addEventListener('beforeunload', function() {
            if (currentBlobUrl) {
              try { URL.revokeObjectURL(currentBlobUrl); } catch (_) {}
              currentBlobUrl = null;
            }
          });
          mount();
        })();
        </script>
        </body>
        </html>
        """
    }

    private static func extractTagText(tag: String, from html: String) -> String? {
        let lower = html.lowercased()
        let openToken = "<\(tag)"
        let closeToken = "</\(tag)>"
        guard let openStart = lower.range(of: openToken),
              let openEnd = lower[openStart.upperBound...].firstIndex(of: ">") else {
            return nil
        }
        let contentStart = lower.index(after: openEnd)
        guard let closeRange = lower.range(of: closeToken, range: contentStart..<lower.endIndex) else {
            return nil
        }
        let rawContent = String(html[contentStart..<closeRange.lowerBound])
        // Strip nested inline tags (e.g. <h1><span>Title</span></h1>) and collapse whitespace.
        var stripped = ""
        var insideTag = false
        for ch in rawContent {
            if ch == "<" { insideTag = true; continue }
            if ch == ">" { insideTag = false; continue }
            if !insideTag { stripped.append(ch) }
        }
        let collapsed = stripped
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        return collapsed.isEmpty ? nil : collapsed
    }

    private static func countStructuralOpenTags(in lowerHTML: String) -> Int {
        let tags = [
            "<div", "<section", "<main", "<article", "<header", "<footer",
            "<table", "<form", "<button", "<input", "<select", "<figure",
            "<h1", "<h2", "<h3", "<p", "<ul", "<ol", "<dl", "<nav", "<aside"
        ]
        var total = 0
        for tag in tags {
            var searchStart = lowerHTML.startIndex
            while let range = lowerHTML.range(of: tag, range: searchStart..<lowerHTML.endIndex) {
                let after = range.upperBound
                if after == lowerHTML.endIndex ||
                    lowerHTML[after] == ">" ||
                    lowerHTML[after] == "/" ||
                    lowerHTML[after].isWhitespace {
                    total += 1
                    if total >= 2 { return total }
                }
                searchStart = range.upperBound
            }
        }
        return total
    }
}
