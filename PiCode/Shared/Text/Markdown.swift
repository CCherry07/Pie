//
//  Markdown.swift
//  PiCode
//
//  Inline file-reference linking helpers shared by `MarkdownFileLinkPreprocessor`
//  to turn plain-text `path/to/file.swift:42` spans into `picode://` links before
//  the WebView Markdown renderer parses transcript or preview Markdown.
//

import Foundation

enum MarkdownInline {
    /// Rewrites plain-text path references like `Sources/App.swift:42` into
    /// `picode://` links so the transcript can open them on click.
    static func linkingFileReferences(_ text: String) -> String {
        guard text.contains("/") || text.contains(".") else { return text }
        let pattern = #"(?<![\w./@-])((?:[\w.@+-]+/)+[\w.@+-]+\.[A-Za-z0-9]{1,12}|[\w.@+-]+\.[A-Za-z0-9]{1,12})(?::(\d{1,7}))?"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        // A path inside an authored link's label or destination, or inside an
        // inline code span, is already marked up. Rewriting it would turn
        // `[path](picode://file?path=…)` into literal text, because the path in
        // the URL is itself a match.
        let protected = alreadyMarkedRanges(in: text)

        var result = ""
        var cursor = 0
        for match in matches {
            guard !protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) else { continue }
            let full = ns.substring(with: match.range)
            guard MarkdownInline.isLikelyFilePath(full) else { continue }
            result += ns.substring(with: NSRange(location: cursor, length: match.range.location - cursor))
            let pathRange = match.range(at: 1)
            let path = ns.substring(with: pathRange)
            let lineRange = match.range(at: 2)
            let line = lineRange.location == NSNotFound ? nil : ns.substring(with: lineRange)
            var encoded = path.addingPercentEncoding(withAllowedCharacters: .urlQueryValueAllowed) ?? path
            if let line { encoded += "&line=\(line)" }
            let label = line == nil ? path : "\(path):\(line!)"
            result += "[\(label)](picode://file?path=\(encoded))"
            cursor = match.range.location + match.range.length
        }
        result += ns.substring(from: cursor)
        return result
    }

    /// Spans that are already markdown: authored links and inline code. Returned as
    /// `NSRange`s so the linker can skip any file path that falls inside one.
    private static func alreadyMarkedRanges(in text: String) -> [NSRange] {
        let pattern = #"\[[^\]]*\]\([^)]*\)|`[^`\n]*`"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = text as NSString
        return regex.matches(in: text, range: NSRange(location: 0, length: ns.length)).map(\.range)
    }

    /// Guards against turning prose numbers like `3.14` or versions into links.
    static func isLikelyFilePath(_ token: String) -> Bool {
        let withoutLine = token.split(separator: ":").first.map(String.init) ?? token
        let ext = (withoutLine as NSString).pathExtension.lowercased()
        guard !ext.isEmpty else { return false }
        let known = FileClassification.textExtensions
            .union(FileClassification.imageExtensions)
            .union(["xcodeproj", "xcworkspace", "app", "dylib", "so", "wasm", "lock", "resolved"])
        if known.contains(ext) { return true }
        // Require a directory separator for unknown extensions so `v1.2` stays text.
        return withoutLine.contains("/") && ext.count <= 12 && ext.allSatisfy { $0.isLetter || $0.isNumber }
    }
}

extension CharacterSet {
    /// Query values must escape `&`, `=`, and `?`, unlike `.urlQueryAllowed`.
    static var urlQueryValueAllowed: CharacterSet {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=?+#")
        return set
    }
}
