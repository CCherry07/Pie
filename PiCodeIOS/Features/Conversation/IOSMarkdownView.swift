//
//  IOSMarkdownView.swift
//  PiCodeIOS
//
//  Full block-level GFM Markdown parser and native SwiftUI renderer for iOS /
//  iPadOS conversations: headings, paragraphs, styled inline code pills,
//  unordered/ordered/nested/task lists, GFM tables, blockquotes & GitHub alerts,
//  thematic breaks, and syntax-highlighted copyable code cards.
//

import SwiftUI
import UIKit

// MARK: - Legacy Code-Fence Splitter (Kept for Compatibility)

enum IOSMarkdownBlock: Equatable {
    case prose(String)
    case code(language: String, code: String)

    static func parse(_ raw: String) -> [IOSMarkdownBlock] {
        let lines = raw.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        var blocks: [IOSMarkdownBlock] = []
        var proseLines: [String] = []
        var codeLines: [String] = []
        var inFence = false
        var fenceMarker = ""
        var fenceLang = ""

        func flushProse() {
            let joined = proseLines.joined(separator: "\n")
            if !joined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                blocks.append(.prose(joined))
            }
            proseLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if !inFence {
                if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                    let markerChar = trimmed.first!
                    let prefixLen = trimmed.prefix(while: { $0 == markerChar }).count
                    if prefixLen >= 3 {
                        flushProse()
                        inFence = true
                        fenceMarker = String(repeating: markerChar, count: prefixLen)
                        fenceLang = String(trimmed.dropFirst(prefixLen))
                            .trimmingCharacters(in: .whitespaces)
                            .split(whereSeparator: \.isWhitespace)
                            .first
                            .map(String.init) ?? ""
                        codeLines.removeAll(keepingCapacity: true)
                        continue
                    }
                }
                proseLines.append(line)
            } else {
                if trimmed.hasPrefix(fenceMarker),
                   trimmed.dropFirst(fenceMarker.count).trimmingCharacters(in: .whitespaces).isEmpty {
                    blocks.append(.code(language: fenceLang, code: codeLines.joined(separator: "\n")))
                    codeLines.removeAll(keepingCapacity: true)
                    inFence = false
                    fenceMarker = ""
                    fenceLang = ""
                } else {
                    codeLines.append(line)
                }
            }
        }

        if inFence {
            blocks.append(.code(language: fenceLang, code: codeLines.joined(separator: "\n")))
        } else {
            flushProse()
        }

        return blocks
    }
}

// MARK: - Block-Level GFM Markdown AST

enum IOSMarkdownTableAlignment: Equatable, Sendable {
    case leading
    case center
    case trailing

    var horizontalAlignment: HorizontalAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var textAlignment: TextAlignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }

    var frameAlignment: Alignment {
        switch self {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        }
    }
}

enum IOSMarkdownAlertKind: String, Equatable, Sendable {
    case note
    case tip
    case important
    case warning
    case caution

    var label: String {
        switch self {
        case .note: return IOSL10n.string("Note")
        case .tip: return IOSL10n.string("Tip")
        case .important: return IOSL10n.string("Important")
        case .warning: return IOSL10n.string("Warning")
        case .caution: return IOSL10n.string("Caution")
        }
    }

    var symbol: String {
        switch self {
        case .note: return "info.circle.fill"
        case .tip: return "lightbulb.fill"
        case .important: return "exclamationmark.bubble.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .caution: return "octagon.fill"
        }
    }

    var tint: Color {
        switch self {
        case .note: return IOSTheme.accent
        case .tip: return IOSTheme.addedAccent
        case .important: return IOSTheme.toolSearch
        case .warning: return IOSTheme.toolEdit
        case .caution: return IOSTheme.errorForeground
        }
    }
}

struct IOSMarkdownListItem: Equatable, Sendable {
    enum Marker: Equatable, Sendable {
        case bullet
        case ordered(String)
        case task(checked: Bool)

        var isOrdered: Bool {
            if case .ordered = self { return true }
            return false
        }
    }

    var indentLevel: Int
    var marker: Marker
    var text: String
}

enum IOSRichMarkdownBlock: Equatable, Sendable {
    case heading(level: Int, text: String)
    case paragraph(String)
    case code(language: String, code: String)
    case list([IOSMarkdownListItem])
    case blockquote(alertKind: IOSMarkdownAlertKind?, blocks: [IOSRichMarkdownBlock])
    case table(headers: [String], alignments: [IOSMarkdownTableAlignment], rows: [[String]])
    case thematicBreak
}

// MARK: - Block-Level GFM Markdown Parser

enum IOSRichMarkdownParser {
    static func parse(_ raw: String) -> [IOSRichMarkdownBlock] {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        return parseLines(lines)
    }

    private static func parseLines(_ lines: [String]) -> [IOSRichMarkdownBlock] {
        var blocks: [IOSRichMarkdownBlock] = []
        var index = 0
        let count = lines.count

        while index < count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Skip blank lines.
            if trimmed.isEmpty {
                index += 1
                continue
            }

            // 2. Fenced code block (``` or ~~~).
            if let fence = parseFenceOpen(trimmed) {
                var codeLines: [String] = []
                index += 1
                while index < count {
                    let candidate = lines[index]
                    let candidateTrimmed = candidate.trimmingCharacters(in: .whitespaces)
                    if isFenceClose(candidateTrimmed, markerChar: fence.char, minLength: fence.length) {
                        index += 1
                        break
                    }
                    codeLines.append(candidate)
                    index += 1
                }
                blocks.append(.code(language: fence.language, code: codeLines.joined(separator: "\n")))
                continue
            }

            // 3. ATX Heading (# ... ######).
            if let heading = parseHeading(trimmed) {
                blocks.append(.heading(level: heading.level, text: heading.text))
                index += 1
                continue
            }

            // 4. Thematic break (---, ***, ___).
            if isThematicBreak(trimmed) {
                blocks.append(.thematicBreak)
                index += 1
                continue
            }

            // 5. Blockquote (> ...), with GitHub [!NOTE]/[!TIP]/... callout support.
            if trimmed.hasPrefix(">") {
                var quoteLines: [String] = []
                while index < count {
                    let qLine = lines[index]
                    let qTrimmed = qLine.trimmingCharacters(in: .whitespaces)
                    if qTrimmed.hasPrefix(">") {
                        var rest = qTrimmed.dropFirst()
                        if rest.first == " " {
                            rest = rest.dropFirst()
                        }
                        quoteLines.append(String(rest))
                        index += 1
                    } else if qTrimmed.isEmpty {
                        break
                    } else {
                        break
                    }
                }
                var alertKind: IOSMarkdownAlertKind?
                if let first = quoteLines.first, let detected = parseAlertDirective(first) {
                    alertKind = detected
                    quoteLines.removeFirst()
                }
                let innerBlocks = parseLines(quoteLines)
                if !innerBlocks.isEmpty || alertKind != nil {
                    blocks.append(.blockquote(alertKind: alertKind, blocks: innerBlocks))
                }
                continue
            }

            // 6. GFM Pipe Table (header row + separator row `| --- | :---: |`).
            if index + 1 < count,
               let alignments = parseTableSeparator(lines[index + 1]),
               let headers = parseTableRow(line),
               !headers.isEmpty,
               headers.count == alignments.count {
                index += 2
                var rows: [[String]] = []
                while index < count {
                    let rowLine = lines[index]
                    let rowTrimmed = rowLine.trimmingCharacters(in: .whitespaces)
                    if rowTrimmed.isEmpty || !rowTrimmed.contains("|") {
                        break
                    }
                    if isThematicBreak(rowTrimmed) || parseFenceOpen(rowTrimmed) != nil {
                        break
                    }
                    guard var cells = parseTableRow(rowLine) else { break }
                    if cells.count < headers.count {
                        cells.append(contentsOf: Array(repeating: "", count: headers.count - cells.count))
                    } else if cells.count > headers.count {
                        cells = Array(cells.prefix(headers.count))
                    }
                    rows.append(cells)
                    index += 1
                }
                blocks.append(.table(headers: headers, alignments: alignments, rows: rows))
                continue
            }

            // 7. List block (unordered, ordered, nested, and GFM task items).
            if let firstItem = parseListItem(line) {
                var items: [IOSMarkdownListItem] = [firstItem]
                index += 1
                while index < count {
                    let nextLine = lines[index]
                    let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                    if nextTrimmed.isEmpty {
                        // Continue across a loose blank line only if the next list item belongs
                        // to the same list kind (or is indented under the current item).
                        if index + 1 < count,
                           let upcoming = parseListItem(lines[index + 1]),
                           upcoming.indentLevel > 0 || upcoming.marker.isOrdered == firstItem.marker.isOrdered {
                            index += 1
                            continue
                        }
                        break
                    }
                    if parseFenceOpen(nextTrimmed) != nil
                        || parseHeading(nextTrimmed) != nil
                        || isThematicBreak(nextTrimmed)
                        || nextTrimmed.hasPrefix(">") {
                        break
                    }
                    if let nextItem = parseListItem(nextLine) {
                        items.append(nextItem)
                        index += 1
                    } else if nextLine.hasPrefix("  ") || nextLine.hasPrefix("\t") {
                        // Indented continuation line for the current list item.
                        let lastIdx = items.count - 1
                        items[lastIdx].text += "\n" + nextTrimmed
                        index += 1
                    } else {
                        break
                    }
                }
                blocks.append(.list(items))
                continue
            }

            // 8. Paragraph: accumulate until blank line or next block construct.
            var paragraphLines: [String] = [line]
            index += 1
            while index < count {
                let nextLine = lines[index]
                let nextTrimmed = nextLine.trimmingCharacters(in: .whitespaces)
                if nextTrimmed.isEmpty { break }
                if parseFenceOpen(nextTrimmed) != nil
                    || parseHeading(nextTrimmed) != nil
                    || isThematicBreak(nextTrimmed)
                    || nextTrimmed.hasPrefix(">")
                    || parseListItem(nextLine) != nil {
                    break
                }
                if index + 1 < count,
                   let aligns = parseTableSeparator(lines[index + 1]),
                   let hdrs = parseTableRow(nextLine),
                   hdrs.count == aligns.count {
                    break
                }
                // Setext heading (`Title\n===` or `Title\n---`).
                if paragraphLines.count == 1, let setextLevel = parseSetextUnderline(nextTrimmed) {
                    let title = paragraphLines[0].trimmingCharacters(in: .whitespaces)
                    blocks.append(.heading(level: setextLevel, text: title))
                    paragraphLines.removeAll()
                    index += 1
                    break
                }
                paragraphLines.append(nextLine)
                index += 1
            }
            if !paragraphLines.isEmpty {
                let text = paragraphLines.joined(separator: "\n")
                if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    blocks.append(.paragraph(text))
                }
            }
        }

        return blocks
    }

    // MARK: - Line Matchers

    private static func parseFenceOpen(_ trimmed: String) -> (char: Character, length: Int, language: String)? {
        guard let ch = trimmed.first, ch == "`" || ch == "~" else { return nil }
        let len = trimmed.prefix(while: { $0 == ch }).count
        guard len >= 3 else { return nil }
        let info = String(trimmed.dropFirst(len)).trimmingCharacters(in: .whitespaces)
        // Backtick info strings cannot contain backticks (avoids matching inline ```code``` on one line).
        if ch == "`" && info.contains("`") { return nil }
        let lang = info.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
        return (ch, len, lang)
    }

    private static func isFenceClose(_ trimmed: String, markerChar: Character, minLength: Int) -> Bool {
        guard trimmed.first == markerChar else { return false }
        let len = trimmed.prefix(while: { $0 == markerChar }).count
        guard len >= minLength else { return false }
        return trimmed.dropFirst(len).trimmingCharacters(in: .whitespaces).isEmpty
    }

    private static func parseHeading(_ trimmed: String) -> (level: Int, text: String)? {
        guard trimmed.first == "#" else { return nil }
        let hashes = trimmed.prefix(while: { $0 == "#" }).count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard rest.first == " " || rest.first == "\t" else { return nil }
        var text = String(rest).trimmingCharacters(in: .whitespaces)
        // Strip optional closing ATX hashes (`## Title ##`).
        while text.hasSuffix("#") {
            let withoutHash = text.dropLast()
            if withoutHash.last == " " || withoutHash.last == "\t" || withoutHash.isEmpty {
                text = String(withoutHash).trimmingCharacters(in: .whitespaces)
            } else {
                break
            }
        }
        guard !text.isEmpty else { return nil }
        return (hashes, text)
    }

    private static func parseSetextUnderline(_ trimmed: String) -> Int? {
        guard trimmed.count >= 3 else { return nil }
        if trimmed.allSatisfy({ $0 == "=" }) { return 1 }
        if trimmed.allSatisfy({ $0 == "-" }) { return 2 }
        return nil
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first else { return false }
        guard first == "-" || first == "*" || first == "_" else { return false }
        return stripped.allSatisfy { $0 == first }
    }

    private static func parseAlertDirective(_ line: String) -> IOSMarkdownAlertKind? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.hasPrefix("[!"), trimmed.hasSuffix("]") else { return nil }
        let inner = String(trimmed.dropFirst(2).dropLast()).lowercased()
        return IOSMarkdownAlertKind(rawValue: inner)
    }

    private static func parseListItem(_ line: String) -> IOSMarkdownListItem? {
        var leadingSpaces = 0
        var idx = line.startIndex
        while idx < line.endIndex {
            let ch = line[idx]
            if ch == " " {
                leadingSpaces += 1
            } else if ch == "\t" {
                leadingSpaces += 2
            } else {
                break
            }
            idx = line.index(after: idx)
        }
        let rest = line[idx...]
        guard !rest.isEmpty else { return nil }
        let indentLevel = min(leadingSpaces / 2, 4)

        // Unordered list (`- `, `* `, `+ `) + GFM task list (`- [ ] `, `- [x] `).
        if let first = rest.first, first == "-" || first == "*" || first == "+" {
            let afterMarker = rest.dropFirst()
            if afterMarker.first == " " || afterMarker.first == "\t" {
                let body = String(afterMarker.dropFirst()).trimmingCharacters(in: .whitespaces)
                if body.hasPrefix("[ ] ") || body == "[ ]" {
                    let taskText = body.count > 4 ? String(body.dropFirst(4)) : ""
                    return IOSMarkdownListItem(indentLevel: indentLevel, marker: .task(checked: false), text: taskText)
                }
                if body.hasPrefix("[x] ") || body.hasPrefix("[X] ") || body == "[x]" || body == "[X]" {
                    let taskText = body.count > 4 ? String(body.dropFirst(4)) : ""
                    return IOSMarkdownListItem(indentLevel: indentLevel, marker: .task(checked: true), text: taskText)
                }
                return IOSMarkdownListItem(indentLevel: indentLevel, marker: .bullet, text: body)
            }
        }

        // Ordered list (`1. `, `2) `).
        var numEnd = rest.startIndex
        while numEnd < rest.endIndex, rest[numEnd].isNumber {
            numEnd = rest.index(after: numEnd)
        }
        if numEnd > rest.startIndex, numEnd < rest.endIndex {
            let delim = rest[numEnd]
            let afterDelim = rest.index(after: numEnd)
            if (delim == "." || delim == ")"),
               afterDelim < rest.endIndex,
               (rest[afterDelim] == " " || rest[afterDelim] == "\t") {
                let label = String(rest[..<numEnd]) + "."
                let body = String(rest[rest.index(after: afterDelim)...]).trimmingCharacters(in: .whitespaces)
                return IOSMarkdownListItem(indentLevel: indentLevel, marker: .ordered(label), text: body)
            }
        }

        return nil
    }

    private static func parseTableRow(_ line: String) -> [String]? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        guard trimmed.contains("|") else { return nil }

        var inner = trimmed
        if inner.hasPrefix("|") { inner.removeFirst() }
        if inner.hasSuffix("|") && !inner.hasSuffix("\\|") { inner.removeLast() }

        var cells: [String] = []
        var current = ""
        var escaped = false
        var inCode = false
        for ch in inner {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" {
                escaped = true
                continue
            }
            if ch == "`" {
                inCode.toggle()
                current.append(ch)
                continue
            }
            if ch == "|" && !inCode {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells
    }

    private static func parseTableSeparator(_ line: String) -> [IOSMarkdownTableAlignment]? {
        guard let cells = parseTableRow(line), !cells.isEmpty else { return nil }
        var alignments: [IOSMarkdownTableAlignment] = []
        for cell in cells {
            let t = cell.trimmingCharacters(in: .whitespaces)
            guard t.count >= 2 else { return nil }
            let startsColon = t.hasPrefix(":")
            let endsColon = t.hasSuffix(":")
            var middle = Substring(t)
            if startsColon { middle = middle.dropFirst() }
            if endsColon { middle = middle.dropLast() }
            guard !middle.isEmpty, middle.allSatisfy({ $0 == "-" }) else { return nil }
            if startsColon && endsColon {
                alignments.append(.center)
            } else if endsColon {
                alignments.append(.trailing)
            } else {
                alignments.append(.leading)
            }
        }
        return alignments
    }
}

// MARK: - Inline Markdown Stylist (Inline Code Pills + Weights + Links)

enum IOSMarkdownInlineRenderer {
    static func attributed(
        _ raw: String,
        baseFontSize: CGFloat = 15,
        baseWeight: Font.Weight = .regular,
        foreground: Color = IOSTheme.foreground
    ) -> AttributedString {
        let parsed: AttributedString
        if let md = try? AttributedString(
            markdown: raw,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            parsed = md
        } else {
            parsed = AttributedString(raw)
        }

        var styled = parsed
        styled.font = .system(size: baseFontSize, weight: baseWeight)
        styled.foregroundColor = foreground

        for run in styled.runs {
            let range = run.range
            let intent = run.inlinePresentationIntent ?? []

            if intent.contains(.code) {
                let codeSize = max(11.5, baseFontSize - 1.5)
                styled[range].font = .system(size: codeSize, weight: baseWeight == .regular ? .regular : .medium, design: .monospaced)
                styled[range].backgroundColor = IOSTheme.inlineCodeFill
            } else if intent.contains(.stronglyEmphasized) && intent.contains(.emphasized) {
                styled[range].font = .system(size: baseFontSize, weight: .semibold).italic()
            } else if intent.contains(.stronglyEmphasized) {
                styled[range].font = .system(size: baseFontSize, weight: baseWeight == .bold ? .bold : .semibold)
            } else if intent.contains(.emphasized) {
                styled[range].font = .system(size: baseFontSize, weight: baseWeight).italic()
            }

            if intent.contains(.strikethrough) {
                styled[range].strikethroughStyle = .single
            }

            if run.link != nil {
                styled[range].foregroundColor = IOSTheme.accent
                styled[range].underlineStyle = .single
            }
        }

        return styled
    }
}

// MARK: - Lightweight Syntax Highlighter for Code Cards

private enum IOSCodeHighlighter {
    private static let keywordColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.78, green: 0.57, blue: 0.92, alpha: 1)
            : UIColor(red: 0.61, green: 0.14, blue: 0.58, alpha: 1)
    })
    private static let stringColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.59, green: 0.80, blue: 0.53, alpha: 1)
            : UIColor(red: 0.13, green: 0.50, blue: 0.22, alpha: 1)
    })
    private static let numberColor = Color(uiColor: UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 0.87, green: 0.68, blue: 0.45, alpha: 1)
            : UIColor(red: 0.72, green: 0.36, blue: 0.04, alpha: 1)
    })
    private static let commentColor = IOSTheme.tertiaryForeground

    private static let sharedKeywords: Set<String> = [
        "func", "let", "var", "struct", "class", "enum", "protocol", "extension",
        "import", "return", "if", "else", "guard", "switch", "case", "default",
        "for", "while", "in", "break", "continue", "try", "catch", "throw", "throws",
        "async", "await", "actor", "public", "private", "internal", "fileprivate",
        "static", "final", "override", "init", "self", "Self", "true", "false", "nil",
        "fn", "pub", "mut", "impl", "trait", "match", "use", "mod", "crate", "where",
        "const", "type", "interface", "export", "from", "function", "new", "null", "undefined",
        "def", "class", "None", "True", "False", "lambda", "with", "as", "pass", "raise",
        "package", "go", "defer", "chan", "select", "range", "map",
        "SELECT", "FROM", "WHERE", "JOIN", "GROUP", "ORDER", "BY", "LIMIT", "INSERT", "UPDATE", "DELETE",
    ]

    static func attributed(code: String, language: String) -> AttributedString {
        let lowerLang = language.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        // Diff / Patch dedicated coloring.
        if lowerLang == "diff" || lowerLang == "patch" {
            return highlightDiff(code)
        }

        var result = AttributedString(code)
        result.font = .system(size: 13, design: .monospaced)
        result.foregroundColor = IOSTheme.foreground

        // Avoid expensive scanning on massive pastes (> 24 KB).
        guard code.utf8.count <= 24_576, !lowerLang.isEmpty, lowerLang != "text", lowerLang != "txt", lowerLang != "plain" else {
            return result
        }

        let isHashCommentLang = ["python", "py", "bash", "sh", "zsh", "shell", "yaml", "yml", "toml", "ruby", "rb"].contains(lowerLang)
        let isSlashCommentLang = !isHashCommentLang && lowerLang != "json"

        // Highlight line-by-line cleanly (comments, quoted strings, numbers, keywords).
        var lineStart = code.startIndex
        while lineStart < code.endIndex {
            let lineEnd = code[lineStart...].firstIndex(of: "\n") ?? code.endIndex
            highlightLine(
                in: code,
                range: lineStart..<lineEnd,
                target: &result,
                isSlashCommentLang: isSlashCommentLang,
                isHashCommentLang: isHashCommentLang
            )
            if lineEnd == code.endIndex { break }
            lineStart = code.index(after: lineEnd)
        }

        return result
    }

    private static func highlightDiff(_ code: String) -> AttributedString {
        var result = AttributedString()
        let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
        for (i, rawLine) in lines.enumerated() {
            var part = AttributedString(String(rawLine) + (i == lines.count - 1 ? "" : "\n"))
            part.font = .system(size: 13, design: .monospaced)
            if rawLine.hasPrefix("+") && !rawLine.hasPrefix("+++") {
                part.foregroundColor = IOSTheme.addedAccent
            } else if rawLine.hasPrefix("-") && !rawLine.hasPrefix("---") {
                part.foregroundColor = IOSTheme.removedAccent
            } else if rawLine.hasPrefix("@@") {
                part.foregroundColor = IOSTheme.accent
            } else {
                part.foregroundColor = IOSTheme.foreground
            }
            result.append(part)
        }
        return result
    }

    private static func highlightLine(
        in source: String,
        range: Range<String.Index>,
        target: inout AttributedString,
        isSlashCommentLang: Bool,
        isHashCommentLang: Bool
    ) {
        var i = range.lowerBound
        while i < range.upperBound {
            let ch = source[i]

            // Line comment (`//` or `#`).
            if isSlashCommentLang && ch == "/" {
                let next = source.index(after: i)
                if next < range.upperBound && source[next] == "/" {
                    apply(color: commentColor, range: i..<range.upperBound, in: source, target: &target)
                    return
                }
            }
            if isHashCommentLang && ch == "#" {
                apply(color: commentColor, range: i..<range.upperBound, in: source, target: &target)
                return
            }

            // String literal (`"` or `'`).
            if ch == "\"" || ch == "'" {
                let quote = ch
                var end = source.index(after: i)
                var escaped = false
                while end < range.upperBound {
                    let c = source[end]
                    if escaped {
                        escaped = false
                    } else if c == "\\" {
                        escaped = true
                    } else if c == quote {
                        end = source.index(after: end)
                        break
                    }
                    end = source.index(after: end)
                }
                apply(color: stringColor, range: i..<end, in: source, target: &target)
                i = end
                continue
            }

            // Numbers.
            if ch.isNumber {
                var end = source.index(after: i)
                while end < range.upperBound,
                      source[end].isNumber || source[end] == "." || source[end] == "_" || source[end] == "x" || source[end].isHexDigit {
                    end = source.index(after: end)
                }
                apply(color: numberColor, range: i..<end, in: source, target: &target)
                i = end
                continue
            }

            // Identifiers & keywords.
            if ch.isLetter || ch == "_" {
                var end = source.index(after: i)
                while end < range.upperBound, source[end].isLetter || source[end].isNumber || source[end] == "_" {
                    end = source.index(after: end)
                }
                let word = String(source[i..<end])
                if sharedKeywords.contains(word) {
                    apply(color: keywordColor, range: i..<end, in: source, target: &target)
                }
                i = end
                continue
            }

            i = source.index(after: i)
        }
    }

    private static func apply(
        color: Color,
        range: Range<String.Index>,
        in source: String,
        target: inout AttributedString
    ) {
        if let attrRange = Range(range, in: target) {
            target[attrRange].foregroundColor = color
        }
    }
}

// MARK: - SwiftUI Block-Level Markdown Renderer

struct IOSMarkdownContentView: View {
    let raw: String
    let isError: Bool
    var baseFontSize: CGFloat = 15
    var foreground: Color? = nil

    private var resolvedForeground: Color {
        if isError { return IOSTheme.errorForeground }
        return foreground ?? IOSTheme.foreground
    }

    var body: some View {
        let blocks = IOSRichMarkdownParser.parse(raw)
        VStack(alignment: .leading, spacing: baseFontSize <= 13.5 ? 7 : 10) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { index, block in
                renderBlock(block, isFirst: index == 0)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private func renderBlock(_ block: IOSRichMarkdownBlock, isFirst: Bool) -> some View {
        switch block {
        case .heading(let level, let text):
            headingView(level: level, text: text, isFirst: isFirst)

        case .paragraph(let text):
            Text(
                IOSMarkdownInlineRenderer.attributed(
                    text,
                    baseFontSize: baseFontSize,
                    foreground: resolvedForeground
                )
            )
            .lineSpacing(baseFontSize <= 13.5 ? 3 : 4)
            .tint(IOSTheme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)

        case .code(let language, let code):
            IOSCodeCardView(language: language, code: code)

        case .list(let items):
            listView(items)

        case .blockquote(let alertKind, let innerBlocks):
            blockquoteView(alertKind: alertKind, blocks: innerBlocks)

        case .table(let headers, let alignments, let rows):
            tableView(headers: headers, alignments: alignments, rows: rows)

        case .thematicBreak:
            Rectangle()
                .fill(IOSTheme.cardStroke.opacity(0.85))
                .frame(height: 0.75)
                .padding(.vertical, 4)
        }
    }

    @ViewBuilder
    private func headingView(level: Int, text: String, isFirst: Bool) -> some View {
        let scale = baseFontSize / 15.0
        let size: CGFloat = switch level {
        case 1: 20.5 * scale
        case 2: 17.5 * scale
        case 3: 15.8 * scale
        default: 14.8 * scale
        }
        let weight: Font.Weight = level <= 2 ? .bold : .semibold
        let color: Color = level >= 5 ? IOSTheme.secondaryForeground : resolvedForeground

        VStack(alignment: .leading, spacing: 5) {
            Text(
                IOSMarkdownInlineRenderer.attributed(
                    text,
                    baseFontSize: size,
                    baseWeight: weight,
                    foreground: color
                )
            )
            .lineSpacing(2)
            .tint(IOSTheme.accent)
            .fixedSize(horizontal: false, vertical: true)
            .textSelection(.enabled)

            if level == 1 {
                Rectangle()
                    .fill(IOSTheme.cardStroke.opacity(0.65))
                    .frame(height: 0.5)
            }
        }
        .padding(.top, isFirst ? 0 : (level <= 2 ? 6 : 3))
    }

    @ViewBuilder
    private func listView(_ items: [IOSMarkdownListItem]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    listMarkerView(item.marker, indentLevel: item.indentLevel)

                    Text(
                        IOSMarkdownInlineRenderer.attributed(
                            item.text,
                            baseFontSize: baseFontSize,
                            foreground: resolvedForeground
                        )
                    )
                    .lineSpacing(baseFontSize <= 13.5 ? 2.5 : 3.5)
                    .tint(IOSTheme.accent)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)
                }
                .padding(.leading, CGFloat(item.indentLevel) * 16)
            }
        }
    }

    @ViewBuilder
    private func listMarkerView(_ marker: IOSMarkdownListItem.Marker, indentLevel: Int) -> some View {
        switch marker {
        case .bullet:
            Text(indentLevel % 2 == 0 ? "•" : "◦")
                .font(.system(size: baseFontSize, weight: .semibold))
                .foregroundStyle(IOSTheme.secondaryForeground)
                .frame(minWidth: 12, alignment: .center)

        case .ordered(let label):
            Text(verbatim: label)
                .font(.system(size: baseFontSize - 0.5, weight: .medium).monospacedDigit())
                .foregroundStyle(IOSTheme.secondaryForeground)
                .frame(minWidth: 18, alignment: .trailing)

        case .task(let checked):
            Image(systemName: checked ? "checkmark.square.fill" : "square")
                .font(.system(size: baseFontSize - 1, weight: .medium))
                .foregroundStyle(checked ? IOSTheme.accent : IOSTheme.tertiaryForeground)
                .frame(minWidth: 16, alignment: .center)
        }
    }

    @ViewBuilder
    private func blockquoteView(alertKind: IOSMarkdownAlertKind?, blocks: [IOSRichMarkdownBlock]) -> some View {
        let barColor = alertKind?.tint ?? IOSTheme.cardStroke
        VStack(alignment: .leading, spacing: 6) {
            if let alertKind {
                HStack(spacing: 6) {
                    Image(systemName: alertKind.symbol)
                        .font(.system(size: 12, weight: .semibold))
                    Text(verbatim: alertKind.label)
                        .font(.system(size: 12.5, weight: .semibold))
                }
                .foregroundStyle(alertKind.tint)
            }

            ForEach(Array(blocks.enumerated()), id: \.offset) { idx, inner in
                AnyView(renderBlock(inner, isFirst: idx == 0))
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, alertKind == nil ? 0 : 12)
        .padding(.vertical, alertKind == nil ? 2 : 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            alertKind.map { $0.tint.opacity(0.08) } ?? Color.clear,
            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
        )
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                .fill(barColor)
                .frame(width: 3)
        }
    }

    @ViewBuilder
    private func tableView(
        headers: [String],
        alignments: [IOSMarkdownTableAlignment],
        rows: [[String]]
    ) -> some View {
        let cellFontSize = max(12.5, baseFontSize - 1.5)
        ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .leading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow {
                    ForEach(Array(headers.enumerated()), id: \.offset) { col, header in
                        let align = alignments.indices.contains(col) ? alignments[col] : .leading
                        Text(
                            IOSMarkdownInlineRenderer.attributed(
                                header,
                                baseFontSize: cellFontSize,
                                baseWeight: .semibold,
                                foreground: resolvedForeground
                            )
                        )
                        .multilineTextAlignment(align.textAlignment)
                        .frame(minWidth: 76, maxWidth: 260, alignment: align.frameAlignment)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                    }
                }
                .background(IOSTheme.codeHeaderBackground)

                ForEach(Array(rows.enumerated()), id: \.offset) { rowIdx, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { col, cell in
                            let align = alignments.indices.contains(col) ? alignments[col] : .leading
                            Text(
                                IOSMarkdownInlineRenderer.attributed(
                                    cell,
                                    baseFontSize: cellFontSize,
                                    foreground: resolvedForeground
                                )
                            )
                            .multilineTextAlignment(align.textAlignment)
                            .frame(minWidth: 76, maxWidth: 260, alignment: align.frameAlignment)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6.5)
                        }
                    }
                    .background(rowIdx.isMultiple(of: 2) ? Color.clear : IOSTheme.codeHeaderBackground.opacity(0.45))
                    .overlay(alignment: .top) {
                        Rectangle()
                            .fill(IOSTheme.cardStroke.opacity(0.55))
                            .frame(height: 0.5)
                    }
                }
            }
            .textSelection(.enabled)
        }
        .background(
            IOSTheme.codeBlockBackground.opacity(0.55),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(IOSTheme.cardStroke.opacity(0.75), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Copyable Syntax-Highlighted Code Card

struct IOSCodeCardView: View {
    let language: String
    let code: String
    @State private var copied = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(verbatim: language.isEmpty ? "text" : language.lowercased())
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(IOSTheme.tertiaryForeground)

                Spacer(minLength: 4)

                Button {
                    UIPasteboard.general.string = code
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    copied = true
                    Task {
                        try? await Task.sleep(for: .seconds(1.5))
                        copied = false
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: copied ? "checkmark" : "doc.on.doc")
                            .font(.system(size: 11))
                        Text(copied ? IOSL10n.string("Copied") : IOSL10n.string("Copy"))
                            .font(.system(size: 11.5, weight: .medium))
                    }
                    .foregroundStyle(copied ? IOSTheme.addedAccent : IOSTheme.secondaryForeground)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(IOSTheme.codeHeaderBackground)

            Rectangle()
                .fill(IOSTheme.cardStroke.opacity(0.65))
                .frame(height: 0.5)

            ScrollView(.horizontal, showsIndicators: false) {
                Text(IOSCodeHighlighter.attributed(code: code, language: language))
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(
            IOSTheme.codeBlockBackground,
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(IOSTheme.cardStroke.opacity(0.75), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}
