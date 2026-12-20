//
//  FileRenderModels.swift
//  PiCode
//
//  Pure file-rendering classification, view-mode policy, JSON/JSONL tree parser,
//  RFC 4180 CSV/TSV parser, and sandboxed SVG/HTML preview document builder.
//
//  Zero SwiftUI/AppKit dependencies so unit tests exercise every parser directly.
//

import CoreFoundation
import Foundation

// MARK: - Renderable File Classification & View Mode

/// Text-backed file types that support dual-mode (`Preview` / `Raw`) rendering
/// in both the `.file` editor tab and the `Files` inline preview pane.
enum FileRenderKind: String, CaseIterable, Hashable, Sendable {
    case markdown
    case svg
    case html
    case json
    case jsonl
    case csv
    case tsv

    static func detect(forPath path: String) -> FileRenderKind? {
        switch (path as NSString).pathExtension.lowercased() {
        case "md", "markdown", "mdown", "mkd", "mdx":
            return .markdown
        case "svg":
            return .svg
        case "html", "htm", "xhtml":
            return .html
        case "json", "geojson", "webmanifest", "arb":
            return .json
        case "jsonl", "ndjson":
            return .jsonl
        case "csv":
            return .csv
        case "tsv":
            return .tsv
        default:
            return nil
        }
    }

    var defaultMode: FileViewMode { .preview }

    var isJSONFamily: Bool {
        self == .json || self == .jsonl
    }

    var isTableFamily: Bool {
        self == .csv || self == .tsv
    }

    var tableDelimiter: Character {
        self == .tsv ? "\t" : ","
    }
}

/// Active presentation mode for dual-mode renderable files.
enum FileViewMode: String, CaseIterable, Identifiable, Sendable {
    case preview
    case raw

    var id: String { rawValue }
}

/// Backdrop style behind transparent SVG or raster image previews.
enum FileVisualBackdrop: String, CaseIterable, Identifiable, Sendable {
    case checker
    case light
    case dark

    var id: String { rawValue }
}

// MARK: - JSON / JSONL Tree Parser

struct FileJSONParseError: Error, Equatable, Sendable {
    var message: String
}

struct FileJSONNode: Identifiable, Equatable, Sendable {
    enum Value: Equatable, Sendable {
        case object([FileJSONNode])
        case array([FileJSONNode])
        case string(String)
        case number(String)
        case bool(Bool)
        case null

        var isContainer: Bool {
            switch self {
            case .object, .array: return true
            default: return false
            }
        }

        var children: [FileJSONNode] {
            switch self {
            case .object(let items), .array(let items): return items
            default: return []
            }
        }

        var childCount: Int {
            children.count
        }
    }

    /// Stable JSONPath-like identifier (e.g. `"$"`, `"$.scripts.build"`, `"$[0].id"`).
    var id: String
    /// Object property name when nested inside an object.
    var key: String?
    /// Array element index when nested inside an array.
    var index: Int?
    var value: Value

    var isContainer: Bool { value.isContainer }
    var children: [FileJSONNode] { value.children }

    /// Copyable JSON representation of this node's value.
    var copyableValueText: String {
        switch value {
        case .string(let s): return s
        case .number(let n): return n
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        case .object, .array:
            return Self.prettyPrint(self, indent: 0)
        }
    }

    private static func prettyPrint(_ node: FileJSONNode, indent: Int) -> String {
        let pad = String(repeating: "  ", count: indent)
        let childPad = String(repeating: "  ", count: indent + 1)
        switch node.value {
        case .string(let s):
            return Self.quoteJSONString(s)
        case .number(let n):
            return n
        case .bool(let b):
            return b ? "true" : "false"
        case .null:
            return "null"
        case .object(let children):
            if children.isEmpty { return "{}" }
            let body = children.map { child in
                let keyText = Self.quoteJSONString(child.key ?? "")
                return "\(childPad)\(keyText): \(prettyPrint(child, indent: indent + 1))"
            }.joined(separator: ",\n")
            return "{\n\(body)\n\(pad)}"
        case .array(let children):
            if children.isEmpty { return "[]" }
            let body = children.map { child in
                "\(childPad)\(prettyPrint(child, indent: indent + 1))"
            }.joined(separator: ",\n")
            return "[\n\(body)\n\(pad)]"
        }
    }

    private static func quoteJSONString(_ value: String) -> String {
        var escaped = "\""
        escaped.reserveCapacity(value.count + 2)
        for ch in value {
            switch ch {
            case "\"": escaped += "\\\""
            case "\\": escaped += "\\\\"
            case "\n": escaped += "\\n"
            case "\r": escaped += "\\r"
            case "\t": escaped += "\\t"
            default: escaped.append(ch)
            }
        }
        escaped.append("\"")
        return escaped
    }
}

struct FileJSONFlatRow: Identifiable, Equatable, Sendable {
    var id: String { node.id }
    var node: FileJSONNode
    var depth: Int
    var isExpanded: Bool
}

enum FileJSONParser {
    static let defaultMaxNodes = 25_000

    static func parse(
        _ text: String,
        isJSONLines: Bool = false,
        maxNodes: Int = defaultMaxNodes
    ) -> Result<(root: FileJSONNode, totalNodes: Int, truncated: Bool), FileJSONParseError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return .failure(FileJSONParseError(message: "Empty JSON document."))
        }

        if isJSONLines {
            return parseJSONLines(trimmed, maxNodes: maxNodes)
        }

        guard let data = text.data(using: .utf8) else {
            return .failure(FileJSONParseError(message: "Document is not valid UTF-8."))
        }

        do {
            let raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
            var count = 0
            var truncated = false
            let root = buildNode(
                raw: raw,
                path: "$",
                key: nil,
                index: nil,
                count: &count,
                maxNodes: maxNodes,
                truncated: &truncated
            )
            return .success((root: root, totalNodes: count, truncated: truncated))
        } catch {
            return .failure(FileJSONParseError(message: error.localizedDescription))
        }
    }

    private static func parseJSONLines(
        _ text: String,
        maxNodes: Int
    ) -> Result<(root: FileJSONNode, totalNodes: Int, truncated: Bool), FileJSONParseError> {
        let lines = text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline)
        var children: [FileJSONNode] = []
        var count = 1
        var truncated = false

        for (lineOffset, rawLine) in lines.enumerated() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            if count >= maxNodes {
                truncated = true
                break
            }
            guard let data = line.data(using: .utf8) else {
                return .failure(FileJSONParseError(message: "Line \(lineOffset + 1): invalid UTF-8."))
            }
            do {
                let raw = try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
                let idx = children.count
                let node = buildNode(
                    raw: raw,
                    path: "$[\(idx)]",
                    key: nil,
                    index: idx,
                    count: &count,
                    maxNodes: maxNodes,
                    truncated: &truncated
                )
                children.append(node)
            } catch {
                return .failure(FileJSONParseError(message: "Line \(lineOffset + 1): \(error.localizedDescription)"))
            }
        }

        let root = FileJSONNode(id: "$", key: nil, index: nil, value: .array(children))
        return .success((root: root, totalNodes: count, truncated: truncated))
    }

    private static func buildNode(
        raw: Any,
        path: String,
        key: String?,
        index: Int?,
        count: inout Int,
        maxNodes: Int,
        truncated: inout Bool
    ) -> FileJSONNode {
        count += 1

        if raw is NSNull {
            return FileJSONNode(id: path, key: key, index: index, value: .null)
        }
        if let dict = raw as? [String: Any] {
            let sortedKeys = dict.keys.sorted()
            var children: [FileJSONNode] = []
            children.reserveCapacity(min(sortedKeys.count, max(0, maxNodes - count)))
            for childKey in sortedKeys {
                if count >= maxNodes {
                    truncated = true
                    break
                }
                guard let childValue = dict[childKey] else { continue }
                let childPath = "\(path).\(childKey)"
                children.append(
                    buildNode(
                        raw: childValue,
                        path: childPath,
                        key: childKey,
                        index: nil,
                        count: &count,
                        maxNodes: maxNodes,
                        truncated: &truncated
                    )
                )
            }
            return FileJSONNode(id: path, key: key, index: index, value: .object(children))
        }
        if let array = raw as? [Any] {
            var children: [FileJSONNode] = []
            children.reserveCapacity(min(array.count, max(0, maxNodes - count)))
            for (i, item) in array.enumerated() {
                if count >= maxNodes {
                    truncated = true
                    break
                }
                let childPath = "\(path)[\(i)]"
                children.append(
                    buildNode(
                        raw: item,
                        path: childPath,
                        key: nil,
                        index: i,
                        count: &count,
                        maxNodes: maxNodes,
                        truncated: &truncated
                    )
                )
            }
            return FileJSONNode(id: path, key: key, index: index, value: .array(children))
        }
        if let str = raw as? String {
            return FileJSONNode(id: path, key: key, index: index, value: .string(str))
        }
        if let number = raw as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return FileJSONNode(id: path, key: key, index: index, value: .bool(number.boolValue))
            }
            return FileJSONNode(id: path, key: key, index: index, value: .number(number.stringValue))
        }
        return FileJSONNode(id: path, key: key, index: index, value: .string(String(describing: raw)))
    }

    /// Returns container IDs up to `maxDepth` for clean initial expansion.
    static func defaultExpandedIDs(for root: FileJSONNode, maxDepth: Int = 1) -> Set<String> {
        var ids: Set<String> = []
        func visit(_ node: FileJSONNode, depth: Int) {
            guard node.isContainer, depth <= maxDepth else { return }
            ids.insert(node.id)
            if depth < maxDepth {
                for child in node.children where child.isContainer {
                    visit(child, depth: depth + 1)
                }
            }
        }
        visit(root, depth: 0)
        return ids
    }

    /// Returns every container ID in the tree (used for Expand All).
    static func allContainerIDs(in root: FileJSONNode) -> Set<String> {
        var ids: Set<String> = []
        func visit(_ node: FileJSONNode) {
            guard node.isContainer else { return }
            ids.insert(node.id)
            for child in node.children {
                visit(child)
            }
        }
        visit(root)
        return ids
    }

    /// Filters a JSON tree by case-insensitive substring match against keys or leaf values.
    static func filter(_ node: FileJSONNode, query: String) -> FileJSONNode? {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return node }

        func matchesSelf(_ n: FileJSONNode) -> Bool {
            if let key = n.key, key.lowercased().contains(needle) {
                return true
            }
            switch n.value {
            case .string(let s): return s.lowercased().contains(needle)
            case .number(let num): return num.lowercased().contains(needle)
            case .bool(let b): return (b ? "true" : "false").contains(needle)
            case .null: return "null".contains(needle)
            case .object, .array: return false
            }
        }

        if matchesSelf(node) {
            return node
        }

        switch node.value {
        case .object(let children):
            let kept = children.compactMap { filter($0, query: needle) }
            guard !kept.isEmpty else { return nil }
            return FileJSONNode(id: node.id, key: node.key, index: node.index, value: .object(kept))
        case .array(let children):
            let kept = children.compactMap { filter($0, query: needle) }
            guard !kept.isEmpty else { return nil }
            return FileJSONNode(id: node.id, key: node.key, index: node.index, value: .array(kept))
        default:
            return nil
        }
    }

    /// Flattens visible nodes for smooth `LazyVStack` rendering.
    static func flatten(
        root: FileJSONNode,
        expandedIDs: Set<String>,
        forceExpandAll: Bool = false
    ) -> [FileJSONFlatRow] {
        var rows: [FileJSONFlatRow] = []

        func visit(_ node: FileJSONNode, depth: Int) {
            let expanded = node.isContainer && (forceExpandAll || expandedIDs.contains(node.id))
            rows.append(FileJSONFlatRow(node: node, depth: depth, isExpanded: expanded))
            if expanded {
                for child in node.children {
                    visit(child, depth: depth + 1)
                }
            }
        }

        visit(root, depth: 0)
        return rows
    }
}

// MARK: - RFC 4180 CSV / TSV Parser

struct FileCSVTable: Equatable, Sendable {
    var headers: [String]
    var rows: [[String]]
    var delimiter: Character
    var totalRowCount: Int
    var isTruncated: Bool

    var columnCount: Int { headers.count }
    var isEmpty: Bool { headers.isEmpty && rows.isEmpty }
}

enum FileCSVParser {
    static let defaultMaxRows = 2_000

    static func parse(
        _ text: String,
        delimiter: Character = ",",
        maxRows: Int = defaultMaxRows
    ) -> FileCSVTable {
        var source = text
        if source.unicodeScalars.first == "\u{FEFF}" {
            source = String(source.unicodeScalars.dropFirst())
        }
        guard !source.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return FileCSVTable(headers: [], rows: [], delimiter: delimiter, totalRowCount: 0, isTruncated: false)
        }

        var parsedRecords: [[String]] = []
        parsedRecords.reserveCapacity(min(maxRows + 1, 256))
        var totalRecords = 0
        var truncated = false

        var currentRow: [String] = []
        var fieldBytes: [UInt8] = []
        fieldBytes.reserveCapacity(64)
        var inQuotes = false

        let delimByte: UInt8 = delimiter == "\t" ? 0x09 : (delimiter.utf8.first ?? 0x2C)
        let bytes = Array(source.utf8)
        let count = bytes.count
        var i = 0

        func finishRow() {
            currentRow.append(String(decoding: fieldBytes, as: UTF8.self))
            fieldBytes.removeAll(keepingCapacity: true)
            totalRecords += 1
            // Record 0 is header; data rows start from record 1.
            if parsedRecords.count <= maxRows {
                parsedRecords.append(currentRow)
            } else {
                truncated = true
            }
            currentRow = []
        }

        while i < count {
            let b = bytes[i]
            if inQuotes {
                if b == 0x22 { // '"'
                    if i + 1 < count && bytes[i + 1] == 0x22 {
                        fieldBytes.append(0x22)
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    fieldBytes.append(b)
                }
            } else {
                if b == 0x22 && fieldBytes.isEmpty {
                    inQuotes = true
                } else if b == delimByte {
                    currentRow.append(String(decoding: fieldBytes, as: UTF8.self))
                    fieldBytes.removeAll(keepingCapacity: true)
                } else if b == 0x0D || b == 0x0A { // '\r' or '\n'
                    if b == 0x0D && i + 1 < count && bytes[i + 1] == 0x0A {
                        i += 1
                    }
                    finishRow()
                    if parsedRecords.count > maxRows {
                        // Fast-count remaining logical rows without allocating field Strings.
                        i += 1
                        var tailHasContent = false
                        var tailInQuotes = false
                        while i < count {
                            let tb = bytes[i]
                            if tailInQuotes {
                                if tb == 0x22 {
                                    if i + 1 < count && bytes[i + 1] == 0x22 {
                                        i += 2
                                        continue
                                    }
                                    tailInQuotes = false
                                }
                                tailHasContent = true
                            } else if tb == 0x22 {
                                tailInQuotes = true
                                tailHasContent = true
                            } else if tb == 0x0D || tb == 0x0A {
                                if tb == 0x0D && i + 1 < count && bytes[i + 1] == 0x0A {
                                    i += 1
                                }
                                if tailHasContent {
                                    totalRecords += 1
                                    truncated = true
                                    tailHasContent = false
                                }
                            } else {
                                tailHasContent = true
                            }
                            i += 1
                        }
                        if tailHasContent {
                            totalRecords += 1
                            truncated = true
                        }
                        break
                    }
                } else {
                    fieldBytes.append(b)
                }
            }
            i += 1
        }

        if !fieldBytes.isEmpty || !currentRow.isEmpty {
            finishRow()
        }

        // Drop a single trailing completely blank row if present.
        if parsedRecords.count > 1,
           let last = parsedRecords.last,
           last.allSatisfy({ $0.isEmpty }) {
            parsedRecords.removeLast()
            totalRecords = max(0, totalRecords - 1)
        }

        guard let rawHeader = parsedRecords.first else {
            return FileCSVTable(headers: [], rows: [], delimiter: delimiter, totalRowCount: 0, isTruncated: false)
        }

        let rawDataRows = Array(parsedRecords.dropFirst())
        let colCount = max(
            rawHeader.count,
            rawDataRows.map(\.count).max() ?? 0
        )

        var normalizedHeaders: [String] = []
        normalizedHeaders.reserveCapacity(colCount)
        for col in 0..<colCount {
            let value = col < rawHeader.count ? rawHeader[col].trimmingCharacters(in: .whitespaces) : ""
            normalizedHeaders.append(value.isEmpty ? "Col \(col + 1)" : value)
        }

        let normalizedRows: [[String]] = rawDataRows.map { row in
            if row.count == colCount { return row }
            if row.count < colCount {
                return row + Array(repeating: "", count: colCount - row.count)
            }
            return Array(row.prefix(colCount))
        }

        let totalDataRows = max(0, totalRecords - 1)
        return FileCSVTable(
            headers: normalizedHeaders,
            rows: normalizedRows,
            delimiter: delimiter,
            totalRowCount: totalDataRows,
            isTruncated: truncated
        )
    }
}

// MARK: - Sandboxed SVG & HTML Preview Document Builder

enum FileHTMLPreviewDocument {
    /// Strict CSP for static preview documents (blocks scripts and remote network loads).
    static let staticCSP =
        "default-src 'none'; style-src 'unsafe-inline' data:; img-src data: blob:; font-src data:; media-src data:;"

    private static let scriptTagRegex = try? NSRegularExpression(
        pattern: "<script\\b[^>]*>[\\s\\S]*?</script\\s*>|<script\\b[^>]*/>",
        options: [.caseInsensitive]
    )
    private static let headTagRegex = try? NSRegularExpression(
        pattern: "<head[^>]*>",
        options: [.caseInsensitive]
    )
    private static let htmlTagRegex = try? NSRegularExpression(
        pattern: "<html[^>]*>",
        options: [.caseInsensitive]
    )

    /// Strips `<script>...</script>` elements defensively (in addition to WebKit
    /// disabling JavaScript execution at the engine level).
    static func stripScriptTags(from markup: String) -> String {
        guard let regex = scriptTagRegex else { return markup }
        let range = NSRange(markup.startIndex..., in: markup)
        return regex.stringByReplacingMatches(in: markup, options: [], range: range, withTemplate: "")
    }

    /// Builds a self-contained, Retina-crisp, script-free HTML wrapper for an SVG document.
    static func svgDocument(svgMarkup: String, backdrop: FileVisualBackdrop) -> String {
        let safeSVG = stripScriptTags(from: svgMarkup)
        let backgroundCSS: String
        switch backdrop {
        case .checker:
            backgroundCSS = """
            background-color: #f3f4f6;
            background-image:
              linear-gradient(45deg, #e2e4e9 25%, transparent 25%),
              linear-gradient(-45deg, #e2e4e9 25%, transparent 25%),
              linear-gradient(45deg, transparent 75%, #e2e4e9 75%),
              linear-gradient(-45deg, transparent 75%, #e2e4e9 75%);
            background-size: 16px 16px;
            background-position: 0 0, 0 8px, 8px -8px, -8px 0px;
            """
        case .light:
            backgroundCSS = "background-color: #ffffff;"
        case .dark:
            backgroundCSS = "background-color: #16181d;"
        }

        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(staticCSP)">
        <style>
          html, body {
            margin: 0;
            padding: 0;
            width: 100%;
            height: 100%;
            overflow: auto;
            \(backgroundCSS)
          }
          body {
            display: flex;
            align-items: center;
            justify-content: center;
            min-height: 100%;
            box-sizing: border-box;
            padding: 20px;
          }
          svg {
            max-width: 100%;
            max-height: calc(100vh - 40px);
            width: auto;
            height: auto;
            display: block;
          }
        </style>
        </head>
        <body>\(safeSVG)</body>
        </html>
        """
    }

    /// Wraps raw HTML with a strict static CSP meta tag and strips `<script>` tags.
    static func staticHTMLDocument(rawHTML: String) -> String {
        let safeHTML = stripScriptTags(from: rawHTML)
        let cspTag = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(staticCSP)\">"
        let fullNSRange = NSRange(safeHTML.startIndex..., in: safeHTML)

        if let headMatch = headTagRegex?.firstMatch(in: safeHTML, options: [], range: fullNSRange),
           let headRange = Range(headMatch.range, in: safeHTML) {
            var result = safeHTML
            result.insert(contentsOf: "\n\(cspTag)\n", at: headRange.upperBound)
            return result
        }
        if let htmlMatch = htmlTagRegex?.firstMatch(in: safeHTML, options: [], range: fullNSRange),
           let htmlRange = Range(htmlMatch.range, in: safeHTML) {
            var result = safeHTML
            result.insert(contentsOf: "\n<head>\(cspTag)</head>\n", at: htmlRange.upperBound)
            return result
        }
        return """
        <!doctype html>
        <html>
        <head>
        <meta charset="utf-8">
        \(cspTag)
        <style>
          body {
            font-family: -apple-system, BlinkMacSystemFont, sans-serif;
            margin: 16px;
            color: #111827;
            background: #ffffff;
          }
        </style>
        </head>
        <body>\(safeHTML)</body>
        </html>
        """
    }

    struct MarkdownPreviewOptions: Equatable, Sendable {
        var isDark: Bool
        var baseFontSize: Double = 14
        var codeFontFamily: String? = nil
        var syntaxPaletteID: String = "standard"
        var isCompact: Bool = false
        var copyLabel: String = "Copy"
        var copiedLabel: String = "Copied"
    }

    private struct MarkdownPreviewPayload: Encodable {
        var markdown: String
        var copy: String
        var copied: String
    }

    /// Builds a self-contained, nonce-locked HTML document for static `.md`
    /// file previews reusing `TranscriptWebTemplate`'s GFM Markdown & syntax
    /// highlighting core and `SyntaxPaletteSpec` colors.
    static func markdownDocument(
        markdown: String,
        options: MarkdownPreviewOptions
    ) -> String {
        let preprocessed = MarkdownBlockSplitter.cachedPreprocess(markdown)
        let palette = SyntaxPaletteSpec.spec(forID: options.syntaxPaletteID).variant(isDark: options.isDark)
        let nonce = UUID().uuidString.replacingOccurrences(of: "-", with: "")
        let csp = "default-src 'none'; style-src 'unsafe-inline'; script-src 'nonce-\(nonce)'; img-src data: blob:; font-src data:;"

        let payload = MarkdownPreviewPayload(
            markdown: preprocessed,
            copy: options.copyLabel,
            copied: options.copiedLabel
        )
        let encodedPayload: String
        if let data = try? JSONEncoder().encode(payload),
           let raw = String(data: data, encoding: .utf8) {
            // Prevent any literal `</script>` sequence or line separator from breaking out of JSON tag.
            encodedPayload = raw
                .replacingOccurrences(of: "</", with: "<\\/")
                .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
                .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        } else {
            encodedPayload = #"{"markdown":"","copy":"Copy","copied":"Copied"}"#
        }

        let codeFontCSS: String
        if let custom = options.codeFontFamily?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            let safe = custom.replacingOccurrences(of: "\"", with: "")
            codeFontCSS = "\"\(safe)\", \"SF Mono\", ui-monospace, Menlo, monospace"
        } else {
            codeFontCSS = "\"SF Mono\", ui-monospace, Menlo, Monaco, Consolas, monospace"
        }

        let baseSize = max(11, options.baseFontSize)
        let codeSize = max(10, baseSize - 1)
        let noticeSize = max(11, baseSize - 1)
        let padX = options.isCompact ? 14 : 22
        let padY = options.isCompact ? 12 : 18
        let darkClass = options.isDark ? " class=\"dark\"" : ""

        return """
        <!doctype html>
        <html lang="en"\(darkClass)>
        <head>
        <meta charset="utf-8">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <style>
        :root {
          color-scheme: light;
          --bg: #ffffff;
          --fg: rgba(0, 0, 0, 0.88);
          --fg-2: rgba(0, 0, 0, 0.56);
          --fg-3: rgba(0, 0, 0, 0.36);
          --border: rgba(0, 0, 0, 0.09);
          --border-subtle: rgba(0, 0, 0, 0.06);
          --hover-bg: rgba(0, 0, 0, 0.055);
          --code-bg: #f6f7f9;
          --code-header-bg: rgba(0, 0, 0, 0.032);
          --inline-code-bg: rgba(0, 0, 0, 0.055);
          --accent: #007aff;
          --accent-soft: rgba(0, 122, 255, 0.12);
          --added: #268547;
          --removed: #b83338;
          --syn-kw: \(SyntaxPaletteVariant.hex(palette.keyword));
          --syn-str: \(SyntaxPaletteVariant.hex(palette.string));
          --syn-num: \(SyntaxPaletteVariant.hex(palette.number));
          --syn-com: \(SyntaxPaletteVariant.hex(palette.comment));
          --syn-type: \(SyntaxPaletteVariant.hex(palette.type));
          --syn-fn: \(SyntaxPaletteVariant.hex(palette.function));
          --syn-prop: \(SyntaxPaletteVariant.hex(palette.attribute));
          --font-size: \(baseSize)px;
          --code-size: \(codeSize)px;
          --notice-size: \(noticeSize)px;
          --code-font: \(codeFontCSS);
        }
        html.dark {
          color-scheme: dark;
          --bg: #171717;
          --fg: rgba(255, 255, 255, 0.90);
          --fg-2: rgba(255, 255, 255, 0.58);
          --fg-3: rgba(255, 255, 255, 0.36);
          --border: rgba(255, 255, 255, 0.10);
          --border-subtle: rgba(255, 255, 255, 0.06);
          --hover-bg: rgba(255, 255, 255, 0.08);
          --code-bg: #1e1e1e;
          --code-header-bg: rgba(255, 255, 255, 0.04);
          --inline-code-bg: rgba(255, 255, 255, 0.08);
          --accent: #3b9eff;
          --accent-soft: rgba(59, 158, 255, 0.16);
          --added: #63b07a;
          --removed: #cc666b;
        }
        *, *::before, *::after { box-sizing: border-box; }
        html, body {
          margin: 0;
          padding: 0;
          width: 100%;
          min-height: 100%;
          background: var(--bg);
          color: var(--fg);
          font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "PingFang SC", "Helvetica Neue", system-ui, sans-serif;
          font-size: var(--font-size);
          line-height: 1.62;
          -webkit-font-smoothing: antialiased;
        }
        .ico {
          display: inline-flex;
          align-items: center;
          justify-content: center;
          width: 15px;
          height: 15px;
          flex-shrink: 0;
        }
        .ico svg { width: 100%; height: 100%; display: block; }
        .ico-sm { width: 13px; height: 13px; }
        #doc {
          max-width: 820px;
          padding: \(padY)px \(padX)px;
          user-select: text;
          -webkit-user-select: text;
          word-break: break-word;
        }
        \(TranscriptWebTemplate.markdownCSS)
        /* Document-grade heading hierarchy for standalone Markdown files */
        #doc.md-block h1 {
          font-size: calc(var(--font-size) + 5px);
          font-weight: 700;
          margin: 20px 0 10px 0;
          padding-bottom: 6px;
          border-bottom: 1px solid var(--border-subtle);
        }
        #doc.md-block h2 {
          font-size: calc(var(--font-size) + 2.5px);
          font-weight: 650;
          margin: 18px 0 8px 0;
          padding-bottom: 4px;
          border-bottom: 1px solid var(--border-subtle);
        }
        #doc.md-block h3 {
          font-size: calc(var(--font-size) + 1px);
          font-weight: 650;
          margin: 14px 0 6px 0;
        }
        #doc.md-block > :first-child { margin-top: 0; }
        </style>
        </head>
        <body>
        <article id="doc" class="md-block"></article>
        <script type="application/json" id="pie-md-payload">\(encodedPayload)</script>
        <script nonce="\(nonce)">
        (() => {
          'use strict';
          const payload = JSON.parse(document.getElementById('pie-md-payload').textContent || '{}');
          const ICONS = {
            'copy-01': '<rect x="9" y="9" width="11" height="11" rx="2"/><path d="M5 15H4a2 2 0 0 1-2-2V4a2 2 0 0 1 2-2h9a2 2 0 0 1 2 2v1"/>',
            'checkmark-circle-01': '<circle cx="12" cy="12" r="9"/><polyline points="8.5 12.5 11 15 15.8 9.5"/>'
          };
          function iconHtml(name, cls) {
            const body = ICONS[name] || ICONS['copy-01'];
            return '<span class="ico ' + (cls || '') + '"><svg viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.85" stroke-linecap="round" stroke-linejoin="round">' + body + '</svg></span>';
          }
          function str(key, fallback) {
            return payload[key] || fallback;
          }
        \(TranscriptWebTemplate.markdownRendererJS)
          const doc = document.getElementById('doc');
          doc.innerHTML = renderMarkdown(payload.markdown || '');

          // Generate GitHub-style heading anchors so in-document #links work.
          for (const h of doc.querySelectorAll('h1, h2, h3, h4, h5, h6')) {
            const slug = (h.textContent || '').trim().toLowerCase()
              .replace(/[^\\p{L}\\p{N}\\s-]/gu, '')
              .replace(/\\s+/g, '-');
            if (slug && !h.id) h.id = slug;
          }

          doc.addEventListener('click', (e) => {
            const copyBtn = e.target.closest('[data-action="copy-code"]');
            if (copyBtn) {
              const codeEl = copyBtn.closest('.code-card')?.querySelector('pre code');
              const text = codeEl ? codeEl.textContent : '';
              try {
                window.webkit?.messageHandlers?.pieMarkdownBridge?.postMessage({ type: 'copyCode', text });
              } catch (_) {}
              copyBtn.classList.add('copied');
              copyBtn.innerHTML = iconHtml('checkmark-circle-01', 'ico-sm') + '<span>' + escapeHtml(str('copied', 'Copied')) + '</span>';
              setTimeout(() => {
                copyBtn.classList.remove('copied');
                copyBtn.innerHTML = iconHtml('copy-01', 'ico-sm') + '<span>' + escapeHtml(str('copy', 'Copy')) + '</span>';
              }, 1400);
            }
          });
        })();
        </script>
        </body>
        </html>
        """
    }
}
