//
//  Typography.swift
//  PiCode
//
//  The app's one reading size.
//
//  The sidebar's menu of chats and projects, the transcript's content and the
//  composer's text are all the same kind of thing — text read and typed at the
//  keyboard — so they are all the same size. It is an explicit point size rather
//  than a semantic style because the styles disagree: measured on macOS, `.body`
//  and `.headline` resolve to 13pt but `.callout` resolves to 12 and
//  `.subheadline` to 11, so "use `.body` here and `.callout` there" quietly
//  produces three sizes. Change `baseSize` and every surface follows.
//
//  Metadata — timestamps, badges, pills, captions — is deliberately *not* this
//  size. It is not what is being read; it is what is being referred to. Code — a
//  fenced block in the transcript and an inline span inside a sentence — is the
//  other exception, and for the same reason: it is referred to rather than read
//  (`codeBlock`).
//

import AppKit
import SwiftUI

enum Typography {
    private final class Storage: @unchecked Sendable {
        let lock = NSLock()
        var baseSize: CGFloat = 14
        var codeFontFamilyName: String? = nil
        /// Validated font family name confirmed available on this Mac once at `configure`
        /// time so `monospacedFont(size:)` does not allocate a probe `NSFont` on every render.
        var validatedCodeFontFamilyName: String? = nil
    }

    private static let storage = Storage()

    /// Updates the global reading size and optional monospace font family.
    /// Safe to call from PreferencesStore on launch and whenever appearance settings change.
    static func configure(baseSize: CGFloat, codeFontFamilyName: String?) {
        let clamped = min(max(baseSize, 11), 22)
        let cleaned = codeFontFamilyName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let configuredName = (cleaned?.isEmpty == false) ? cleaned : nil
        let validatedName: String? = configuredName.flatMap { name in
            NSFont(name: name, size: clamped) != nil ? name : nil
        }
        storage.lock.lock()
        storage.baseSize = clamped
        storage.codeFontFamilyName = configuredName
        storage.validatedCodeFontFamilyName = validatedName
        storage.lock.unlock()
    }

    /// The one size for anything the user reads or types: menu rows, message
    /// content, code, and the composer.
    static var baseSize: CGFloat {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.baseSize
    }

    /// Optional custom monospace font family name (e.g. "Menlo", "JetBrains Mono").
    /// `nil` uses the system monospace font.
    static var codeFontFamilyName: String? {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.codeFontFamilyName
    }

    private static var validatedCodeFontFamilyName: String? {
        storage.lock.lock()
        defer { storage.lock.unlock() }
        return storage.validatedCodeFontFamilyName
    }

    /// Resolves a SwiftUI monospace font honoring the user's configured code font family.
    static func monospacedFont(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        if let family = validatedCodeFontFamilyName {
            return Font.custom(family, size: size).weight(weight)
        }
        return Font.system(size: size, weight: weight, design: .monospaced)
    }

    /// Resolves an AppKit monospace `NSFont` honoring the user's configured code font family.
    static func monospacedNSFont(size: CGFloat, weight: NSFont.Weight = .regular) -> NSFont {
        if let family = validatedCodeFontFamilyName, let custom = NSFont(name: family, size: size) {
            return custom
        }
        return NSFont.monospacedSystemFont(ofSize: size, weight: weight)
    }

    /// Prose. Regular weight, because a size is not a weight.
    static var body: Font { Font.system(size: baseSize, weight: .regular) }

    /// Prose that has to carry a little emphasis — a tool name, a label inside
    /// content. Bold is reserved for first-level headings.
    static var bodySemibold: Font { Font.system(size: baseSize, weight: .semibold) }

    /// Agent notices — errors, banners, the composer's tray: one step below the
    /// reading size, so what the agent says about the session recedes from the
    /// conversation itself.
    static var notice: Font { Font.system(size: baseSize - 1, weight: .regular) }
    static var noticeSemibold: Font { Font.system(size: baseSize - 1, weight: .semibold) }
    static var noticeCode: Font { monospacedFont(size: baseSize - 1) }

    /// Code, commands, paths and JSON: the same size as prose, in monospace.
    static var code: Font { monospacedFont(size: baseSize) }

    /// Machine text that sits inside prose: the well a fenced block is drawn in,
    /// and an inline span inside a sentence. One step below the reading size: a
    /// block is scanned for a line rather than read like prose, and an inline span
    /// has to recede from the sentence it is quoted in — the step down is what keeps
    /// it from competing with the transcript around it. The inspector's blocks are
    /// one step smaller again (`codeBlockCompact`), because that panel is a
    /// reference to glance at rather than a second reading column.
    static var codeBlock: Font { monospacedFont(size: baseSize - 1) }

    /// Machine text in the inspector — a command's transcript and a read file drawn
    /// plain, and the recessed well a diff is kept in. Two steps below the reading
    /// size, because the panel is a reference to glance at rather than a second
    /// reading column; nothing is boxing the plain text in to say it is apart, so the
    /// size is what makes it recede.
    static var codeBlockCompact: Font { monospacedFont(size: baseSize - 2) }

    /// Syntax-highlighted code in the inspector sits two points below prose.
    static var inspectorCode: Font { monospacedFont(size: baseSize - 2) }
}
