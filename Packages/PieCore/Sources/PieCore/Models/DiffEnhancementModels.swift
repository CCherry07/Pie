//
//  DiffEnhancementModels.swift
//  PiCode
//
//  Pure Foundation engines for native diff review:
//  1. Myers token-level intra-line word diff highlighting
//  2. Unified hunk header parsing and single-hunk `git apply` patch extraction
//  3. Expandable unchanged context line injection (above, between, below hunks)
//  4. Case-insensitive UTF-16 in-diff search matching
//
//  Zero SwiftUI/AppKit or third-party dependencies so standalone Foundation
//  smoke tests compile and verify every algorithm directly.
//

import Foundation

// MARK: - Intra-line Word Diff

/// UTF-16 range inside a diff line's `text` representing a changed word/token
/// or a search match.
public struct DiffUTF16Range: Equatable, Hashable, Sendable {
    public var location: Int
    public var length: Int

    public init(location: Int, length: Int) {
        self.location = location
        self.length = length
    }

    public var end: Int { location + length }
    public var nsRange: NSRange { NSRange(location: location, length: length) }
}

public enum DiffWordHighlighter {
    private struct Token: Equatable {
        public var text: String
        public var location: Int // UTF-16 offset
        public var length: Int   // UTF-16 length
    }

    /// Maximum line length (in UTF-16 units) for computing intra-line diffs.
    private static let maxLineLength = 2_000
    /// Maximum paired deletion/addition lines to word-diff per file so huge
    /// refactored files or lockfiles stay bounded in latency.
    public static let maxPairsPerFile = 500
    /// Maximum tokens per line before skipping Myers diff on minified lines.
    public static let maxTokensPerLine = 256

    /// Computes UTF-16 highlight ranges keyed by `GitDiffLine.id` for paired
    /// contiguous deletion/addition blocks.
    public static func highlights(for lines: [GitDiffLine]) -> [Int: [DiffUTF16Range]] {
        var result: [Int: [DiffUTF16Range]] = [:]
        var index = 0
        var processedPairs = 0

        while index < lines.count, processedPairs < maxPairsPerFile {
            guard lines[index].kind == .deletion else {
                index += 1
                continue
            }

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

            let remainingBudget = maxPairsPerFile - processedPairs
            let pairCount = min(min(deletions.count, additions.count), remainingBudget)
            for offset in 0..<pairCount {
                processedPairs += 1
                let oldLine = deletions[offset]
                let newLine = additions[offset]
                let pair = diffPair(old: oldLine.text, new: newLine.text)
                if !pair.oldRanges.isEmpty {
                    result[oldLine.id] = pair.oldRanges
                }
                if !pair.newRanges.isEmpty {
                    result[newLine.id] = pair.newRanges
                }
            }
        }

        return result
    }

    /// Computes changed UTF-16 ranges between two single lines using Swift's
    /// standard library Myers `CollectionDifference` over semantic tokens.
    public static func diffPair(old: String, new: String) -> (oldRanges: [DiffUTF16Range], newRanges: [DiffUTF16Range]) {
        guard old != new, !old.isEmpty, !new.isEmpty else { return ([], []) }
        let oldUTF16Count = old.utf16.count
        let newUTF16Count = new.utf16.count
        guard oldUTF16Count <= maxLineLength, newUTF16Count <= maxLineLength else { return ([], []) }

        let oldTokens = tokenize(old, maxTokens: maxTokensPerLine)
        let newTokens = tokenize(new, maxTokens: maxTokensPerLine)
        guard !oldTokens.isEmpty, !newTokens.isEmpty,
              oldTokens.count <= maxTokensPerLine, newTokens.count <= maxTokensPerLine else {
            return ([], [])
        }

        let oldTexts = oldTokens.map(\.text)
        let newTexts = newTokens.map(\.text)
        let diff = newTexts.difference(from: oldTexts)

        var removedIndices: Set<Int> = []
        var insertedIndices: Set<Int> = []
        for change in diff {
            switch change {
            case .remove(let offset, _, _):
                removedIndices.insert(offset)
            case .insert(let offset, _, _):
                insertedIndices.insert(offset)
            }
        }

        // Skip noisy highlighting when lines share too little non-whitespace text.
        var unchangedChars = 0
        for (idx, token) in oldTokens.enumerated() where !removedIndices.contains(idx) {
            if !isWhitespace(token.text) {
                unchangedChars += token.length
            }
        }
        let oldNonWS = oldTokens.reduce(0) { $0 + (isWhitespace($1.text) ? 0 : $1.length) }
        let newNonWS = newTokens.reduce(0) { $0 + (isWhitespace($1.text) ? 0 : $1.length) }
        let maxNonWS = max(oldNonWS, newNonWS)
        if maxNonWS > 0, Double(unchangedChars) / Double(maxNonWS) < 0.25 {
            return ([], [])
        }

        let oldRanges = mergeRanges(tokens: oldTokens, changedIndices: removedIndices)
        let newRanges = mergeRanges(tokens: newTokens, changedIndices: insertedIndices)
        return (oldRanges, newRanges)
    }

    private static func tokenize(_ text: String, maxTokens: Int) -> [Token] {
        var tokens: [Token] = []
        var current = ""
        var currentStart = 0
        var currentKind: UInt8 = 0 // 0=none, 1=word, 2=space
        var utf16Offset = 0

        func flush() {
            guard !current.isEmpty else { return }
            let len = current.utf16.count
            tokens.append(Token(text: current, location: currentStart, length: len))
            current = ""
            currentKind = 0
        }

        for scalar in text.unicodeScalars {
            let v = scalar.value
            let scalarLen = scalar.utf16.count
            let isWord: Bool
            if v < 0x80 {
                isWord = (v >= 0x30 && v <= 0x39)
                    || (v >= 0x41 && v <= 0x5A)
                    || (v >= 0x61 && v <= 0x7A)
                    || v == 0x5F
            } else {
                isWord = CharacterSet.alphanumerics.contains(scalar)
            }
            let isSpace = v == 0x20 || v == 0x09

            if isWord {
                if currentKind != 1 {
                    flush()
                    if tokens.count > maxTokens { return tokens }
                    currentStart = utf16Offset
                    currentKind = 1
                }
                current.unicodeScalars.append(scalar)
            } else if isSpace {
                if currentKind != 2 {
                    flush()
                    if tokens.count > maxTokens { return tokens }
                    currentStart = utf16Offset
                    currentKind = 2
                }
                current.unicodeScalars.append(scalar)
            } else {
                flush()
                tokens.append(Token(text: String(scalar), location: utf16Offset, length: scalarLen))
                if tokens.count > maxTokens { return tokens }
            }
            utf16Offset += scalarLen
        }
        flush()
        return tokens
    }

    private static func mergeRanges(tokens: [Token], changedIndices: Set<Int>) -> [DiffUTF16Range] {
        var raw: [DiffUTF16Range] = []
        for (idx, token) in tokens.enumerated() where changedIndices.contains(idx) {
            raw.append(DiffUTF16Range(location: token.location, length: token.length))
        }
        guard !raw.isEmpty else { return [] }

        var merged: [DiffUTF16Range] = [raw[0]]
        for next in raw.dropFirst() {
            let lastIndex = merged.count - 1
            if next.location <= merged[lastIndex].end {
                let newEnd = max(merged[lastIndex].end, next.end)
                merged[lastIndex] = DiffUTF16Range(
                    location: merged[lastIndex].location,
                    length: newEnd - merged[lastIndex].location
                )
            } else {
                merged.append(next)
            }
        }
        return merged
    }

    private static func isWhitespace(_ text: String) -> Bool {
        text.allSatisfy { $0 == " " || $0 == "\t" }
    }
}

// MARK: - Hunk Parsing & Single-Hunk Patch Synthesis

public struct DiffHunkHeader: Equatable, Hashable, Sendable {
    public var oldStart: Int
    public var oldCount: Int
    public var newStart: Int
    public var newCount: Int
    public var sectionHeading: String?

    public init(
        oldStart: Int,
        oldCount: Int,
        newStart: Int,
        newCount: Int,
        sectionHeading: String? = nil
    ) {
        self.oldStart = oldStart
        self.oldCount = oldCount
        self.newStart = newStart
        self.newCount = newCount
        self.sectionHeading = sectionHeading
    }

    public var oldEnd: Int {
        oldCount == 0 ? oldStart : (oldStart + oldCount - 1)
    }

    public var newEnd: Int {
        newCount == 0 ? newStart : (newStart + newCount - 1)
    }

    /// Parses a unified diff hunk header such as:
    /// `@@ -42,7 +45,9 @@ func loadDiff() async`
    public static func parse(_ rawLine: String) -> DiffHunkHeader? {
        guard rawLine.hasPrefix("@@") else { return nil }
        let afterOpen = rawLine.dropFirst(2)
        guard let closeRange = afterOpen.range(of: "@@") else { return nil }

        let rangeSegment = afterOpen[..<closeRange.lowerBound].trimmingCharacters(in: .whitespaces)
        let trailing = afterOpen[closeRange.upperBound...].trimmingCharacters(in: .whitespaces)
        let heading = trailing.isEmpty ? nil : trailing

        var oldSpec: (Int, Int)?
        var newSpec: (Int, Int)?
        for token in rangeSegment.split(separator: " ") {
            if token.hasPrefix("-") {
                oldSpec = parseRange(String(token.dropFirst()))
            } else if token.hasPrefix("+") {
                newSpec = parseRange(String(token.dropFirst()))
            }
        }
        guard let oldSpec, let newSpec else { return nil }
        return DiffHunkHeader(
            oldStart: oldSpec.0,
            oldCount: oldSpec.1,
            newStart: newSpec.0,
            newCount: newSpec.1,
            sectionHeading: heading
        )
    }

    private static func parseRange(_ spec: String) -> (Int, Int)? {
        let parts = spec.split(separator: ",", maxSplits: 1)
        guard let start = Int(parts[0]) else { return nil }
        let count = parts.count > 1 ? (Int(parts[1]) ?? 1) : 1
        return (start, max(0, count))
    }
}

public struct DiffHunk: Identifiable, Equatable, Sendable {
    /// Matches `GitDiffLine.id` of the `.hunk` line in the parsed diff.
    public var id: Int
    public var index: Int
    public var header: DiffHunkHeader
    public var additions: Int
    public var deletions: Int
    /// Standalone unified patch for this single hunk, ready to feed into
    /// `git apply --cached` / `git apply -R` when `canApply` is true.
    public var patchText: String?

    public init(
        id: Int,
        index: Int,
        header: DiffHunkHeader,
        additions: Int,
        deletions: Int,
        patchText: String? = nil
    ) {
        self.id = id
        self.index = index
        self.header = header
        self.additions = additions
        self.deletions = deletions
        self.patchText = patchText
    }

    public var canApply: Bool { patchText != nil }
}

public enum DiffHunkExtractor {
    /// Extracts hunk descriptors and standalone single-hunk patches from raw
    /// `git diff` output. Line indices align 1-to-1 with `parseDiff(diff)`.
    public static func extractHunks(from rawDiff: String) -> [DiffHunk] {
        guard !rawDiff.isEmpty else { return [] }
        let rawLines = rawDiff.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)

        var fileHeader: [String] = []
        var sawMinusHeader = false
        var sawPlusHeader = false
        var isNewOrDeletedFile = false
        var hunks: [DiffHunk] = []
        var hunkStartIndices: [Int] = []

        for (index, line) in rawLines.enumerated() {
            if line.hasPrefix("@@") {
                hunkStartIndices.append(index)
                continue
            }
            if hunkStartIndices.isEmpty {
                if line.hasPrefix("diff --git ") || line.hasPrefix("index ")
                    || line.hasPrefix("old mode ") || line.hasPrefix("new mode ")
                    || line.hasPrefix("new file mode ") || line.hasPrefix("deleted file mode ")
                    || line.hasPrefix("rename from ") || line.hasPrefix("rename to ")
                    || line.hasPrefix("--- ") || line.hasPrefix("+++ ") {
                    fileHeader.append(line)
                    if line.hasPrefix("--- ") { sawMinusHeader = true }
                    if line.hasPrefix("+++ ") { sawPlusHeader = true }
                    if line.hasPrefix("new file mode ") || line.hasPrefix("deleted file mode ") {
                        isNewOrDeletedFile = true
                    }
                }
            }
        }

        let hasValidGitHeader = sawMinusHeader && sawPlusHeader && !fileHeader.isEmpty

        for (hunkOrder, startIdx) in hunkStartIndices.enumerated() {
            let endIdx = (hunkOrder + 1 < hunkStartIndices.count)
                ? hunkStartIndices[hunkOrder + 1]
                : rawLines.count

            guard let header = DiffHunkHeader.parse(rawLines[startIdx]) else { continue }

            var bodyLines: [String] = [rawLines[startIdx]]
            var additions = 0
            var deletions = 0

            for idx in (startIdx + 1)..<endIdx {
                let line = rawLines[idx]
                // Stop if a second file section starts inside a combined diff.
                if line.hasPrefix("diff --git ") || line.hasPrefix("diff --session ") {
                    break
                }
                // Trailing blank line created by final newline of diff output
                if idx == endIdx - 1, line.isEmpty {
                    continue
                }
                if line.hasPrefix("+") {
                    additions += 1
                    bodyLines.append(line)
                } else if line.hasPrefix("-") {
                    deletions += 1
                    bodyLines.append(line)
                } else if line.hasPrefix(" ") || line.hasPrefix("\\ ") {
                    bodyLines.append(line)
                } else if line.isEmpty {
                    // Preserve blank context line when git omits leading space
                    bodyLines.append(" ")
                }
            }

            // Single-hunk apply is safe on standard modified files (or single-hunk new/deleted files)
            let canSynthesizePatch = hasValidGitHeader && (!isNewOrDeletedFile || hunkStartIndices.count == 1)
            let patchText: String? = canSynthesizePatch
                ? (fileHeader + bodyLines).joined(separator: "\n") + "\n"
                : nil

            hunks.append(DiffHunk(
                id: startIdx,
                index: hunkOrder,
                header: header,
                additions: additions,
                deletions: deletions,
                patchText: patchText
            ))
        }

        return hunks
    }

    /// Returns true for redundant git diff header boilerplate that is already
    /// surfaced in the DiffReviewView header bar (file icon, path, diff stats).
    public static func isBoilerplateMetadata(_ line: GitDiffLine) -> Bool {
        guard line.kind == .metadata else { return false }
        let text = line.text
        return text.hasPrefix("diff --git ")
            || text.hasPrefix("index ")
            || text.hasPrefix("--- ")
            || text.hasPrefix("+++ ")
            || text.hasPrefix("new file mode ")
            || text.hasPrefix("deleted file mode ")
            || text.hasPrefix("old mode ")
            || text.hasPrefix("new mode ")
            || text.isEmpty
    }
}

// MARK: - Expandable Context Gaps

/// Represents a hidden range of unchanged lines between two hunks (or at file
/// boundaries) that can be expanded on demand using the full file content.
public struct DiffContextGap: Identifiable, Equatable, Sendable {
    public enum Position: Equatable, Hashable, Sendable {
        /// Before the first hunk (starts at line 1).
        case leading(beforeHunkID: Int)
        /// Between two hunks.
        case between(afterHunkID: Int, beforeHunkID: Int)
        /// After the final hunk through EOF.
        case trailing(afterHunkID: Int)
    }

    public var id: String {
        switch position {
        case .leading(let id): return "gap-leading-\(id)"
        case .between(let a, let b): return "gap-between-\(a)-\(b)"
        case .trailing(let id): return "gap-trailing-\(id)"
        }
    }

    public var position: Position
    /// 1-based inclusive range in the new file.
    public var newStartLine: Int
    public var newEndLine: Int
    /// Offset `oldLine = newLine + oldLineDelta` for lines inside this gap.
    public var oldLineDelta: Int

    public init(
        position: Position,
        newStartLine: Int,
        newEndLine: Int,
        oldLineDelta: Int
    ) {
        self.position = position
        self.newStartLine = newStartLine
        self.newEndLine = newEndLine
        self.oldLineDelta = oldLineDelta
    }

    public var hiddenCount: Int {
        max(0, newEndLine - newStartLine + 1)
    }
}

public struct DiffExpandedRanges: Equatable, Sendable {
    /// Keyed by `DiffContextGap.id`: how many lines have been expanded from the
    /// top (`fromTop`) and bottom (`fromBottom`) of that gap.
    public var expansions: [String: (fromTop: Int, fromBottom: Int)] = [:]

    public init(expansions: [String: (fromTop: Int, fromBottom: Int)] = [:]) {
        self.expansions = expansions
    }

    public static func == (lhs: DiffExpandedRanges, rhs: DiffExpandedRanges) -> Bool {
        guard lhs.expansions.count == rhs.expansions.count else { return false }
        for (key, value) in lhs.expansions {
            guard let other = rhs.expansions[key],
                  other.fromTop == value.fromTop,
                  other.fromBottom == value.fromBottom else {
                return false
            }
        }
        return true
    }

    public mutating func expandDown(gapID: String, by count: Int) {
        var entry = expansions[gapID] ?? (0, 0)
        entry.fromTop += count
        expansions[gapID] = entry
    }

    public mutating func expandUp(gapID: String, by count: Int) {
        var entry = expansions[gapID] ?? (0, 0)
        entry.fromBottom += count
        expansions[gapID] = entry
    }

    public mutating func expandAll(gap: DiffContextGap) {
        expansions[gap.id] = (gap.hiddenCount, 0)
    }
}

/// Unified render item after filtering boilerplate and injecting expandable
/// context gaps and user-expanded unchanged lines.
public enum DiffDisplayItem: Identifiable, Equatable, Sendable {
    case line(GitDiffLine)
    case expandGap(DiffContextGap)

    public var id: String {
        switch self {
        case .line(let line): return "line-\(line.id)"
        case .expandGap(let gap): return gap.id
        }
    }
}

public enum DiffContextExpander {
    /// Builds display items combining parsed diff lines (minus noisy headers)
    /// with expandable context gaps and any lines already expanded by the user.
    public static func buildDisplayItems(
        lines: [GitDiffLine],
        hunks: [DiffHunk],
        fileLines: [String]?,
        expanded: DiffExpandedRanges,
        showRawHeaders: Bool = false
    ) -> [DiffDisplayItem] {
        let filteredLines = showRawHeaders
            ? lines
            : lines.filter { !DiffHunkExtractor.isBoilerplateMetadata($0) }

        guard let fileLines, !fileLines.isEmpty, !hunks.isEmpty else {
            return filteredLines.map(DiffDisplayItem.line)
        }

        let hunkByID = Dictionary(uniqueKeysWithValues: hunks.map { ($0.id, $0) })
        var items: [DiffDisplayItem] = []
        items.reserveCapacity(filteredLines.count + hunks.count * 2)

        var previousHunk: DiffHunk?

        for line in filteredLines {
            if line.kind == .hunk, let hunk = hunkByID[line.id] {
                if let prev = previousHunk {
                    let gapStart = prev.header.newEnd + 1
                    let gapEnd = hunk.header.newStart - 1
                    if gapStart <= gapEnd, gapEnd <= fileLines.count {
                        let gap = DiffContextGap(
                            position: .between(afterHunkID: prev.id, beforeHunkID: hunk.id),
                            newStartLine: gapStart,
                            newEndLine: gapEnd,
                            oldLineDelta: hunk.header.oldStart - hunk.header.newStart
                        )
                        appendGap(gap, fileLines: fileLines, expanded: expanded, to: &items)
                    }
                } else if hunk.header.newStart > 1, hunk.header.oldStart > 0 {
                    let gapEnd = min(hunk.header.newStart - 1, fileLines.count)
                    if gapEnd >= 1 {
                        let gap = DiffContextGap(
                            position: .leading(beforeHunkID: hunk.id),
                            newStartLine: 1,
                            newEndLine: gapEnd,
                            oldLineDelta: hunk.header.oldStart - hunk.header.newStart
                        )
                        appendGap(gap, fileLines: fileLines, expanded: expanded, to: &items)
                    }
                }
                previousHunk = hunk
            }

            items.append(.line(line))
        }

        // Trailing gap after the last hunk through EOF
        if let last = previousHunk, last.header.newCount > 0 {
            let gapStart = last.header.newEnd + 1
            let gapEnd = fileLines.count
            if gapStart <= gapEnd {
                let delta = (last.header.oldEnd + 1) - gapStart
                let gap = DiffContextGap(
                    position: .trailing(afterHunkID: last.id),
                    newStartLine: gapStart,
                    newEndLine: gapEnd,
                    oldLineDelta: delta
                )
                appendGap(gap, fileLines: fileLines, expanded: expanded, to: &items)
            }
        }

        return items
    }

    private static func appendGap(
        _ gap: DiffContextGap,
        fileLines: [String],
        expanded: DiffExpandedRanges,
        to items: inout [DiffDisplayItem]
    ) {
        let state = expanded.expansions[gap.id] ?? (0, 0)
        let total = gap.hiddenCount
        let topCount = min(state.fromTop, total)
        let remainingAfterTop = total - topCount
        let bottomCount = min(state.fromBottom, remainingAfterTop)

        if topCount > 0 {
            for newLine in gap.newStartLine..<(gap.newStartLine + topCount) {
                items.append(.line(expandedLine(newLine: newLine, oldLineDelta: gap.oldLineDelta, fileLines: fileLines)))
            }
        }

        let remainingStart = gap.newStartLine + topCount
        let remainingEnd = gap.newEndLine - bottomCount
        if remainingStart <= remainingEnd {
            let remainingGap = DiffContextGap(
                position: gap.position,
                newStartLine: remainingStart,
                newEndLine: remainingEnd,
                oldLineDelta: gap.oldLineDelta
            )
            items.append(.expandGap(remainingGap))
        }

        if bottomCount > 0 {
            for newLine in (gap.newEndLine - bottomCount + 1)...gap.newEndLine {
                items.append(.line(expandedLine(newLine: newLine, oldLineDelta: gap.oldLineDelta, fileLines: fileLines)))
            }
        }
    }

    private static func expandedLine(
        newLine: Int,
        oldLineDelta: Int,
        fileLines: [String]
    ) -> GitDiffLine {
        let text = (newLine >= 1 && newLine <= fileLines.count) ? fileLines[newLine - 1] : ""
        let oldLine = max(1, newLine + oldLineDelta)
        // Negative IDs guarantee zero collision with parsed diff line IDs (0...).
        return GitDiffLine(
            id: -100_000 - newLine,
            kind: .context,
            text: text,
            oldLine: oldLine,
            newLine: newLine
        )
    }
}

// MARK: - Split Rows with Expandable Gaps

public struct EnhancedSplitDiffRow: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case metadata(GitDiffLine)
        case hunk(GitDiffLine)
        case expandGap(DiffContextGap)
        case pair(old: GitDiffLine?, new: GitDiffLine?)
    }

    public var id: String
    public var kind: Kind

    public init(id: String, kind: Kind) {
        self.id = id
        self.kind = kind
    }

    public static func build(from items: [DiffDisplayItem]) -> [EnhancedSplitDiffRow] {
        var rows: [EnhancedSplitDiffRow] = []
        rows.reserveCapacity(items.count)
        var index = 0
        var pairSequence = 0

        while index < items.count {
            switch items[index] {
            case .expandGap(let gap):
                rows.append(EnhancedSplitDiffRow(id: gap.id, kind: .expandGap(gap)))
                index += 1
            case .line(let line):
                switch line.kind {
                case .metadata:
                    rows.append(EnhancedSplitDiffRow(id: "meta-\(line.id)", kind: .metadata(line)))
                    index += 1
                case .hunk:
                    rows.append(EnhancedSplitDiffRow(id: "hunk-\(line.id)", kind: .hunk(line)))
                    index += 1
                case .context:
                    rows.append(EnhancedSplitDiffRow(id: "ctx-\(line.id)", kind: .pair(old: line, new: line)))
                    index += 1
                case .deletion:
                    var deletions: [GitDiffLine] = []
                    while index < items.count, case .line(let next) = items[index], next.kind == .deletion {
                        deletions.append(next)
                        index += 1
                    }
                    var additions: [GitDiffLine] = []
                    while index < items.count, case .line(let next) = items[index], next.kind == .addition {
                        additions.append(next)
                        index += 1
                    }
                    let count = max(deletions.count, additions.count)
                    for offset in 0..<count {
                        let oldLine = offset < deletions.count ? deletions[offset] : nil
                        let newLine = offset < additions.count ? additions[offset] : nil
                        rows.append(EnhancedSplitDiffRow(
                            id: "pair-\(pairSequence)-\(oldLine?.id ?? -1)-\(newLine?.id ?? -1)",
                            kind: .pair(old: oldLine, new: newLine)
                        ))
                        pairSequence += 1
                    }
                case .addition:
                    rows.append(EnhancedSplitDiffRow(
                        id: "pair-\(pairSequence)--\(line.id)",
                        kind: .pair(old: nil, new: line)
                    ))
                    pairSequence += 1
                    index += 1
                }
            }
        }
        return rows
    }
}

// MARK: - In-Diff Search

public struct DiffSearchMatch: Equatable, Hashable, Sendable {
    public var lineID: Int
    public var range: DiffUTF16Range

    public init(lineID: Int, range: DiffUTF16Range) {
        self.lineID = lineID
        self.range = range
    }
}

public enum DiffSearchMatcher {
    public static func matches(query: String, in items: [DiffDisplayItem]) -> [DiffSearchMatch] {
        let needle = query.trimmingCharacters(in: .newlines)
        guard !needle.isEmpty else { return [] }

        var results: [DiffSearchMatch] = []
        for item in items {
            guard case .line(let line) = item,
                  line.kind != .metadata,
                  line.kind != .hunk,
                  !line.text.isEmpty else {
                continue
            }
            let ns = line.text as NSString
            var searchStart = 0
            while searchStart < ns.length {
                let found = ns.range(
                    of: needle,
                    options: [.caseInsensitive],
                    range: NSRange(location: searchStart, length: ns.length - searchStart)
                )
                guard found.location != NSNotFound, found.length > 0 else { break }
                results.append(DiffSearchMatch(
                    lineID: line.id,
                    range: DiffUTF16Range(location: found.location, length: found.length)
                ))
                searchStart = found.location + found.length
            }
        }
        return results
    }
}
