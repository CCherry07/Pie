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

/// Semantic syntax palette synchronized with `AppTheme` / `ResolvedThemePalette`.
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
        var current: SyntaxTheme = SyntaxTheme.from(
            light: AppTheme.resolved(isDark: false),
            dark: AppTheme.resolved(isDark: true)
        )
    }

    private static let storage = ActiveStorage()

    static var active: SyntaxTheme {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.current
    }

    static func syncWithAppTheme() {
        let resolved = from(
            light: AppTheme.resolved(isDark: false),
            dark: AppTheme.resolved(isDark: true)
        )
        storage.lock.lock()
        storage.current = resolved
        storage.lock.unlock()
    }

    private static func adaptive(dark: ThemeColor, light: ThemeColor) -> Color {
        let darkNS = dark.nsColor()
        let lightNS = light.nsColor()
        return Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? darkNS : lightNS
        })
    }

    /// Adaptive syntax theme pairing a resolved light track and dark track.
    static func from(light: ResolvedThemePalette, dark: ResolvedThemePalette) -> SyntaxTheme {
        SyntaxTheme(
            id: "\(light.signature)|\(dark.signature)",
            plain: adaptive(dark: dark.foreground, light: light.foreground),
            keyword: adaptive(dark: dark.syntax.keyword, light: light.syntax.keyword),
            type: adaptive(dark: dark.syntax.type, light: light.syntax.type),
            string: adaptive(dark: dark.syntax.string, light: light.syntax.string),
            number: adaptive(dark: dark.syntax.number, light: light.syntax.number),
            comment: adaptive(dark: dark.syntax.comment, light: light.syntax.comment),
            function: adaptive(dark: dark.syntax.function, light: light.syntax.function),
            attribute: adaptive(dark: dark.syntax.attribute, light: light.syntax.attribute),
            inserted: adaptive(dark: dark.syntax.inserted, light: light.syntax.inserted),
            deleted: adaptive(dark: dark.syntax.deleted, light: light.syntax.deleted)
        )
    }

    /// Concrete single-track syntax theme for explicit light/dark previews.
    static func from(palette: ResolvedThemePalette) -> SyntaxTheme {
        SyntaxTheme(
            id: "single:\(palette.signature)",
            plain: palette.foreground.color(),
            keyword: palette.syntax.keyword.color(),
            type: palette.syntax.type.color(),
            string: palette.syntax.string.color(),
            number: palette.syntax.number.color(),
            comment: palette.syntax.comment.color(),
            function: palette.syntax.function.color(),
            attribute: palette.syntax.attribute.color(),
            inserted: palette.syntax.inserted.color(),
            deleted: palette.syntax.deleted.color()
        )
    }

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
        attributed.foregroundColor = theme.plain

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
