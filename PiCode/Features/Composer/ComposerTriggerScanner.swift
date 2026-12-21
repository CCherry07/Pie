//
//  ComposerTriggerScanner.swift
//  PiCode
//
//  Pure UTF-16 trigger detection and syntax token scanning for the composer.
//
//  Operates purely on Foundation strings and UTF-16 code units so offsets match
//  AppKit / TextKit 2 NSRange values exactly (including CJK and emoji) and can
//  be unit-tested without spinning up a window or STTextView.
//

import Foundation

struct ComposerTokenMatch: Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case command
        case fileMention
        case gitHubReference
    }

    let kind: Kind
    let utf16Range: NSRange
}

enum ComposerActiveTrigger: Equatable, Sendable {
    case command(query: String, replaceRange: NSRange)
    case file(query: String, replaceRange: NSRange)
    case gitHubReference(query: String, replaceRange: NSRange)
}

enum ComposerTriggerScanner {
    private static let slash = UTF16.CodeUnit(UInt8(ascii: "/"))
    private static let atSign = UTF16.CodeUnit(UInt8(ascii: "@"))
    private static let hashSign = UTF16.CodeUnit(UInt8(ascii: "#"))

    /// Detects the active autocomplete trigger immediately before `caretUTF16Offset`.
    ///
    /// - Leading `/` on the first line with no whitespace/newline before the caret
    ///   produces `.command(query:replaceRange:)` covering `0..<caretUTF16Offset`.
    /// - Otherwise, scanning backwards to the nearest whitespace/newline/start-of-text,
    ///   a token beginning with `@` produces `.file(query:replaceRange:)` covering
    ///   `atUTF16Offset..<caretUTF16Offset` so earlier `@path` tokens on previous lines
    ///   never interfere with the current trigger.
    static func activeTrigger(in text: String, caretUTF16Offset: Int) -> ComposerActiveTrigger? {
        let ns = text as NSString
        let length = ns.length
        let caret = max(0, min(caretUTF16Offset, length))
        guard caret > 0 else { return nil }

        // Scan backwards from the caret to the nearest whitespace/start-of-text in O(tokenLength).
        var tokenStart = caret
        while tokenStart > 0 && !isWhitespaceOrNewline(ns.character(at: tokenStart - 1)) {
            tokenStart -= 1
        }

        if tokenStart == 0 && ns.character(at: 0) == slash {
            let query = caret > 1 ? ns.substring(with: NSRange(location: 1, length: caret - 1)) : ""
            return .command(query: query, replaceRange: NSRange(location: 0, length: caret))
        }

        guard tokenStart < caret else { return nil }
        let lead = ns.character(at: tokenStart)
        if lead == atSign {
            let queryLength = caret - tokenStart - 1
            let query = queryLength > 0 ? ns.substring(with: NSRange(location: tokenStart + 1, length: queryLength)) : ""
            return .file(query: query, replaceRange: NSRange(location: tokenStart, length: caret - tokenStart))
        }
        if lead == hashSign {
            // Avoid triggering on Markdown heading hashes (`##` or `# ` at start of line).
            let queryLength = caret - tokenStart - 1
            let query = queryLength > 0 ? ns.substring(with: NSRange(location: tokenStart + 1, length: queryLength)) : ""
            if query.hasPrefix("#") { return nil }
            return .gitHubReference(query: query, replaceRange: NSRange(location: tokenStart, length: caret - tokenStart))
        }
        return nil
    }

    /// Scans `text` for non-empty leading `/command`, whitespace/start-delimited
    /// `@path`, and numeric `#123` PR/Issue reference tokens.
    static func highlightTokens(in text: String) -> [ComposerTokenMatch] {
        guard !text.isEmpty else { return [] }
        // Fast bail-out: if text has none of `/`, `@`, or `#`, there can be zero tokens.
        let utf8 = text.utf8
        if utf8.first != UInt8(ascii: "/")
            && !utf8.contains(UInt8(ascii: "@"))
            && !utf8.contains(UInt8(ascii: "#")) {
            return []
        }

        let ns = text as NSString
        let length = ns.length
        var matches: [ComposerTokenMatch] = []
        var index = 0

        while index < length {
            while index < length && isWhitespaceOrNewline(ns.character(at: index)) {
                index += 1
            }
            guard index < length else { break }

            let start = index
            while index < length && !isWhitespaceOrNewline(ns.character(at: index)) {
                index += 1
            }

            let tokenLength = index - start
            guard tokenLength > 1 else { continue }

            let first = ns.character(at: start)
            if start == 0 && first == slash {
                matches.append(ComposerTokenMatch(kind: .command, utf16Range: NSRange(location: start, length: tokenLength)))
            } else if first == atSign {
                matches.append(ComposerTokenMatch(kind: .fileMention, utf16Range: NSRange(location: start, length: tokenLength)))
            } else if first == hashSign {
                // Only highlight `#<digits>` (e.g. `#42`) so Markdown headings (`##`) stay plain.
                var allDigits = true
                for pos in (start + 1)..<index {
                    let ch = ns.character(at: pos)
                    if ch < UInt16(UInt8(ascii: "0")) || ch > UInt16(UInt8(ascii: "9")) {
                        allDigits = false
                        break
                    }
                }
                if allDigits {
                    matches.append(ComposerTokenMatch(kind: .gitHubReference, utf16Range: NSRange(location: start, length: tokenLength)))
                }
            }
        }

        return matches
    }

    @inline(__always)
    private static func isWhitespaceOrNewline(_ unit: UTF16.CodeUnit) -> Bool {
        if unit < 0x80 {
            return unit == 0x20 || unit == 0x09 || unit == 0x0A || unit == 0x0D || unit == 0x0B || unit == 0x0C
        }
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
