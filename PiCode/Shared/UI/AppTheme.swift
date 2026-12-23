//
//  AppTheme.swift
//  PiCode
//
//  Runtime-configurable adaptive color engine backed by `ThemePalette`.
//
//  Every token resolves per appearance (`light` vs `dark`) through a pre-allocated
//  `DynamicColorBank` of `NSColor(name:)` providers:
//   - Zero heap allocations during draw passes.
//   - Changing presets or custom color overrides swaps in a fresh `DynamicColorBank`
//     (new `NSColor` identities) alongside `appearanceRevision`, guaranteeing every
//     SwiftUI surface and AppKit control repaints immediately.
//   - All colors materialize in sRGB (never grayscale) so CoreText, MinimapView,
//     and CSS serialization behave identically across every render surface.
//

import AppKit
import SwiftUI

private final class DynamicColorBank: @unchecked Sendable {
    let light: ResolvedThemePalette
    let dark: ResolvedThemePalette

    // MARK: - Core surfaces & ink
    let background: Color
    let elevated: Color
    let foreground: Color
    let secondaryForeground: Color
    let codeBlockBackground: Color
    let userBubble: Color

    // MARK: - Brand / accent
    let accent: Color
    let accentNSColor: NSColor
    let accentSoft: Color
    let accentForeground: Color

    // MARK: - Composer chrome
    let composerFill: Color
    let composerInnerCardFill: Color
    let composerOuterCradleFill: Color
    let composerOuterCradleFocusedFill: Color
    let composerOuterCradleStroke: Color
    let composerOuterCradleFocusedStroke: Color
    let composerTopHighlight: Color
    let composerStroke: Color
    let composerFocusedStroke: Color
    let composerGhostHoverFill: Color
    let composerControlFill: Color
    let composerControlHoverFill: Color
    let composerControlStrokeTop: Color
    let composerControlStroke: Color
    let composerControlHoverStroke: Color
    let composerSendActiveFill: Color
    let composerSendActiveHoverFill: Color
    let composerSendActiveForeground: Color
    let composerControlText: Color
    let composerControlTextSecondary: Color
    let composerControlIcon: Color
    let composerControlIconMuted: Color
    let composerShadow: Color
    let composerFocusedShadow: Color
    let composerTrustTint: Color
    let composerEffortMinimalTint: Color
    let composerEffortMediumTint: Color
    let composerEffortHighTint: Color
    let composerEffortPeakTint: Color
    let composerEffortPeakAccent: Color
    let composerContextRingTint: Color
    let composerPermissionPlanTint: Color
    let composerPermissionDontAskTint: Color
    let composerPermissionAskTint: Color
    let composerPermissionAcceptEditsTint: Color
    let composerPermissionAutoTint: Color
    let composerPermissionBypassTint: Color
    let composerSendDisabledFill: Color
    let composerSendDisabledForeground: Color
    let prominentPillFill: Color
    let prominentPillText: Color
    let settingsCard: Color
    let railSelection: Color
    let composerContextFill: Color
    let cardStroke: Color
    let inlineCodeFill: Color

    // MARK: - Diff & selection
    let diffAddedFill: Color
    let diffRemovedFill: Color
    let diffAddedGutterFill: Color
    let diffRemovedGutterFill: Color
    let diffContextGutterFill: Color
    let diffSelectionFill: Color
    let diffSelectionGutterFill: Color
    let diffSelectionAccent: Color
    let diffTextSelectionFill: Color
    let diffAddedWordFill: Color
    let diffRemovedWordFill: Color
    let diffAddedAccent: Color
    let diffRemovedAccent: Color

    // MARK: - Sidebar & popovers
    let sidebarRowHighlight: Color
    let popoverCardFill: Color
    let popoverCardStroke: Color
    let popoverControlFill: Color
    let popoverRowHover: Color
    let popoverDivider: Color
    let promptContextPillFill: Color
    let promptContextPillHoverFill: Color
    let promptContextQuoteTint: Color
    let errorCardIcon: Color

    init(light: ResolvedThemePalette, dark: ResolvedThemePalette) {
        self.light = light
        self.dark = dark

        func makeNS(dark d: NSColor, light l: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? d : l
            }
        }
        func make(dark d: NSColor, light l: NSColor) -> Color {
            Color(nsColor: makeNS(dark: d, light: l))
        }

        let darkInk = dark.foreground
        let lightInk = light.foreground

        // Core surfaces & ink
        background = make(dark: dark.background.nsColor(), light: light.background.nsColor())
        elevated = make(dark: dark.elevated.nsColor(), light: light.elevated.nsColor())
        foreground = make(dark: dark.foreground.nsColor(), light: light.foreground.nsColor())
        secondaryForeground = make(
            dark: dark.foreground.nsColor(alpha: 0.62),
            light: light.foreground.nsColor(alpha: 0.58)
        )
        codeBlockBackground = make(dark: dark.codeBg.nsColor(), light: light.codeBg.nsColor())
        userBubble = make(dark: dark.userBubbleNSColor, light: light.userBubbleNSColor)

        // Accent
        accentNSColor = makeNS(dark: dark.accent.nsColor(), light: light.accent.nsColor())
        accent = Color(nsColor: accentNSColor)
        accentSoft = make(
            dark: dark.accent.nsColor(alpha: 0.18),
            light: light.accent.nsColor(alpha: 0.12)
        )
        accentForeground = make(
            dark: dark.accentForeground.nsColor(),
            light: light.accentForeground.nsColor()
        )

        // Composer surfaces
        composerFill = make(dark: dark.composerFill.nsColor(), light: light.composerFill.nsColor())
        composerInnerCardFill = make(
            dark: dark.composerFill.nsColor(alpha: 0.94),
            light: light.composerFill.nsColor(alpha: 0.96)
        )
        composerOuterCradleFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.036),
            light: lightInk.nsColor(alpha: 0.026)
        )
        composerOuterCradleFocusedFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.052),
            light: lightInk.nsColor(alpha: 0.038)
        )
        composerOuterCradleStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.075),
            light: lightInk.nsColor(alpha: 0.065)
        )
        composerOuterCradleFocusedStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.125),
            light: lightInk.nsColor(alpha: 0.105)
        )
        composerTopHighlight = make(
            dark: ThemeColor.white.nsColor(alpha: 0.10),
            light: ThemeColor.white.nsColor(alpha: 0.95)
        )
        composerStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.115),
            light: lightInk.nsColor(alpha: 0.115)
        )
        composerFocusedStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.21),
            light: lightInk.nsColor(alpha: 0.20)
        )
        composerGhostHoverFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.085),
            light: lightInk.nsColor(alpha: 0.055)
        )
        composerControlFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.068),
            light: lightInk.nsColor(alpha: 0.04)
        )
        composerControlHoverFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.12),
            light: lightInk.nsColor(alpha: 0.075)
        )
        composerControlStrokeTop = make(
            dark: ThemeColor.white.nsColor(alpha: 0.13),
            light: lightInk.nsColor(alpha: 0.08)
        )
        composerControlStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.075),
            light: lightInk.nsColor(alpha: 0.115)
        )
        composerControlHoverStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.18),
            light: lightInk.nsColor(alpha: 0.16)
        )

        let darkSendFill = darkInk.blended(with: .white, fraction: 0.45)
        let lightSendFill = lightInk.blended(with: .black, fraction: 0.35)
        composerSendActiveFill = make(
            dark: darkSendFill.nsColor(),
            light: lightSendFill.nsColor()
        )
        composerSendActiveHoverFill = make(
            dark: ThemeColor.white.nsColor(),
            light: lightSendFill.blended(with: .white, fraction: 0.12).nsColor()
        )
        composerSendActiveForeground = make(
            dark: darkSendFill.bestContrastingText().nsColor(),
            light: lightSendFill.bestContrastingText().nsColor()
        )

        composerControlText = make(
            dark: darkInk.nsColor(alpha: 0.94),
            light: lightInk.nsColor(alpha: 0.90)
        )
        composerControlTextSecondary = make(
            dark: darkInk.nsColor(alpha: 0.80),
            light: lightInk.nsColor(alpha: 0.76)
        )
        composerControlIcon = make(
            dark: darkInk.nsColor(alpha: 0.78),
            light: lightInk.nsColor(alpha: 0.72)
        )
        composerControlIconMuted = make(
            dark: darkInk.nsColor(alpha: 0.65),
            light: lightInk.nsColor(alpha: 0.56)
        )
        composerShadow = make(
            dark: ThemeColor.black.nsColor(alpha: 0.36),
            light: ThemeColor(rgb: 0x0F172A).nsColor(alpha: 0.075)
        )
        composerFocusedShadow = make(
            dark: ThemeColor.black.nsColor(alpha: 0.46),
            light: ThemeColor(rgb: 0x0F172A).nsColor(alpha: 0.10)
        )

        composerTrustTint = make(
            dark: NSColor(srgbRed: 0.30, green: 0.83, blue: 0.56, alpha: 1.0),
            light: NSColor(srgbRed: 0.09, green: 0.56, blue: 0.34, alpha: 1.0)
        )
        composerEffortMinimalTint = make(
            dark: NSColor(srgbRed: 0.56, green: 0.67, blue: 0.78, alpha: 1.0),
            light: NSColor(srgbRed: 0.31, green: 0.42, blue: 0.53, alpha: 1.0)
        )
        composerEffortMediumTint = make(
            dark: dark.accent.nsColor(),
            light: light.accent.nsColor()
        )
        composerEffortHighTint = make(
            dark: NSColor(srgbRed: 0.63, green: 0.56, blue: 1.0, alpha: 1.0),
            light: NSColor(srgbRed: 0.36, green: 0.26, blue: 0.84, alpha: 1.0)
        )
        composerEffortPeakTint = make(
            dark: NSColor(srgbRed: 0.96, green: 0.46, blue: 0.72, alpha: 1.0),
            light: NSColor(srgbRed: 0.73, green: 0.18, blue: 0.50, alpha: 1.0)
        )
        composerEffortPeakAccent = make(
            dark: NSColor(srgbRed: 0.99, green: 0.58, blue: 0.28, alpha: 1.0),
            light: NSColor(srgbRed: 0.84, green: 0.35, blue: 0.14, alpha: 1.0)
        )
        composerContextRingTint = make(
            dark: dark.accent.nsColor(),
            light: light.accent.nsColor()
        )
        composerPermissionPlanTint = make(
            dark: NSColor(srgbRed: 0.52, green: 0.65, blue: 1.0, alpha: 1.0),
            light: NSColor(srgbRed: 0.23, green: 0.36, blue: 0.80, alpha: 1.0)
        )
        composerPermissionDontAskTint = make(
            dark: NSColor(srgbRed: 0.52, green: 0.71, blue: 0.82, alpha: 1.0),
            light: NSColor(srgbRed: 0.22, green: 0.37, blue: 0.46, alpha: 1.0)
        )
        composerPermissionAskTint = make(
            dark: NSColor(srgbRed: 0.28, green: 0.84, blue: 0.56, alpha: 1.0),
            light: NSColor(srgbRed: 0.08, green: 0.52, blue: 0.31, alpha: 1.0)
        )
        composerPermissionAcceptEditsTint = make(
            dark: NSColor(srgbRed: 0.24, green: 0.80, blue: 0.88, alpha: 1.0),
            light: NSColor(srgbRed: 0.05, green: 0.48, blue: 0.55, alpha: 1.0)
        )
        composerPermissionAutoTint = make(
            dark: NSColor(srgbRed: 0.97, green: 0.69, blue: 0.26, alpha: 1.0),
            light: NSColor(srgbRed: 0.75, green: 0.42, blue: 0.03, alpha: 1.0)
        )
        composerPermissionBypassTint = make(
            dark: NSColor(srgbRed: 0.98, green: 0.44, blue: 0.48, alpha: 1.0),
            light: NSColor(srgbRed: 0.77, green: 0.20, blue: 0.24, alpha: 1.0)
        )

        composerSendDisabledFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.11),
            light: lightInk.nsColor(alpha: 0.075)
        )
        composerSendDisabledForeground = make(
            dark: ThemeColor.white.nsColor(alpha: 0.36),
            light: lightInk.nsColor(alpha: 0.34)
        )

        prominentPillFill = make(
            dark: darkInk.blended(with: .white, fraction: 0.60).nsColor(),
            light: lightInk.blended(with: .black, fraction: 0.30).nsColor()
        )
        prominentPillText = make(
            dark: darkInk.blended(with: .white, fraction: 0.60).bestContrastingText().nsColor(),
            light: lightInk.blended(with: .black, fraction: 0.30).bestContrastingText().nsColor()
        )

        settingsCard = make(dark: dark.settingsCard.nsColor(), light: light.settingsCard.nsColor())
        railSelection = make(dark: dark.railSelection.nsColor(), light: light.railSelection.nsColor())
        composerContextFill = make(dark: dark.composerContextFill.nsColor(), light: light.composerContextFill.nsColor())
        cardStroke = make(dark: dark.cardStroke.nsColor(), light: light.cardStroke.nsColor())
        inlineCodeFill = make(
            dark: dark.markdown.inlineCodeBg.nsColor(),
            light: light.markdown.inlineCodeBg.nsColor()
        )

        // Diff & selection tokens (derived directly from diffAdded / diffRemoved / accent)
        diffAddedFill = make(
            dark: dark.diffAdded.nsColor(alpha: 0.14),
            light: light.diffAdded.nsColor(alpha: 0.095)
        )
        diffRemovedFill = make(
            dark: dark.diffRemoved.nsColor(alpha: 0.14),
            light: light.diffRemoved.nsColor(alpha: 0.095)
        )
        diffAddedGutterFill = make(
            dark: dark.diffAdded.nsColor(alpha: 0.23),
            light: light.diffAdded.nsColor(alpha: 0.155)
        )
        diffRemovedGutterFill = make(
            dark: dark.diffRemoved.nsColor(alpha: 0.23),
            light: light.diffRemoved.nsColor(alpha: 0.155)
        )
        diffContextGutterFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.024),
            light: ThemeColor.black.nsColor(alpha: 0.022)
        )
        diffSelectionFill = make(
            dark: dark.accent.nsColor(alpha: 0.18),
            light: light.accent.nsColor(alpha: 0.11)
        )
        diffSelectionGutterFill = make(
            dark: dark.accent.nsColor(alpha: 0.30),
            light: light.accent.nsColor(alpha: 0.18)
        )
        diffSelectionAccent = make(
            dark: dark.accent.nsColor(alpha: 0.92),
            light: light.accent.nsColor(alpha: 0.88)
        )
        diffTextSelectionFill = make(
            dark: dark.accent.nsColor(alpha: 0.42),
            light: light.accent.nsColor(alpha: 0.26)
        )
        diffAddedWordFill = make(
            dark: dark.diffAdded.nsColor(alpha: 0.34),
            light: light.diffAdded.nsColor(alpha: 0.24)
        )
        diffRemovedWordFill = make(
            dark: dark.diffRemoved.nsColor(alpha: 0.34),
            light: light.diffRemoved.nsColor(alpha: 0.24)
        )
        diffAddedAccent = make(
            dark: dark.diffAdded.nsColor(),
            light: light.diffAdded.nsColor()
        )
        diffRemovedAccent = make(
            dark: dark.diffRemoved.nsColor(),
            light: light.diffRemoved.nsColor()
        )

        // Sidebar & popovers
        sidebarRowHighlight = make(
            dark: ThemeColor.white.nsColor(alpha: 0.08),
            light: ThemeColor.black.nsColor(alpha: 0.055)
        )
        popoverCardFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.055),
            light: ThemeColor.black.nsColor(alpha: 0.036)
        )
        popoverCardStroke = make(
            dark: ThemeColor.white.nsColor(alpha: 0.09),
            light: ThemeColor.black.nsColor(alpha: 0.065)
        )
        popoverControlFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.085),
            light: ThemeColor.black.nsColor(alpha: 0.055)
        )
        popoverRowHover = make(
            dark: ThemeColor.white.nsColor(alpha: 0.095),
            light: ThemeColor.black.nsColor(alpha: 0.06)
        )
        popoverDivider = make(
            dark: ThemeColor.white.nsColor(alpha: 0.09),
            light: ThemeColor.black.nsColor(alpha: 0.075)
        )
        promptContextPillFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.085),
            light: ThemeColor.black.nsColor(alpha: 0.048)
        )
        promptContextPillHoverFill = make(
            dark: ThemeColor.white.nsColor(alpha: 0.13),
            light: ThemeColor.black.nsColor(alpha: 0.078)
        )
        promptContextQuoteTint = make(
            dark: dark.quoteTint.nsColor(),
            light: light.quoteTint.nsColor()
        )
        errorCardIcon = make(
            dark: NSColor.systemRed,
            light: NSColor.labelColor
        )
    }
}

private final class AppThemeRuntime: @unchecked Sendable {
    static let shared = AppThemeRuntime()

    private let lock = NSLock()
    private var configuration: AppThemeConfiguration
    private var bank: DynamicColorBank
    private var revision: UInt64 = 0

    private init() {
        let initialConfig = AppThemeConfiguration()
        let light = ResolvedThemePalette.resolve(configuration: initialConfig, isDark: false)
        let dark = ResolvedThemePalette.resolve(configuration: initialConfig, isDark: true)
        self.configuration = initialConfig
        self.bank = DynamicColorBank(light: light, dark: dark)
    }

    var currentBank: DynamicColorBank {
        lock.lock()
        defer { lock.unlock() }
        return bank
    }

    var currentConfiguration: AppThemeConfiguration {
        lock.lock()
        defer { lock.unlock() }
        return configuration
    }

    var currentRevision: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return revision
    }

    func resolved(isDark: Bool) -> ResolvedThemePalette {
        lock.lock()
        defer { lock.unlock() }
        return isDark ? bank.dark : bank.light
    }

    func apply(
        configuration: AppThemeConfiguration,
        systemAccentLight: ThemeColor?,
        systemAccentDark: ThemeColor?
    ) {
        let light = ResolvedThemePalette.resolve(
            configuration: configuration,
            isDark: false,
            systemAccent: systemAccentLight
        )
        let dark = ResolvedThemePalette.resolve(
            configuration: configuration,
            isDark: true,
            systemAccent: systemAccentDark
        )
        let nextBank = DynamicColorBank(light: light, dark: dark)
        lock.lock()
        self.configuration = configuration
        self.bank = nextBank
        self.revision &+= 1
        lock.unlock()
    }
}

enum AppTheme {
    private static var bank: DynamicColorBank { AppThemeRuntime.shared.currentBank }

    static var configuration: AppThemeConfiguration { AppThemeRuntime.shared.currentConfiguration }
    static var revision: UInt64 { AppThemeRuntime.shared.currentRevision }

    static func resolved(isDark: Bool) -> ResolvedThemePalette {
        AppThemeRuntime.shared.resolved(isDark: isDark)
    }

    static func resolved(for colorScheme: ColorScheme) -> ResolvedThemePalette {
        resolved(isDark: colorScheme == .dark)
    }

    /// Reads macOS System Accent Color for a specific appearance in sRGB.
    static func systemAccentColor(isDark: Bool) -> ThemeColor {
        let appearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        var resolved = NSColor.systemBlue
        if let appearance {
            appearance.performAsCurrentDrawingAppearance {
                resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.systemBlue
            }
        } else {
            resolved = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.systemBlue
        }
        return ThemeColor(nsColor: resolved)
    }

    /// Rebuilds the active runtime palette bank from `configuration`.
    static func apply(configuration: AppThemeConfiguration) {
        let sysLight = configuration.followSystemAccent ? systemAccentColor(isDark: false) : nil
        let sysDark = configuration.followSystemAccent ? systemAccentColor(isDark: true) : nil
        AppThemeRuntime.shared.apply(
            configuration: configuration,
            systemAccentLight: sysLight,
            systemAccentDark: sysDark
        )
    }

    // MARK: - Core Semantic Tokens

    static var background: Color { bank.background }
    static var elevated: Color { bank.elevated }
    static var foreground: Color { bank.foreground }
    static var secondaryForeground: Color { bank.secondaryForeground }
    static var codeBlockBackground: Color { bank.codeBlockBackground }
    static var userBubble: Color { bank.userBubble }

    /// Unified brand / accent color across SwiftUI, AppKit, WebView, and Visual Replies.
    static var accent: Color { bank.accent }
    static var accentNSColor: NSColor { bank.accentNSColor }
    static var accentSoft: Color { bank.accentSoft }
    static var accentForeground: Color { bank.accentForeground }

    // MARK: - Composer & Chrome Tokens

    static var composerFill: Color { bank.composerFill }
    static var composerInnerCardFill: Color { bank.composerInnerCardFill }
    static var composerOuterCradleFill: Color { bank.composerOuterCradleFill }
    static var composerOuterCradleFocusedFill: Color { bank.composerOuterCradleFocusedFill }
    static var composerOuterCradleStroke: Color { bank.composerOuterCradleStroke }
    static var composerOuterCradleFocusedStroke: Color { bank.composerOuterCradleFocusedStroke }
    static var composerTopHighlight: Color { bank.composerTopHighlight }
    static var composerStroke: Color { bank.composerStroke }
    static var composerFocusedStroke: Color { bank.composerFocusedStroke }
    static var composerGhostHoverFill: Color { bank.composerGhostHoverFill }
    static var composerControlFill: Color { bank.composerControlFill }
    static var composerControlHoverFill: Color { bank.composerControlHoverFill }
    static var composerControlStrokeTop: Color { bank.composerControlStrokeTop }
    static var composerControlStroke: Color { bank.composerControlStroke }
    static var composerControlHoverStroke: Color { bank.composerControlHoverStroke }
    static var composerSendActiveFill: Color { bank.composerSendActiveFill }
    static var composerSendActiveHoverFill: Color { bank.composerSendActiveHoverFill }
    static var composerSendActiveForeground: Color { bank.composerSendActiveForeground }
    static var composerControlText: Color { bank.composerControlText }
    static var composerControlTextSecondary: Color { bank.composerControlTextSecondary }
    static var composerControlIcon: Color { bank.composerControlIcon }
    static var composerControlIconMuted: Color { bank.composerControlIconMuted }
    static var composerShadow: Color { bank.composerShadow }
    static var composerFocusedShadow: Color { bank.composerFocusedShadow }
    static var composerTrustTint: Color { bank.composerTrustTint }
    static var composerEffortMinimalTint: Color { bank.composerEffortMinimalTint }
    static var composerEffortMediumTint: Color { bank.composerEffortMediumTint }
    static var composerEffortHighTint: Color { bank.composerEffortHighTint }
    static var composerEffortPeakTint: Color { bank.composerEffortPeakTint }
    static var composerEffortPeakAccent: Color { bank.composerEffortPeakAccent }
    static var composerContextRingTint: Color { bank.composerContextRingTint }
    static var composerPermissionPlanTint: Color { bank.composerPermissionPlanTint }
    static var composerPermissionDontAskTint: Color { bank.composerPermissionDontAskTint }
    static var composerPermissionAskTint: Color { bank.composerPermissionAskTint }
    static var composerPermissionAcceptEditsTint: Color { bank.composerPermissionAcceptEditsTint }
    static var composerPermissionAutoTint: Color { bank.composerPermissionAutoTint }
    static var composerPermissionBypassTint: Color { bank.composerPermissionBypassTint }
    static var composerSendDisabledFill: Color { bank.composerSendDisabledFill }
    static var composerSendDisabledForeground: Color { bank.composerSendDisabledForeground }
    static var prominentPillFill: Color { bank.prominentPillFill }
    static var prominentPillText: Color { bank.prominentPillText }
    static var settingsCard: Color { bank.settingsCard }
    static var railSelection: Color { bank.railSelection }
    static var composerContextFill: Color { bank.composerContextFill }
    static var cardStroke: Color { bank.cardStroke }
    static var inlineCodeFill: Color { bank.inlineCodeFill }

    // MARK: - Diff & Selection Tokens

    static var diffAddedFill: Color { bank.diffAddedFill }
    static var diffRemovedFill: Color { bank.diffRemovedFill }
    static var diffAddedGutterFill: Color { bank.diffAddedGutterFill }
    static var diffRemovedGutterFill: Color { bank.diffRemovedGutterFill }
    static var diffContextGutterFill: Color { bank.diffContextGutterFill }
    static var diffSelectionFill: Color { bank.diffSelectionFill }
    static var diffSelectionGutterFill: Color { bank.diffSelectionGutterFill }
    static var diffSelectionAccent: Color { bank.diffSelectionAccent }
    static var diffTextSelectionFill: Color { bank.diffTextSelectionFill }
    static var diffAddedWordFill: Color { bank.diffAddedWordFill }
    static var diffRemovedWordFill: Color { bank.diffRemovedWordFill }
    static var diffAddedAccent: Color { bank.diffAddedAccent }
    static var diffRemovedAccent: Color { bank.diffRemovedAccent }

    // MARK: - Sidebar & Popover Tokens

    static var sidebarRowHighlight: Color { bank.sidebarRowHighlight }
    static var popoverCardFill: Color { bank.popoverCardFill }
    static var popoverCardStroke: Color { bank.popoverCardStroke }
    static var popoverControlFill: Color { bank.popoverControlFill }
    static var popoverRowHover: Color { bank.popoverRowHover }
    static var popoverDivider: Color { bank.popoverDivider }
    static var promptContextPillFill: Color { bank.promptContextPillFill }
    static var promptContextPillHoverFill: Color { bank.promptContextPillHoverFill }
    static var promptContextQuoteTint: Color { bank.promptContextQuoteTint }
    static var errorCardIcon: Color { bank.errorCardIcon }

    // MARK: - Helpers

    private static func dynamic(dark: NSColor, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
        })
    }

    static func translucent(dark: UInt32, light: NSColor, alpha: CGFloat) -> Color {
        dynamic(
            dark: NSColor(rgb: dark).withAlphaComponent(alpha),
            light: light.withAlphaComponent(alpha)
        )
    }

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
