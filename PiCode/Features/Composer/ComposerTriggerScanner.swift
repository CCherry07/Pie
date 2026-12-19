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
    }

    let kind: Kind
    let utf16Range: NSRange
}

enum ComposerActiveTrigger: Equatable, Sendable {
    case command(query: String, replaceRange: NSRange)
    case file(query: String, replaceRange: NSRange)
}

enum ComposerTriggerScanner {
    private static let slash = UTF16.CodeUnit(UInt8(ascii: "/"))
    private static let atSign = UTF16.CodeUnit(UInt8(ascii: "@"))

    /// Detects the active autocomplete trigger immediately before `caretUTF16Offset`.
    ///
    /// - Leading `/` on the first line with no whitespace/newline before the caret
    ///   produces `.command(query:replaceRange:)` covering `0..<caretUTF16Offset`.
    /// - Otherwise, scanning backwards to the nearest whitespace/newline/start-of-text,
    ///   a token beginning with `@` produces `.file(query:replaceRange:)` covering
    ///   `atUTF16Offset..<caretUTF16Offset` so earlier `@path` tokens on previous lines
    ///   never interfere with the current trigger.
    static func activeTrigger(in text: String, caretUTF16Offset: Int) -> ComposerActiveTrigger? {
        let units = Array(text.utf16)
        let caret = max(0, min(caretUTF16Offset, units.count))
        guard caret > 0 else { return nil }

        if units[0] == slash && !units[1..<caret].contains(where: isWhitespaceOrNewline) {
            let query = String(decoding: units[1..<caret], as: UTF16.self)
            return .command(query: query, replaceRange: NSRange(location: 0, length: caret))
        }

        var tokenStart = caret
        while tokenStart > 0 && !isWhitespaceOrNewline(units[tokenStart - 1]) {
            tokenStart -= 1
        }

        guard tokenStart < caret, units[tokenStart] == atSign else { return nil }
        let query = String(decoding: units[(tokenStart + 1)..<caret], as: UTF16.self)
        return .file(query: query, replaceRange: NSRange(location: tokenStart, length: caret - tokenStart))
    }

    /// Scans `text` for non-empty leading `/command` and whitespace/start-delimited
    /// `@path` tokens. Bare `/` or `@` and email-like strings (`foo@bar.com`) are excluded.
    static func highlightTokens(in text: String) -> [ComposerTokenMatch] {
        let units = Array(text.utf16)
        guard !units.isEmpty else { return [] }

        var matches: [ComposerTokenMatch] = []
        var index = 0

        while index < units.count {
            while index < units.count && isWhitespaceOrNewline(units[index]) {
                index += 1
            }
            guard index < units.count else { break }

            let start = index
            while index < units.count && !isWhitespaceOrNewline(units[index]) {
                index += 1
            }

            let length = index - start
            guard length > 1 else { continue }

            let first = units[start]
            if start == 0 && first == slash {
                matches.append(ComposerTokenMatch(kind: .command, utf16Range: NSRange(location: start, length: length)))
            } else if first == atSign {
                matches.append(ComposerTokenMatch(kind: .fileMention, utf16Range: NSRange(location: start, length: length)))
            }
        }

        return matches
    }

    private static func isWhitespaceOrNewline(_ unit: UTF16.CodeUnit) -> Bool {
        guard let scalar = Unicode.Scalar(unit) else { return false }
        return CharacterSet.whitespacesAndNewlines.contains(scalar)
    }
}
