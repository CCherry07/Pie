//
//  MarkdownBlockSplitter.swift
//  PiCode
//
//  Splits Markdown into top-level structural blocks so streaming assistant
//  replies freeze every completed block (parsed & laid out once) and only
//  re-parse the single active tail block on each token delta.
//

import Foundation

struct MarkdownBlock: Identifiable, Equatable, Sendable {
    /// Stable zero-based block index within the message.
    var id: Int
    var text: String
}

struct MarkdownBlockSplit: Equatable, Sendable {
    var settled: [MarkdownBlock]
    var streamingTail: MarkdownBlock?
}

enum MarkdownBlockSplitter {
    /// Threshold above which even completed responses are chunked along top-level
    /// block boundaries so massive replies stay incremental in the WebView DOM.
    static let settledChunkThreshold = 2_400
    private static let targetSettledChunkSize = 1_600

    /// Cached link-preprocessed Markdown text for immutable blocks.
    private static let preprocessCache = RenderCache<String>(totalCostLimit: 2_000_000)

    static func cachedPreprocess(_ markdown: String) -> String {
        preprocessCache.value(forKey: markdown, cost: max(16, markdown.utf8.count)) {
            MarkdownFileLinkPreprocessor.preprocess(markdown)
        }
    }

    /// Partitions `markdown` into frozen `settled` blocks and an optional live
    /// `streamingTail` block.
    static func split(_ markdown: String, isStreaming: Bool) -> MarkdownBlockSplit {
        guard !markdown.isEmpty else {
            return MarkdownBlockSplit(settled: [], streamingTail: nil)
        }

        // Preserve full-document parsing when reference-style link definitions exist
        // (`[ref]: https://...`) so cross-block references stay intact.
        if containsLinkReferenceDefinition(markdown) {
            if isStreaming {
                return MarkdownBlockSplit(settled: [], streamingTail: MarkdownBlock(id: 0, text: markdown))
            }
            return MarkdownBlockSplit(settled: [MarkdownBlock(id: 0, text: markdown)], streamingTail: nil)
        }

        if !isStreaming && markdown.count <= settledChunkThreshold {
            return MarkdownBlockSplit(settled: [MarkdownBlock(id: 0, text: markdown)], streamingTail: nil)
        }

        let rawBlocks = topLevelBlocks(in: markdown)
        guard !rawBlocks.isEmpty else {
            return MarkdownBlockSplit(settled: [], streamingTail: nil)
        }

        if isStreaming {
            if rawBlocks.count == 1 {
                return MarkdownBlockSplit(
                    settled: [],
                    streamingTail: MarkdownBlock(id: 0, text: rawBlocks[0])
                )
            }
            let settled = rawBlocks.dropLast().enumerated().map {
                MarkdownBlock(id: $0.offset, text: $0.element)
            }
            let tail = MarkdownBlock(id: rawBlocks.count - 1, text: rawBlocks[rawBlocks.count - 1])
            return MarkdownBlockSplit(settled: settled, streamingTail: tail)
        }

        // Settled long document: coalesce adjacent small blocks into ~1.6KB chunks
        // along exact top-level block boundaries to keep SwiftUI view count tiny
        // while keeping each chunk cheap to lay out and cache.
        var chunks: [MarkdownBlock] = []
        var buffer = ""
        for block in rawBlocks {
            if !buffer.isEmpty && buffer.count + block.count + 2 > targetSettledChunkSize {
                chunks.append(MarkdownBlock(id: chunks.count, text: buffer))
                buffer = block
            } else {
                if !buffer.isEmpty { buffer.append("\n\n") }
                buffer.append(block)
            }
        }
        if !buffer.isEmpty {
            chunks.append(MarkdownBlock(id: chunks.count, text: buffer))
        }
        return MarkdownBlockSplit(settled: chunks, streamingTail: nil)
    }

    /// Splits Markdown into top-level blocks respecting fenced code blocks
    /// (`` ``` `` / `~~~`), ATX headings, thematic breaks, tables, blockquotes,
    /// and lists.
    static func topLevelBlocks(in markdown: String) -> [String] {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let lines = normalized.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard !lines.isEmpty else { return [] }

        var blocks: [String] = []
        var current: [String] = []
        var activeFence: (char: Character, length: Int)?

        func flushCurrent(preserveTrailingBlankLines: Bool = false) {
            while current.first?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                current.removeFirst()
            }
            if !preserveTrailingBlankLines {
                while current.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    current.removeLast()
                }
            }
            guard !current.isEmpty else { return }
            blocks.append(current.joined(separator: "\n"))
            current.removeAll(keepingCapacity: true)
        }

        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            // 1. Inside a fenced code block: consume verbatim until matching closing fence.
            if let fence = activeFence {
                current.append(line)
                if isClosingFence(trimmed, char: fence.char, minLength: fence.length) {
                    activeFence = nil
                    flushCurrent()
                }
                index += 1
                continue
            }

            // 2. Opening fenced code block (` ``` ` or `~~~`).
            if let opened = parseOpeningFence(trimmed) {
                // Keep code fences inside an indented list item attached to that list.
                let indent = leadingSpaceCount(line)
                if indent >= 2 && !current.isEmpty {
                    current.append(line)
                    activeFence = opened
                } else {
                    flushCurrent()
                    current.append(line)
                    activeFence = opened
                }
                index += 1
                continue
            }

            // 3. Blank line: ends the current block unless it bridges a loose list
            //    (where the next non-blank line is another list marker or indented body).
            if trimmed.isEmpty {
                if !current.isEmpty {
                    if isLooseListBridge(current: current, lines: lines, from: index + 1) {
                        current.append(line)
                    } else {
                        flushCurrent()
                    }
                }
                index += 1
                continue
            }

            // 4. Standalone ATX heading (`# Heading`) or thematic break (`---`, `***`).
            if isATXHeading(trimmed) || isThematicBreak(trimmed) {
                flushCurrent()
                current.append(line)
                flushCurrent()
                index += 1
                continue
            }

            current.append(line)
            index += 1
        }

        flushCurrent(preserveTrailingBlankLines: activeFence != nil)
        return blocks
    }

    // MARK: - Syntax Classifiers

    private static func parseOpeningFence(_ trimmed: String) -> (char: Character, length: Int)? {
        guard let first = trimmed.first, first == "`" || first == "~" else { return nil }
        var count = 0
        for ch in trimmed {
            if ch == first { count += 1 } else { break }
        }
        guard count >= 3 else { return nil }
        // CommonMark: backtick info strings cannot contain backticks.
        if first == "`" {
            let rest = trimmed.dropFirst(count)
            if rest.contains("`") { return nil }
        }
        return (first, count)
    }

    private static func isClosingFence(_ trimmed: String, char: Character, minLength: Int) -> Bool {
        guard !trimmed.isEmpty else { return false }
        var count = 0
        for ch in trimmed {
            if ch == char {
                count += 1
            } else {
                return false
            }
        }
        return count >= minLength
    }

    private static func isATXHeading(_ trimmed: String) -> Bool {
        guard trimmed.hasPrefix("#") else { return false }
        var hashes = 0
        var rest = Substring(trimmed)
        while rest.first == "#" {
            hashes += 1
            rest = rest.dropFirst()
        }
        return hashes >= 1 && hashes <= 6 && (rest.isEmpty || rest.first == " " || rest.first == "\t")
    }

    private static func isThematicBreak(_ trimmed: String) -> Bool {
        let stripped = trimmed.filter { !$0.isWhitespace }
        guard stripped.count >= 3, let first = stripped.first,
              first == "-" || first == "*" || first == "_" else {
            return false
        }
        return stripped.allSatisfy { $0 == first }
    }

    private static func isListItemLine(_ line: String) -> Bool {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("- ") || trimmed.hasPrefix("* ") || trimmed.hasPrefix("+ ") {
            return true
        }
        var digits = 0
        var cursor = trimmed.startIndex
        while cursor < trimmed.endIndex, trimmed[cursor].isNumber {
            digits += 1
            cursor = trimmed.index(after: cursor)
            if digits > 9 { return false }
        }
        guard digits > 0, cursor < trimmed.endIndex else { return false }
        let sep = trimmed[cursor]
        guard sep == "." || sep == ")" else { return false }
        let after = trimmed.index(after: cursor)
        return after < trimmed.endIndex && trimmed[after] == " "
    }

    private static func isLooseListBridge(current: [String], lines: [String], from nextStart: Int) -> Bool {
        guard let firstNonEmpty = current.first(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }),
              isListItemLine(firstNonEmpty) else {
            return false
        }
        var idx = nextStart
        while idx < lines.count {
            let trimmed = lines[idx].trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty {
                return isListItemLine(lines[idx]) || leadingSpaceCount(lines[idx]) >= 2
            }
            idx += 1
        }
        return false
    }

    private static func leadingSpaceCount(_ line: String) -> Int {
        var count = 0
        for ch in line {
            if ch == " " { count += 1 }
            else if ch == "\t" { count += 4 }
            else { break }
        }
        return count
    }

    private static func containsLinkReferenceDefinition(_ markdown: String) -> Bool {
        guard markdown.contains("]:") else { return false }
        for rawLine in markdown.split(separator: "\n", omittingEmptySubsequences: true) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("["), let close = trimmed.range(of: "]: ") {
                if close.lowerBound > trimmed.index(after: trimmed.startIndex) {
                    return true
                }
            }
        }
        return false
    }
}
