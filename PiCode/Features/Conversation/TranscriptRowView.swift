//
//  TranscriptRowView.swift
//  PiCode
//
//  Shared typography, spacing, and bubble palette constants used by the
//  transcript payload builder and flying-prompt overlay.
//

import AppKit
import SwiftUI

enum TranscriptStyle {
    static let text: Font = Typography.body
    static let lineHeightMultiple: CGFloat = 1.6

    static let lineSpacing: CGFloat = {
        let natural = NSLayoutManager().defaultLineHeight(for: .systemFont(ofSize: Typography.baseSize))
        return max(0, Typography.baseSize * lineHeightMultiple - natural)
    }()

    /// The start of a message too long to lay out whole, or `nil` when it is
    /// short enough to draw as is. Stops at `lineLimit` lines or `byteLimit`
    /// UTF-8 bytes, whichever comes first, and never reads further than that.
    static func collapsedPreview(of text: String, lineLimit: Int = 24, byteLimit: Int = 4_000) -> String? {
        let utf8 = text.utf8
        var index = utf8.startIndex
        var scanned = 0
        var newlines = 0
        while index < utf8.endIndex, scanned < byteLimit {
            if utf8[index] == UInt8(ascii: "\n") {
                newlines += 1
                if newlines == lineLimit { break }
            }
            index = utf8.index(after: index)
            scanned += 1
        }
        guard index < utf8.endIndex else { return nil }
        return String(text[..<index])
    }

    static func userBubbleFill(_ scheme: ColorScheme) -> Color {
        switch scheme {
        case .dark: return Color(.sRGB, red: 0.20, green: 0.42, blue: 0.68, opacity: 0.40)
        default: return Color(.sRGB, red: 0.906, green: 0.953, blue: 1.0, opacity: 1)
        }
    }
}
