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

/// Draft line-level review comment attached to a specific file, diff source, side, and line.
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
    let linePreview: String
    var body: String

    init(
        id: UUID = UUID(),
        filePath: String,
        source: DiffSource,
        side: Side,
        lineNumber: Int,
        linePreview: String,
        body: String
    ) {
        self.id = id
        self.filePath = filePath
        self.source = source
        self.side = side
        self.lineNumber = lineNumber
        let collapsed = linePreview.oneLinePreview(limit: 120)
        if collapsed.count > 120 {
            self.linePreview = String(collapsed.prefix(119)) + "…"
        } else {
            self.linePreview = collapsed
        }
        self.body = body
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
            let groupComments = (grouped[key] ?? []).sorted { $0.lineNumber < $1.lineNumber }
            var lines: [String] = ["### `\(key.filePath)` (\(key.source.promptLabel))"]
            for comment in groupComments {
                var header = "- **Line \(comment.lineNumber) (\(comment.side.rawValue))**"
                if !comment.linePreview.isEmpty {
                    header += ": \(inlineCode(comment.linePreview))"
                }
                lines.append(header)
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
        diffLines.contains { line in
            switch comment.side {
            case .old:
                return line.kind != .metadata && line.kind != .hunk && line.oldLine == comment.lineNumber
            case .new:
                return line.kind != .metadata && line.kind != .hunk && line.newLine == comment.lineNumber
            case .context:
                return line.kind == .context && (line.newLine == comment.lineNumber || line.oldLine == comment.lineNumber)
            }
        }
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
        if blocks.count == 1, blocks[0].old.isEmpty {
            let count = unified.split(separator: "\n", omittingEmptySubsequences: false).count
            return "@@ -0,0 +1,\(count) @@\n" + unified
        }
        return unified
    }

    private static func formatUnified(_ blocks: [(old: String, new: String)]) -> String {
        var lines: [String] = []
        for (index, block) in blocks.enumerated() {
            if blocks.count > 1 { lines.append("@@ edit \(index + 1)") }
            append(block.old, marker: "-", to: &lines)
            append(block.new, marker: "+", to: &lines)
        }
        return lines.joined(separator: "\n")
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
