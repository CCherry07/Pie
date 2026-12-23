//
//  ThemeCustomizationTests.swift
//  PiCodeTests
//
//  Verifies Pie's unified light/dark/pure-black palette engine, dual-track
//  custom color overrides, WCAG contrast diagnostics, custom preset JSON
//  import/export, and cross-surface color synchronization.
//

import AppKit
import SwiftUI
import XCTest
@testable import Pie

@MainActor
final class ThemeCustomizationTests: XCTestCase {

    func testThemeColorHexParsingAndWCAGContrast() {
        XCTAssertEqual(ThemeColor(hex: "#ff00aa"), ThemeColor(rgb: 0xFF00AA))
        XCTAssertEqual(ThemeColor(hex: "0f8"), ThemeColor(rgb: 0x00FF88))
        XCTAssertEqual(ThemeColor(hex: "#171717FF"), ThemeColor(rgb: 0x171717))
        XCTAssertNil(ThemeColor(hex: "not-a-color"))

        let black = ThemeColor(rgb: 0x000000)
        let white = ThemeColor(rgb: 0xFFFFFF)
        XCTAssertEqual(black.contrastRatio(against: white), 21.0, accuracy: 0.05)
        XCTAssertEqual(black.bestContrastingText(), white)
        XCTAssertEqual(white.bestContrastingText(), ThemeColor(rgb: 0x111111))

        let brightYellow = ThemeColor(rgb: 0xFACC15)
        XCTAssertEqual(brightYellow.bestContrastingText(), ThemeColor(rgb: 0x111111))
    }

    func testDefaultPresetMatchesOriginalPieAppearance() {
        let light = ResolvedThemePalette.resolve(configuration: .init(preset: .default), isDark: false)
        XCTAssertEqual(light.background, ThemeColor(rgb: 0xFFFFFF))
        XCTAssertEqual(light.elevated, ThemeColor(rgb: 0xFAFAFA))
        XCTAssertEqual(light.accent, ThemeColor(rgb: 0x007AFF))
        XCTAssertEqual(light.userBubble, ThemeColor(rgb: 0xE7F3FF))
        XCTAssertEqual(light.codeBg, ThemeColor(rgb: 0xF6F7F9))
        XCTAssertEqual(light.markdown.heading, ThemeColor(rgb: 0x1C1C1E))
        XCTAssertEqual(light.markdown.inlineCode, ThemeColor(rgb: 0x1C1C1E))
        XCTAssertEqual(light.markdown.link, ThemeColor(rgb: 0x007AFF))

        let dark = ResolvedThemePalette.resolve(configuration: .init(preset: .default), isDark: true)
        XCTAssertEqual(dark.background, ThemeColor(rgb: 0x171717))
        XCTAssertEqual(dark.elevated, ThemeColor(rgb: 0x1E1E1E))
        XCTAssertEqual(dark.composerFill, ThemeColor(rgb: 0x262626))
        XCTAssertEqual(dark.accent, ThemeColor(rgb: 0x3B9EFF))
        XCTAssertEqual(dark.userBubble, ThemeColor(rgb: 0x223953))
        XCTAssertEqual(dark.markdown.heading, ThemeColor(rgb: 0xE8E8EC))
        XCTAssertEqual(dark.markdown.inlineCode, ThemeColor(rgb: 0xE8E8EC))
        XCTAssertEqual(dark.markdown.link, ThemeColor(rgb: 0x3B9EFF))
    }

    func testComposerInnerFillTracksLightAndDarkThemeSurfaces() {
        // Non-default light presets carry their warm/cool paper hue into composerFill instead of bleaching white.
        let forgeLight = ResolvedThemePalette.resolve(configuration: .init(preset: .forge), isDark: false)
        XCTAssertNotEqual(forgeLight.composerFill, ThemeColor(rgb: 0xFFFFFF))
        XCTAssertEqual(forgeLight.composerFill, ThemeColor(rgb: 0xF3EFE7))

        let rustLight = ResolvedThemePalette.resolve(configuration: .init(preset: .rust), isDark: false)
        XCTAssertEqual(rustLight.composerFill, ThemeColor(rgb: 0xEAE6DC))

        // Customizing "Surface & cards" in Light or Pure Black Dark propagates directly into composerFill.
        var customLight = AppThemeConfiguration(preset: .default)
        customLight.lightOverrides.surface = ThemeColor(rgb: 0xE5EFFC)
        let resolvedCustomLight = ResolvedThemePalette.resolve(configuration: customLight, isDark: false)
        XCTAssertNotEqual(resolvedCustomLight.composerFill, ThemeColor(rgb: 0xFFFFFF))
        XCTAssertEqual(resolvedCustomLight.settingsCard, ThemeColor(rgb: 0xE5EFFC))

        var customPureBlack = AppThemeConfiguration(preset: .pureBlack)
        customPureBlack.darkOverrides.surface = ThemeColor(rgb: 0x182230)
        let resolvedCustomDark = ResolvedThemePalette.resolve(configuration: customPureBlack, isDark: true)
        XCTAssertNotEqual(resolvedCustomDark.composerFill, ThemeColor(rgb: 0x161618))
    }

    func testAllBuiltInPresetsMaterializeSafeSRGBAndPureBlackIsTrueBlack() {
        let pureBlackDark = ResolvedThemePalette.resolve(
            configuration: AppThemeConfiguration(preset: .pureBlack),
            isDark: true
        )
        XCTAssertEqual(pureBlackDark.background, ThemeColor(rgb: 0x000000))
        XCTAssertEqual(pureBlackDark.terminalBackground, ThemeColor(rgb: 0x000000))
        XCTAssertFalse(pureBlackDark.contrast.hasAnyWarning)

        XCTAssertEqual(AppThemePreset.allCases.count, 11)
        for preset in AppThemePreset.allCases {
            XCTAssertFalse(preset.label.isEmpty)
            XCTAssertFalse(preset.subtitle.isEmpty)
            for isDark in [false, true] {
                let resolved = ResolvedThemePalette.resolve(
                    configuration: AppThemeConfiguration(preset: preset),
                    isDark: isDark
                )
                XCTAssertFalse(
                    resolved.contrast.isTextContrastLow,
                    "Built-in preset \(preset.rawValue) (isDark=\(isDark)) must meet WCAG AA text contrast"
                )
                XCTAssertFalse(
                    resolved.contrast.isTrackPolarityInverted,
                    "Built-in preset \(preset.rawValue) (isDark=\(isDark)) polarity mismatch"
                )
                XCTAssertTrue(resolved.backgroundNSColor.brightnessComponent.isFinite)
                XCTAssertTrue(resolved.elevatedNSColor.brightnessComponent.isFinite)
                XCTAssertTrue(resolved.accentNSColor.brightnessComponent.isFinite)
                XCTAssertTrue(resolved.markdown.heading.nsColor().brightnessComponent.isFinite)
                XCTAssertTrue(resolved.markdown.inlineCode.nsColor().brightnessComponent.isFinite)
                XCTAssertTrue(resolved.markdown.inlineCodeBg.nsColor().brightnessComponent.isFinite)
                XCTAssertEqual(resolved.terminalANSI16.count, 16)
            }
        }
    }

    func testLightAndDarkOverridesRemainIndependentAndReportContrastWarnings() {
        var config = AppThemeConfiguration(preset: .default)
        config.darkOverrides.background = ThemeColor(rgb: 0x000000)
        config.darkOverrides.accent = ThemeColor(rgb: 0x10B981)
        config.lightOverrides.background = ThemeColor(rgb: 0xFAF7F2)
        config.lightOverrides.accent = ThemeColor(rgb: 0xDC2626)

        let darkResolved = ResolvedThemePalette.resolve(configuration: config, isDark: true)
        let lightResolved = ResolvedThemePalette.resolve(configuration: config, isDark: false)

        XCTAssertEqual(darkResolved.background, ThemeColor(rgb: 0x000000))
        XCTAssertEqual(darkResolved.accent, ThemeColor(rgb: 0x10B981))
        XCTAssertEqual(lightResolved.background, ThemeColor(rgb: 0xFAF7F2))
        XCTAssertEqual(lightResolved.accent, ThemeColor(rgb: 0xDC2626))
        XCTAssertNotEqual(darkResolved.signature, lightResolved.signature)

        // Setting a bright white canvas on the Dark track triggers polarity & contrast warnings.
        var badDark = AppThemeConfiguration(preset: .default)
        badDark.darkOverrides.background = ThemeColor(rgb: 0xF8F8F8)
        let badResolved = ResolvedThemePalette.resolve(configuration: badDark, isDark: true)
        XCTAssertTrue(badResolved.contrast.isTrackPolarityInverted)
        XCTAssertTrue(badResolved.contrast.isTextContrastLow)
        XCTAssertTrue(badResolved.contrast.hasAnyWarning)
    }

    func testCustomThemePresetSaveExportImportAndPersistenceRoundtrip() throws {
        let suiteName = "app.picode.themecustomization.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.themeConfiguration.preset = .pureBlack
        prefs.themeConfiguration.darkOverrides.accent = ThemeColor(rgb: 0x22C55E)
        prefs.themeConfiguration.lightOverrides.background = ThemeColor(rgb: 0xFDFBF7)
        prefs.persistAppearanceSettings()

        let saved = prefs.saveCurrentThemeAsCustomPreset(name: "OLED Emerald")
        XCTAssertEqual(prefs.themeConfiguration.selectedCustomPresetID, saved.id)
        XCTAssertFalse(prefs.themeConfiguration.hasAnyOverrides)

        let exportedData = try prefs.exportCurrentThemeJSON()

        // Reload in a fresh PreferencesStore and import into another isolated store.
        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.themeConfiguration.selectedCustomPresetID, saved.id)
        XCTAssertEqual(reloaded.resolvedTheme(isDark: true).background, ThemeColor(rgb: 0x000000))
        XCTAssertEqual(reloaded.resolvedTheme(isDark: true).accent, ThemeColor(rgb: 0x22C55E))
        XCTAssertEqual(reloaded.resolvedTheme(isDark: false).background, ThemeColor(rgb: 0xFDFBF7))

        let suite2 = "app.picode.themecustomization.import.\(UUID().uuidString)"
        let defaults2 = UserDefaults(suiteName: suite2)!
        defer { defaults2.removePersistentDomain(forName: suite2) }
        let importedStore = PreferencesStore(defaults: defaults2)
        let imported = try importedStore.importCustomThemeJSON(exportedData)
        XCTAssertEqual(imported.name, "OLED Emerald")
        XCTAssertEqual(importedStore.resolvedTheme(isDark: true).background, ThemeColor(rgb: 0x000000))
        XCTAssertEqual(importedStore.resolvedTheme(isDark: true).accent, ThemeColor(rgb: 0x22C55E))

        // Reset defaults preserves saved custom presets while restoring the active selection to Default.
        reloaded.resetAppearanceDefaults()
        XCTAssertEqual(reloaded.themeConfiguration.preset, .default)
        XCTAssertNil(reloaded.themeConfiguration.selectedCustomPresetID)
        XCTAssertEqual(reloaded.themeConfiguration.customPresets.count, 1)
    }

    func testCustomColorsPropagateAcrossWebViewMarkdownStaticHTMLAndVisualReplies() {
        let suiteName = "app.picode.themesync.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-themesync-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.themeConfiguration.preset = .pureBlack
        prefs.themeConfiguration.darkOverrides.accent = ThemeColor(rgb: 0xFACC15)
        prefs.themeConfiguration.darkOverrides.syntaxKeyword = ThemeColor(rgb: 0x38BDF8)
        prefs.themeConfiguration.darkOverrides.mdHeading = ThemeColor(rgb: 0xFFC799)
        prefs.themeConfiguration.darkOverrides.mdLink = ThemeColor(rgb: 0x99FFE4)
        prefs.themeConfiguration.darkOverrides.mdCode = ThemeColor(rgb: 0x73DACA)
        prefs.themeConfiguration.darkOverrides.mdCodeBg = ThemeColor(rgb: 0x22201D)
        prefs.themeConfiguration.darkOverrides.mdQuote = ThemeColor(rgb: 0x9C9C9C)
        prefs.themeConfiguration.darkOverrides.mdQuoteBorder = ThemeColor(rgb: 0x525252)
        prefs.themeConfiguration.darkOverrides.mdHr = ThemeColor(rgb: 0x3A3A3A)
        prefs.themeConfiguration.darkOverrides.mdListBullet = ThemeColor(rgb: 0xF28C57)

        let resolvedDark = prefs.resolvedTheme(isDark: true)

        // 1. TranscriptWebTheme
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: false,
            installation: HarnessInstallation(
                harnessID: .pi,
                executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
                version: "0.42.0",
                origin: "test"
            ),
            preferences: prefs,
            drafts: DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json")),
            harness: .descriptor(for: .pi)
        )
        let webTheme = TranscriptWebPayloadBuilder.buildTheme(
            isDark: true,
            horizontalPadding: 22,
            bottomInset: 96,
            reduceMotion: false,
            preferences: prefs,
            controller: controller
        )
        XCTAssertEqual(webTheme.colors.bg, "#000000")
        XCTAssertEqual(webTheme.colors.accent, "#facc15")
        XCTAssertEqual(webTheme.colors.accentFg, "#111111")
        XCTAssertEqual(webTheme.colors.mdHeading, "#ffc799")
        XCTAssertEqual(webTheme.colors.mdLink, "#99ffe4")
        XCTAssertEqual(webTheme.colors.mdCodeFg, "#73daca")
        XCTAssertEqual(webTheme.colors.inlineCodeBg, "#22201d")
        XCTAssertEqual(webTheme.colors.mdQuote, "#9c9c9c")
        XCTAssertEqual(webTheme.colors.mdQuoteBorder, "#525252")
        XCTAssertEqual(webTheme.colors.mdHr, "#3a3a3a")
        XCTAssertEqual(webTheme.colors.mdListBullet, "#f28c57")
        XCTAssertEqual(webTheme.syntax.kw, "#38bdf8")

        // 2. VisualReplyPalette
        let visual = VisualReplyPalette.from(resolvedDark)
        XCTAssertEqual(visual.background, "#000000")
        XCTAssertEqual(visual.accent, "#facc15")

        // 3. Markdown file preview & shared CSS rules
        let mdHTML = FileHTMLPreviewDocument.markdownDocument(
            markdown: "# Hello",
            options: .init(palette: resolvedDark)
        )
        XCTAssertTrue(mdHTML.contains("--bg: #000000;"))
        XCTAssertTrue(mdHTML.contains("--accent: #facc15;"))
        XCTAssertTrue(mdHTML.contains("--accent-fg: #111111;"))
        XCTAssertTrue(mdHTML.contains("--md-heading: #ffc799;"))
        XCTAssertTrue(mdHTML.contains("--md-link: #99ffe4;"))
        XCTAssertTrue(mdHTML.contains("--md-code-fg: #73daca;"))
        XCTAssertTrue(mdHTML.contains("--inline-code-bg: #22201d;"))
        XCTAssertTrue(mdHTML.contains("--md-quote: #9c9c9c;"))
        XCTAssertTrue(mdHTML.contains("--md-quote-border: #525252;"))
        XCTAssertTrue(mdHTML.contains("--md-hr: #3a3a3a;"))
        XCTAssertTrue(mdHTML.contains("--md-list-bullet: #f28c57;"))
        XCTAssertTrue(mdHTML.contains("--syn-kw: #38bdf8;"))
        XCTAssertTrue(mdHTML.contains("::selection"))
        XCTAssertTrue(mdHTML.contains("color: var(--accent-fg);"))

        // 4. Static HTML fallback respects dark palette instead of hardcoding white
        let staticHTML = FileHTMLPreviewDocument.staticHTMLDocument(
            rawHTML: "<p>Fragment</p>",
            palette: resolvedDark
        )
        XCTAssertTrue(staticHTML.contains("color-scheme: dark;"))
        XCTAssertTrue(staticHTML.contains("background: #000000;"))
        XCTAssertTrue(staticHTML.contains("color: #facc15;"))

        // 5. FileIcon rasterization produces distinct light/dark variants for dual-appearance icons
        let tomlLight = TranscriptFileIconAssetStore.shared.pngData(forStem: "toml", isDark: false)
        let tomlDark = TranscriptFileIconAssetStore.shared.pngData(forStem: "toml", isDark: true)
        XCTAssertNotNil(tomlLight)
        XCTAssertNotNil(tomlDark)
        XCTAssertNotEqual(tomlLight, tomlDark)
    }

    func testSwitchingBackToSystemAppearanceImmediatelyResolvesSystemColorScheme() {
        let suiteName = "app.picode.systemappearance.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.setSystemIsDarkForTesting(false)
        XCTAssertEqual(prefs.resolvedColorScheme, .light)

        prefs.appearance = .dark
        XCTAssertEqual(prefs.resolvedColorScheme, .dark)

        // Returning to `.system` yields a concrete `.light` scheme (never nil)
        // so macOS SwiftUI windows immediately drop their dark override.
        prefs.appearance = .system
        XCTAssertEqual(prefs.resolvedColorScheme, .light)

        // When macOS switches to Dark Mode while Pie follows System, it tracks live.
        prefs.setSystemIsDarkForTesting(true)
        XCTAssertEqual(prefs.resolvedColorScheme, .dark)

        // Locking to Light overrides System Dark, and returning to System restores Dark.
        prefs.appearance = .light
        XCTAssertEqual(prefs.resolvedColorScheme, .light)
        prefs.appearance = .system
        XCTAssertEqual(prefs.resolvedColorScheme, .dark)
    }
}
