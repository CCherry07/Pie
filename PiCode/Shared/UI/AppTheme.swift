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
    static let composerTopHighlight = dynamic(
        dark: NSColor(white: 1, alpha: 0.07),
        light: NSColor(white: 1, alpha: 0.6)
    )

    /// The composer's outline: a faint light edge on the dark box, a grey
    /// hairline on the white one.
    static let composerStroke = dynamic(
        dark: NSColor(white: 1, alpha: 0.04),
        light: NSColor(white: 0, alpha: 0.10)
    )

    /// The composer's drop shadow: deep on dark, soft on light.
    static let composerShadow = dynamic(
        dark: NSColor(white: 0, alpha: 0.25),
        light: NSColor(white: 0, alpha: 0.07)
    )

    /// The composer's disabled send circle: soft neutral pill calibrated for
    /// macOS's `.disabled(true)` dimming so the glyph stays legible in both
    /// light and dark appearances.
    static let composerSendDisabledFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.22),
        light: NSColor(white: 0, alpha: 0.20)
    )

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
    static let inlineCodeFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.07),
        light: NSColor(white: 0, alpha: 0.05)
    )

    /// Low-saturation Pierre / T3 Code-inspired diff fills, continuous gutter
    /// strips, and intra-line word highlight tokens (non-stacked).
    static let diffAddedFill = dynamic(
        dark: NSColor(srgbRed: 0.16, green: 0.56, blue: 0.30, alpha: 0.13),
        light: NSColor(srgbRed: 0.12, green: 0.62, blue: 0.28, alpha: 0.085)
    )

    static let diffRemovedFill = dynamic(
        dark: NSColor(srgbRed: 0.78, green: 0.24, blue: 0.27, alpha: 0.13),
        light: NSColor(srgbRed: 0.82, green: 0.18, blue: 0.22, alpha: 0.085)
    )

    static let diffAddedGutterFill = dynamic(
        dark: NSColor(srgbRed: 0.16, green: 0.56, blue: 0.30, alpha: 0.22),
        light: NSColor(srgbRed: 0.12, green: 0.62, blue: 0.28, alpha: 0.145)
    )

    static let diffRemovedGutterFill = dynamic(
        dark: NSColor(srgbRed: 0.78, green: 0.24, blue: 0.27, alpha: 0.22),
        light: NSColor(srgbRed: 0.82, green: 0.18, blue: 0.22, alpha: 0.145)
    )

    static let diffContextGutterFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.024),
        light: NSColor(white: 0, alpha: 0.022)
    )

    /// Selection band tokens when selecting a line or multi-line range for a review comment.
    static let diffSelectionFill = dynamic(
        dark: NSColor(srgbRed: 0.25, green: 0.50, blue: 0.92, alpha: 0.18),
        light: NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 0.10)
    )

    static let diffSelectionGutterFill = dynamic(
        dark: NSColor(srgbRed: 0.25, green: 0.50, blue: 0.92, alpha: 0.30),
        light: NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 0.17)
    )

    static let diffSelectionAccent = dynamic(
        dark: NSColor(srgbRed: 0.40, green: 0.64, blue: 1.0, alpha: 0.92),
        light: NSColor(srgbRed: 0.16, green: 0.45, blue: 0.92, alpha: 0.85)
    )

    /// Native-feeling character-level selection fill inside diff code lines.
    static let diffTextSelectionFill = dynamic(
        dark: NSColor(srgbRed: 0.24, green: 0.48, blue: 0.86, alpha: 0.46),
        light: NSColor(srgbRed: 0.20, green: 0.50, blue: 0.96, alpha: 0.26)
    )

    /// Higher-contrast intra-line word diff fills layered on top of line fills.
    static let diffAddedWordFill = dynamic(
        dark: NSColor(srgbRed: 0.20, green: 0.68, blue: 0.36, alpha: 0.34),
        light: NSColor(srgbRed: 0.13, green: 0.60, blue: 0.28, alpha: 0.24)
    )

    static let diffRemovedWordFill = dynamic(
        dark: NSColor(srgbRed: 0.85, green: 0.28, blue: 0.30, alpha: 0.34),
        light: NSColor(srgbRed: 0.80, green: 0.18, blue: 0.20, alpha: 0.24)
    )

    static let diffAddedAccent = dynamic(
        dark: NSColor(srgbRed: 0.39, green: 0.69, blue: 0.48, alpha: 1),
        light: NSColor(srgbRed: 0.15, green: 0.52, blue: 0.28, alpha: 1)
    )

    static let diffRemovedAccent = dynamic(
        dark: NSColor(srgbRed: 0.80, green: 0.40, blue: 0.42, alpha: 1),
        light: NSColor(srgbRed: 0.72, green: 0.20, blue: 0.22, alpha: 1)
    )

    /// A hovered or active row in the sidebar: a faint lift of the primary
    /// colour, a touch lighter in the light appearance so it reads as a tint of
    /// the column rather than a grey block.
    static let sidebarRowHighlight = dynamic(
        dark: NSColor(white: 1, alpha: 0.08),
        light: NSColor(white: 0, alpha: 0.055)
    )

    /// Subtle translucent grouped card surface inside macOS 27 Liquid Glass
    /// popovers (Control Center / Settings popover hierarchy).
    static let popoverCardFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.055),
        light: NSColor(white: 0, alpha: 0.036)
    )

    /// Delicate inner hairline border around popover grouped cards and search wells.
    static let popoverCardStroke = dynamic(
        dark: NSColor(white: 1, alpha: 0.09),
        light: NSColor(white: 0, alpha: 0.065)
    )

    /// Translucent control well inside popovers (icon badges, circular back button,
    /// search capsule, metadata pills).
    static let popoverControlFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.085),
        light: NSColor(white: 0, alpha: 0.055)
    )

    /// Hover highlight for interactive rows and buttons inside macOS 27 popovers.
    static let popoverRowHover = dynamic(
        dark: NSColor(white: 1, alpha: 0.095),
        light: NSColor(white: 0, alpha: 0.06)
    )

    /// Ultra-soft inset separator line inside Liquid Glass popovers.
    static let popoverDivider = dynamic(
        dark: NSColor(white: 1, alpha: 0.09),
        light: NSColor(white: 0, alpha: 0.075)
    )

    /// Subtle pill fill behind carried quote / annotation context chips in the composer.
    static let promptContextPillFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.085),
        light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.048)
    )

    /// Hover state for carried context pills in the composer.
    static let promptContextPillHoverFill = dynamic(
        dark: NSColor(white: 1, alpha: 0.13),
        light: NSColor(srgbRed: 0.0, green: 0.0, blue: 0.0, alpha: 0.078)
    )

    /// Crisp slate-blue foreground for carried quote / annotation pills in the composer.
    static let promptContextQuoteTint = dynamic(
        dark: NSColor(srgbRed: 0.48, green: 0.74, blue: 1.0, alpha: 1.0),
        light: NSColor(srgbRed: 0.11, green: 0.35, blue: 0.62, alpha: 1.0)
    )

    /// The icon on an error notice: red in the dark appearance, the label colour
    /// in the light one.
    static let errorCardIcon = dynamic(
        dark: NSColor.systemRed,
        light: NSColor.labelColor
    )

    /// Pre-allocates both `NSColor` values once outside the appearance provider
    /// closure so dynamic color resolution performs zero heap allocations per draw.
    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    /// `adaptive`, at `alpha` opacity in both appearances.
    static func translucent(dark: UInt32, light: NSColor, alpha: CGFloat) -> Color {
        dynamic(
            dark: NSColor(rgb: dark).withAlphaComponent(alpha),
            light: light.withAlphaComponent(alpha)
        )
    }

    /// `dark` in the dark appearance, `light` in the light one. The provider is
    /// consulted every time AppKit needs the colour, so a system appearance
    /// change repaints without PiCode tracking it.
    static func adaptive(dark: UInt32, light: NSColor) -> Color {
        dynamic(dark: NSColor(rgb: dark), light: light)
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
