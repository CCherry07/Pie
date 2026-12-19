//
//  DiffReviewModels.swift
//  PiCode
//
//  Pure value types for git/session diffs, line-level review comments, comment
//  anchoring & formatting, and chronological session write diffs. Zero UI or
//  third-party dependencies so standalone Foundation tests compile directly.
//

import Foundation

/// One parsed line of a unified diff with original and updated line numbers.
struct GitDiffLine: Identifiable, Equatable, Hashable, Sendable {
    enum Kind: String, Equatable, Hashable, Sendable {
        case metadata
        case hunk
        case context
        case addition
        case deletion
    }

    let id: Int
    let kind: Kind
    let text: String
    let oldLine: Int?
    let newLine: Int?

    var marker: String {
        switch kind {
        case .addition: return "+"
        case .deletion: return "−"
        default: return ""
        }
    }
}

/// Origin of a diff displayed in the inspector.
enum DiffSource: String, Codable, Hashable, Sendable {
    case workingTree
    case staged
    case sessionWrite

    var label: String {
        switch self {
        case .workingTree: return L10n.string("Working Tree")
        case .staged: return L10n.string("Staged")
        case .sessionWrite: return L10n.string("Session Write")
        }
    }

    var promptLabel: String {
        switch self {
        case .workingTree: return "Working Tree"
        case .staged: return "Staged"
        case .sessionWrite: return "Session Write"
        }
    }
}

/// Display layout for the diff review viewer.
enum DiffLayoutMode: String, CaseIterable, Identifiable, Sendable {
    case unified
    case split

    var id: String { rawValue }
}

/// One aligned row in a side-by-side (split) diff view.
struct SplitDiffRow: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case metadata(GitDiffLine)
        case hunk(GitDiffLine)
        case pair(old: GitDiffLine?, new: GitDiffLine?)
    }

    let id: Int
    let kind: Kind

    var oldLine: GitDiffLine? {
        guard case .pair(let old, _) = kind else { return nil }
        return old
    }

    var newLine: GitDiffLine? {
        guard case .pair(_, let new) = kind else { return nil }
        return new
    }
}

/// Draft line- or range-level review comment attached to a specific file, diff source, side, and line(s).
struct DiffReviewComment: Identifiable, Equatable, Sendable {
    enum Side: String, Codable, Hashable, Sendable {
        case old
        case new
        case context
    }

    let id: UUID
    let filePath: String
    let source: DiffSource
    let side: Side
    let lineNumber: Int
    let endLineNumber: Int
    let linePreview: String
    let codeSnippet: String?
    var body: String

    var isMultiLine: Bool {
        endLineNumber > lineNumber || snippetLineCount > 1
    }

    var lineRange: ClosedRange<Int> {
        lineNumber...endLineNumber
    }

    var selectedLineCount: Int {
        max(1, max(endLineNumber - lineNumber + 1, snippetLineCount))
    }

    private var snippetLineCount: Int {
        guard let codeSnippet, !codeSnippet.isEmpty else { return 0 }
        return codeSnippet.split(separator: "\n", omittingEmptySubsequences: false).count
    }

    init(
        id: UUID = UUID(),
        filePath: String,
        source: DiffSource,
        side: Side,
        lineNumber: Int,
        endLineNumber: Int? = nil,
        linePreview: String,
        codeSnippet: String? = nil,
        body: String
    ) {
        self.id = id
        self.filePath = filePath
        self.source = source
        self.side = side
        let normalizedEnd = endLineNumber ?? lineNumber
        self.lineNumber = min(lineNumber, normalizedEnd)
        self.endLineNumber = max(lineNumber, normalizedEnd)
        let collapsed = linePreview.oneLinePreview(limit: 120)
        if collapsed.count > 120 {
            self.linePreview = String(collapsed.prefix(119)) + "…"
        } else {
            self.linePreview = collapsed
        }
        self.codeSnippet = Self.normalizeSnippet(codeSnippet)
        self.body = body
    }

    private static func normalizeSnippet(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let trimmed = raw.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return nil }
        let maxLines = 40
        let maxChars = 2_400
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: false)
        var clipped = lines.prefix(maxLines).joined(separator: "\n")
        if lines.count > maxLines {
            clipped += "\n…"
        }
        if clipped.count > maxChars {
            clipped = String(clipped.prefix(maxChars - 1)) + "…"
        }
        return clipped
    }
}

/// Resolved single-line or multi-line anchor produced from a user selection in a diff.
struct DiffSelectionRangeAnchor: Equatable, Hashable, Sendable {
    let side: DiffReviewComment.Side
    let startLine: Int
    let endLine: Int
    let linePreview: String
    let codeSnippet: String?
    let selectedLineIDs: Set<Int>

    let startUTF16Offset: Int?
    let endUTF16Offset: Int?

    var isMultiLine: Bool {
        endLine > startLine || selectedLineIDs.count > 1
    }

    var lineCount: Int {
        max(selectedLineIDs.count, endLine - startLine + 1)
    }

    init(
        side: DiffReviewComment.Side,
        startLine: Int,
        endLine: Int,
        linePreview: String,
        codeSnippet: String?,
        selectedLineIDs: Set<Int>,
        startUTF16Offset: Int? = nil,
        endUTF16Offset: Int? = nil
    ) {
        self.side = side
        self.startLine = startLine
        self.endLine = endLine
        self.linePreview = linePreview
        self.codeSnippet = codeSnippet
        self.selectedLineIDs = selectedLineIDs
        self.startUTF16Offset = startUTF16Offset
        self.endUTF16Offset = endUTF16Offset
    }
}

/// Builds a `DiffSelectionRangeAnchor` from one or more selected `GitDiffLine`s,
/// optionally sliced to exact UTF-16 character bounds on the first and last line.
enum DiffCommentRangeBuilder {
    static func build(
        from selectedLines: [GitDiffLine],
        forcedSide: DiffReviewComment.Side? = nil,
        startUTF16Offset: Int? = nil,
        endUTF16Offset: Int? = nil
    ) -> DiffSelectionRangeAnchor? {
        let codeLines = selectedLines.filter { $0.kind != .metadata && $0.kind != .hunk }
        guard !codeLines.isEmpty else { return nil }

        let lineIDs = Set(codeLines.map(\.id))

        if codeLines.count == 1, let single = codeLines.first {
            guard let resolved = singleLineTarget(single, forcedSide: forcedSide) else { return nil }
            let nsText = single.text as NSString
            let length = nsText.length
            var normalizedStart: Int?
            var normalizedEnd: Int?
            var excerpt: String?
            if let s = startUTF16Offset, let e = endUTF16Offset {
                let lo = min(max(0, min(s, e)), length)
                let hi = min(max(0, max(s, e)), length)
                if hi > lo {
                    let sliced = nsText.substring(with: NSRange(location: lo, length: hi - lo))
                    if !sliced.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        normalizedStart = lo
                        normalizedEnd = hi
                        excerpt = sliced
                    }
                }
            }
            return DiffSelectionRangeAnchor(
                side: resolved.side,
                startLine: resolved.lineNumber,
                endLine: resolved.lineNumber,
                linePreview: excerpt ?? single.text,
                codeSnippet: excerpt ?? (single.text.isEmpty ? nil : single.text),
                selectedLineIDs: lineIDs,
                startUTF16Offset: normalizedStart,
                endUTF16Offset: normalizedEnd
            )
        }

        let hasAdditions = codeLines.contains { $0.kind == .addition }
        let hasDeletions = codeLines.contains { $0.kind == .deletion }
        let isMixedDiffSides = hasAdditions && hasDeletions

        let resolvedSide: DiffReviewComment.Side
        if let forcedSide {
            resolvedSide = forcedSide
        } else if !hasAdditions && !hasDeletions {
            resolvedSide = .context
        } else if !hasDeletions {
            resolvedSide = .new
        } else if !hasAdditions {
            resolvedSide = .old
        } else if let last = codeLines.last {
            resolvedSide = (last.kind == .deletion) ? .old : .new
        } else {
            resolvedSide = .new
        }

        let numbers: [Int] = codeLines.compactMap { line in
            switch resolvedSide {
            case .old: return line.oldLine
            case .new: return line.newLine
            case .context: return line.newLine ?? line.oldLine
            }
        }
        let snippet = formatSnippet(
            codeLines,
            includeDiffMarkers: isMixedDiffSides,
            startUTF16Offset: startUTF16Offset,
            endUTF16Offset: endUTF16Offset
        )
        guard let startLine = numbers.min(), let endLine = numbers.max() else {
            guard let fallback = codeLines.last.flatMap({ singleLineTarget($0, forcedSide: forcedSide) }) else {
                return nil
            }
            return DiffSelectionRangeAnchor(
                side: fallback.side,
                startLine: fallback.lineNumber,
                endLine: fallback.lineNumber,
                linePreview: codeLines.first?.text ?? "",
                codeSnippet: snippet,
                selectedLineIDs: lineIDs,
                startUTF16Offset: startUTF16Offset,
                endUTF16Offset: endUTF16Offset
            )
        }

        let preview = codeLines.first(where: { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty })?.text
            ?? codeLines.first?.text
            ?? ""

        return DiffSelectionRangeAnchor(
            side: resolvedSide,
            startLine: startLine,
            endLine: endLine,
            linePreview: preview,
            codeSnippet: snippet,
            selectedLineIDs: lineIDs,
            startUTF16Offset: startUTF16Offset,
            endUTF16Offset: endUTF16Offset
        )
    }

    private static func singleLineTarget(
        _ line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> (side: DiffReviewComment.Side, lineNumber: Int)? {
        if let forcedSide {
            switch forcedSide {
            case .old:
                guard let n = line.oldLine else { return nil }
                return (.old, n)
            case .new:
                guard let n = line.newLine else { return nil }
                return (.new, n)
            case .context:
                guard let n = line.newLine ?? line.oldLine else { return nil }
                return (.context, n)
            }
        }
        switch line.kind {
        case .addition:
            guard let n = line.newLine else { return nil }
            return (.new, n)
        case .deletion:
            guard let n = line.oldLine else { return nil }
            return (.old, n)
        case .context:
            guard let n = line.newLine ?? line.oldLine else { return nil }
            return (.context, n)
        case .metadata, .hunk:
            return nil
        }
    }

    private static func formatSnippet(
        _ lines: [GitDiffLine],
        includeDiffMarkers: Bool,
        startUTF16Offset: Int?,
        endUTF16Offset: Int?
    ) -> String {
        lines.enumerated().map { idx, line in
            let text: String
            if idx == 0, let s = startUTF16Offset {
                let ns = line.text as NSString
                let clamped = min(max(0, s), ns.length)
                text = ns.substring(from: clamped)
            } else if idx == lines.count - 1, let e = endUTF16Offset {
                let ns = line.text as NSString
                let clamped = min(max(0, e), ns.length)
                text = ns.substring(to: clamped)
            } else {
                text = line.text
            }
            guard includeDiffMarkers else { return text }
            switch line.kind {
            case .addition: return "+\(text)"
            case .deletion: return "-\(text)"
            default: return " \(text)"
            }
        }.joined(separator: "\n")
    }
}

enum DiffCommentFormatter {
    /// Aligns unified diff lines into side-by-side rows. Contiguous deletions
    /// followed immediately by contiguous additions are paired onto shared rows.
    static func pairSplitRows(_ lines: [GitDiffLine]) -> [SplitDiffRow] {
        var rows: [SplitDiffRow] = []
        rows.reserveCapacity(lines.count)
        var index = 0
        var nextID = 0

        while index < lines.count {
            let line = lines[index]
            switch line.kind {
            case .metadata:
                rows.append(SplitDiffRow(id: nextID, kind: .metadata(line)))
                nextID += 1
                index += 1
            case .hunk:
                rows.append(SplitDiffRow(id: nextID, kind: .hunk(line)))
                nextID += 1
                index += 1
            case .context:
                rows.append(SplitDiffRow(id: nextID, kind: .pair(old: line, new: line)))
                nextID += 1
                index += 1
            case .deletion:
                var deletions: [GitDiffLine] = []
                while index < lines.count, lines[index].kind == .deletion {
                    deletions.append(lines[index])
                    index += 1
                }
                var additions: [GitDiffLine] = []
                while index < lines.count, lines[index].kind == .addition {
                    additions.append(lines[index])
                    index += 1
                }
                let count = max(deletions.count, additions.count)
                for offset in 0..<count {
                    let oldLine = offset < deletions.count ? deletions[offset] : nil
                    let newLine = offset < additions.count ? additions[offset] : nil
                    rows.append(SplitDiffRow(id: nextID, kind: .pair(old: oldLine, new: newLine)))
                    nextID += 1
                }
            case .addition:
                rows.append(SplitDiffRow(id: nextID, kind: .pair(old: nil, new: line)))
                nextID += 1
                index += 1
            }
        }

        return rows
    }

    /// Partitions comments belonging strictly to `(filePath, source)` into those
    /// whose `(side, lineNumber)` still exists in `diffLines` and those whose line
    /// disappeared. Comments for other files or diff sources are excluded from both.
    static func partition(
        comments: [DiffReviewComment],
        diffLines: [GitDiffLine],
        filePath: String,
        source: DiffSource
    ) -> (anchored: [DiffReviewComment], stale: [DiffReviewComment]) {
        var anchored: [DiffReviewComment] = []
        var stale: [DiffReviewComment] = []

        for comment in comments where comment.filePath == filePath && comment.source == source {
            if isAnchored(comment, in: diffLines) {
                anchored.append(comment)
            } else {
                stale.append(comment)
            }
        }
        return (anchored: anchored, stale: stale)
    }

    /// Formats review comments as structured Markdown suitable for inserting into the composer.
    static func format(_ comments: [DiffReviewComment]) -> String {
        guard !comments.isEmpty else { return "" }

        struct GroupKey: Hashable {
            let filePath: String
            let source: DiffSource
        }

        var orderedKeys: [GroupKey] = []
        var grouped: [GroupKey: [DiffReviewComment]] = [:]
        for comment in comments {
            let key = GroupKey(filePath: comment.filePath, source: comment.source)
            if grouped[key] == nil {
                orderedKeys.append(key)
            }
            grouped[key, default: []].append(comment)
        }

        var sections: [String] = ["Review comments:"]
        for key in orderedKeys {
            let groupComments = (grouped[key] ?? []).sorted {
                if $0.lineNumber != $1.lineNumber { return $0.lineNumber < $1.lineNumber }
                return $0.endLineNumber < $1.endLineNumber
            }
            var lines: [String] = ["### `\(key.filePath)` (\(key.source.promptLabel))"]
            for comment in groupComments {
                let hasMultilineSnippet = comment.codeSnippet?.contains("\n") == true
                if comment.isMultiLine || hasMultilineSnippet {
                    let lineSpec = comment.endLineNumber > comment.lineNumber
                        ? "Lines \(comment.lineNumber)–\(comment.endLineNumber)"
                        : "Line \(comment.lineNumber)"
                    var header = "- **\(lineSpec) (\(comment.side.rawValue))**"
                    if comment.codeSnippet == nil, !comment.linePreview.isEmpty {
                        header += ": \(inlineCode(comment.linePreview))"
                    }
                    lines.append(header)
                    if let snippet = comment.codeSnippet, !snippet.isEmpty {
                        let fence = fencedCodeDelimiter(for: snippet)
                        lines.append("  \(fence)")
                        for snippetLine in snippet.split(separator: "\n", omittingEmptySubsequences: false) {
                            lines.append("  \(snippetLine)")
                        }
                        lines.append("  \(fence)")
                    }
                } else {
                    var header = "- **Line \(comment.lineNumber) (\(comment.side.rawValue))**"
                    let inlineTarget = comment.codeSnippet ?? comment.linePreview
                    if !inlineTarget.isEmpty {
                        header += ": \(inlineCode(inlineTarget))"
                    }
                    lines.append(header)
                }
                let trimmedBody = comment.body.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmedBody.isEmpty {
                    for bodyLine in trimmedBody.split(separator: "\n", omittingEmptySubsequences: false) {
                        lines.append("  \(bodyLine)")
                    }
                }
            }
            sections.append(lines.joined(separator: "\n"))
        }
        return sections.joined(separator: "\n\n")
    }

    private static func isAnchored(_ comment: DiffReviewComment, in diffLines: [GitDiffLine]) -> Bool {
        let anchorLine = comment.endLineNumber
        return diffLines.contains { line in
            switch comment.side {
            case .old:
                return line.kind != .metadata && line.kind != .hunk && line.oldLine == anchorLine
            case .new:
                return line.kind != .metadata && line.kind != .hunk && line.newLine == anchorLine
            case .context:
                return line.kind == .context && (line.newLine ?? line.oldLine) == anchorLine
            }
        }
    }

    private static func fencedCodeDelimiter(for text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(3, longestRun + 1))
    }

    private static func inlineCode(_ text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        let fence = String(repeating: "`", count: max(1, longestRun + 1))
        let needsPadding = text.hasPrefix("`") || text.hasSuffix("`")
        if needsPadding {
            return "\(fence) \(text) \(fence)"
        }
        return "\(fence)\(text)\(fence)"
    }
}

/// Concatenates chronological `edit`/`write` patches for one file from transcript items.
enum SessionWriteDiffBuilder {
    private static let writeToolNames: Set<String> = [
        "write", "edit", "multiedit", "patch", "apply_patch"
    ]

    static func combinedDiff(for path: String, in items: [TranscriptItem]) -> String {
        let target = normalizePath(path)
        var sections: [String] = []
        var changeIndex = 0

        for item in items {
            guard item.kind == .toolCall,
                  item.toolStatus != .failure,
                  item.toolStatus != .cancelled,
                  let toolName = item.toolName?.lowercased(),
                  writeToolNames.contains(toolName),
                  let itemPath = item.toolFilePath,
                  normalizePath(itemPath) == target,
                  let patch = patchText(for: item),
                  !patch.isEmpty else {
                continue
            }

            changeIndex += 1
            let header = "diff --session #\(changeIndex) (\(toolName)) \(itemPath)"
            sections.append("\(header)\n\(patch)")
        }

        return sections.joined(separator: "\n\n")
    }

    private static func patchText(for item: TranscriptItem) -> String? {
        if let patch = item.toolDetails?.string("patch"), !patch.isEmpty {
            if patch.contains("\n@@ ") || patch.hasPrefix("@@ ") {
                let lines = patch.split(separator: "\n", omittingEmptySubsequences: false)
                let body = lines.drop { !$0.hasPrefix("@@") }
                let text = body.joined(separator: "\n").trimmingCharacters(in: .newlines)
                if !text.isEmpty { return text }
            } else {
                let trimmed = patch.trimmingCharacters(in: .newlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }

        let blocks = item.editBlocks
        guard !blocks.isEmpty else { return nil }
        let unified = formatUnified(blocks)
        guard !unified.isEmpty else { return nil }
        return unified
    }

    private static func formatUnified(_ blocks: [(old: String, new: String)]) -> String {
        var sections: [String] = []
        var oldCursor = 1
        var newCursor = 1
        for (index, block) in blocks.enumerated() {
            var blockLines: [String] = []
            append(block.old, marker: "-", to: &blockLines)
            append(block.new, marker: "+", to: &blockLines)
            guard !blockLines.isEmpty else { continue }
            let oldCount = blockLines.reduce(0) { $0 + ($1.hasPrefix("-") ? 1 : 0) }
            let newCount = blockLines.reduce(0) { $0 + ($1.hasPrefix("+") ? 1 : 0) }
            let oldStart = oldCount > 0 ? oldCursor : 0
            let newStart = newCount > 0 ? newCursor : 0
            let heading = blocks.count > 1 ? " edit \(index + 1)" : ""
            sections.append("@@ -\(oldStart),\(oldCount) +\(newStart),\(newCount) @@\(heading)")
            sections.append(contentsOf: blockLines)
            oldCursor += oldCount
            newCursor += newCount
        }
        return sections.joined(separator: "\n")
    }

    private static func append(_ text: String, marker: String, to lines: inout [String]) {
        guard !text.isEmpty else { return }
        var parts = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if parts.last == "" { parts.removeLast() }
        for part in parts { lines.append(marker + part) }
    }

    private static func normalizePath(_ path: String) -> String {
        var result = path
        while result.hasPrefix("./") {
            result.removeFirst(2)
        }
        while result.contains("//") {
            result = result.replacingOccurrences(of: "//", with: "/")
        }
        return result
    }
}
