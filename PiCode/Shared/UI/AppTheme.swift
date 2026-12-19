//
//  AppTheme.swift
//  PiCode
//
//  PiCode's background palette.
//
//  The light appearance keeps the system's own window backgrounds. The dark
//  appearance uses two flat greys, so that stacked surfaces stay legible without
//  leaning on vibrancy:
//
//    - `background` — #171717. The base the app sits on: the transcript, the
//      content header's band, the terminal panel, the package browser.
//    - `elevated`   — #1E1E1E. One step above the base, for the columns and
//      cards laid on top of it: the sidebar, the inspector, the settings cards.
//
//  Both resolve per appearance through `NSColor(name:)`, so a single view has no
//  `colorScheme` checks and the two values live in exactly one place.
//

import AppKit
import SwiftUI

enum AppTheme {
    /// The base background: #171717 in the dark appearance, the system's text
    /// background in the light one.
    static let background = adaptive(dark: 0x171717, light: NSColor(white: 1, alpha: 1))

    /// A surface one step above the base: #1E1E1E in the dark appearance, the
    /// system's text background in the light one.
    static let elevated = adaptive(dark: 0x1E1E1E, light: NSColor(white: 0.98, alpha: 1))

    /// The composer box: #262626 in the dark appearance and pure white in the
    /// light one, one gentle step above the elevated surface.
    static let composerFill = adaptive(
        dark: 0x262626,
        light: NSColor(white: 1, alpha: 1)
    )

    /// The composer's top inner highlight: a faint 1px sheen along the upper
    /// edge in dark mode and a crisp highlight in light mode.
    static let composerTopHighlight = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07)
            : NSColor(white: 1, alpha: 0.6)
    })

    /// The composer's outline: a faint light edge on the dark box, a grey
    /// hairline on the white one.
    static let composerStroke = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.04)
            : NSColor(white: 0, alpha: 0.10)
    })

    /// The composer's drop shadow: deep on dark, soft on light.
    static let composerShadow = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0, alpha: 0.25)
            : NSColor(white: 0, alpha: 0.07)
    })

    /// The composer's disabled send circle: soft neutral pill calibrated for
    /// macOS's `.disabled(true)` dimming so the glyph stays legible in both
    /// light and dark appearances.
    static let composerSendDisabledFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.22)
            : NSColor(white: 0, alpha: 0.20)
    })

    /// The emphasised pill button: white on dark, near-black on light.
    static let prominentPillFill = adaptive(dark: 0xFFFFFF, light: NSColor(white: 0.1, alpha: 1))
    static let prominentPillText = adaptive(dark: 0x111111, light: NSColor(white: 1, alpha: 1))

    /// The cards on a settings page: a step above the page in the dark
    /// appearance, white with a hairline in the light one.
    static let settingsCard = adaptive(dark: 0x1E1E1E, light: NSColor(white: 1, alpha: 1))

    /// The selected pill/control fill in the sidebar footer and inspector.
    static let railSelection = adaptive(dark: 0x444444, light: NSColor(white: 0.898, alpha: 1))

    /// The context strip the composer sits on (project, runtime, branch).
    static let composerContextFill = adaptive(dark: 0x1F1F1F, light: NSColor(white: 0.96, alpha: 1))

    /// The hairline around the content card and between its panes.
    static let cardStroke = adaptive(dark: 0x3c3c3c, light: NSColor(white: 0.90, alpha: 1))

    /// The pill behind an inline code span: a low-opacity tint so dense prose
    /// lists stay legible without competing with surrounding text.
    static let inlineCodeFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07)
            : NSColor(white: 0, alpha: 0.05)
    })

    /// Low-saturation Pierre / T3 Code-inspired diff fills, continuous gutter
    /// strips, and intra-line word highlight tokens (non-stacked).
    static let diffAddedFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.16, green: 0.56, blue: 0.30, alpha: 0.13)
            : NSColor(srgbRed: 0.12, green: 0.62, blue: 0.28, alpha: 0.085)
    })

    static let diffRemovedFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.78, green: 0.24, blue: 0.27, alpha: 0.13)
            : NSColor(srgbRed: 0.82, green: 0.18, blue: 0.22, alpha: 0.085)
    })

    static let diffAddedGutterFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.16, green: 0.56, blue: 0.30, alpha: 0.22)
            : NSColor(srgbRed: 0.12, green: 0.62, blue: 0.28, alpha: 0.145)
    })

    static let diffRemovedGutterFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.78, green: 0.24, blue: 0.27, alpha: 0.22)
            : NSColor(srgbRed: 0.82, green: 0.18, blue: 0.22, alpha: 0.145)
    })

    static let diffContextGutterFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.024)
            : NSColor(white: 0, alpha: 0.022)
    })

    /// Selection band tokens when selecting a line or multi-line range for a review comment.
    static let diffSelectionFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.25, green: 0.50, blue: 0.92, alpha: 0.18)
            : NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 0.10)
    })

    static let diffSelectionGutterFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.25, green: 0.50, blue: 0.92, alpha: 0.30)
            : NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 0.17)
    })

    static let diffSelectionAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.40, green: 0.64, blue: 1.0, alpha: 0.92)
            : NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 0.85)
    })

    /// Native-feeling character-level selection fill inside diff code lines.
    static let diffTextSelectionFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.24, green: 0.48, blue: 0.86, alpha: 0.46)
            : NSColor(srgbRed: 0.20, green: 0.50, blue: 0.96, alpha: 0.26)
    })

    /// Higher-contrast intra-line word diff fills layered on top of line fills.
    static let diffAddedWordFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.20, green: 0.68, blue: 0.36, alpha: 0.34)
            : NSColor(srgbRed: 0.13, green: 0.60, blue: 0.28, alpha: 0.24)
    })

    static let diffRemovedWordFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.85, green: 0.28, blue: 0.30, alpha: 0.34)
            : NSColor(srgbRed: 0.80, green: 0.18, blue: 0.20, alpha: 0.24)
    })

    static let diffAddedAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.39, green: 0.69, blue: 0.48, alpha: 1)
            : NSColor(srgbRed: 0.15, green: 0.52, blue: 0.28, alpha: 1)
    })

    static let diffRemovedAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.80, green: 0.40, blue: 0.42, alpha: 1)
            : NSColor(srgbRed: 0.72, green: 0.20, blue: 0.22, alpha: 1)
    })

    /// A hovered or active row in the sidebar: a faint lift of the primary
    /// colour, a touch lighter in the light appearance so it reads as a tint of
    /// the column rather than a grey block.
    static let sidebarRowHighlight = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08)
            : NSColor(white: 0, alpha: 0.055)
    })

    /// The icon on an error notice: red in the dark appearance, the label colour
    /// in the light one.
    static let errorCardIcon = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.systemRed
            : NSColor.labelColor
    })

    /// `adaptive`, at `alpha` opacity in both appearances.
    static func translucent(dark: UInt32, light: NSColor, alpha: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(rgb: dark).withAlphaComponent(alpha)
                : light.withAlphaComponent(alpha)
        })
    }

    /// `dark` in the dark appearance, `light` in the light one. The provider is
    /// consulted every time AppKit needs the colour, so a system appearance
    /// change repaints without PiCode tracking it.
    static func adaptive(dark: UInt32, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(rgb: dark)
                : light
        })
    }
}

extension NSColor {
    /// An opaque sRGB colour from `0xRRGGBB`.
    convenience init(rgb: UInt32) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }
}
