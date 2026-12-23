//
//  IOSTheme.swift
//  PiCodeIOS
//
//  Adaptive Light/Dark palette and cognitive-intensity / risk visual primitives
//  matched token-for-token with desktop Pie (`AppTheme.swift`, `ThemePalette.swift`,
//  `ComposerReasoningSlider.swift`, and `ComposerPermissionControl.swift`).
//

import SwiftUI
import UIKit

enum IOSTheme {
    // MARK: - Helpers

    private static func dynamic(dark: UIColor, light: UIColor) -> Color {
        Color(uiColor: UIColor { traits in
            traits.userInterfaceStyle == .dark ? dark : light
        })
    }

    private static func rgb(_ hex: UInt32, alpha: CGFloat = 1.0) -> UIColor {
        UIColor(
            red: CGFloat((hex >> 16) & 0xFF) / 255.0,
            green: CGFloat((hex >> 8) & 0xFF) / 255.0,
            blue: CGFloat(hex & 0xFF) / 255.0,
            alpha: alpha
        )
    }

    private static func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, alpha: CGFloat = 1.0) -> UIColor {
        UIColor(red: r, green: g, blue: b, alpha: alpha)
    }

    // MARK: - Core Semantic Surfaces & Ink (Desktop Default Preset)

    static let background = dynamic(dark: rgb(0x171717), light: rgb(0xFFFFFF))
    static let elevated = dynamic(dark: rgb(0x1E1E1E), light: rgb(0xFAFAFA))
    static let foreground = dynamic(dark: rgb(0xEBEBF0), light: rgb(0x1C1C1E))
    static let secondaryForeground = dynamic(
        dark: rgb(0xEBEBF0, alpha: 0.62),
        light: rgb(0x1C1C1E, alpha: 0.58)
    )
    static let tertiaryForeground = dynamic(
        dark: rgb(0xEBEBF0, alpha: 0.40),
        light: rgb(0x1C1C1E, alpha: 0.40)
    )
    static let codeBlockBackground = dynamic(dark: rgb(0x1E1E1E), light: rgb(0xF6F7F9))
    static let codeHeaderBackground = dynamic(
        dark: UIColor.white.withAlphaComponent(0.045),
        light: UIColor.black.withAlphaComponent(0.032)
    )
    static let inlineCodeFill = dynamic(dark: rgb(0x2A2A2A), light: rgb(0xF1F1F1))
    static let userBubble = dynamic(dark: rgb(0x223953), light: rgb(0xE7F3FF))

    // MARK: - Accent

    static let accent = dynamic(dark: rgb(0x3B9EFF), light: rgb(0x007AFF))
    static let accentSoft = dynamic(
        dark: rgb(0x3B9EFF, alpha: 0.18),
        light: rgb(0x007AFF, alpha: 0.12)
    )
    static let accentForeground = Color.white

    // MARK: - Composer Double-Bezel Chrome (Matched to AppTheme.swift)

    static let composerFill = dynamic(dark: rgb(0x262626), light: rgb(0xFFFFFF))
    static let composerContextFill = dynamic(dark: rgb(0x1F1F1F), light: rgb(0xF5F5F5))
    static let cardStroke = dynamic(dark: rgb(0x3C3C3C), light: rgb(0xE5E5E5))
    static let sidebarRowHighlight = dynamic(
        dark: UIColor.white.withAlphaComponent(0.08),
        light: UIColor.black.withAlphaComponent(0.055)
    )

    static let composerOuterCradleFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.036),
        light: rgb(0x1C1C1E, alpha: 0.026)
    )
    static let composerOuterCradleFocusedFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.052),
        light: rgb(0x1C1C1E, alpha: 0.038)
    )
    static let composerOuterCradleStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.075),
        light: rgb(0x1C1C1E, alpha: 0.065)
    )
    static let composerOuterCradleFocusedStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.125),
        light: rgb(0x1C1C1E, alpha: 0.105)
    )
    static let composerTopHighlight = dynamic(
        dark: UIColor.white.withAlphaComponent(0.10),
        light: UIColor.white.withAlphaComponent(0.95)
    )
    static let composerStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.115),
        light: rgb(0x1C1C1E, alpha: 0.115)
    )
    static let composerFocusedStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.21),
        light: rgb(0x1C1C1E, alpha: 0.20)
    )
    static let composerGhostHoverFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.085),
        light: rgb(0x1C1C1E, alpha: 0.055)
    )
    static let composerControlFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.068),
        light: rgb(0x1C1C1E, alpha: 0.04)
    )
    static let composerControlStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.075),
        light: rgb(0x1C1C1E, alpha: 0.115)
    )
    static let composerControlHoverStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.18),
        light: rgb(0x1C1C1E, alpha: 0.16)
    )

    // Obsidian ink on Light (#121213), crisp luminous ivory on Dark (#F4F4F7).
    static let composerSendActiveFill = dynamic(
        dark: rgb(0xF4F4F7),
        light: rgb(0x121213)
    )
    static let composerSendActiveForeground = dynamic(
        dark: rgb(0x111111),
        light: rgb(0xFFFFFF)
    )
    static let composerSendDisabledFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.11),
        light: rgb(0x1C1C1E, alpha: 0.075)
    )
    static let composerSendDisabledForeground = dynamic(
        dark: UIColor.white.withAlphaComponent(0.36),
        light: rgb(0x1C1C1E, alpha: 0.34)
    )

    static let composerControlText = dynamic(
        dark: rgb(0xEBEBF0, alpha: 0.94),
        light: rgb(0x1C1C1E, alpha: 0.90)
    )
    static let composerControlTextSecondary = dynamic(
        dark: rgb(0xEBEBF0, alpha: 0.80),
        light: rgb(0x1C1C1E, alpha: 0.76)
    )
    static let composerControlIcon = dynamic(
        dark: rgb(0xEBEBF0, alpha: 0.78),
        light: rgb(0x1C1C1E, alpha: 0.72)
    )
    static let composerControlIconMuted = dynamic(
        dark: rgb(0xEBEBF0, alpha: 0.65),
        light: rgb(0x1C1C1E, alpha: 0.56)
    )

    static let composerShadow = dynamic(
        dark: UIColor.black.withAlphaComponent(0.36),
        light: rgb(0x0F172A, alpha: 0.075)
    )
    static let composerFocusedShadow = dynamic(
        dark: UIColor.black.withAlphaComponent(0.46),
        light: rgb(0x0F172A, alpha: 0.10)
    )

    // MARK: - Reasoning Effort Spectrum (Matched to AppTheme.swift)

    static let composerEffortMinimalTint = dynamic(
        dark: srgb(0.56, 0.67, 0.78),
        light: srgb(0.31, 0.42, 0.53)
    )
    static let composerEffortMediumTint = accent
    static let composerEffortHighTint = dynamic(
        dark: srgb(0.63, 0.56, 1.0),
        light: srgb(0.36, 0.26, 0.84)
    )
    static let composerEffortPeakTint = dynamic(
        dark: srgb(0.96, 0.46, 0.72),
        light: srgb(0.73, 0.18, 0.50)
    )
    static let composerEffortPeakAccent = dynamic(
        dark: srgb(0.99, 0.58, 0.28),
        light: srgb(0.84, 0.35, 0.14)
    )

    // MARK: - Permission Risk Spectrum (Matched to AppTheme.swift)

    static let composerPermissionPlanTint = dynamic(
        dark: srgb(0.52, 0.65, 1.0),
        light: srgb(0.23, 0.36, 0.80)
    )
    static let composerPermissionDontAskTint = dynamic(
        dark: srgb(0.52, 0.71, 0.82),
        light: srgb(0.22, 0.37, 0.46)
    )
    static let composerPermissionAskTint = dynamic(
        dark: srgb(0.28, 0.84, 0.56),
        light: srgb(0.08, 0.52, 0.31)
    )
    static let composerPermissionAcceptEditsTint = dynamic(
        dark: srgb(0.24, 0.80, 0.88),
        light: srgb(0.05, 0.48, 0.55)
    )
    static let composerPermissionAutoTint = dynamic(
        dark: srgb(0.97, 0.69, 0.26),
        light: srgb(0.75, 0.42, 0.03)
    )
    static let composerPermissionBypassTint = dynamic(
        dark: srgb(0.98, 0.44, 0.48),
        light: srgb(0.77, 0.20, 0.24)
    )

    // MARK: - Popover / Sheet Cards

    static let popoverCardFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.055),
        light: UIColor.black.withAlphaComponent(0.036)
    )
    static let popoverCardStroke = dynamic(
        dark: UIColor.white.withAlphaComponent(0.09),
        light: UIColor.black.withAlphaComponent(0.065)
    )
    static let popoverControlFill = dynamic(
        dark: UIColor.white.withAlphaComponent(0.085),
        light: UIColor.black.withAlphaComponent(0.055)
    )
    static let popoverDivider = dynamic(
        dark: UIColor.white.withAlphaComponent(0.09),
        light: UIColor.black.withAlphaComponent(0.075)
    )

    // MARK: - Tool Badge Category Tints (Matched to TranscriptWebTemplate.swift)

    static let toolTerminal = dynamic(dark: rgb(0x34D399), light: rgb(0x059669))
    static let toolEdit = dynamic(dark: rgb(0xFBBF24), light: rgb(0xD97706))
    static let toolWrite = dynamic(dark: rgb(0x38BDF8), light: rgb(0x0284C7))
    static let toolRead = dynamic(dark: rgb(0x818CF8), light: rgb(0x4F46E5))
    static let toolSearch = dynamic(dark: rgb(0xA78BFA), light: rgb(0x7C3AED))
    static let toolWeb = dynamic(dark: rgb(0x22D3EE), light: rgb(0x0891B2))
    static let toolMcp = dynamic(dark: rgb(0xFB923C), light: rgb(0xEA580C))
    static let toolSubagent = dynamic(dark: rgb(0xC084FC), light: rgb(0x9333EA))
    static let toolWrench = dynamic(dark: rgb(0x94A3B8), light: rgb(0x64748B))
    static let errorForeground = dynamic(dark: rgb(0xF16B68), light: rgb(0xC9302C))
    static let errorBackground = dynamic(
        dark: rgb(0xF16B68, alpha: 0.14),
        light: rgb(0xC9302C, alpha: 0.10)
    )
    static let addedAccent = dynamic(dark: rgb(0x63B07A), light: rgb(0x22863A))
    static let removedAccent = dynamic(dark: rgb(0xCC666B), light: rgb(0xCB2431))

    static func toolVisuals(for toolName: String, isError: Bool) -> (symbol: String, tint: Color) {
        if isError {
            return ("exclamationmark.triangle.fill", errorForeground)
        }
        let lower = toolName.lowercased()
        if lower.contains("bash") || lower.contains("shell") || lower.contains("exec") || lower.contains("term") {
            return ("terminal", toolTerminal)
        }
        if lower.contains("edit") || lower.contains("patch") {
            return ("pencil", toolEdit)
        }
        if lower.contains("write") || lower.contains("create") {
            return ("doc.badge.plus", toolWrite)
        }
        if lower.contains("read") || lower.contains("cat") || lower.contains("view") {
            return ("doc.text", toolRead)
        }
        if lower.contains("grep") || lower.contains("search") || lower.contains("find") || lower.contains("glob") || lower.contains("ls") {
            return ("magnifyingglass", toolSearch)
        }
        if lower.contains("web") || lower.contains("fetch") || lower.contains("browser") || lower.contains("http") {
            return ("globe", toolWeb)
        }
        if lower.contains("subagent") || lower.contains("agent") || lower.contains("task") {
            return ("person.2", toolSubagent)
        }
        if lower.contains("mcp") {
            return ("puzzlepiece.extension", toolMcp)
        }
        return ("wrench.and.screwdriver", toolWrench)
    }
}

// MARK: - Reasoning Effort Visual Style (Matched to ComposerReasoningSlider.swift)

struct IOSReasoningEffortVisualStyle: Equatable {
    /// 0 = off, 1 = minimal/low, 2 = medium, 3 = high, 4 = xhigh/max/ultra.
    var tier: Int
    var litBars: Int
    var primaryTint: Color
    var secondaryTint: Color

    var isActive: Bool { tier > 0 }
    var isPeak: Bool { tier >= 4 }

    var gradient: LinearGradient {
        LinearGradient(
            colors: [primaryTint, secondaryTint],
            startPoint: .leading,
            endPoint: .trailing
        )
    }

    static func resolve(for rawLevel: String?) -> IOSReasoningEffortVisualStyle {
        let normalized = rawLevel?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        switch normalized {
        case "", "off", "none":
            return IOSReasoningEffortVisualStyle(
                tier: 0,
                litBars: 0,
                primaryTint: IOSTheme.composerControlIcon,
                secondaryTint: IOSTheme.composerControlIcon
            )
        case "minimal", "min", "low":
            return IOSReasoningEffortVisualStyle(
                tier: 1,
                litBars: 1,
                primaryTint: IOSTheme.composerEffortMinimalTint,
                secondaryTint: IOSTheme.composerEffortMinimalTint
            )
        case "medium", "med", "balanced":
            return IOSReasoningEffortVisualStyle(
                tier: 2,
                litBars: 2,
                primaryTint: IOSTheme.composerEffortMediumTint,
                secondaryTint: IOSTheme.composerEffortMediumTint
            )
        case "high":
            return IOSReasoningEffortVisualStyle(
                tier: 3,
                litBars: 3,
                primaryTint: IOSTheme.composerEffortHighTint,
                secondaryTint: IOSTheme.composerEffortHighTint
            )
        case "xhigh", "max", "ultra", "extreme":
            return IOSReasoningEffortVisualStyle(
                tier: 4,
                litBars: 4,
                primaryTint: IOSTheme.composerEffortPeakTint,
                secondaryTint: IOSTheme.composerEffortPeakAccent
            )
        default:
            return IOSReasoningEffortVisualStyle(
                tier: 2,
                litBars: 2,
                primaryTint: IOSTheme.composerEffortMediumTint,
                secondaryTint: IOSTheme.composerEffortMediumTint
            )
        }
    }
}

/// Compact 4-bar ascending cognitive intensity indicator (`▁▃▅▇`).
struct IOSReasoningIntensityBars: View {
    var style: IOSReasoningEffortVisualStyle
    var scale: CGFloat = 1.0

    private static let heights: [CGFloat] = [3.5, 5.5, 7.5, 9.5]

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.3 * scale) {
            ForEach(0..<4, id: \.self) { index in
                let isLit = index < style.litBars
                Capsule()
                    .fill(barFill(at: index, isLit: isLit))
                    .frame(
                        width: 1.85 * scale,
                        height: Self.heights[index] * scale
                    )
            }
        }
        .frame(height: 9.5 * scale, alignment: .bottom)
        .accessibilityHidden(true)
    }

    private func barFill(at index: Int, isLit: Bool) -> AnyShapeStyle {
        guard isLit else {
            return AnyShapeStyle(style.primaryTint.opacity(0.22))
        }
        if style.isPeak {
            return AnyShapeStyle(index >= 2 ? style.secondaryTint : style.primaryTint)
        }
        return AnyShapeStyle(style.primaryTint)
    }
}

/// Shared reasoning effort pill combining intensity color, optional 4-bar meter,
/// and localized label across the composer trigger and picker sheet.
struct IOSReasoningEffortBadge: View {
    var rawLevel: String?
    var label: String
    var showBars: Bool = true
    var isActive: Bool = false
    var size: BadgeSize = .compact

    enum BadgeSize {
        case compact
        case regular
    }

    private var style: IOSReasoningEffortVisualStyle {
        IOSReasoningEffortVisualStyle.resolve(for: rawLevel)
    }

    var body: some View {
        let horizontalPadding: CGFloat = size == .compact ? 6 : 8.5
        let verticalPadding: CGFloat = size == .compact ? 2 : 3
        let fontSize: CGFloat = size == .compact ? 10.5 : 11.5
        let barScale: CGFloat = size == .compact ? 0.92 : 1.05

        HStack(spacing: size == .compact ? 4 : 5) {
            if showBars && style.isActive {
                IOSReasoningIntensityBars(style: style, scale: barScale)
            }
            Text(verbatim: label)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(labelForeground)
                .lineLimit(1)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(Capsule().fill(badgeBackground))
        .overlay(
            Capsule()
                .strokeBorder(badgeBorder, lineWidth: style.isPeak ? 0.7 : 0.55)
        )
        .fixedSize(horizontal: true, vertical: false)
    }

    private var labelForeground: AnyShapeStyle {
        if style.isPeak {
            return AnyShapeStyle(style.gradient)
        }
        return AnyShapeStyle(style.primaryTint)
    }

    private var badgeBackground: AnyShapeStyle {
        if !style.isActive {
            return AnyShapeStyle(IOSTheme.popoverControlFill)
        }
        if style.isPeak {
            let alpha = isActive ? 0.19 : 0.13
            return AnyShapeStyle(
                LinearGradient(
                    colors: [style.primaryTint.opacity(alpha), style.secondaryTint.opacity(alpha)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        return AnyShapeStyle(style.primaryTint.opacity(isActive ? 0.17 : 0.12))
    }

    private var badgeBorder: AnyShapeStyle {
        if !style.isActive {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [IOSTheme.popoverCardStroke, IOSTheme.popoverCardStroke.opacity(0.6)],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
        }
        if style.isPeak {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [style.primaryTint.opacity(0.42), style.secondaryTint.opacity(0.36)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        return AnyShapeStyle(
            LinearGradient(
                colors: [style.primaryTint.opacity(0.34), style.primaryTint.opacity(0.20)],
                startPoint: .top,
                endPoint: .bottom
            )
        )
    }
}

/// Four-pip operational risk gauge visualizing a permission mode's autonomy
/// from 0 (read-only / fail-closed) to 4 (unprompted local bypass).
struct IOSPermissionRiskMeter: View {
    var level: Int
    var tint: Color

    var body: some View {
        HStack(spacing: 2.5) {
            ForEach(0..<4, id: \.self) { index in
                let isLit = index < level
                Capsule()
                    .fill(isLit ? tint.opacity(0.88) : tint.opacity(0.18))
                    .frame(width: 6.5, height: 3)
            }
        }
        .accessibilityHidden(true)
    }
}
