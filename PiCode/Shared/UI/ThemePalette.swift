//
//  ThemePalette.swift
//  PiCode
//
//  Single source of truth for Pie's light/dark palettes, built-in theme presets
//  (including Pure Black OLED and pi-rs TUI's non-system themes), Markdown
//  semantic rendering tokens, user color customization overrides, WCAG contrast
//  derivation, and JSON import/export.
//

import AppKit
import Foundation
import SwiftUI

// MARK: - sRGB 24-bit Theme Color

/// Canonical 24-bit sRGB color (`0xRRGGBB`) encoded as `#RRGGBB` in JSON.
/// Always materializes sRGB `NSColor` instances (never grayscale colorspaces),
/// keeping `brightnessComponent`, CoreText, and `CodeEditSourceEditor` safe.
struct ThemeColor: Hashable, Sendable, Codable {
    var rgb: UInt32

    init(rgb: UInt32) {
        self.rgb = rgb & 0xFFFFFF
    }

    init(r: UInt8, g: UInt8, b: UInt8) {
        self.rgb = (UInt32(r) << 16) | (UInt32(g) << 8) | UInt32(b)
    }

    init?(hex raw: String) {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("#") {
            cleaned.removeFirst()
        }
        if cleaned.count == 3 {
            var expanded = ""
            expanded.reserveCapacity(6)
            for ch in cleaned {
                expanded.append(ch)
                expanded.append(ch)
            }
            cleaned = expanded
        } else if cleaned.count == 8 {
            // Accept #RRGGBBAA by taking the leading RGB channels.
            cleaned = String(cleaned.prefix(6))
        }
        guard cleaned.count == 6, let value = UInt32(cleaned, radix: 16) else {
            return nil
        }
        self.rgb = value & 0xFFFFFF
    }

    init(nsColor: NSColor) {
        let resolved = nsColor.usingColorSpace(.sRGB) ?? nsColor.usingColorSpace(.deviceRGB)
        if let resolved {
            let r = UInt8(clamping: Int((min(max(resolved.redComponent, 0), 1) * 255).rounded()))
            let g = UInt8(clamping: Int((min(max(resolved.greenComponent, 0), 1) * 255).rounded()))
            let b = UInt8(clamping: Int((min(max(resolved.blueComponent, 0), 1) * 255).rounded()))
            self.init(r: r, g: g, b: b)
        } else {
            self.init(rgb: 0x007AFF)
        }
    }

    init(swiftUIColor: Color) {
        self.init(nsColor: NSColor(swiftUIColor))
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if let hex = try? container.decode(String.self), let parsed = ThemeColor(hex: hex) {
            self = parsed
            return
        }
        if let raw = try? container.decode(UInt32.self) {
            self = ThemeColor(rgb: raw)
            return
        }
        throw DecodingError.dataCorruptedError(in: container, debugDescription: "Invalid hex color")
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(hexString)
    }

    var redByte: UInt8 { UInt8((rgb >> 16) & 0xFF) }
    var greenByte: UInt8 { UInt8((rgb >> 8) & 0xFF) }
    var blueByte: UInt8 { UInt8(rgb & 0xFF) }

    var red: Double { Double(redByte) / 255.0 }
    var green: Double { Double(greenByte) / 255.0 }
    var blue: Double { Double(blueByte) / 255.0 }

    /// Lowercase `#rrggbb` string suitable for CSS and JSON.
    var hexString: String {
        String(format: "#%06x", rgb)
    }

    /// Uppercase `#RRGGBB` string suitable for user-facing Hex editors.
    var displayHexString: String {
        String(format: "#%06X", rgb)
    }

    func cssRGBA(alpha: Double) -> String {
        let clamped = min(max(alpha, 0), 1)
        let alphaText = String(format: "%.3f", clamped)
            .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
        return "rgba(\(redByte), \(greenByte), \(blueByte), \(alphaText))"
    }

    func nsColor(alpha: CGFloat = 1.0) -> NSColor {
        NSColor(srgbRed: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: alpha)
    }

    func color(alpha: Double = 1.0) -> Color {
        Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    func blended(with other: ThemeColor, fraction rawFraction: Double) -> ThemeColor {
        let t = min(max(rawFraction, 0), 1)
        let r = UInt8(clamping: Int((red * (1 - t) + other.red * t) * 255.0 + 0.5))
        let g = UInt8(clamping: Int((green * (1 - t) + other.green * t) * 255.0 + 0.5))
        let b = UInt8(clamping: Int((blue * (1 - t) + other.blue * t) * 255.0 + 0.5))
        return ThemeColor(r: r, g: g, b: b)
    }

    /// WCAG 2.1 relative luminance in `[0, 1]`.
    var relativeLuminance: Double {
        func linearize(_ channel: Double) -> Double {
            channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
    }

    /// WCAG 2.1 contrast ratio in `[1, 21]`.
    func contrastRatio(against other: ThemeColor) -> Double {
        let l1 = max(relativeLuminance, other.relativeLuminance)
        let l2 = min(relativeLuminance, other.relativeLuminance)
        return (l1 + 0.05) / (l2 + 0.05)
    }

    /// Picks whichever foreground (`light` or `dark`) yields stronger WCAG contrast
    /// against this color as a background.
    func bestContrastingText(
        light: ThemeColor = ThemeColor(rgb: 0xFFFFFF),
        dark: ThemeColor = ThemeColor(rgb: 0x111111)
    ) -> ThemeColor {
        contrastRatio(against: light) >= contrastRatio(against: dark) ? light : dark
    }

    static let white = ThemeColor(rgb: 0xFFFFFF)
    static let black = ThemeColor(rgb: 0x000000)
}

// MARK: - Syntax & Markdown Semantic Colors

struct ThemeSyntaxColors: Hashable, Sendable, Codable {
    var keyword: ThemeColor
    var type: ThemeColor
    var string: ThemeColor
    var number: ThemeColor
    var comment: ThemeColor
    var function: ThemeColor
    var attribute: ThemeColor
    var variable: ThemeColor
    var inserted: ThemeColor
    var deleted: ThemeColor
}

/// Dedicated Markdown semantic colors modeled on pi-rs TUI's `md*` theme tokens.
struct ThemeMarkdownColors: Hashable, Sendable, Codable {
    var heading: ThemeColor
    var link: ThemeColor
    var inlineCode: ThemeColor
    var inlineCodeBg: ThemeColor
    var quote: ThemeColor
    var quoteBorder: ThemeColor
    var hr: ThemeColor
    var listBullet: ThemeColor
}

// MARK: - Mode Palette & User Overrides

/// Complete palette specification for a single appearance track (Light or Dark).
struct ThemeModePalette: Hashable, Sendable, Codable {
    var background: ThemeColor
    var surface: ThemeColor
    var accent: ThemeColor
    var foreground: ThemeColor
    var userBubble: ThemeColor
    var selectionBg: ThemeColor? = nil
    var diffAdded: ThemeColor
    var diffRemoved: ThemeColor
    var markdown: ThemeMarkdownColors
    var syntax: ThemeSyntaxColors
    var terminalBackground: ThemeColor? = nil
    var terminalForeground: ThemeColor? = nil
    var terminalCursor: ThemeColor? = nil
    var terminalANSI: [ThemeColor]? = nil

    func applying(_ overrides: ThemeModeOverrides) -> ThemeModePalette {
        var copy = self
        if let v = overrides.background { copy.background = v }
        if let v = overrides.surface { copy.surface = v }
        if let v = overrides.accent { copy.accent = v }
        if let v = overrides.foreground { copy.foreground = v }
        if let v = overrides.userBubble { copy.userBubble = v }
        if let v = overrides.diffAdded { copy.diffAdded = v }
        if let v = overrides.diffRemoved { copy.diffRemoved = v }
        if let v = overrides.mdHeading { copy.markdown.heading = v }
        if let v = overrides.mdLink { copy.markdown.link = v }
        if let v = overrides.mdCode { copy.markdown.inlineCode = v }
        if let v = overrides.mdCodeBg { copy.markdown.inlineCodeBg = v }
        if let v = overrides.mdQuote { copy.markdown.quote = v }
        if let v = overrides.mdQuoteBorder { copy.markdown.quoteBorder = v }
        if let v = overrides.mdHr { copy.markdown.hr = v }
        if let v = overrides.mdListBullet { copy.markdown.listBullet = v }
        if let v = overrides.syntaxKeyword { copy.syntax.keyword = v }
        if let v = overrides.syntaxType { copy.syntax.type = v }
        if let v = overrides.syntaxString { copy.syntax.string = v }
        if let v = overrides.syntaxNumber { copy.syntax.number = v }
        if let v = overrides.syntaxComment { copy.syntax.comment = v }
        if let v = overrides.syntaxFunction { copy.syntax.function = v }
        if let v = overrides.syntaxAttribute { copy.syntax.attribute = v }
        if let v = overrides.syntaxVariable { copy.syntax.variable = v }
        if let v = overrides.diffAdded { copy.syntax.inserted = v }
        if let v = overrides.diffRemoved { copy.syntax.deleted = v }
        if let v = overrides.terminalBackground { copy.terminalBackground = v }
        if let v = overrides.terminalForeground { copy.terminalForeground = v }
        if let v = overrides.terminalCursor { copy.terminalCursor = v }
        return copy
    }
}

/// Sparse per-mode user overrides layered on top of the active preset.
/// `nil` fields inherit from the selected preset so users can tweak a single
/// accent, canvas, or Markdown token without copying 25 hex values.
struct ThemeModeOverrides: Hashable, Sendable, Codable {
    var background: ThemeColor?
    var surface: ThemeColor?
    var accent: ThemeColor?
    var foreground: ThemeColor?
    var userBubble: ThemeColor?
    var diffAdded: ThemeColor?
    var diffRemoved: ThemeColor?
    var mdHeading: ThemeColor?
    var mdLink: ThemeColor?
    var mdCode: ThemeColor?
    var mdCodeBg: ThemeColor?
    var mdQuote: ThemeColor?
    var mdQuoteBorder: ThemeColor?
    var mdHr: ThemeColor?
    var mdListBullet: ThemeColor?
    var syntaxKeyword: ThemeColor?
    var syntaxType: ThemeColor?
    var syntaxString: ThemeColor?
    var syntaxNumber: ThemeColor?
    var syntaxComment: ThemeColor?
    var syntaxFunction: ThemeColor?
    var syntaxAttribute: ThemeColor?
    var syntaxVariable: ThemeColor?
    var terminalBackground: ThemeColor?
    var terminalForeground: ThemeColor?
    var terminalCursor: ThemeColor?

    var isEmpty: Bool {
        self == ThemeModeOverrides()
    }

    var overrideCount: Int {
        let fields: [ThemeColor?] = [
            background, surface, accent, foreground, userBubble, diffAdded, diffRemoved,
            mdHeading, mdLink, mdCode, mdCodeBg, mdQuote, mdQuoteBorder, mdHr, mdListBullet,
            syntaxKeyword, syntaxType, syntaxString, syntaxNumber, syntaxComment,
            syntaxFunction, syntaxAttribute, syntaxVariable,
            terminalBackground, terminalForeground, terminalCursor
        ]
        return fields.reduce(0) { $0 + ($1 == nil ? 0 : 1) }
    }
}

/// Saved user-authored theme preset storing both Light and Dark tracks.
struct SavedCustomTheme: Identifiable, Hashable, Sendable, Codable {
    var id: String
    var name: String
    var light: ThemeModePalette
    var dark: ThemeModePalette

    init(id: String = UUID().uuidString, name: String, light: ThemeModePalette, dark: ThemeModePalette) {
        self.id = id
        self.name = name
        self.light = light
        self.dark = dark
    }
}

/// Portable JSON file format for sharing custom Pie themes.
struct ExportedPieTheme: Hashable, Sendable, Codable {
    static let currentSchemaVersion = 2

    var schemaVersion: Int
    var name: String
    var light: ThemeModePalette
    var dark: ThemeModePalette

    init(name: String, light: ThemeModePalette, dark: ThemeModePalette) {
        self.schemaVersion = Self.currentSchemaVersion
        self.name = name
        self.light = light
        self.dark = dark
    }
}

// MARK: - Built-in Theme Presets (Pie + pi-rs TUI Non-System Theme Family)

enum AppThemePreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case `default`
    case pureBlack
    case vesper
    case forge
    case rust
    case ink
    case geist
    case ayu
    case tokyoNight
    case catppuccin
    case emerald

    var id: String { rawValue }

    var label: String {
        switch self {
        case .default: return "Default"
        case .pureBlack: return "Pure Black"
        case .vesper: return "Vesper"
        case .forge: return "Forge"
        case .rust: return "Rust"
        case .ink: return "Ink"
        case .geist: return "Geist"
        case .ayu: return "Ayu"
        case .tokyoNight: return "Tokyo Night"
        case .catppuccin: return "Catppuccin"
        case .emerald: return "Emerald"
        }
    }

    var subtitle: String {
        switch self {
        case .default: return "Crisp white & graphite"
        case .pureBlack: return "High-contrast OLED black"
        case .vesper: return "Obsidian & warm amber"
        case .forge: return "Atelier light · Forge copper"
        case .rust: return "Parchment light · Cast iron"
        case .ink: return "Paper light · Celadon ink"
        case .geist: return "Monochrome & ice blue"
        case .ayu: return "Deep navy & amber"
        case .tokyoNight: return "Cobalt, lavender & cyan"
        case .catppuccin: return "Latte & Mocha pastel"
        case .emerald: return "Forest jade & slate"
        }
    }

    var lightPalette: ThemeModePalette {
        switch self {
        case .default:
            // Preserves Pie's exact original Light appearance (neutral ink, #007AFF accent,
            // monochrome Markdown inline code/headings, #E7F3FF user bubble).
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xFFFFFF),
                surface: ThemeColor(rgb: 0xFAFAFA),
                accent: ThemeColor(rgb: 0x007AFF),
                foreground: ThemeColor(rgb: 0x1C1C1E),
                userBubble: ThemeColor(rgb: 0xE7F3FF),
                selectionBg: ThemeColor(rgb: 0xB3D6FF),
                diffAdded: ThemeColor(rgb: 0x268547),
                diffRemoved: ThemeColor(rgb: 0xB83338),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x1C1C1E),
                    link: ThemeColor(rgb: 0x007AFF),
                    inlineCode: ThemeColor(rgb: 0x1C1C1E),
                    inlineCodeBg: ThemeColor(rgb: 0xF1F1F1),
                    quote: ThemeColor(rgb: 0x707070),
                    quoteBorder: ThemeColor(rgb: 0xE8E8E8),
                    hr: ThemeColor(rgb: 0xE8E8E8),
                    listBullet: ThemeColor(rgb: 0x1C1C1E)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x9B2393),
                    type: ThemeColor(rgb: 0x0B4F79),
                    string: ThemeColor(rgb: 0xC41A16),
                    number: ThemeColor(rgb: 0x1C00CF),
                    comment: ThemeColor(rgb: 0x6A737D),
                    function: ThemeColor(rgb: 0x326D74),
                    attribute: ThemeColor(rgb: 0x5C2699),
                    variable: ThemeColor(rgb: 0x326D74),
                    inserted: ThemeColor(rgb: 0x22863A),
                    deleted: ThemeColor(rgb: 0xCB2431)
                ),
                terminalForeground: ThemeColor(rgb: 0x1A1A1A),
                terminalCursor: ThemeColor(rgb: 0x1A1A1A)
            )
        case .pureBlack:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xFFFFFF),
                surface: ThemeColor(rgb: 0xF5F5F7),
                accent: ThemeColor(rgb: 0x0066FF),
                foreground: ThemeColor(rgb: 0x0F1115),
                userBubble: ThemeColor(rgb: 0xE6F0FF),
                selectionBg: ThemeColor(rgb: 0xCFE2FF),
                diffAdded: ThemeColor(rgb: 0x15803D),
                diffRemoved: ThemeColor(rgb: 0xDC2626),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x000000),
                    link: ThemeColor(rgb: 0x0066FF),
                    inlineCode: ThemeColor(rgb: 0xA626A4),
                    inlineCodeBg: ThemeColor(rgb: 0xF0F2F5),
                    quote: ThemeColor(rgb: 0x525866),
                    quoteBorder: ThemeColor(rgb: 0xCBD0D8),
                    hr: ThemeColor(rgb: 0xE0E3E8),
                    listBullet: ThemeColor(rgb: 0x8A909E)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x9B2393),
                    type: ThemeColor(rgb: 0x0B4F79),
                    string: ThemeColor(rgb: 0xC41A16),
                    number: ThemeColor(rgb: 0x1C00CF),
                    comment: ThemeColor(rgb: 0x6A737D),
                    function: ThemeColor(rgb: 0x2B6CB0),
                    attribute: ThemeColor(rgb: 0x5C2699),
                    variable: ThemeColor(rgb: 0x1F2937),
                    inserted: ThemeColor(rgb: 0x15803D),
                    deleted: ThemeColor(rgb: 0xDC2626)
                )
            )
        case .vesper:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xFCFBF8),
                surface: ThemeColor(rgb: 0xF3F0EA),
                accent: ThemeColor(rgb: 0xB45309),
                foreground: ThemeColor(rgb: 0x1C1917),
                userBubble: ThemeColor(rgb: 0xF5ECE0),
                selectionBg: ThemeColor(rgb: 0xEAE4DA),
                diffAdded: ThemeColor(rgb: 0x0F766E),
                diffRemoved: ThemeColor(rgb: 0xC8333A),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x0C0A09),
                    link: ThemeColor(rgb: 0x0F766E),
                    inlineCode: ThemeColor(rgb: 0xB45309),
                    inlineCodeBg: ThemeColor(rgb: 0xF0EAE0),
                    quote: ThemeColor(rgb: 0x57534E),
                    quoteBorder: ThemeColor(rgb: 0xC6BEB2),
                    hr: ThemeColor(rgb: 0xDDD7CC),
                    listBullet: ThemeColor(rgb: 0x8C857B)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xB45309),
                    type: ThemeColor(rgb: 0x1C1917),
                    string: ThemeColor(rgb: 0x0F766E),
                    number: ThemeColor(rgb: 0x9A3412),
                    comment: ThemeColor(rgb: 0x78716C),
                    function: ThemeColor(rgb: 0xA16207),
                    attribute: ThemeColor(rgb: 0x7E22CE),
                    variable: ThemeColor(rgb: 0x115E59),
                    inserted: ThemeColor(rgb: 0x0F766E),
                    deleted: ThemeColor(rgb: 0xC8333A)
                )
            )
        case .forge:
            // Paired directly with pi-rs `atelier.json` (Light · warm studio & terracotta)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xF7F4EE),
                surface: ThemeColor(rgb: 0xEFEAE0),
                accent: ThemeColor(rgb: 0xB3451C),
                foreground: ThemeColor(rgb: 0x1D1E20),
                userBubble: ThemeColor(rgb: 0xF1E6DC),
                selectionBg: ThemeColor(rgb: 0xE2EAF0),
                diffAdded: ThemeColor(rgb: 0x1B6F50),
                diffRemoved: ThemeColor(rgb: 0xBD2E36),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x111214),
                    link: ThemeColor(rgb: 0x256F9C),
                    inlineCode: ThemeColor(rgb: 0x9E3C16),
                    inlineCodeBg: ThemeColor(rgb: 0xE9E2D4),
                    quote: ThemeColor(rgb: 0x5C5E64),
                    quoteBorder: ThemeColor(rgb: 0xBCB7AC),
                    hr: ThemeColor(rgb: 0xBCB7AC),
                    listBullet: ThemeColor(rgb: 0x9A958B)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xB3451C),
                    type: ThemeColor(rgb: 0x945A14),
                    string: ThemeColor(rgb: 0x247044),
                    number: ThemeColor(rgb: 0x99600B),
                    comment: ThemeColor(rgb: 0x7D7F86),
                    function: ThemeColor(rgb: 0x256F9C),
                    attribute: ThemeColor(rgb: 0x6B4C9A),
                    variable: ThemeColor(rgb: 0x1C6F80),
                    inserted: ThemeColor(rgb: 0x1B6F50),
                    deleted: ThemeColor(rgb: 0xBD2E36)
                )
            )
        case .rust:
            // Paired directly with pi-rs `parchment.json` (Light · warm parchment & rust)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xEFECE4),
                surface: ThemeColor(rgb: 0xE4DFD4),
                accent: ThemeColor(rgb: 0xB7410E),
                foreground: ThemeColor(rgb: 0x2A2623),
                userBubble: ThemeColor(rgb: 0xE8DDD1),
                selectionBg: ThemeColor(rgb: 0xDFD7C8),
                diffAdded: ThemeColor(rgb: 0x246B40),
                diffRemoved: ThemeColor(rgb: 0xB5282C),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x1C1816),
                    link: ThemeColor(rgb: 0x226285),
                    inlineCode: ThemeColor(rgb: 0x8F3112),
                    inlineCodeBg: ThemeColor(rgb: 0xDFD8CA),
                    quote: ThemeColor(rgb: 0x5D554E),
                    quoteBorder: ThemeColor(rgb: 0xB7AFA2),
                    hr: ThemeColor(rgb: 0xB7AFA2),
                    listBullet: ThemeColor(rgb: 0x948B7E)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xA3370C),
                    type: ThemeColor(rgb: 0x8C5408),
                    string: ThemeColor(rgb: 0x246B40),
                    number: ThemeColor(rgb: 0x9C4416),
                    comment: ThemeColor(rgb: 0x7A7168),
                    function: ThemeColor(rgb: 0x226285),
                    attribute: ThemeColor(rgb: 0x8C5408),
                    variable: ThemeColor(rgb: 0x23685F),
                    inserted: ThemeColor(rgb: 0x246B40),
                    deleted: ThemeColor(rgb: 0xB5282C)
                )
            )
        case .ink:
            // Paired directly with pi-rs `paper-light.json` (Light · warm paper & ink)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xFFFCF0),
                surface: ThemeColor(rgb: 0xF2F0E5),
                accent: ThemeColor(rgb: 0x205EA6),
                foreground: ThemeColor(rgb: 0x181715),
                userBubble: ThemeColor(rgb: 0xF4EBE1),
                selectionBg: ThemeColor(rgb: 0xE2EAF2),
                diffAdded: ThemeColor(rgb: 0x24837B),
                diffRemoved: ThemeColor(rgb: 0xAF3029),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x100F0F),
                    link: ThemeColor(rgb: 0x205EA6),
                    inlineCode: ThemeColor(rgb: 0x9A3412),
                    inlineCodeBg: ThemeColor(rgb: 0xECE8DC),
                    quote: ThemeColor(rgb: 0x575550),
                    quoteBorder: ThemeColor(rgb: 0xA39F96),
                    hr: ThemeColor(rgb: 0xA39F96),
                    listBullet: ThemeColor(rgb: 0x78756E)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x205EA6),
                    type: ThemeColor(rgb: 0x9A3412),
                    string: ThemeColor(rgb: 0x66800B),
                    number: ThemeColor(rgb: 0xBC5215),
                    comment: ThemeColor(rgb: 0x78756E),
                    function: ThemeColor(rgb: 0x5E409D),
                    attribute: ThemeColor(rgb: 0xBC5215),
                    variable: ThemeColor(rgb: 0x24837B),
                    inserted: ThemeColor(rgb: 0x24837B),
                    deleted: ThemeColor(rgb: 0xAF3029)
                )
            )
        case .geist:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xFFFFFF),
                surface: ThemeColor(rgb: 0xFAFAFA),
                accent: ThemeColor(rgb: 0x0070F3),
                foreground: ThemeColor(rgb: 0x171717),
                userBubble: ThemeColor(rgb: 0xEBF5FF),
                selectionBg: ThemeColor(rgb: 0xDCEBFF),
                diffAdded: ThemeColor(rgb: 0x1A7F37),
                diffRemoved: ThemeColor(rgb: 0xE5484D),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x000000),
                    link: ThemeColor(rgb: 0x0070F3),
                    inlineCode: ThemeColor(rgb: 0x0062D6),
                    inlineCodeBg: ThemeColor(rgb: 0xF0F4F8),
                    quote: ThemeColor(rgb: 0x666666),
                    quoteBorder: ThemeColor(rgb: 0xD4D4D8),
                    hr: ThemeColor(rgb: 0xE4E4E7),
                    listBullet: ThemeColor(rgb: 0x8F8F98)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x0070F3),
                    type: ThemeColor(rgb: 0x171717),
                    string: ThemeColor(rgb: 0x0E8A5F),
                    number: ThemeColor(rgb: 0x0062D6),
                    comment: ThemeColor(rgb: 0x71717A),
                    function: ThemeColor(rgb: 0x7928CA),
                    attribute: ThemeColor(rgb: 0x7928CA),
                    variable: ThemeColor(rgb: 0x0284C7),
                    inserted: ThemeColor(rgb: 0x1A7F37),
                    deleted: ThemeColor(rgb: 0xE5484D)
                )
            )
        case .ayu:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xFAFAFA),
                surface: ThemeColor(rgb: 0xF3F4F5),
                accent: ThemeColor(rgb: 0xD97706),
                foreground: ThemeColor(rgb: 0x3D424D),
                userBubble: ThemeColor(rgb: 0xFBF0E4),
                selectionBg: ThemeColor(rgb: 0xE4EEF7),
                diffAdded: ThemeColor(rgb: 0x3D8B27),
                diffRemoved: ThemeColor(rgb: 0xC93B42),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x1F2430),
                    link: ThemeColor(rgb: 0x2574A9),
                    inlineCode: ThemeColor(rgb: 0xD95C00),
                    inlineCodeBg: ThemeColor(rgb: 0xEFECE6),
                    quote: ThemeColor(rgb: 0x6C7680),
                    quoteBorder: ThemeColor(rgb: 0xD2D6DC),
                    hr: ThemeColor(rgb: 0xE1E4E8),
                    listBullet: ThemeColor(rgb: 0x939CA6)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xD95C00),
                    type: ThemeColor(rgb: 0x2574A9),
                    string: ThemeColor(rgb: 0x5B8C1B),
                    number: ThemeColor(rgb: 0x8246BF),
                    comment: ThemeColor(rgb: 0x828C99),
                    function: ThemeColor(rgb: 0xC27810),
                    attribute: ThemeColor(rgb: 0xB85124),
                    variable: ThemeColor(rgb: 0x2574A9),
                    inserted: ThemeColor(rgb: 0x3D8B27),
                    deleted: ThemeColor(rgb: 0xC93B42)
                )
            )
        case .tokyoNight:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xF7F8FC),
                surface: ThemeColor(rgb: 0xECEFF8),
                accent: ThemeColor(rgb: 0x2E7DE9),
                foreground: ThemeColor(rgb: 0x24283B),
                userBubble: ThemeColor(rgb: 0xE2ECFE),
                selectionBg: ThemeColor(rgb: 0xD6E2F9),
                diffAdded: ThemeColor(rgb: 0x248A5A),
                diffRemoved: ThemeColor(rgb: 0xC93652),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x2E5BBF),
                    link: ThemeColor(rgb: 0x0F7A94),
                    inlineCode: ThemeColor(rgb: 0x117A65),
                    inlineCodeBg: ThemeColor(rgb: 0xE8EDF7),
                    quote: ThemeColor(rgb: 0x616885),
                    quoteBorder: ThemeColor(rgb: 0xBAC2DC),
                    hr: ThemeColor(rgb: 0xD2D8EA),
                    listBullet: ThemeColor(rgb: 0x8A92AE)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x7847BD),
                    type: ThemeColor(rgb: 0x0F7A94),
                    string: ThemeColor(rgb: 0x487A2B),
                    number: ThemeColor(rgb: 0xB15C00),
                    comment: ThemeColor(rgb: 0x7A8299),
                    function: ThemeColor(rgb: 0x2E5BBF),
                    attribute: ThemeColor(rgb: 0x9A6B16),
                    variable: ThemeColor(rgb: 0x343B58),
                    inserted: ThemeColor(rgb: 0x248A5A),
                    deleted: ThemeColor(rgb: 0xC93652)
                )
            )
        case .catppuccin:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xEFF1F5),
                surface: ThemeColor(rgb: 0xE6E9EF),
                accent: ThemeColor(rgb: 0x8839EF),
                foreground: ThemeColor(rgb: 0x4C4F69),
                userBubble: ThemeColor(rgb: 0xE3DBF8),
                selectionBg: ThemeColor(rgb: 0xD8DFEE),
                diffAdded: ThemeColor(rgb: 0x40A02B),
                diffRemoved: ThemeColor(rgb: 0xD20F39),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x1E66F5),
                    link: ThemeColor(rgb: 0x04A5E5),
                    inlineCode: ThemeColor(rgb: 0x179299),
                    inlineCodeBg: ThemeColor(rgb: 0xE3E7F0),
                    quote: ThemeColor(rgb: 0x6C6F85),
                    quoteBorder: ThemeColor(rgb: 0xACB0BE),
                    hr: ThemeColor(rgb: 0xCCD0DA),
                    listBullet: ThemeColor(rgb: 0x8C8FA1)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x8839EF),
                    type: ThemeColor(rgb: 0xDF8E1D),
                    string: ThemeColor(rgb: 0x40A02B),
                    number: ThemeColor(rgb: 0xFE640B),
                    comment: ThemeColor(rgb: 0x7C7F93),
                    function: ThemeColor(rgb: 0x1E66F5),
                    attribute: ThemeColor(rgb: 0x179299),
                    variable: ThemeColor(rgb: 0x04A5E5),
                    inserted: ThemeColor(rgb: 0x40A02B),
                    deleted: ThemeColor(rgb: 0xD20F39)
                )
            )
        case .emerald:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0xF6FAF8),
                surface: ThemeColor(rgb: 0xEBF3EE),
                accent: ThemeColor(rgb: 0x059669),
                foreground: ThemeColor(rgb: 0x162620),
                userBubble: ThemeColor(rgb: 0xDFF3EA),
                selectionBg: ThemeColor(rgb: 0xD4ECE2),
                diffAdded: ThemeColor(rgb: 0x059669),
                diffRemoved: ThemeColor(rgb: 0xDC2626),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x064E3B),
                    link: ThemeColor(rgb: 0x0284C7),
                    inlineCode: ThemeColor(rgb: 0x047857),
                    inlineCodeBg: ThemeColor(rgb: 0xE3F0EA),
                    quote: ThemeColor(rgb: 0x4B6359),
                    quoteBorder: ThemeColor(rgb: 0xB4CBC0),
                    hr: ThemeColor(rgb: 0xCFE0D8),
                    listBullet: ThemeColor(rgb: 0x749184)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x059669),
                    type: ThemeColor(rgb: 0x0284C7),
                    string: ThemeColor(rgb: 0x15803D),
                    number: ThemeColor(rgb: 0xB45309),
                    comment: ThemeColor(rgb: 0x6E847A),
                    function: ThemeColor(rgb: 0x0369A1),
                    attribute: ThemeColor(rgb: 0x0D9488),
                    variable: ThemeColor(rgb: 0x0F766E),
                    inserted: ThemeColor(rgb: 0x059669),
                    deleted: ThemeColor(rgb: 0xDC2626)
                )
            )
        }
    }

    var darkPalette: ThemeModePalette {
        switch self {
        case .default:
            // Preserves Pie's exact original Dark appearance (#171717 / #1E1E1E, #3B9EFF accent,
            // neutral Markdown headings/inline code, muted blue #223953 user bubble).
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x171717),
                surface: ThemeColor(rgb: 0x1E1E1E),
                accent: ThemeColor(rgb: 0x3B9EFF),
                foreground: ThemeColor(rgb: 0xEBEBF0),
                userBubble: ThemeColor(rgb: 0x223953),
                selectionBg: ThemeColor(rgb: 0x264363),
                diffAdded: ThemeColor(rgb: 0x63B07A),
                diffRemoved: ThemeColor(rgb: 0xCC666B),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xE8E8EC),
                    link: ThemeColor(rgb: 0x3B9EFF),
                    inlineCode: ThemeColor(rgb: 0xE8E8EC),
                    inlineCodeBg: ThemeColor(rgb: 0x2A2A2A),
                    quote: ThemeColor(rgb: 0x9E9E9E),
                    quoteBorder: ThemeColor(rgb: 0x2E2E2E),
                    hr: ThemeColor(rgb: 0x2E2E2E),
                    listBullet: ThemeColor(rgb: 0xE8E8EC)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xFC5FA3),
                    type: ThemeColor(rgb: 0x9EF1DD),
                    string: ThemeColor(rgb: 0xFC6A5D),
                    number: ThemeColor(rgb: 0xD0BF69),
                    comment: ThemeColor(rgb: 0x7F8C98),
                    function: ThemeColor(rgb: 0x67B7A4),
                    attribute: ThemeColor(rgb: 0xA167E6),
                    variable: ThemeColor(rgb: 0x67B7A4),
                    inserted: ThemeColor(rgb: 0x63B07A),
                    deleted: ThemeColor(rgb: 0xCC666B)
                ),
                terminalForeground: ThemeColor(rgb: 0xE5E5E5),
                terminalCursor: ThemeColor(rgb: 0xE5E5E5)
            )
        case .pureBlack:
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x000000),
                surface: ThemeColor(rgb: 0x0E0E10),
                accent: ThemeColor(rgb: 0x58A6FF),
                foreground: ThemeColor(rgb: 0xF2F4F8),
                userBubble: ThemeColor(rgb: 0x152236),
                selectionBg: ThemeColor(rgb: 0x1B2B45),
                diffAdded: ThemeColor(rgb: 0x56D364),
                diffRemoved: ThemeColor(rgb: 0xF85149),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xFFFFFF),
                    link: ThemeColor(rgb: 0x58A6FF),
                    inlineCode: ThemeColor(rgb: 0x79C0FF),
                    inlineCodeBg: ThemeColor(rgb: 0x161B22),
                    quote: ThemeColor(rgb: 0x9CA3AF),
                    quoteBorder: ThemeColor(rgb: 0x30363D),
                    hr: ThemeColor(rgb: 0x262B32),
                    listBullet: ThemeColor(rgb: 0x6E7681)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xFF7B72),
                    type: ThemeColor(rgb: 0x79C0FF),
                    string: ThemeColor(rgb: 0xA5D6FF),
                    number: ThemeColor(rgb: 0xD2A8FF),
                    comment: ThemeColor(rgb: 0x8B949E),
                    function: ThemeColor(rgb: 0xD2A8FF),
                    attribute: ThemeColor(rgb: 0xFFA657),
                    variable: ThemeColor(rgb: 0xE6EDF3),
                    inserted: ThemeColor(rgb: 0x56D364),
                    deleted: ThemeColor(rgb: 0xF85149)
                )
            )
        case .vesper:
            // Matches pi-rs `vesper.json` (Dark · obsidian & warm amber)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x101010),
                surface: ThemeColor(rgb: 0x171717),
                accent: ThemeColor(rgb: 0xFFC799),
                foreground: ThemeColor(rgb: 0xEAEAEA),
                userBubble: ThemeColor(rgb: 0x241F1A),
                selectionBg: ThemeColor(rgb: 0x2A2724),
                diffAdded: ThemeColor(rgb: 0x99FFE4),
                diffRemoved: ThemeColor(rgb: 0xFF8080),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xFFFFFF),
                    link: ThemeColor(rgb: 0x99FFE4),
                    inlineCode: ThemeColor(rgb: 0xFFC799),
                    inlineCodeBg: ThemeColor(rgb: 0x22201D),
                    quote: ThemeColor(rgb: 0x9C9C9C),
                    quoteBorder: ThemeColor(rgb: 0x525252),
                    hr: ThemeColor(rgb: 0x525252),
                    listBullet: ThemeColor(rgb: 0x737373)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xFFC799),
                    type: ThemeColor(rgb: 0xFFFFFF),
                    string: ThemeColor(rgb: 0x99FFE4),
                    number: ThemeColor(rgb: 0xFFC799),
                    comment: ThemeColor(rgb: 0x737373),
                    function: ThemeColor(rgb: 0xFFE0B5),
                    attribute: ThemeColor(rgb: 0xD4A8FF),
                    variable: ThemeColor(rgb: 0xB8F5E6),
                    inserted: ThemeColor(rgb: 0x99FFE4),
                    deleted: ThemeColor(rgb: 0xFF8080)
                )
            )
        case .forge:
            // Matches pi-rs `forge.json` (Dark · rust copper & glacier blue)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x121316),
                surface: ThemeColor(rgb: 0x181A1F),
                accent: ThemeColor(rgb: 0xF28C57),
                foreground: ThemeColor(rgb: 0xE8E6E1),
                userBubble: ThemeColor(rgb: 0x25201E),
                selectionBg: ThemeColor(rgb: 0x222933),
                diffAdded: ThemeColor(rgb: 0x5CC99B),
                diffRemoved: ThemeColor(rgb: 0xEE6D6B),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xF6F4EF),
                    link: ThemeColor(rgb: 0x62B2DB),
                    inlineCode: ThemeColor(rgb: 0xF5BC69),
                    inlineCodeBg: ThemeColor(rgb: 0x242122),
                    quote: ThemeColor(rgb: 0x90949E),
                    quoteBorder: ThemeColor(rgb: 0x41454F),
                    hr: ThemeColor(rgb: 0x41454F),
                    listBullet: ThemeColor(rgb: 0x525763)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xF28C57),
                    type: ThemeColor(rgb: 0xF5BC69),
                    string: ThemeColor(rgb: 0x7FD6AB),
                    number: ThemeColor(rgb: 0xF4B742),
                    comment: ThemeColor(rgb: 0x666B76),
                    function: ThemeColor(rgb: 0x62B2DB),
                    attribute: ThemeColor(rgb: 0xB58AE0),
                    variable: ThemeColor(rgb: 0x7CCCEB),
                    inserted: ThemeColor(rgb: 0x5CC99B),
                    deleted: ThemeColor(rgb: 0xEE6D6B)
                )
            )
        case .rust:
            // Matches pi-rs `rust.json` (Dark · cast iron, rust & patina)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x151312),
                surface: ThemeColor(rgb: 0x1C1917),
                accent: ThemeColor(rgb: 0xEC6F3C),
                foreground: ThemeColor(rgb: 0xE6DFD5),
                userBubble: ThemeColor(rgb: 0x261D18),
                selectionBg: ThemeColor(rgb: 0x2A231F),
                diffAdded: ThemeColor(rgb: 0x74CF84),
                diffRemoved: ThemeColor(rgb: 0xEF6660),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xF5EFE6),
                    link: ThemeColor(rgb: 0x67B8A8),
                    inlineCode: ThemeColor(rgb: 0xDEA584),
                    inlineCodeBg: ThemeColor(rgb: 0x27201C),
                    quote: ThemeColor(rgb: 0x968D84),
                    quoteBorder: ThemeColor(rgb: 0x47403B),
                    hr: ThemeColor(rgb: 0x47403B),
                    listBullet: ThemeColor(rgb: 0x5C544D)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xEC6F3C),
                    type: ThemeColor(rgb: 0xEAB563),
                    string: ThemeColor(rgb: 0x88CC8A),
                    number: ThemeColor(rgb: 0xF09A6E),
                    comment: ThemeColor(rgb: 0x6E665E),
                    function: ThemeColor(rgb: 0xDEA584),
                    attribute: ThemeColor(rgb: 0xEAB563),
                    variable: ThemeColor(rgb: 0x8EC7BC),
                    inserted: ThemeColor(rgb: 0x74CF84),
                    deleted: ThemeColor(rgb: 0xEF6660)
                )
            )
        case .ink:
            // Matches pi-rs `ink.json` (Dark · sandalwood & celadon)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x131516),
                surface: ThemeColor(rgb: 0x191C1E),
                accent: ThemeColor(rgb: 0x6EC4B8),
                foreground: ThemeColor(rgb: 0xE6E4DD),
                userBubble: ThemeColor(rgb: 0x24211C),
                selectionBg: ThemeColor(rgb: 0x1E2A29),
                diffAdded: ThemeColor(rgb: 0x78C78E),
                diffRemoved: ThemeColor(rgb: 0xE06D6E),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xF3F1EB),
                    link: ThemeColor(rgb: 0x7BB5DC),
                    inlineCode: ThemeColor(rgb: 0x85D6CA),
                    inlineCodeBg: ThemeColor(rgb: 0x1F2728),
                    quote: ThemeColor(rgb: 0x8F9693),
                    quoteBorder: ThemeColor(rgb: 0x414946),
                    hr: ThemeColor(rgb: 0x414946),
                    listBullet: ThemeColor(rgb: 0x505956)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xE0A96D),
                    type: ThemeColor(rgb: 0xD8C79A),
                    string: ThemeColor(rgb: 0x8FD19E),
                    number: ThemeColor(rgb: 0xE0A96D),
                    comment: ThemeColor(rgb: 0x656D6A),
                    function: ThemeColor(rgb: 0x6EC4B8),
                    attribute: ThemeColor(rgb: 0xD8C79A),
                    variable: ThemeColor(rgb: 0x8AC4D0),
                    inserted: ThemeColor(rgb: 0x78C78E),
                    deleted: ThemeColor(rgb: 0xE06D6E)
                )
            )
        case .geist:
            // Matches pi-rs `geist.json` (Dark · monochrome & ice blue)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x0A0A0A),
                surface: ThemeColor(rgb: 0x141416),
                accent: ThemeColor(rgb: 0x52A8FF),
                foreground: ThemeColor(rgb: 0xEDEDED),
                userBubble: ThemeColor(rgb: 0x151E2C),
                selectionBg: ThemeColor(rgb: 0x1C2433),
                diffAdded: ThemeColor(rgb: 0x45D483),
                diffRemoved: ThemeColor(rgb: 0xFF6166),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xFFFFFF),
                    link: ThemeColor(rgb: 0x52A8FF),
                    inlineCode: ThemeColor(rgb: 0x79C0FF),
                    inlineCodeBg: ThemeColor(rgb: 0x1B212B),
                    quote: ThemeColor(rgb: 0xA1A1AA),
                    quoteBorder: ThemeColor(rgb: 0x52525B),
                    hr: ThemeColor(rgb: 0x52525B),
                    listBullet: ThemeColor(rgb: 0x71717A)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x52A8FF),
                    type: ThemeColor(rgb: 0xFFFFFF),
                    string: ThemeColor(rgb: 0x6EE7B7),
                    number: ThemeColor(rgb: 0x79C0FF),
                    comment: ThemeColor(rgb: 0x71717A),
                    function: ThemeColor(rgb: 0xC4B5FD),
                    attribute: ThemeColor(rgb: 0xC4B5FD),
                    variable: ThemeColor(rgb: 0x7DD3FC),
                    inserted: ThemeColor(rgb: 0x45D483),
                    deleted: ThemeColor(rgb: 0xFF6166)
                )
            )
        case .ayu:
            // Matches pi-rs `ayu.json` (Dark · deep navy & amber)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x0F1419),
                surface: ThemeColor(rgb: 0x151B22),
                accent: ThemeColor(rgb: 0xFFB454),
                foreground: ThemeColor(rgb: 0xD0D7DE),
                userBubble: ThemeColor(rgb: 0x211D18),
                selectionBg: ThemeColor(rgb: 0x1D2836),
                diffAdded: ThemeColor(rgb: 0xAAD94C),
                diffRemoved: ThemeColor(rgb: 0xF07178),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xF3F4F5),
                    link: ThemeColor(rgb: 0x59C2FF),
                    inlineCode: ThemeColor(rgb: 0xFF8F40),
                    inlineCodeBg: ThemeColor(rgb: 0x1D242D),
                    quote: ThemeColor(rgb: 0x828E9B),
                    quoteBorder: ThemeColor(rgb: 0x323C48),
                    hr: ThemeColor(rgb: 0x323C48),
                    listBullet: ThemeColor(rgb: 0x4A5564)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xFF8F40),
                    type: ThemeColor(rgb: 0x59C2FF),
                    string: ThemeColor(rgb: 0xAAD94C),
                    number: ThemeColor(rgb: 0xD2A6FF),
                    comment: ThemeColor(rgb: 0x636E7B),
                    function: ThemeColor(rgb: 0xFFB454),
                    attribute: ThemeColor(rgb: 0xF29668),
                    variable: ThemeColor(rgb: 0x95E6CB),
                    inserted: ThemeColor(rgb: 0xAAD94C),
                    deleted: ThemeColor(rgb: 0xF07178)
                )
            )
        case .tokyoNight:
            // Matches pi-rs `tokyo-night.json` (Dark · crisp cobalt & cyan)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x1A1B26),
                surface: ThemeColor(rgb: 0x16161E),
                accent: ThemeColor(rgb: 0x7DCFFF),
                foreground: ThemeColor(rgb: 0xD5DDF8),
                userBubble: ThemeColor(rgb: 0x232A42),
                selectionBg: ThemeColor(rgb: 0x283457),
                diffAdded: ThemeColor(rgb: 0x9ECE6A),
                diffRemoved: ThemeColor(rgb: 0xF7768E),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0x7AA2F7),
                    link: ThemeColor(rgb: 0x7DCFFF),
                    inlineCode: ThemeColor(rgb: 0x73DACA),
                    inlineCodeBg: ThemeColor(rgb: 0x252A40),
                    quote: ThemeColor(rgb: 0x9AA5CE),
                    quoteBorder: ThemeColor(rgb: 0x565F89),
                    hr: ThemeColor(rgb: 0x565F89),
                    listBullet: ThemeColor(rgb: 0x565F89)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xBB9AF7),
                    type: ThemeColor(rgb: 0x2AC3DE),
                    string: ThemeColor(rgb: 0x9ECE6A),
                    number: ThemeColor(rgb: 0xFF9E64),
                    comment: ThemeColor(rgb: 0x6F7BB6),
                    function: ThemeColor(rgb: 0x7AA2F7),
                    attribute: ThemeColor(rgb: 0xE0AF68),
                    variable: ThemeColor(rgb: 0x7DCFFF),
                    inserted: ThemeColor(rgb: 0x9ECE6A),
                    deleted: ThemeColor(rgb: 0xF7768E)
                )
            )
        case .catppuccin:
            // Matches pi-rs `catppuccin.json` (Dark · soft pastel rose & sky)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x1E1E2E),
                surface: ThemeColor(rgb: 0x181825),
                accent: ThemeColor(rgb: 0xCBA6F7),
                foreground: ThemeColor(rgb: 0xDCE3FA),
                userBubble: ThemeColor(rgb: 0x282D46),
                selectionBg: ThemeColor(rgb: 0x313244),
                diffAdded: ThemeColor(rgb: 0xA6E3A1),
                diffRemoved: ThemeColor(rgb: 0xF38BA8),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xB4BEFE),
                    link: ThemeColor(rgb: 0x89DCEB),
                    inlineCode: ThemeColor(rgb: 0x94E2D5),
                    inlineCodeBg: ThemeColor(rgb: 0x2C2D40),
                    quote: ThemeColor(rgb: 0xA6ADC8),
                    quoteBorder: ThemeColor(rgb: 0x6C7086),
                    hr: ThemeColor(rgb: 0x6C7086),
                    listBullet: ThemeColor(rgb: 0x6C7086)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0xCBA6F7),
                    type: ThemeColor(rgb: 0xF9E2AF),
                    string: ThemeColor(rgb: 0xA6E3A1),
                    number: ThemeColor(rgb: 0xFAB387),
                    comment: ThemeColor(rgb: 0x7F849C),
                    function: ThemeColor(rgb: 0x89B4FA),
                    attribute: ThemeColor(rgb: 0x94E2D5),
                    variable: ThemeColor(rgb: 0x89DCEB),
                    inserted: ThemeColor(rgb: 0xA6E3A1),
                    deleted: ThemeColor(rgb: 0xF38BA8)
                )
            )
        case .emerald:
            // Matches pi-rs `emerald.json` (Dark · forest jade & slate)
            return ThemeModePalette(
                background: ThemeColor(rgb: 0x111614),
                surface: ThemeColor(rgb: 0x171D1A),
                accent: ThemeColor(rgb: 0x3ECF8E),
                foreground: ThemeColor(rgb: 0xE6EEE9),
                userBubble: ThemeColor(rgb: 0x172620),
                selectionBg: ThemeColor(rgb: 0x1C2B24),
                diffAdded: ThemeColor(rgb: 0x3ECF8E),
                diffRemoved: ThemeColor(rgb: 0xF87171),
                markdown: ThemeMarkdownColors(
                    heading: ThemeColor(rgb: 0xD1FAE5),
                    link: ThemeColor(rgb: 0x7DD3FC),
                    inlineCode: ThemeColor(rgb: 0x6EE7B7),
                    inlineCodeBg: ThemeColor(rgb: 0x1B2922),
                    quote: ThemeColor(rgb: 0x94A89E),
                    quoteBorder: ThemeColor(rgb: 0x4C5E56),
                    hr: ThemeColor(rgb: 0x4C5E56),
                    listBullet: ThemeColor(rgb: 0x6C8077)
                ),
                syntax: ThemeSyntaxColors(
                    keyword: ThemeColor(rgb: 0x3ECF8E),
                    type: ThemeColor(rgb: 0x93C5FD),
                    string: ThemeColor(rgb: 0xA7F3D0),
                    number: ThemeColor(rgb: 0xFCD34D),
                    comment: ThemeColor(rgb: 0x6C8077),
                    function: ThemeColor(rgb: 0x7DD3FC),
                    attribute: ThemeColor(rgb: 0xA7F3D0),
                    variable: ThemeColor(rgb: 0x5EEAD4),
                    inserted: ThemeColor(rgb: 0x3ECF8E),
                    deleted: ThemeColor(rgb: 0xF87171)
                )
            )
        }
    }
}

// MARK: - Top-level Theme Configuration

struct AppThemeConfiguration: Hashable, Sendable, Codable {
    var preset: AppThemePreset = .default
    /// When set, resolves base Light/Dark palettes from the matching entry in `customPresets`.
    var selectedCustomPresetID: String? = nil
    /// When true, uses macOS System Accent Color for accent-derived tokens (unless overridden).
    var followSystemAccent: Bool = false
    var lightOverrides: ThemeModeOverrides = .init()
    var darkOverrides: ThemeModeOverrides = .init()
    var customPresets: [SavedCustomTheme] = []

    func basePalette(isDark: Bool) -> ThemeModePalette {
        if let customID = selectedCustomPresetID,
           let custom = customPresets.first(where: { $0.id == customID }) {
            return isDark ? custom.dark : custom.light
        }
        return isDark ? preset.darkPalette : preset.lightPalette
    }

    func overrides(isDark: Bool) -> ThemeModeOverrides {
        isDark ? darkOverrides : lightOverrides
    }

    mutating func setOverrides(_ value: ThemeModeOverrides, isDark: Bool) {
        if isDark {
            darkOverrides = value
        } else {
            lightOverrides = value
        }
    }

    func effectiveModePalette(isDark: Bool) -> ThemeModePalette {
        basePalette(isDark: isDark).applying(overrides(isDark: isDark))
    }

    var hasAnyOverrides: Bool {
        !lightOverrides.isEmpty || !darkOverrides.isEmpty
    }

    var activeDisplayName: String {
        if let customID = selectedCustomPresetID,
           let custom = customPresets.first(where: { $0.id == customID }) {
            return custom.name
        }
        return preset.label
    }

    /// Stable hash signature covering every color field so render caches
    /// invalidate automatically on any single-token tweak.
    var cacheSignature: String {
        var hasher = Hasher()
        hasher.combine(preset)
        hasher.combine(selectedCustomPresetID)
        hasher.combine(followSystemAccent)
        hasher.combine(lightOverrides)
        hasher.combine(darkOverrides)
        if let customID = selectedCustomPresetID,
           let custom = customPresets.first(where: { $0.id == customID }) {
            hasher.combine(custom)
        }
        return String(UInt64(bitPattern: Int64(hasher.finalize())), radix: 36)
    }

    /// Curated accent swatches offered in the Color Studio quick picker.
    static let accentSwatches: [(name: String, light: ThemeColor, dark: ThemeColor)] = [
        ("Pie Blue", ThemeColor(rgb: 0x007AFF), ThemeColor(rgb: 0x3B9EFF)),
        ("Amber", ThemeColor(rgb: 0xB45309), ThemeColor(rgb: 0xFFC799)),
        ("Copper", ThemeColor(rgb: 0xB3451C), ThemeColor(rgb: 0xF28C57)),
        ("Emerald", ThemeColor(rgb: 0x059669), ThemeColor(rgb: 0x3ECF8E)),
        ("Celadon", ThemeColor(rgb: 0x0D9488), ThemeColor(rgb: 0x6EC4B8)),
        ("Cyan", ThemeColor(rgb: 0x0284C7), ThemeColor(rgb: 0x7DCFFF)),
        ("Lavender", ThemeColor(rgb: 0x8839EF), ThemeColor(rgb: 0xCBA6F7)),
        ("Rose", ThemeColor(rgb: 0xE11D48), ThemeColor(rgb: 0xFB7185))
    ]

    /// Curated canvas background swatches for quick Light / Dark switching.
    static func canvasSwatches(isDark: Bool) -> [(name: String, background: ThemeColor, surface: ThemeColor)] {
        if isDark {
            return [
                ("Graphite", ThemeColor(rgb: 0x171717), ThemeColor(rgb: 0x1E1E1E)),
                ("Pure Black", ThemeColor(rgb: 0x000000), ThemeColor(rgb: 0x0E0E10)),
                ("Obsidian", ThemeColor(rgb: 0x101010), ThemeColor(rgb: 0x171717)),
                ("Ayu Navy", ThemeColor(rgb: 0x0F1419), ThemeColor(rgb: 0x151B22)),
                ("Cast Iron", ThemeColor(rgb: 0x151312), ThemeColor(rgb: 0x1C1917)),
                ("Tokyo Night", ThemeColor(rgb: 0x1A1B26), ThemeColor(rgb: 0x16161E))
            ]
        }
        return [
            ("Pure White", ThemeColor(rgb: 0xFFFFFF), ThemeColor(rgb: 0xFAFAFA)),
            ("Paper Light", ThemeColor(rgb: 0xFFFCF0), ThemeColor(rgb: 0xF2F0E5)),
            ("Atelier", ThemeColor(rgb: 0xF7F4EE), ThemeColor(rgb: 0xEFEAE0)),
            ("Parchment", ThemeColor(rgb: 0xEFECE4), ThemeColor(rgb: 0xE4DFD4)),
            ("Catppuccin", ThemeColor(rgb: 0xEFF1F5), ThemeColor(rgb: 0xE6E9EF))
        ]
    }
}

// MARK: - Contrast Diagnostics

struct ThemeContrastReport: Equatable, Sendable {
    var textOnBackground: Double
    var accentOnBackground: Double
    var backgroundLuminance: Double
    var isDarkTrack: Bool

    var isTextContrastLow: Bool { textOnBackground < 4.5 }
    var isAccentContrastLow: Bool { accentOnBackground < 3.0 }
    var isTrackPolarityInverted: Bool {
        isDarkTrack ? (backgroundLuminance > 0.35) : (backgroundLuminance < 0.45)
    }
    var hasAnyWarning: Bool {
        isTextContrastLow || isAccentContrastLow || isTrackPolarityInverted
    }
}

// MARK: - Fully Resolved Theme Snapshot (Consumed by All 6 Render Surfaces)

struct ResolvedThemePalette: Equatable, Sendable {
    var isDark: Bool
    var signature: String
    var mode: ThemeModePalette

    // Core semantic colors
    var background: ThemeColor
    var elevated: ThemeColor
    var composerFill: ThemeColor
    var composerContextFill: ThemeColor
    var settingsCard: ThemeColor
    var codeBg: ThemeColor
    var tooltipBg: ThemeColor

    var foreground: ThemeColor
    var accent: ThemeColor
    var accentForeground: ThemeColor
    var userBubble: ThemeColor
    var selectionBg: ThemeColor
    var diffAdded: ThemeColor
    var diffRemoved: ThemeColor
    var markdown: ThemeMarkdownColors
    var syntax: ThemeSyntaxColors

    // Derived borders / neutral surfaces
    var cardStroke: ThemeColor
    var railSelection: ThemeColor
    var lineHighlight: ThemeColor
    var invisibles: ThemeColor

    // Terminal
    var terminalBackground: ThemeColor
    var terminalForeground: ThemeColor
    var terminalCursor: ThemeColor
    var terminalCursorText: ThemeColor
    var terminalSelectionBackground: ThemeColor
    var terminalSelectionForeground: ThemeColor
    var terminalANSI16: [ThemeColor]

    // Contrast report for Settings Color Studio guardrails
    var contrast: ThemeContrastReport

    // MARK: - Resolution

    static func resolve(
        configuration: AppThemeConfiguration,
        isDark: Bool,
        systemAccent: ThemeColor? = nil
    ) -> ResolvedThemePalette {
        let baseMode = configuration.basePalette(isDark: isDark)
        var mode = configuration.effectiveModePalette(isDark: isDark)
        let overrides = configuration.overrides(isDark: isDark)
        if configuration.followSystemAccent, overrides.accent == nil, let systemAccent {
            mode.accent = systemAccent
        }
        // Keep Markdown links coupled to accent on presets whose base link equals base accent
        // (such as Default & Pure Black), while preserving intentional dual-hue presets like Vesper/Forge.
        if overrides.mdLink == nil, baseMode.markdown.link == baseMode.accent {
            mode.markdown.link = mode.accent
        }

        let bg = mode.background
        let elevated = mode.surface
        let fg = mode.foreground
        let accent = mode.accent
        let accentFg = accent.bestContrastingText()

        let composerFill: ThemeColor
        let composerContextFill: ThemeColor
        let settingsCard: ThemeColor
        let codeBg: ThemeColor
        let tooltipBg: ThemeColor
        let cardStroke: ThemeColor
        let railSelection: ThemeColor
        let lineHighlight: ThemeColor
        let invisibles: ThemeColor

        if isDark {
            let isOriginalDarkDefault = bg.rgb == 0x171717 && elevated.rgb == 0x1E1E1E
            let pureBlackDefault = bg.rgb == 0x000000 && elevated.rgb == 0x0E0E10
            let pureBlackLift = bg.rgb == 0x000000
            let elevatedIsDarker = elevated.relativeLuminance < bg.relativeLuminance
            composerFill = isOriginalDarkDefault
                ? ThemeColor(rgb: 0x262626)
                : (pureBlackDefault
                    ? ThemeColor(rgb: 0x161618)
                    : (elevatedIsDarker ? bg.blended(with: .white, fraction: 0.055) : elevated.blended(with: .white, fraction: 0.045)))
            composerContextFill = isOriginalDarkDefault ? ThemeColor(rgb: 0x1F1F1F) : bg.blended(with: elevated, fraction: 0.72)
            settingsCard = elevatedIsDarker ? bg.blended(with: .white, fraction: 0.045) : elevated
            codeBg = elevated
            tooltipBg = isOriginalDarkDefault ? ThemeColor(rgb: 0x2A2A2C) : settingsCard.blended(with: .white, fraction: 0.075)
            cardStroke = isOriginalDarkDefault ? ThemeColor(rgb: 0x3C3C3C) : settingsCard.blended(with: .white, fraction: pureBlackLift ? 0.16 : 0.14)
            railSelection = isOriginalDarkDefault ? ThemeColor(rgb: 0x444444) : settingsCard.blended(with: .white, fraction: 0.18)
            lineHighlight = isOriginalDarkDefault ? ThemeColor(rgb: 0x222222) : bg.blended(with: .white, fraction: 0.06)
            invisibles = isOriginalDarkDefault ? ThemeColor(rgb: 0x505056) : bg.blended(with: fg, fraction: 0.28)
        } else {
            let isOriginalLightDefault = bg.rgb == 0xFFFFFF && elevated.rgb == 0xFAFAFA
            composerFill = isOriginalLightDefault
                ? ThemeColor(rgb: 0xFFFFFF)
                : (overrides.surface != nil
                    ? elevated.blended(with: bg, fraction: 0.25)
                    : elevated.blended(with: bg, fraction: 0.50))
            composerContextFill = isOriginalLightDefault ? ThemeColor(rgb: 0xF5F5F5) : bg.blended(with: .black, fraction: 0.038)
            settingsCard = isOriginalLightDefault
                ? ThemeColor(rgb: 0xFFFFFF)
                : (overrides.surface != nil ? elevated : bg.blended(with: .white, fraction: 0.45))
            codeBg = isOriginalLightDefault ? ThemeColor(rgb: 0xF6F7F9) : bg.blended(with: elevated, fraction: 0.85)
            tooltipBg = isOriginalLightDefault ? ThemeColor(rgb: 0xFFFFFF) : bg.blended(with: .white, fraction: 0.80)
            cardStroke = isOriginalLightDefault ? ThemeColor(rgb: 0xE5E5E5) : bg.blended(with: .black, fraction: 0.11)
            railSelection = isOriginalLightDefault ? ThemeColor(rgb: 0xE5E5E5) : bg.blended(with: .black, fraction: 0.105)
            lineHighlight = isOriginalLightDefault ? ThemeColor(rgb: 0xF5F5F7) : bg.blended(with: .black, fraction: 0.035)
            invisibles = isOriginalLightDefault ? ThemeColor(rgb: 0xC4C4C8) : bg.blended(with: fg, fraction: 0.25)
        }

        let resolvedSelectionBg: ThemeColor
        if overrides.accent != nil || configuration.followSystemAccent {
            resolvedSelectionBg = isDark
                ? accent.blended(with: bg, fraction: 0.65)
                : accent.blended(with: bg, fraction: 0.76)
        } else if let presetSel = mode.selectionBg {
            resolvedSelectionBg = presetSel
        } else {
            resolvedSelectionBg = isDark
                ? accent.blended(with: bg, fraction: 0.65)
                : accent.blended(with: bg, fraction: 0.76)
        }

        let termBg = mode.terminalBackground ?? bg
        let termFg = mode.terminalForeground ?? fg
        let termCursor = mode.terminalCursor ?? termFg
        let termCursorText = termCursor.bestContrastingText(
            light: .white,
            dark: bg.relativeLuminance < 0.25 ? bg : ThemeColor(rgb: 0x171717)
        )
        let termSelBg = resolvedSelectionBg
        let termSelFg = termSelBg.bestContrastingText()
        let ansi16: [ThemeColor]
        if let customANSI = mode.terminalANSI, customANSI.count == 16 {
            ansi16 = customANSI
        } else {
            ansi16 = isDark ? Self.defaultDarkANSI16 : Self.defaultLightANSI16
        }

        let contrast = ThemeContrastReport(
            textOnBackground: fg.contrastRatio(against: bg),
            accentOnBackground: accent.contrastRatio(against: bg),
            backgroundLuminance: bg.relativeLuminance,
            isDarkTrack: isDark
        )

        var sigHasher = Hasher()
        sigHasher.combine(configuration.cacheSignature)
        sigHasher.combine(isDark)
        sigHasher.combine(accent.rgb)
        let signature = "\(isDark ? "d" : "l"):\(String(UInt64(bitPattern: Int64(sigHasher.finalize())), radix: 36))"

        return ResolvedThemePalette(
            isDark: isDark,
            signature: signature,
            mode: mode,
            background: bg,
            elevated: elevated,
            composerFill: composerFill,
            composerContextFill: composerContextFill,
            settingsCard: settingsCard,
            codeBg: codeBg,
            tooltipBg: tooltipBg,
            foreground: fg,
            accent: accent,
            accentForeground: accentFg,
            userBubble: mode.userBubble,
            selectionBg: resolvedSelectionBg,
            diffAdded: mode.diffAdded,
            diffRemoved: mode.diffRemoved,
            markdown: mode.markdown,
            syntax: mode.syntax,
            cardStroke: cardStroke,
            railSelection: railSelection,
            lineHighlight: lineHighlight,
            invisibles: invisibles,
            terminalBackground: termBg,
            terminalForeground: termFg,
            terminalCursor: termCursor,
            terminalCursorText: termCursorText,
            terminalSelectionBackground: termSelBg,
            terminalSelectionForeground: termSelFg,
            terminalANSI16: ansi16,
            contrast: contrast
        )
    }

    // MARK: - Derived NSColor / CSS helpers

    var backgroundNSColor: NSColor { background.nsColor() }
    var elevatedNSColor: NSColor { elevated.nsColor() }
    var foregroundNSColor: NSColor { foreground.nsColor() }
    var accentNSColor: NSColor { accent.nsColor() }

    var selectionRGBA: (r: Double, g: Double, b: Double, a: Double) {
        if isDark {
            return (accent.red, accent.green, accent.blue, 0.34)
        }
        return (accent.red, accent.green, accent.blue, 0.22)
    }

    var selectionCSS: String {
        selectionBg.cssRGBA(alpha: isDark ? 0.72 : 0.78)
    }

    var userBubbleNSColor: NSColor {
        userBubble.nsColor(alpha: 1.0)
    }

    var userBubbleCSS: String {
        userBubble.hexString
    }

    var secondaryForegroundCSS: String {
        foreground.cssRGBA(alpha: isDark ? 0.62 : 0.58)
    }

    var tertiaryForegroundCSS: String {
        foreground.cssRGBA(alpha: isDark ? 0.40 : 0.40)
    }

    var borderCSS: String {
        (isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: isDark ? 0.11 : 0.095)
    }

    var borderSubtleCSS: String {
        (isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: isDark ? 0.065 : 0.06)
    }

    var hoverBgCSS: String {
        (isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: isDark ? 0.08 : 0.055)
    }

    var codeHeaderBgCSS: String {
        (isDark ? ThemeColor.white : ThemeColor.black).cssRGBA(alpha: isDark ? 0.045 : 0.032)
    }

    var inlineCodeBgCSS: String {
        markdown.inlineCodeBg.hexString
    }

    var accentSoftCSS: String {
        accent.cssRGBA(alpha: isDark ? 0.18 : 0.12)
    }

    var mdLinkSoftCSS: String {
        markdown.link.cssRGBA(alpha: isDark ? 0.18 : 0.12)
    }

    var diffAddedBgCSS: String {
        diffAdded.cssRGBA(alpha: isDark ? 0.15 : 0.11)
    }

    var diffRemovedBgCSS: String {
        diffRemoved.cssRGBA(alpha: isDark ? 0.15 : 0.11)
    }

    var quoteTint: ThemeColor {
        isDark
            ? accent.blended(with: .white, fraction: 0.22)
            : accent.blended(with: .black, fraction: 0.24)
    }

    /// Unified 16-color ANSI palette shared across SwiftTerm PTY and bash output renderer.
    static let defaultDarkANSI16: [ThemeColor] = [
        ThemeColor(rgb: 0x3C3E44), // 0 black (legible dark gray)
        ThemeColor(rgb: 0xE06C75), // 1 red
        ThemeColor(rgb: 0x7EC699), // 2 green
        ThemeColor(rgb: 0xE5C07B), // 3 yellow
        ThemeColor(rgb: 0x61AFEF), // 4 blue
        ThemeColor(rgb: 0xC678DD), // 5 magenta
        ThemeColor(rgb: 0x56B6C2), // 6 cyan
        ThemeColor(rgb: 0xD4D4D4), // 7 white
        ThemeColor(rgb: 0x6E737D), // 8 bright black
        ThemeColor(rgb: 0xF28B94), // 9 bright red
        ThemeColor(rgb: 0x98D8B1), // 10 bright green
        ThemeColor(rgb: 0xF0D196), // 11 bright yellow
        ThemeColor(rgb: 0x7CC2FA), // 12 bright blue
        ThemeColor(rgb: 0xD99BE8), // 13 bright magenta
        ThemeColor(rgb: 0x76D0DC), // 14 bright cyan
        ThemeColor(rgb: 0xFFFFFF)  // 15 bright white
    ]

    static let defaultLightANSI16: [ThemeColor] = [
        ThemeColor(rgb: 0x1A1A1A), // 0 black
        ThemeColor(rgb: 0xC72E36), // 1 red
        ThemeColor(rgb: 0x1F7A3E), // 2 green
        ThemeColor(rgb: 0x9A6700), // 3 yellow
        ThemeColor(rgb: 0x0969DA), // 4 blue
        ThemeColor(rgb: 0x8250DF), // 5 magenta
        ThemeColor(rgb: 0x0E7C86), // 6 cyan
        ThemeColor(rgb: 0x57606A), // 7 white
        ThemeColor(rgb: 0x6E7781), // 8 bright black
        ThemeColor(rgb: 0xCF222E), // 9 bright red
        ThemeColor(rgb: 0x1A7F37), // 10 bright green
        ThemeColor(rgb: 0xBF8700), // 11 bright yellow
        ThemeColor(rgb: 0x218BFF), // 12 bright blue
        ThemeColor(rgb: 0xA475F9), // 13 bright magenta
        ThemeColor(rgb: 0x1B9AAA), // 14 bright cyan
        ThemeColor(rgb: 0x24292F)  // 15 bright white
    ]
}
