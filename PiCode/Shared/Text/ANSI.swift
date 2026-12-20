//
//  ANSI.swift
//  PiCode
//
//  Terminal output from the bash tool arrives with ANSI escape sequences. The
//  transcript renders it as styled text instead of dumping raw escapes, while
//  keeping the log selectable and copyable as plain text.
//

import AppKit
import SwiftUI

enum ANSIParser {
    private static let attributedCache = RenderCache<AttributedString>(totalCostLimit: 2_000_000)

    /// Strips every escape sequence (CSI, OSC, and short escapes) and normalizes
    /// carriage-return overwrites in O(N) time using a single-line buffer.
    static func plainText(_ text: String) -> String {
        guard text.utf8.contains(0x1B) || text.utf8.contains(0x0D) else { return text }

        var output = ""
        output.reserveCapacity(text.utf8.count)
        var currentLine = ""
        var iterator = text.unicodeScalars.makeIterator()

        while let scalar = iterator.next() {
            if scalar == "\u{1B}" {
                consumeEscape(&iterator)
                continue
            }
            if scalar == "\r" {
                // Keep only the final frame of an in-place progress line in O(1).
                currentLine.removeAll(keepingCapacity: true)
                continue
            }
            if scalar == "\n" {
                output.append(currentLine)
                output.append("\n")
                currentLine.removeAll(keepingCapacity: true)
                continue
            }
            currentLine.unicodeScalars.append(scalar)
        }
        if !currentLine.isEmpty {
            output.append(currentLine)
        }
        return output
    }

    /// Builds a styled string, mapping SGR attributes to semantic colors in O(N)
    /// time (buffering the current line so `\r` progress bars never rescan the
    /// whole output) with bounded caching.
    static func attributed(
        _ text: String,
        scheme: ColorScheme,
        baseFont: Font = .system(.body, design: .monospaced),
        defaultForeground: Color? = nil
    ) -> AttributedString {
        let keyPrefix = "\(scheme == .dark ? "d" : "l"):\(defaultForeground != nil ? "1" : "0"):\(Int(Typography.baseSize * 10))"
        let cacheKey = RenderCache<AttributedString>.compactKey(prefix: keyPrefix, content: text)
        return attributedCache.value(forKey: cacheKey, cost: max(16, text.utf8.count)) {
            buildAttributedUncached(
                text,
                scheme: scheme,
                baseFont: baseFont,
                defaultForeground: defaultForeground
            )
        }
    }

    private static func buildAttributedUncached(
        _ text: String,
        scheme: ColorScheme,
        baseFont: Font,
        defaultForeground: Color?
    ) -> AttributedString {
        var committed = AttributedString()
        var currentLine = AttributedString()
        var state = SGRState()

        var index = text.startIndex
        let endIndex = text.endIndex

        func appendSegment(_ slice: Substring, to target: inout AttributedString) {
            guard !slice.isEmpty else { return }
            var segment = AttributedString(slice)
            segment.font = state.bold ? .system(.body, design: .monospaced).bold() : baseFont
            segment.foregroundColor = state.foreground(scheme: scheme, defaultColor: defaultForeground)
            if state.underline {
                segment.underlineStyle = .single
            }
            if state.italic {
                segment.inlinePresentationIntent = .emphasized
            }
            target.append(segment)
        }

        while index < endIndex {
            let character = text[index]

            if character == "\u{1B}" {
                let next = text.index(after: index)
                guard next < endIndex else { break }
                let lead = text[next]
                if lead == "[" {
                    var cursor = text.index(after: next)
                    var parameters = ""
                    var final: Character?
                    while cursor < endIndex {
                        let value = text[cursor]
                        if value.isNumber || value == ";" || value == "?" || value == ":" || value == ">" || value == "<" {
                            parameters.append(value)
                            cursor = text.index(after: cursor)
                            continue
                        }
                        final = value
                        cursor = text.index(after: cursor)
                        break
                    }
                    if final == "m" {
                        state.apply(parameters)
                    }
                    index = cursor
                    continue
                } else if lead == "]" {
                    // Skip OSC (`ESC ] ... BEL|ST`).
                    var cursor = text.index(after: next)
                    while cursor < endIndex {
                        let c = text[cursor]
                        cursor = text.index(after: cursor)
                        if c == "\u{07}" { break }
                        if c == "\u{1B}" {
                            if cursor < endIndex { cursor = text.index(after: cursor) }
                            break
                        }
                    }
                    index = cursor
                    continue
                } else {
                    index = text.index(after: next)
                    continue
                }
            }

            if character == "\r" {
                // Handle `\r\n` as a normal line break; standalone `\r` clears the
                // current line in O(1) without touching committed lines.
                let afterCR = text.index(after: index)
                if afterCR < endIndex && text[afterCR] == "\n" {
                    committed.append(currentLine)
                    committed.append(AttributedString("\n"))
                    currentLine = AttributedString()
                    index = text.index(after: afterCR)
                } else {
                    currentLine = AttributedString()
                    index = afterCR
                }
                continue
            }

            if character == "\n" {
                committed.append(currentLine)
                committed.append(AttributedString("\n"))
                currentLine = AttributedString()
                index = text.index(after: index)
                continue
            }

            let start = index
            while index < endIndex {
                let ch = text[index]
                if ch == "\u{1B}" || ch == "\r" || ch == "\n" { break }
                index = text.index(after: index)
            }
            appendSegment(text[start..<index], to: &currentLine)
        }

        if !currentLine.characters.isEmpty {
            committed.append(currentLine)
        }
        return committed
    }

    private static func consumeEscape<I: IteratorProtocol>(_ iterator: inout I) where I.Element == Unicode.Scalar {
        // Handles CSI (`ESC [ ... 0x40-0x7E`), OSC (`ESC ] ... BEL|ST`), and short escapes.
        guard let next = iterator.next() else { return }
        if next == "[" {
            while let scalar = iterator.next() {
                if scalar.value >= 0x40 && scalar.value <= 0x7E { return }
            }
        } else if next == "]" {
            while let scalar = iterator.next() {
                if scalar == "\u{07}" { return }
                if scalar == "\u{1B}" {
                    _ = iterator.next()
                    return
                }
            }
        }
    }

    struct SGRState {
        var bold = false
        var dim = false
        var italic = false
        var underline = false
        var inverse = false
        var foregroundIndex: Int?
        var backgroundIndex: Int?
        var trueColor: (r: Double, g: Double, b: Double)?
        var backgroundColor: Color?

        mutating func apply(_ parameters: String) {
            let values = parameters
                .split(separator: ";", omittingEmptySubsequences: false)
                .map { Int($0) ?? 0 }
            let codes = values.isEmpty ? [0] : values
            var index = 0
            while index < codes.count {
                let code = codes[index]
                switch code {
                case 0:
                    self = SGRState()
                case 1: bold = true
                case 2: dim = true
                case 3: italic = true
                case 4: underline = true
                case 7: inverse = true
                case 22: bold = false; dim = false
                case 23: italic = false
                case 24: underline = false
                case 27: inverse = false
                case 30...37:
                    foregroundIndex = code - 30
                    trueColor = nil
                case 39:
                    foregroundIndex = nil
                    trueColor = nil
                case 40...47:
                    backgroundIndex = code - 40
                case 49:
                    backgroundIndex = nil
                    backgroundColor = nil
                case 90...97:
                    foregroundIndex = code - 90 + 8
                    trueColor = nil
                case 100...107:
                    backgroundIndex = code - 100 + 8
                case 38, 48:
                    // Extended color: `38;5;n` or `38;2;r;g;b`.
                    guard index + 1 < codes.count else { break }
                    let mode = codes[index + 1]
                    if mode == 5, index + 2 < codes.count {
                        let value = codes[index + 2]
                        if code == 38 {
                            foregroundIndex = value
                            trueColor = nil
                        } else {
                            backgroundIndex = value
                        }
                        index += 2
                    } else if mode == 2, index + 4 < codes.count {
                        let r = Double(codes[index + 2]) / 255
                        let g = Double(codes[index + 3]) / 255
                        let b = Double(codes[index + 4]) / 255
                        if code == 38 {
                            trueColor = (r, g, b)
                        } else {
                            backgroundColor = Color(.sRGB, red: r, green: g, blue: b)
                        }
                        index += 4
                    }
                default:
                    break
                }
                index += 1
            }
        }

        func foreground(scheme: ColorScheme, defaultColor: Color? = nil) -> Color {
            if let trueColor {
                return Color(.sRGB, red: trueColor.r, green: trueColor.g, blue: trueColor.b)
            }
            if let foregroundIndex {
                return ANSIPalette.color(index: foregroundIndex, scheme: scheme)
            }
            return defaultColor ?? Color(nsColor: .labelColor)
        }
    }
}

/// Standard ANSI palette, tuned per appearance so dim colors stay readable on
/// both light and dark backgrounds.
enum ANSIPalette {
    static func color(index: Int, scheme: ColorScheme) -> Color {
        let table = scheme == .dark ? dark : light
        return table[((index % 16) + 16) % 16]
    }

    private static let dark: [Color] = [
        Color(.sRGB, red: 0.35, green: 0.35, blue: 0.38),   // black -> gray
        Color(.sRGB, red: 0.94, green: 0.42, blue: 0.42),   // red
        Color(.sRGB, red: 0.48, green: 0.82, blue: 0.48),   // green
        Color(.sRGB, red: 0.94, green: 0.78, blue: 0.42),   // yellow
        Color(.sRGB, red: 0.45, green: 0.65, blue: 0.96),   // blue
        Color(.sRGB, red: 0.80, green: 0.55, blue: 0.95),   // magenta
        Color(.sRGB, red: 0.42, green: 0.82, blue: 0.86),   // cyan
        Color(.sRGB, red: 0.88, green: 0.88, blue: 0.90),   // white
        Color(.sRGB, red: 0.50, green: 0.50, blue: 0.54),   // bright black
        Color(.sRGB, red: 1.00, green: 0.55, blue: 0.55),
        Color(.sRGB, red: 0.60, green: 0.92, blue: 0.60),
        Color(.sRGB, red: 1.00, green: 0.88, blue: 0.55),
        Color(.sRGB, red: 0.58, green: 0.75, blue: 1.00),
        Color(.sRGB, red: 0.88, green: 0.65, blue: 1.00),
        Color(.sRGB, red: 0.55, green: 0.92, blue: 0.95),
        Color(.sRGB, red: 1.00, green: 1.00, blue: 1.00)
    ]

    private static let light: [Color] = [
        Color(.sRGB, red: 0.20, green: 0.20, blue: 0.22),
        Color(.sRGB, red: 0.75, green: 0.16, blue: 0.16),
        Color(.sRGB, red: 0.12, green: 0.52, blue: 0.18),
        Color(.sRGB, red: 0.62, green: 0.45, blue: 0.02),
        Color(.sRGB, red: 0.13, green: 0.33, blue: 0.78),
        Color(.sRGB, red: 0.58, green: 0.20, blue: 0.72),
        Color(.sRGB, red: 0.06, green: 0.48, blue: 0.52),
        Color(.sRGB, red: 0.35, green: 0.35, blue: 0.38),
        Color(.sRGB, red: 0.45, green: 0.45, blue: 0.48),
        Color(.sRGB, red: 0.88, green: 0.22, blue: 0.22),
        Color(.sRGB, red: 0.16, green: 0.60, blue: 0.22),
        Color(.sRGB, red: 0.72, green: 0.53, blue: 0.02),
        Color(.sRGB, red: 0.15, green: 0.40, blue: 0.88),
        Color(.sRGB, red: 0.68, green: 0.25, blue: 0.82),
        Color(.sRGB, red: 0.05, green: 0.55, blue: 0.60),
        Color(.sRGB, red: 0.15, green: 0.15, blue: 0.17)
    ]
}
