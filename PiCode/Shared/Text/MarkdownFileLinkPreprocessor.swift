//
//  MarkdownFileLinkPreprocessor.swift
//  PiCode
//
//  Dependency-free Markdown preprocessor that rewrites bare file path references
//  (e.g. `Sources/Hit.swift:42`) into `picode://file?path=...&line=...` links
//  before handing the document to a Markdown renderer.
//
//  Respects CommonMark fenced code blocks (```` ``` ```` and `~~~`, including
//  unterminated streaming fences), inline code spans of any backtick length,
//  existing Markdown links/images, reference link definitions, and URI autolinks.
//

import Foundation

enum MarkdownFileLinkPreprocessor {
    private struct FenceState {
        let marker: UInt8
        let length: Int
        let blockquoteDepth: Int
    }

    /// Rewrites bare file references in Markdown prose into `picode://` links
    /// while leaving code fences (including unclosed streaming fences), inline
    /// code spans, existing links/images, and autolinks untouched.
    static func preprocess(_ markdown: String) -> String {
        guard !markdown.isEmpty else { return markdown }
        let utf8 = markdown.utf8
        guard utf8.contains(UInt8(ascii: "/")) || utf8.contains(UInt8(ascii: ".")) else {
            return markdown
        }

        var output = ""
        output.reserveCapacity(utf8.count + utf8.count / 16)

        var openFence: FenceState?
        var proseParagraphStart: String.Index?
        var lineStart = utf8.startIndex

        func flushProseParagraph(upTo end: String.Index) {
            guard let start = proseParagraphStart else { return }
            proseParagraphStart = nil
            if start < end {
                processProseParagraph(markdown[start..<end], into: &output)
            }
        }

        while lineStart < utf8.endIndex {
            let newlineIndex = utf8[lineStart...].firstIndex(of: UInt8(ascii: "\n"))
            let lineFullEnd = newlineIndex.map { utf8.index(after: $0) } ?? utf8.endIndex
            let lineContentEnd: String.Index
            if let newlineIndex {
                if newlineIndex > lineStart,
                   utf8[utf8.index(before: newlineIndex)] == UInt8(ascii: "\r") {
                    lineContentEnd = utf8.index(before: newlineIndex)
                } else {
                    lineContentEnd = newlineIndex
                }
            } else {
                lineContentEnd = utf8.endIndex
            }

            // Handle active fenced code block (including unterminated streaming fences).
            if let fence = openFence {
                let (quoteDepth, afterQuotes) = stripBlockquotePrefix(in: utf8, from: lineStart, end: lineContentEnd)
                if quoteDepth < fence.blockquoteDepth {
                    // Exited the blockquote containing this fence; close and re-evaluate this line as normal.
                    openFence = nil
                } else {
                    output.append(contentsOf: markdown[lineStart..<lineFullEnd])
                    if isClosingFence(in: utf8, from: afterQuotes, end: lineContentEnd, fence: fence) {
                        openFence = nil
                    }
                    lineStart = lineFullEnd
                    continue
                }
            }

            // Check for an opening fenced code block (``` or ~~~).
            if let newFence = parseOpeningFence(in: utf8, from: lineStart, end: lineContentEnd) {
                flushProseParagraph(upTo: lineStart)
                openFence = newFence
                output.append(contentsOf: markdown[lineStart..<lineFullEnd])
                lineStart = lineFullEnd
                continue
            }

            // Blank line ends any active prose paragraph so unclosed spans never leak across paragraphs.
            if isBlankLine(in: utf8, from: lineStart, end: lineContentEnd) {
                flushProseParagraph(upTo: lineStart)
                output.append(contentsOf: markdown[lineStart..<lineFullEnd])
                lineStart = lineFullEnd
                continue
            }

            // Reference link definition (`[id]: https://...`) is left verbatim.
            if isReferenceLinkDefinition(in: utf8, from: lineStart, end: lineContentEnd) {
                flushProseParagraph(upTo: lineStart)
                output.append(contentsOf: markdown[lineStart..<lineFullEnd])
                lineStart = lineFullEnd
                continue
            }

            if proseParagraphStart == nil {
                proseParagraphStart = lineStart
            }
            lineStart = lineFullEnd
        }

        flushProseParagraph(upTo: utf8.endIndex)
        return output
    }

    // MARK: - Block-level scanning

    private static func stripBlockquotePrefix(
        in utf8: String.UTF8View,
        from start: String.Index,
        end: String.Index
    ) -> (depth: Int, index: String.Index) {
        var index = start
        var depth = 0
        while index < end {
            var cursor = index
            var spaces = 0
            while cursor < end, spaces < 3, utf8[cursor] == UInt8(ascii: " ") {
                cursor = utf8.index(after: cursor)
                spaces += 1
            }
            guard cursor < end, utf8[cursor] == UInt8(ascii: ">") else {
                break
            }
            depth += 1
            index = utf8.index(after: cursor)
            if index < end, utf8[index] == UInt8(ascii: " ") || utf8[index] == UInt8(ascii: "\t") {
                index = utf8.index(after: index)
            }
        }
        return (depth, index)
    }

    private static func parseOpeningFence(
        in utf8: String.UTF8View,
        from start: String.Index,
        end: String.Index
    ) -> FenceState? {
        let (quoteDepth, afterQuotes) = stripBlockquotePrefix(in: utf8, from: start, end: end)
        var cursor = afterQuotes
        while cursor < end, utf8[cursor] == UInt8(ascii: " ") || utf8[cursor] == UInt8(ascii: "\t") {
            cursor = utf8.index(after: cursor)
        }
        guard cursor < end else { return nil }
        let marker = utf8[cursor]
        guard marker == UInt8(ascii: "`") || marker == UInt8(ascii: "~") else { return nil }

        var count = 0
        while cursor < end, utf8[cursor] == marker {
            count += 1
            cursor = utf8.index(after: cursor)
        }
        guard count >= 3 else { return nil }

        // CommonMark §4.5: backtick fence info strings cannot contain backticks.
        // This prevents inline spans like ```code``` on a single line from opening a fence.
        if marker == UInt8(ascii: "`") {
            var infoCursor = cursor
            while infoCursor < end {
                if utf8[infoCursor] == UInt8(ascii: "`") {
                    return nil
                }
                infoCursor = utf8.index(after: infoCursor)
            }
        }

        return FenceState(marker: marker, length: count, blockquoteDepth: quoteDepth)
    }

    private static func isClosingFence(
        in utf8: String.UTF8View,
        from start: String.Index,
        end: String.Index,
        fence: FenceState
    ) -> Bool {
        var cursor = start
        while cursor < end, utf8[cursor] == UInt8(ascii: " ") || utf8[cursor] == UInt8(ascii: "\t") {
            cursor = utf8.index(after: cursor)
        }
        var count = 0
        while cursor < end, utf8[cursor] == fence.marker {
            count += 1
            cursor = utf8.index(after: cursor)
        }
        guard count >= fence.length else { return false }
        while cursor < end {
            let byte = utf8[cursor]
            guard byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\t") else { return false }
            cursor = utf8.index(after: cursor)
        }
        return true
    }

    private static func isBlankLine(
        in utf8: String.UTF8View,
        from start: String.Index,
        end: String.Index
    ) -> Bool {
        let (_, afterQuotes) = stripBlockquotePrefix(in: utf8, from: start, end: end)
        var cursor = afterQuotes
        while cursor < end {
            let byte = utf8[cursor]
            if byte != UInt8(ascii: " ") && byte != UInt8(ascii: "\t") {
                return false
            }
            cursor = utf8.index(after: cursor)
        }
        return true
    }

    private static func isReferenceLinkDefinition(
        in utf8: String.UTF8View,
        from start: String.Index,
        end: String.Index
    ) -> Bool {
        var cursor = start
        var spaces = 0
        while cursor < end, spaces < 3, utf8[cursor] == UInt8(ascii: " ") {
            cursor = utf8.index(after: cursor)
            spaces += 1
        }
        guard cursor < end, utf8[cursor] == UInt8(ascii: "[") else { return false }
        cursor = utf8.index(after: cursor)
        let labelStart = cursor
        while cursor < end {
            let byte = utf8[cursor]
            if byte == UInt8(ascii: "\\") {
                cursor = utf8.index(after: cursor)
                if cursor < end { cursor = utf8.index(after: cursor) }
                continue
            }
            if byte == UInt8(ascii: "[") { return false }
            if byte == UInt8(ascii: "]") {
                guard cursor > labelStart else { return false }
                let next = utf8.index(after: cursor)
                guard next < end, utf8[next] == UInt8(ascii: ":") else { return false }
                let afterColon = utf8.index(after: next)
                return afterColon == end
                    || utf8[afterColon] == UInt8(ascii: " ")
                    || utf8[afterColon] == UInt8(ascii: "\t")
            }
            cursor = utf8.index(after: cursor)
        }
        return false
    }

    // MARK: - Inline prose scanning

    private static func processProseParagraph(_ paragraph: Substring, into output: inout String) {
        let utf8 = paragraph.utf8
        guard utf8.contains(UInt8(ascii: "/")) || utf8.contains(UInt8(ascii: ".")) else {
            output.append(contentsOf: paragraph)
            return
        }

        var index = utf8.startIndex
        var proseStart = index

        while index < utf8.endIndex {
            let byte = utf8[index]

            // Backslash escape: keep escaped ASCII punctuation literal so it won't open code/links.
            if byte == UInt8(ascii: "\\") {
                let next = utf8.index(after: index)
                if next < utf8.endIndex, isASCIIPunctuation(utf8[next]) {
                    index = utf8.index(after: next)
                } else {
                    index = next
                }
                continue
            }

            // Inline code span (any number of backticks).
            if byte == UInt8(ascii: "`") {
                let spanEnd = scanInlineCodeSpanEnd(in: utf8, from: index)
                appendLinkedProse(paragraph[proseStart..<index], into: &output)
                output.append(contentsOf: paragraph[index..<spanEnd])
                index = spanEnd
                proseStart = index
                continue
            }

            // Markdown link or image: `[label](dest)`, `![alt](dest)`, `[label][ref]`.
            if byte == UInt8(ascii: "[") || byte == UInt8(ascii: "!") {
                let bracketStart: String.Index?
                if byte == UInt8(ascii: "!") {
                    let next = utf8.index(after: index)
                    bracketStart = (next < utf8.endIndex && utf8[next] == UInt8(ascii: "[")) ? next : nil
                } else {
                    bracketStart = index
                }

                if let bracketStart,
                   let linkEnd = scanMarkdownLinkEnd(in: utf8, from: bracketStart) {
                    appendLinkedProse(paragraph[proseStart..<index], into: &output)
                    output.append(contentsOf: paragraph[index..<linkEnd])
                    index = linkEnd
                    proseStart = index
                    continue
                }
            }

            // URI autolink: `<https://...>` / `<picode://...>`.
            if byte == UInt8(ascii: "<"),
               let autolinkEnd = scanAutolinkEnd(in: utf8, from: index) {
                appendLinkedProse(paragraph[proseStart..<index], into: &output)
                output.append(contentsOf: paragraph[index..<autolinkEnd])
                index = autolinkEnd
                proseStart = index
                continue
            }

            index = utf8.index(after: index)
        }

        appendLinkedProse(paragraph[proseStart..<utf8.endIndex], into: &output)
    }

    /// Scans an inline code span starting at `start` (which points to `` ` ``).
    /// Matches CommonMark §6.1 exact-length backtick closing runs; if unclosed
    /// (for example while streaming), protects through the end of the current line.
    private static func scanInlineCodeSpanEnd(
        in utf8: Substring.UTF8View,
        from start: String.Index
    ) -> String.Index {
        var cursor = start
        var tickCount = 0
        while cursor < utf8.endIndex, utf8[cursor] == UInt8(ascii: "`") {
            tickCount += 1
            cursor = utf8.index(after: cursor)
        }

        var search = cursor
        while search < utf8.endIndex {
            if utf8[search] == UInt8(ascii: "`") {
                var closeCount = 0
                while search < utf8.endIndex, utf8[search] == UInt8(ascii: "`") {
                    closeCount += 1
                    search = utf8.index(after: search)
                }
                if closeCount == tickCount {
                    return search
                }
            } else {
                search = utf8.index(after: search)
            }
        }

        // Unclosed backtick run (e.g. mid-stream inline code): protect to end of current line.
        if let newline = utf8[cursor...].firstIndex(of: UInt8(ascii: "\n")) {
            return newline
        }
        return utf8.endIndex
    }

    /// Scans `[label](destination)` or `[label][ref]` starting at `bracketStart` (`[`).
    /// Returns the index immediately after the closing `)` or `]`, or `nil` if not a link.
    private static func scanMarkdownLinkEnd(
        in utf8: Substring.UTF8View,
        from bracketStart: String.Index
    ) -> String.Index? {
        var cursor = utf8.index(after: bracketStart)
        var bracketDepth = 1

        while cursor < utf8.endIndex, bracketDepth > 0 {
            let byte = utf8[cursor]
            if byte == UInt8(ascii: "\\") {
                cursor = utf8.index(after: cursor)
                if cursor < utf8.endIndex { cursor = utf8.index(after: cursor) }
                continue
            }
            if byte == UInt8(ascii: "`") {
                cursor = scanInlineCodeSpanEnd(in: utf8, from: cursor)
                continue
            }
            if byte == UInt8(ascii: "[") {
                bracketDepth += 1
            } else if byte == UInt8(ascii: "]") {
                bracketDepth -= 1
                if bracketDepth == 0 {
                    break
                }
            }
            cursor = utf8.index(after: cursor)
        }

        guard bracketDepth == 0, cursor < utf8.endIndex else { return nil }
        let afterCloseBracket = utf8.index(after: cursor)
        guard afterCloseBracket < utf8.endIndex else { return nil }

        let follower = utf8[afterCloseBracket]

        // Inline link/image destination: `(...)`
        if follower == UInt8(ascii: "(") {
            var dest = utf8.index(after: afterCloseBracket)
            var parenDepth = 1
            var inAngleBrackets = false

            while dest < utf8.endIndex, parenDepth > 0 {
                let byte = utf8[dest]
                if byte == UInt8(ascii: "\\") {
                    dest = utf8.index(after: dest)
                    if dest < utf8.endIndex { dest = utf8.index(after: dest) }
                    continue
                }
                if inAngleBrackets {
                    if byte == UInt8(ascii: ">") {
                        inAngleBrackets = false
                    } else if byte == UInt8(ascii: "\n") {
                        return nil
                    }
                    dest = utf8.index(after: dest)
                    continue
                }
                if byte == UInt8(ascii: "<") {
                    inAngleBrackets = true
                } else if byte == UInt8(ascii: "(") {
                    parenDepth += 1
                } else if byte == UInt8(ascii: ")") {
                    parenDepth -= 1
                    if parenDepth == 0 {
                        return utf8.index(after: dest)
                    }
                }
                dest = utf8.index(after: dest)
            }
            return nil
        }

        // Reference link: `[label][ref]` or `[label][]`
        if follower == UInt8(ascii: "[") {
            var ref = utf8.index(after: afterCloseBracket)
            while ref < utf8.endIndex {
                let byte = utf8[ref]
                if byte == UInt8(ascii: "\\") {
                    ref = utf8.index(after: ref)
                    if ref < utf8.endIndex { ref = utf8.index(after: ref) }
                    continue
                }
                if byte == UInt8(ascii: "[") { return nil }
                if byte == UInt8(ascii: "]") {
                    return utf8.index(after: ref)
                }
                ref = utf8.index(after: ref)
            }
            return nil
        }

        return nil
    }

    /// Scans a CommonMark URI autolink `<scheme:...>` starting at `<`.
    private static func scanAutolinkEnd(
        in utf8: Substring.UTF8View,
        from start: String.Index
    ) -> String.Index? {
        var cursor = utf8.index(after: start)
        guard cursor < utf8.endIndex, isASCIILetter(utf8[cursor]) else { return nil }
        var schemeLen = 1
        cursor = utf8.index(after: cursor)

        while cursor < utf8.endIndex, schemeLen < 32 {
            let byte = utf8[cursor]
            if byte == UInt8(ascii: ":") {
                break
            }
            guard isASCIILetter(byte) || isASCIIDigit(byte)
                    || byte == UInt8(ascii: "+") || byte == UInt8(ascii: ".") || byte == UInt8(ascii: "-") else {
                return nil
            }
            schemeLen += 1
            cursor = utf8.index(after: cursor)
        }

        guard schemeLen >= 2, cursor < utf8.endIndex, utf8[cursor] == UInt8(ascii: ":") else {
            return nil
        }
        cursor = utf8.index(after: cursor)

        while cursor < utf8.endIndex {
            let byte = utf8[cursor]
            if byte == UInt8(ascii: ">") {
                return utf8.index(after: cursor)
            }
            if byte <= 0x20 || byte == UInt8(ascii: "<") {
                return nil
            }
            cursor = utf8.index(after: cursor)
        }
        return nil
    }

    private static func appendLinkedProse(_ slice: Substring, into output: inout String) {
        guard !slice.isEmpty else { return }
        let utf8 = slice.utf8
        guard utf8.contains(UInt8(ascii: "/")) || utf8.contains(UInt8(ascii: ".")) else {
            output.append(contentsOf: slice)
            return
        }
        output.append(MarkdownInline.linkingFileReferencesInPlainProse(String(slice)))
    }

    private static func isASCIILetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
            || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z"))
    }

    private static func isASCIIDigit(_ byte: UInt8) -> Bool {
        byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9")
    }

    private static func isASCIIPunctuation(_ byte: UInt8) -> Bool {
        (byte >= 0x21 && byte <= 0x2F)
            || (byte >= 0x3A && byte <= 0x40)
            || (byte >= 0x5B && byte <= 0x60)
            || (byte >= 0x7B && byte <= 0x7E)
    }
}
