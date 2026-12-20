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
    private static let fileReferenceRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"(?<![\w./@-])((?:[\w.@+-]+/)+[\w.@+-]+\.[A-Za-z0-9]{1,12}|[\w.@+-]+\.[A-Za-z0-9]{1,12})(?::(\d{1,7}))?"#
    )

    private static let alreadyMarkedRegex: NSRegularExpression? = try? NSRegularExpression(
        pattern: #"\[[^\]]*\]\([^)]*\)|`[^`\n]*`"#
    )

    private static let knownFileExtensions: Set<String> = FileClassification.textExtensions
        .union(FileClassification.imageExtensions)
        .union(["xcodeproj", "xcworkspace", "app", "dylib", "so", "wasm", "lock", "resolved"])

    /// Rewrites plain-text path references like `Sources/App.swift:42` into
    /// `picode://` links so the transcript can open them on click.
    static func linkingFileReferences(_ text: String) -> String {
        linkFileReferences(text, skipProtectedScan: false)
    }

    /// Fast path for `MarkdownFileLinkPreprocessor`, which has already carved out
    /// inline code spans, markdown links, and autolinks before passing plain prose.
    static func linkingFileReferencesInPlainProse(_ text: String) -> String {
        linkFileReferences(text, skipProtectedScan: true)
    }

    private static func linkFileReferences(_ text: String, skipProtectedScan: Bool) -> String {
        let utf8 = text.utf8
        guard utf8.contains(UInt8(ascii: "/")) || utf8.contains(UInt8(ascii: ".")) else { return text }
        guard let regex = fileReferenceRegex else { return text }
        let ns = text as NSString
        let matches = regex.matches(in: text, range: NSRange(location: 0, length: ns.length))
        guard !matches.isEmpty else { return text }

        // A path inside an authored link's label or destination, or inside an
        // inline code span, is already marked up. Rewriting it would turn
        // `[path](picode://file?path=…)` into literal text, because the path in
        // the URL is itself a match.
        let protected: [NSRange] = skipProtectedScan ? [] : alreadyMarkedRanges(in: text, nsLength: ns.length)

        var result = ""
        var cursor = 0
        var rewroteAny = false
        for match in matches {
            if !protected.isEmpty,
               protected.contains(where: { NSIntersectionRange($0, match.range).length > 0 }) {
                continue
            }
            let full = ns.substring(with: match.range)
            guard MarkdownInline.isLikelyFilePath(full) else { continue }
            if !rewroteAny {
                result.reserveCapacity(text.utf8.count + matches.count * 32)
                rewroteAny = true
            }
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
        guard rewroteAny else { return text }
        result += ns.substring(from: cursor)
        return result
    }

    /// Spans that are already markdown: authored links and inline code. Returned as
    /// `NSRange`s so the linker can skip any file path that falls inside one.
    private static func alreadyMarkedRanges(in text: String, nsLength: Int) -> [NSRange] {
        guard let regex = alreadyMarkedRegex else { return [] }
        return regex.matches(in: text, range: NSRange(location: 0, length: nsLength)).map(\.range)
    }

    /// Guards against turning prose numbers like `3.14` or versions into links.
    static func isLikelyFilePath(_ token: String) -> Bool {
        let withoutLine: Substring = if let colon = token.firstIndex(of: ":") {
            token[..<colon]
        } else {
            token[...]
        }
        let lastSlash = withoutLine.lastIndex(of: "/")
        let filename: Substring = if let lastSlash {
            withoutLine[withoutLine.index(after: lastSlash)...]
        } else {
            withoutLine
        }
        guard let dot = filename.lastIndex(of: "."), dot > filename.startIndex else { return false }
        let extSlice = filename[filename.index(after: dot)...]
        guard !extSlice.isEmpty else { return false }
        let ext = extSlice.lowercased()
        if knownFileExtensions.contains(ext) { return true }
        // Require a directory separator for unknown extensions so `v1.2` stays text.
        return lastSlash != nil && ext.count <= 12 && ext.allSatisfy { $0.isLetter || $0.isNumber }
    }
}

extension CharacterSet {
    /// Query values must escape `&`, `=`, and `?`, unlike `.urlQueryAllowed`.
    static let urlQueryValueAllowed: CharacterSet = {
        var set = CharacterSet.urlQueryAllowed
        set.remove(charactersIn: "&=?+#")
        return set
    }()
}
