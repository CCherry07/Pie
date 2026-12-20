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
            let sortedKeys = dict.keys.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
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
        var totalRecords = 0
        var truncated = false

        var currentRow: [String] = []
        var currentField = ""
        var inQuotes = false

        let chars = Array(source)
        var i = 0
        let count = chars.count

        func finishRow() {
            currentRow.append(currentField)
            currentField = ""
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
            let ch = chars[i]
            if inQuotes {
                if ch == "\"" {
                    if i + 1 < count && chars[i + 1] == "\"" {
                        currentField.append("\"")
                        i += 2
                        continue
                    } else {
                        inQuotes = false
                    }
                } else {
                    currentField.append(ch)
                }
            } else {
                if ch == "\"" && currentField.isEmpty {
                    inQuotes = true
                } else if ch == delimiter {
                    currentRow.append(currentField)
                    currentField = ""
                } else if ch == "\r\n" || ch == "\n" || ch == "\r" {
                    finishRow()
                } else {
                    currentField.append(ch)
                }
            }
            i += 1
        }

        if !currentField.isEmpty || !currentRow.isEmpty {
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

    /// Strips `<script>...</script>` elements defensively (in addition to WebKit
    /// disabling JavaScript execution at the engine level).
    static func stripScriptTags(from markup: String) -> String {
        guard let regex = try? NSRegularExpression(
            pattern: "<script\\b[^>]*>[\\s\\S]*?</script\\s*>|<script\\b[^>]*/>",
            options: [.caseInsensitive]
        ) else {
            return markup
        }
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

        if let headRange = safeHTML.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
            var result = safeHTML
            result.insert(contentsOf: "\n\(cspTag)\n", at: headRange.upperBound)
            return result
        }
        if let htmlRange = safeHTML.range(of: "<html[^>]*>", options: [.regularExpression, .caseInsensitive]) {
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
}
