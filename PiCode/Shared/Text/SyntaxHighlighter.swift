//
//  SyntaxHighlighter.swift
//  PiCode
//
//  A small, dependency-free highlighter for code blocks in the transcript, tool
//  output, and the file inspector. It is intentionally conservative: when a
//  language is unknown it falls back to plain monospaced text rather than
//  guessing wrong colors.
//
//  Colors are semantic (`Color(nsColor:)` on system colors) so light and dark
//  appearances both read correctly.
//

import AppKit
import SwiftUI

struct SyntaxLanguage: Hashable, Sendable {
    enum Family: String, Sendable {
        case swift, cLike, javascript, python, ruby, shell, json, yaml, toml, markup, css, sql, markdown, diff, plain
    }

    var family: Family
    var label: String

    init(family: Family, label: String) {
        self.family = family
        self.label = label
    }

    init(path: String) {
        self = SyntaxLanguage(identifier: path.pathExtensionLowercased)
    }

    init(identifier: String?) {
        let key = (identifier ?? "").trimmingCharacters(in: .whitespaces).lowercased()
        switch key {
        case "swift": self.init(family: .swift, label: "Swift")
        case "c", "h", "cc", "cpp", "c++", "hpp", "hh", "m", "mm", "cs", "java", "kt", "kts", "go", "rs", "rust",
             "php", "scala", "dart", "gradle", "proto":
            self.init(family: .cLike, label: key.isEmpty ? "Code" : key)
        case "js", "jsx", "ts", "tsx", "mjs", "cjs", "javascript", "typescript", "vue", "svelte":
            self.init(family: .javascript, label: key)
        case "py", "python", "pyi": self.init(family: .python, label: "Python")
        case "rb", "ruby", "rake", "gemspec": self.init(family: .ruby, label: "Ruby")
        case "sh", "bash", "zsh", "fish", "shell", "console", "ksh", "command": self.init(family: .shell, label: "Shell")
        case "json", "jsonl", "json5", "geojson": self.init(family: .json, label: "JSON")
        case "yaml", "yml": self.init(family: .yaml, label: "YAML")
        case "toml", "ini", "cfg", "conf", "env", "properties": self.init(family: .toml, label: key)
        case "html", "htm", "xml", "svg", "xhtml", "plist", "pbxproj": self.init(family: .markup, label: key)
        case "css", "scss", "sass", "less", "styl": self.init(family: .css, label: key)
        case "sql", "graphql", "gql": self.init(family: .sql, label: key)
        case "md", "markdown", "mdx": self.init(family: .markdown, label: "Markdown")
        case "diff", "patch": self.init(family: .diff, label: "Diff")
        case "txt", "text", "log", "": self.init(family: .plain, label: key.isEmpty ? "Text" : "Text")
        default: self.init(family: .plain, label: key)
        }
    }

    static let plain = SyntaxLanguage(family: .plain, label: "Text")
    static let diff = SyntaxLanguage(family: .diff, label: "Diff")
    static let shell = SyntaxLanguage(family: .shell, label: "Shell")
}

/// Single source of truth for RGB token colors across SwiftUI `SyntaxTheme`,
/// `CodeEditSourceEditor`'s `EditorTheme`, and `TranscriptWebView` CSS variables.
struct SyntaxPaletteVariant: Equatable, Sendable {
    var text: UInt32
    var invisibles: UInt32
    var background: UInt32
    var lineHighlight: UInt32
    var selectionRGBA: (r: Double, g: Double, b: Double, a: Double)
    var keyword: UInt32
    var type: UInt32
    var string: UInt32
    var number: UInt32
    var comment: UInt32
    var function: UInt32
    var attribute: UInt32
    var variable: UInt32
    var inserted: UInt32
    var deleted: UInt32

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.text == rhs.text && lhs.keyword == rhs.keyword && lhs.string == rhs.string
            && lhs.type == rhs.type && lhs.comment == rhs.comment && lhs.background == rhs.background
    }

    static func hex(_ rgb: UInt32) -> String {
        String(format: "#%06x", rgb & 0xFFFFFF)
    }
}

struct SyntaxPaletteSpec: Sendable {
    var id: String
    var dark: SyntaxPaletteVariant
    var light: SyntaxPaletteVariant

    func variant(isDark: Bool) -> SyntaxPaletteVariant { isDark ? dark : light }

    static func spec(forID id: String) -> SyntaxPaletteSpec {
        switch id {
        case "tokyoNight": return .tokyoNight
        case "catppuccin": return .catppuccin
        case "ayu": return .ayu
        case "paper": return .paper
        default: return .standard
        }
    }

    static let standard = SyntaxPaletteSpec(
        id: "standard",
        dark: SyntaxPaletteVariant(
            text: 0xEBEBF0, invisibles: 0x505056, background: 0x171717, lineHighlight: 0x222222,
            selectionRGBA: (0.20, 0.42, 0.68, 0.42),
            keyword: 0xFC5FA3, type: 0x9EF1DD, string: 0xFC6A5D, number: 0xD0BF69,
            comment: 0x7F8C98, function: 0x67B7A4, attribute: 0xA167E6, variable: 0x67B7A4,
            inserted: 0x63B07A, deleted: 0xCC666B
        ),
        light: SyntaxPaletteVariant(
            text: 0x1C1C1E, invisibles: 0xC4C4C8, background: 0xFFFFFF, lineHighlight: 0xF5F5F7,
            selectionRGBA: (0.70, 0.84, 1.0, 0.55),
            keyword: 0x9B2393, type: 0x0B4F79, string: 0xC41A16, number: 0x1C00CF,
            comment: 0x6A737D, function: 0x326D74, attribute: 0x5C2699, variable: 0x326D74,
            inserted: 0x22863A, deleted: 0xCB2431
        )
    )

    static let tokyoNight = SyntaxPaletteSpec(
        id: "tokyoNight",
        dark: SyntaxPaletteVariant(
            text: 0xC0CAF5, invisibles: 0x565F89, background: 0x171717, lineHighlight: 0x202330,
            selectionRGBA: (0.24, 0.35, 0.62, 0.42),
            keyword: 0xBB9AF7, type: 0x2AC3DE, string: 0x9ECE6A, number: 0xFF9E64,
            comment: 0x7A82A8, function: 0x7AA2F7, attribute: 0xE0AF68, variable: 0xC0CAF5,
            inserted: 0x73DACA, deleted: 0xF7768E
        ),
        light: SyntaxPaletteVariant(
            text: 0x24283B, invisibles: 0xB8C0D9, background: 0xFFFFFF, lineHighlight: 0xF3F5FA,
            selectionRGBA: (0.66, 0.77, 0.98, 0.55),
            keyword: 0x7847BD, type: 0x0F7A94, string: 0x487A2B, number: 0xB15C00,
            comment: 0x7A8299, function: 0x2E5BBF, attribute: 0x9A6B16, variable: 0x343B58,
            inserted: 0x248A5A, deleted: 0xC93652
        )
    )

    static let catppuccin = SyntaxPaletteSpec(
        id: "catppuccin",
        dark: SyntaxPaletteVariant(
            text: 0xCDD6F4, invisibles: 0x585B70, background: 0x171717, lineHighlight: 0x232433,
            selectionRGBA: (0.35, 0.36, 0.55, 0.45),
            keyword: 0xCBA6F7, type: 0xF9E2AF, string: 0xA6E3A1, number: 0xFAB387,
            comment: 0x7F849C, function: 0x89B4FA, attribute: 0x94E2D5, variable: 0xCDD6F4,
            inserted: 0xA6E3A1, deleted: 0xF38BA8
        ),
        light: SyntaxPaletteVariant(
            text: 0x4C4F69, invisibles: 0xBCC0CC, background: 0xFFFFFF, lineHighlight: 0xF4F5FA,
            selectionRGBA: (0.72, 0.78, 0.96, 0.55),
            keyword: 0x8839EF, type: 0xDF8E1D, string: 0x40A02B, number: 0xFE640B,
            comment: 0x7C7F93, function: 0x1E66F5, attribute: 0x179299, variable: 0x4C4F69,
            inserted: 0x40A02B, deleted: 0xD20F39
        )
    )

    static let ayu = SyntaxPaletteSpec(
        id: "ayu",
        dark: SyntaxPaletteVariant(
            text: 0xBFBDB6, invisibles: 0x4D5566, background: 0x171717, lineHighlight: 0x20242C,
            selectionRGBA: (0.22, 0.35, 0.52, 0.45),
            keyword: 0xFF8F40, type: 0x59C2FF, string: 0xAAD94C, number: 0xD2A6FF,
            comment: 0x7B8494, function: 0xFFB454, attribute: 0xF29668, variable: 0xBFBDB6,
            inserted: 0x7FD962, deleted: 0xF07178
        ),
        light: SyntaxPaletteVariant(
            text: 0x3D424D, invisibles: 0xC4C8D0, background: 0xFFFFFF, lineHighlight: 0xF5F6F8,
            selectionRGBA: (0.72, 0.84, 0.98, 0.55),
            keyword: 0xD95C00, type: 0x2574A9, string: 0x5B8C1B, number: 0x8246BF,
            comment: 0x828C99, function: 0xC27810, attribute: 0xB85124, variable: 0x3D424D,
            inserted: 0x3D8B27, deleted: 0xC93B42
        )
    )

    static let paper = SyntaxPaletteSpec(
        id: "paper",
        dark: SyntaxPaletteVariant(
            text: 0xDEDAD4, invisibles: 0x585550, background: 0x171717, lineHighlight: 0x22201E,
            selectionRGBA: (0.36, 0.34, 0.30, 0.50),
            keyword: 0xD4B59E, type: 0x8FB7C7, string: 0x9BB88C, number: 0xC99E76,
            comment: 0x88847D, function: 0xA6B5D9, attribute: 0xC79BB2, variable: 0xDEDAD4,
            inserted: 0x7FB884, deleted: 0xD48080
        ),
        light: SyntaxPaletteVariant(
            text: 0x292622, invisibles: 0xC9C3BA, background: 0xFFFFFF, lineHighlight: 0xF7F5F0,
            selectionRGBA: (0.85, 0.81, 0.74, 0.55),
            keyword: 0x7A3E1D, type: 0x1F5B73, string: 0x3B662B, number: 0x8A5218,
            comment: 0x7A756D, function: 0x2C4C8A, attribute: 0x7D3B5E, variable: 0x292622,
            inserted: 0x266B36, deleted: 0xA62E2E
        )
    )
}

/// Semantic syntax palette. Adapts cleanly across light and dark appearances.
struct SyntaxTheme: Sendable {
    var id: String
    var plain: Color
    var keyword: Color
    var type: Color
    var string: Color
    var number: Color
    var comment: Color
    var function: Color
    var attribute: Color
    var inserted: Color
    var deleted: Color

    private final class ActiveStorage: @unchecked Sendable {
        let lock = NSLock()
        var current: SyntaxTheme = .standard
    }

    private static let storage = ActiveStorage()

    static var active: SyntaxTheme {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.current
    }

    static func setActive(id: String) {
        let resolved = theme(forID: id)
        storage.lock.lock()
        storage.current = resolved
        storage.lock.unlock()
    }

    static func theme(forID id: String) -> SyntaxTheme {
        switch id {
        case "tokyoNight": return .tokyoNight
        case "catppuccin": return .catppuccin
        case "ayu": return .ayu
        case "paper": return .paper
        default: return .standard
        }
    }

    private static func adaptive(dark: UInt32, light: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(rgb: dark)
                : NSColor(rgb: light)
        })
    }

    private static func fromSpec(_ spec: SyntaxPaletteSpec) -> SyntaxTheme {
        SyntaxTheme(
            id: spec.id,
            plain: Color(nsColor: .labelColor),
            keyword: adaptive(dark: spec.dark.keyword, light: spec.light.keyword),
            type: adaptive(dark: spec.dark.type, light: spec.light.type),
            string: adaptive(dark: spec.dark.string, light: spec.light.string),
            number: adaptive(dark: spec.dark.number, light: spec.light.number),
            comment: adaptive(dark: spec.dark.comment, light: spec.light.comment),
            function: adaptive(dark: spec.dark.function, light: spec.light.function),
            attribute: adaptive(dark: spec.dark.attribute, light: spec.light.attribute),
            inserted: adaptive(dark: spec.dark.inserted, light: spec.light.inserted),
            deleted: adaptive(dark: spec.dark.deleted, light: spec.light.deleted)
        )
    }

    static let standard = SyntaxTheme(
        id: "standard",
        plain: Color(nsColor: .labelColor),
        keyword: Color(nsColor: .systemPink),
        type: Color(nsColor: .systemTeal),
        string: Color(nsColor: .systemRed).opacity(0.85),
        number: Color(nsColor: .systemOrange),
        comment: Color(nsColor: .secondaryLabelColor),
        function: Color(nsColor: .systemPurple),
        attribute: Color(nsColor: .systemBrown),
        inserted: Color(nsColor: .systemGreen),
        deleted: Color(nsColor: .systemRed)
    )

    static let tokyoNight = fromSpec(.tokyoNight)
    static let catppuccin = fromSpec(.catppuccin)
    static let ayu = fromSpec(.ayu)
    static let paper = fromSpec(.paper)

    func color(for kind: TokenKind) -> Color {
        switch kind {
        case .keyword: return keyword
        case .type: return type
        case .string: return string
        case .number: return number
        case .comment: return comment
        case .function: return function
        case .attribute: return attribute
        case .inserted: return inserted
        case .deleted: return deleted
        case .plain: return plain
        }
    }
}

enum TokenKind: Hashable, Sendable {
    case plain, keyword, type, string, number, comment, function, attribute, inserted, deleted
}

enum SyntaxHighlighter {
    /// Highlighting is pure, so its result is remembered. The key carries both
    /// the theme id and language family so switching syntax themes immediately
    /// produces distinct highlighted strings.
    private static let cache = RenderCache<AttributedString>(totalCostLimit: 3_000_000)

    static func highlight(
        _ code: String,
        language: SyntaxLanguage,
        theme: SyntaxTheme? = nil,
        useCache: Bool = true
    ) -> AttributedString {
        let effectiveTheme = theme ?? SyntaxTheme.active
        guard useCache else {
            return highlightUncached(code, language: language, theme: effectiveTheme)
        }
        let key = RenderCache<AttributedString>.compactKey(
            prefix: "\(effectiveTheme.id)\u{1F}\(language.family.rawValue)",
            content: code
        )
        return cache.value(forKey: key, cost: code.utf8.count) {
            highlightUncached(code, language: language, theme: effectiveTheme)
        }
    }

    private static func highlightUncached(_ code: String, language: SyntaxLanguage, theme: SyntaxTheme) -> AttributedString {
        var attributed = AttributedString(code)
        attributed.font = .system(.body, design: .monospaced)

        if language.family == .diff {
            applyDiff(code, to: &attributed, theme: theme)
            return attributed
        }

        let tokenList = tokens(in: code, language: language)
        guard !tokenList.isEmpty else { return attributed }

        // Convert monotonically ordered UTF-16 NSRanges to AttributedString indices in a
        // single O(N) forward scan rather than O(tokens * N) random Range lookups.
        let utf16 = code.utf16
        let totalUTF16 = utf16.count
        var cursorIdx = utf16.startIndex
        var cursorPos = 0

        for token in tokenList {
            let loc = token.range.location
            let len = token.range.length
            let end = loc + len
            guard len > 0, end <= totalUTF16 else { continue }
            if loc < cursorPos {
                cursorIdx = utf16.startIndex
                cursorPos = 0
            }
            let startIdx = utf16.index(cursorIdx, offsetBy: loc - cursorPos)
            let endIdx = utf16.index(startIdx, offsetBy: len)
            cursorIdx = endIdx
            cursorPos = end
            if let attrStart = AttributedString.Index(startIdx, within: attributed),
               let attrEnd = AttributedString.Index(endIdx, within: attributed),
               attrStart < attrEnd {
                attributed[attrStart..<attrEnd].foregroundColor = theme.color(for: token.kind)
            }
        }
        return attributed
    }

    // MARK: - Tokenizer

    struct Token: Sendable {
        var range: NSRange
        var kind: TokenKind
    }

    static func tokens(in code: String, language: SyntaxLanguage) -> [Token] {
        guard language.family != .plain else { return [] }
        let grammar = Grammar.cached(for: language.family)
        let units = ContiguousArray(code.utf16)
        let length = units.count
        guard length > 0 else { return [] }
        var tokens: [Token] = []
        var index = 0

        @inline(__always)
        func match(_ literal: [UInt16], at position: Int) -> Bool {
            let count = literal.count
            guard position + count <= length else { return false }
            for offset in 0..<count {
                if units[position + offset] != literal[offset] { return false }
            }
            return true
        }

        while index < length {
            let character = units[index]

            // Line comments
            if grammar.lineCommentUnits.contains(where: { match($0, at: index) }) {
                var stop = index
                while stop < length, units[stop] != 10 { stop += 1 }
                tokens.append(Token(range: NSRange(location: index, length: stop - index), kind: .comment))
                index = stop
                continue
            }

            // Block comments
            if let pair = grammar.blockCommentUnits.first(where: { match($0.open, at: index) }) {
                var cursor = index + pair.open.count
                let closeLen = pair.close.count
                var stop = length
                while cursor + closeLen <= length {
                    if match(pair.close, at: cursor) {
                        stop = cursor + closeLen
                        break
                    }
                    cursor += 1
                }
                tokens.append(Token(range: NSRange(location: index, length: stop - index), kind: .comment))
                index = stop
                continue
            }

            // Strings
            if let delimiter = grammar.stringDelimiterUnits.first(where: { match($0, at: index) }) {
                let delimLen = delimiter.count
                var cursor = index + delimLen
                var closed = false
                while cursor < length {
                    let unit = units[cursor]
                    if unit == 92 { cursor += 2; continue } // '\\'
                    if match(delimiter, at: cursor) { cursor += delimLen; closed = true; break }
                    if unit == 10, delimLen == 1 { break } // '\n'
                    cursor += 1
                }
                let stop = min(cursor, length)
                if closed || stop > index {
                    tokens.append(Token(range: NSRange(location: index, length: stop - index), kind: .string))
                }
                index = stop
                continue
            }

            // Numbers
            if (character >= 48 && character <= 57) || (character == 46 && index + 1 < length && units[index + 1] >= 48 && units[index + 1] <= 57) {
                var cursor = index
                while cursor < length {
                    let value = units[cursor]
                    let isDigit = (value >= 48 && value <= 57)
                    let isHex = (value >= 97 && value <= 102) || (value >= 65 && value <= 70)
                    let isDecoration = value == 46 || value == 95 || value == 120 || value == 88 || value == 98
                        || value == 111 || value == 79 || value == 101 || value == 69
                    // A sign only continues a number directly after an exponent marker.
                    let previousIsExponent = cursor > index
                        && (units[cursor - 1] == 101 || units[cursor - 1] == 69)
                    let isSignedExponent = previousIsExponent && (value == 43 || value == 45)
                    if isDigit || isHex || isDecoration || isSignedExponent { cursor += 1 } else { break }
                }
                tokens.append(Token(range: NSRange(location: index, length: cursor - index), kind: .number))
                index = cursor
                continue
            }

            // Attributes / decorators (`@MainActor`, `@dataclass`)
            if character == 64 || (grammar.usesAttributes && grammar.attributePrefixUnits.contains(character)) {
                var cursor = index + 1
                while cursor < length, isIdentifierCharacter(units[cursor]) { cursor += 1 }
                if cursor > index + 1 {
                    tokens.append(Token(range: NSRange(location: index, length: cursor - index), kind: .attribute))
                    index = cursor
                    continue
                }
            }

            // Identifiers, keywords, types
            if isIdentifierStart(character) {
                var cursor = index
                while cursor < length, isIdentifierCharacter(units[cursor]) { cursor += 1 }
                let word = String(decoding: units[index..<cursor], as: UTF16.self)
                let kind: TokenKind
                if grammar.keywords.contains(word) {
                    kind = .keyword
                } else if grammar.builtinTypes.contains(word) {
                    kind = .type
                } else if grammar.typeIsUppercase, character >= 65 && character <= 90 {
                    kind = .type
                } else if cursor < length, units[cursor] == 40, grammar.functionsFromCallSyntax {
                    kind = .function
                } else {
                    index = cursor
                    continue
                }
                tokens.append(Token(range: NSRange(location: index, length: cursor - index), kind: kind))
                index = cursor
                continue
            }

            index += 1
        }

        return tokens
    }

    private static func isIdentifierStart(_ value: unichar) -> Bool {
        (value >= 65 && value <= 90) || (value >= 97 && value <= 122) || value == 95 || value == 36
    }

    private static func isIdentifierCharacter(_ value: unichar) -> Bool {
        isIdentifierStart(value) || (value >= 48 && value <= 57)
    }

    private static func applyDiff(_ code: String, to attributed: inout AttributedString, theme: SyntaxTheme) {
        let ns = code as NSString
        var location = 0
        while location < ns.length {
            let lineRange = ns.lineRange(for: NSRange(location: location, length: 0))
            let line = ns.substring(with: lineRange)
            let color: Color?
            if line.hasPrefix("+") && !line.hasPrefix("+++") {
                color = theme.inserted
            } else if line.hasPrefix("-") && !line.hasPrefix("---") {
                color = theme.deleted
            } else if line.hasPrefix("@@") {
                color = theme.keyword
            } else if line.hasPrefix("diff ") || line.hasPrefix("index ") || line.hasPrefix("---") || line.hasPrefix("+++") {
                color = theme.comment
            } else {
                color = nil
            }
            if let color, let range = Range(lineRange, in: attributed) {
                attributed[range].foregroundColor = color
            }
            location = lineRange.location + max(lineRange.length, 1)
        }
    }

    // MARK: - Grammar

    struct Grammar: Sendable {
        var lineComment: [String]
        var blockComment: [(open: String, close: String)]
        var stringDelimiters: [String]
        var lineCommentUnits: [[UInt16]] = []
        var blockCommentUnits: [(open: [UInt16], close: [UInt16])] = []
        var stringDelimiterUnits: [[UInt16]] = []
        var keywords: Set<String>
        var builtinTypes: Set<String>
        var usesAttributes: Bool
        var attributePrefixes: Set<UnicodeScalar>
        var attributePrefixUnits: Set<UInt16> = []
        var typeIsUppercase: Bool
        var functionsFromCallSyntax: Bool

        private static let table: [SyntaxLanguage.Family: Grammar] = [
            .swift: Grammar(family: .swift),
            .cLike: Grammar(family: .cLike),
            .javascript: Grammar(family: .javascript),
            .python: Grammar(family: .python),
            .ruby: Grammar(family: .ruby),
            .shell: Grammar(family: .shell),
            .json: Grammar(family: .json),
            .yaml: Grammar(family: .yaml),
            .toml: Grammar(family: .toml),
            .markup: Grammar(family: .markup),
            .css: Grammar(family: .css),
            .sql: Grammar(family: .sql),
            .markdown: Grammar(family: .markdown),
            .diff: Grammar(family: .diff),
            .plain: Grammar(family: .plain)
        ]

        static func cached(for family: SyntaxLanguage.Family) -> Grammar {
            table[family] ?? Grammar(family: family)
        }

        init(family: SyntaxLanguage.Family) {
            usesAttributes = false
            attributePrefixes = ["@"]
            typeIsUppercase = true
            functionsFromCallSyntax = false
            builtinTypes = []

            switch family {
            case .swift:
                lineComment = ["//"]
                blockComment = [("/*", "*/")]
                stringDelimiters = ["\"\"\"", "\""]
                keywords = Self.swiftKeywords
                builtinTypes = Self.swiftTypes
                usesAttributes = true
                attributePrefixes = ["@", "#"]
                functionsFromCallSyntax = true
            case .cLike:
                lineComment = ["//"]
                blockComment = [("/*", "*/")]
                stringDelimiters = ["\"", "'"]
                keywords = Self.cKeywords
                builtinTypes = Self.cTypes
                configureAttributes()
            case .javascript:
                lineComment = ["//"]
                blockComment = [("/*", "*/")]
                stringDelimiters = ["`", "\"", "'"]
                keywords = Self.jsKeywords
                builtinTypes = Self.jsTypes
            case .python:
                lineComment = ["#"]
                blockComment = []
                stringDelimiters = ["\"\"\"", "'''", "\"", "'"]
                keywords = Self.pythonKeywords
                builtinTypes = Self.pythonTypes
                usesAttributes = true
                attributePrefixes = ["@"]
            case .ruby:
                lineComment = ["#"]
                blockComment = []
                stringDelimiters = ["\"", "'"]
                keywords = Self.rubyKeywords
                builtinTypes = Self.rubyTypes
            case .shell:
                lineComment = ["#"]
                blockComment = []
                stringDelimiters = ["\"", "'"]
                keywords = Self.shellKeywords
                typeIsUppercase = false
            case .json:
                lineComment = ["//"]
                blockComment = []
                stringDelimiters = ["\""]
                keywords = []
                typeIsUppercase = false
            case .yaml:
                lineComment = ["#"]
                blockComment = []
                stringDelimiters = ["\"", "'"]
                keywords = ["true", "false", "null", "~", "yes", "no", "on", "off"]
                typeIsUppercase = false
            case .toml:
                lineComment = ["#"]
                blockComment = []
                stringDelimiters = ["\"\"\"", "\"", "'"]
                keywords = ["true", "false"]
                typeIsUppercase = false
            case .markup:
                lineComment = []
                blockComment = [("<!--", "-->")]
                stringDelimiters = ["\"", "'"]
                keywords = []
                typeIsUppercase = false
            case .css:
                lineComment = ["//"]
                blockComment = [("/*", "*/")]
                stringDelimiters = ["\"", "'"]
                keywords = []
                typeIsUppercase = false
            case .sql:
                lineComment = ["--"]
                blockComment = [("/*", "*/")]
                stringDelimiters = ["'", "\""]
                keywords = Self.sqlKeywords
                typeIsUppercase = false
            case .markdown:
                lineComment = []
                blockComment = []
                stringDelimiters = ["`"]
                keywords = []
                typeIsUppercase = false
            case .diff:
                lineComment = []
                blockComment = []
                stringDelimiters = []
                keywords = []
                typeIsUppercase = false
            case .plain:
                lineComment = []
                blockComment = []
                stringDelimiters = []
                keywords = []
                typeIsUppercase = false
            }

            lineCommentUnits = lineComment.map { Array($0.utf16) }
            blockCommentUnits = blockComment.map { (Array($0.open.utf16), Array($0.close.utf16)) }
            stringDelimiterUnits = stringDelimiters.map { Array($0.utf16) }
            attributePrefixUnits = Set(attributePrefixes.compactMap { scalar in
                scalar.value <= UInt16.max ? UInt16(scalar.value) : nil
            })
        }

        private mutating func configureAttributes() {
            usesAttributes = true
            attributePrefixes = ["@", "#"]
            functionsFromCallSyntax = true
        }
    }
}

private extension SyntaxHighlighter.Grammar {
    static let swiftKeywords: Set<String> = [
        "actor", "any", "as", "associatedtype", "async", "await", "borrowing", "break", "case", "catch", "class",
        "consume", "consuming", "continue", "convenience", "defer", "deinit", "didSet", "distributed", "do", "dynamic",
        "each", "else", "enum", "extension", "fallthrough", "false", "fileprivate", "final", "for", "func", "get",
        "guard", "if", "import", "in", "indirect", "infix", "init", "inout", "internal", "is", "isolated", "lazy",
        "let", "macro", "mutating", "nil", "nonisolated", "open", "operator", "optional", "override", "package",
        "postfix", "precedencegroup", "prefix", "private", "protocol", "public", "repeat", "required", "rethrows",
        "return", "self", "set", "some", "static", "struct", "subscript", "super", "switch", "throw", "throws",
        "true", "try", "typealias", "unowned", "var", "weak", "where", "while", "willSet"
    ]
    static let swiftTypes: Set<String> = [
        "Any", "AnyObject", "Array", "Bool", "Character", "Data", "Dictionary", "Double", "Error", "Float", "Int",
        "Never", "Optional", "Result", "Set", "String", "Substring", "UInt", "URL", "Void"
    ]
    static let cKeywords: Set<String> = [
        "auto", "break", "case", "catch", "class", "const", "constexpr", "continue", "default", "defer", "delete",
        "do", "else", "enum", "explicit", "export", "extern", "final", "for", "friend", "func", "goto", "if",
        "implements", "import", "in", "inline", "interface", "internal", "let", "mutable", "namespace", "new",
        "noexcept", "nullptr", "operator", "override", "package", "private", "protected", "public", "register",
        "return", "sealed", "sizeof", "static", "struct", "super", "switch", "template", "this", "throw", "throws",
        "try", "typedef", "typename", "union", "using", "var", "virtual", "volatile", "while", "async", "await",
        "fn", "impl", "match", "mod", "move", "mut", "pub", "ref", "trait", "type", "unsafe", "use", "where",
        "package", "defer", "go", "chan", "map", "range", "select", "nil", "true", "false"
    ]
    static let cTypes: Set<String> = [
        "bool", "char", "double", "float", "int", "long", "short", "size_t", "string", "uint", "uint8_t", "uint16_t",
        "uint32_t", "uint64_t", "int8_t", "int16_t", "int32_t", "int64_t", "void", "String", "Vec", "Option", "Result",
        "i8", "i16", "i32", "i64", "u8", "u16", "u32", "u64", "f32", "f64", "usize", "bool", "str", "error"
    ]
    static let jsKeywords: Set<String> = [
        "as", "async", "await", "break", "case", "catch", "class", "const", "continue", "debugger", "default",
        "delete", "do", "else", "enum", "export", "extends", "false", "finally", "for", "from", "function", "get",
        "if", "implements", "import", "in", "instanceof", "interface", "let", "new", "null", "of", "package",
        "private", "protected", "public", "readonly", "return", "satisfies", "set", "static", "super", "switch",
        "this", "throw", "true", "try", "type", "typeof", "undefined", "var", "void", "while", "with", "yield"
    ]
    static let jsTypes: Set<String> = [
        "Array", "BigInt", "Boolean", "Date", "Error", "JSON", "Map", "Math", "Number", "Object", "Promise", "Record",
        "RegExp", "Set", "String", "Symbol", "any", "boolean", "never", "number", "string", "unknown", "void"
    ]
    static let pythonKeywords: Set<String> = [
        "and", "as", "assert", "async", "await", "break", "class", "continue", "def", "del", "elif", "else", "except",
        "False", "finally", "for", "from", "global", "if", "import", "in", "is", "lambda", "None", "nonlocal", "not",
        "or", "pass", "raise", "return", "True", "try", "while", "with", "yield", "match", "case", "self"
    ]
    static let pythonTypes: Set<String> = [
        "bool", "bytes", "dict", "float", "frozenset", "int", "list", "object", "set", "str", "tuple", "type"
    ]
    static let rubyKeywords: Set<String> = [
        "alias", "and", "begin", "break", "case", "class", "def", "defined?", "do", "else", "elsif", "end", "ensure",
        "false", "for", "if", "in", "module", "next", "nil", "not", "or", "redo", "rescue", "retry", "return", "self",
        "super", "then", "true", "undef", "unless", "until", "when", "while", "yield", "require", "attr_accessor"
    ]
    static let rubyTypes: Set<String> = ["Array", "Hash", "Integer", "String", "Symbol", "Float"]
    static let shellKeywords: Set<String> = [
        "case", "do", "done", "elif", "else", "esac", "fi", "for", "function", "if", "in", "then", "until", "while",
        "export", "local", "readonly", "return", "set", "unset", "source", "alias", "sudo", "cd", "echo", "printf",
        "grep", "sed", "awk", "find", "xargs", "cat", "ls", "mkdir", "rm", "cp", "mv", "git", "npm", "pnpm", "yarn",
        "bun", "node", "python3", "pip", "swift", "xcodebuild", "curl", "chmod", "kill", "env", "which", "command"
    ]
    static let sqlKeywords: Set<String> = [
        "ALTER", "AND", "AS", "ASC", "BEGIN", "BETWEEN", "BY", "CASE", "CAST", "COMMIT", "CREATE", "DELETE", "DESC",
        "DISTINCT", "DROP", "ELSE", "END", "EXISTS", "FROM", "GROUP", "HAVING", "IF", "IN", "INDEX", "INNER",
        "INSERT", "INTO", "JOIN", "LEFT", "LIKE", "LIMIT", "NOT", "NULL", "OFFSET", "ON", "OR", "ORDER", "OUTER",
        "PRIMARY", "SELECT", "SET", "TABLE", "THEN", "UNION", "UPDATE", "VALUES", "WHEN", "WHERE",
        "select", "from", "where", "insert", "update", "delete", "create", "table", "join", "on", "group", "order",
        "by", "limit", "values", "and", "or", "not", "null", "as"
    ]
}
