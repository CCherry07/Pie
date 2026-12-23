//
//  ThemeColorStudioComponents.swift
//  PiCode
//
//  Visual theme preset cards, live Light/Dark workspace preview, contrast
//  diagnostics banner, and Hex + ColorPicker controls for Pie's Color Studio.
//

import AppKit
import SwiftUI

// MARK: - Preset Card

struct ThemePresetCard: View {
    var title: String
    var subtitle: String? = nil
    var light: ThemeModePalette
    var dark: ThemeModePalette
    var isSelected: Bool
    var isCustomized: Bool = false
    var onSelect: () -> Void
    var onDelete: (() -> Void)? = nil

    @State private var isHovered = false

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 6) {
                // Dual-track thumbnail rasterized into a single cached Metal texture
                // so scrolling 11+ presets never diffs ~280 miniature shape nodes.
                HStack(spacing: 0) {
                    miniTrack(light)
                    miniTrack(dark)
                }
                .drawingGroup(opaque: true)
                .frame(height: 50)
                .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(
                            isSelected ? AppTheme.accent : AppTheme.cardStroke.opacity(isHovered ? 1.0 : 0.78),
                            lineWidth: isSelected ? 2 : 1
                        )
                )
                .padding(2)
                .overlay(
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .strokeBorder(
                            isSelected ? AppTheme.accent.opacity(0.35) : Color.clear,
                            lineWidth: 1.5
                        )
                )

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 5) {
                        Text(verbatim: title)
                            .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.9))
                            .lineLimit(1)
                            .truncationMode(.tail)

                        if isCustomized {
                            Circle()
                                .fill(AppTheme.accent)
                                .frame(width: 5, height: 5)
                                .help(L10n.string("Has custom color overrides"))
                        }

                        Spacer(minLength: 4)

                        if let onDelete, isHovered {
                            Button {
                                onDelete()
                            } label: {
                                HugeIcon(name: "delete-01", size: 11)
                                    .foregroundStyle(.secondary)
                                    .frame(width: 16, height: 16)
                            }
                            .buttonStyle(.plain)
                            .help(L10n.string("Delete custom theme"))
                        } else if isSelected {
                            HugeIcon(name: "checkmark-circle-01", size: 12.5)
                                .foregroundStyle(AppTheme.accent)
                        }
                    }

                    if let subtitle, !subtitle.isEmpty {
                        Text(LocalizedStringKey(subtitle))
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.horizontal, 2)
            }
            .padding(5)
            .background(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(isHovered && !isSelected ? AppTheme.sidebarRowHighlight.opacity(0.55) : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }

    private func miniTrack(_ mode: ThemeModePalette) -> some View {
        HStack(spacing: 0) {
            // Miniature floating macOS sidebar column
            VStack(alignment: .leading, spacing: 2.5) {
                HStack(spacing: 1.5) {
                    Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34).opacity(0.85)).frame(width: 2.8, height: 2.8)
                    Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18).opacity(0.85)).frame(width: 2.8, height: 2.8)
                    Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25).opacity(0.85)).frame(width: 2.8, height: 2.8)
                }
                .padding(.bottom, 1.5)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(mode.accent.color())
                    .frame(width: 11, height: 2.4)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(mode.foreground.color(alpha: 0.36))
                    .frame(width: 9, height: 2)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(mode.foreground.color(alpha: 0.20))
                    .frame(width: 8, height: 2)
                Spacer(minLength: 0)
            }
            .padding(.top, 5)
            .padding(.horizontal, 4)
            .frame(width: 20)
            .frame(maxHeight: .infinity)
            .background(mode.surface.color())

            // Miniature canvas column (bubble + Markdown heading/code/link bars)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 2) {
                    Spacer(minLength: 0)
                    RoundedRectangle(cornerRadius: 2.5)
                        .fill(mode.userBubble.color())
                        .frame(width: 20, height: 6)
                }
                RoundedRectangle(cornerRadius: 1.2)
                    .fill(mode.markdown.heading.color())
                    .frame(width: 18, height: 2.2)
                HStack(spacing: 2.5) {
                    RoundedRectangle(cornerRadius: 1.8)
                        .fill(mode.markdown.inlineCodeBg.color())
                        .frame(width: 15, height: 4.5)
                        .overlay(
                            RoundedRectangle(cornerRadius: 1)
                                .fill(mode.markdown.inlineCode.color())
                                .frame(width: 9, height: 1.8)
                        )
                    RoundedRectangle(cornerRadius: 1.2)
                        .fill(mode.markdown.link.color())
                        .frame(width: 11, height: 2.2)
                }
                HStack(spacing: 2.5) {
                    RoundedRectangle(cornerRadius: 1.2)
                        .fill(mode.syntax.keyword.color())
                        .frame(width: 11, height: 2.2)
                    RoundedRectangle(cornerRadius: 1.2)
                        .fill(mode.syntax.string.color())
                        .frame(width: 13, height: 2.2)
                }
                Spacer(minLength: 0)
            }
            .padding(5)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(mode.background.color())
        }
    }
}

// MARK: - Live Workspace Preview

struct ThemeLiveWorkspacePreview: View, Equatable {
    var palette: ResolvedThemePalette

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.palette == rhs.palette
    }

    private static let previewSnippet = """
    // Live syntax & surface preview
    struct ThemeConfig {
        let accent: String = "custom"
        var contrast: Double = 14.2
    }
    """

    var body: some View {
        let fg = palette.foreground.color()
        let fg2 = palette.foreground.color(alpha: palette.isDark ? 0.62 : 0.58)
        let border = (palette.isDark ? ThemeColor.white : ThemeColor.black)
            .color(alpha: palette.isDark ? 0.12 : 0.10)
        let highlighted = SyntaxHighlighter.highlight(
            Self.previewSnippet,
            language: SyntaxLanguage(identifier: "swift"),
            theme: SyntaxTheme.from(palette: palette)
        )

        VStack(alignment: .leading, spacing: 10) {
            // Concentric macOS 27 Liquid Glass bezel (18pt outer, 6pt inset, 12pt inner canvas)
            HStack(spacing: 0) {
                // Miniature sidebar with macOS window chrome dots
                VStack(alignment: .leading, spacing: 7) {
                    HStack(spacing: 5) {
                        HStack(spacing: 4) {
                            Circle().fill(Color(red: 1.0, green: 0.37, blue: 0.34)).frame(width: 6.5, height: 6.5)
                            Circle().fill(Color(red: 1.0, green: 0.74, blue: 0.18)).frame(width: 6.5, height: 6.5)
                            Circle().fill(Color(red: 0.16, green: 0.79, blue: 0.25)).frame(width: 6.5, height: 6.5)
                        }
                        Spacer(minLength: 0)
                        Circle()
                            .fill(palette.accent.color())
                            .frame(width: 6, height: 6)
                    }
                    .padding(.bottom, 3)

                    sidebarPill(title: "Theme Refactor", active: true, fg: fg, fg2: fg2)
                    sidebarPill(title: "Browser MCP", active: false, fg: fg, fg2: fg2)
                    sidebarPill(title: "Diff Review", active: false, fg: fg, fg2: fg2)

                    Spacer(minLength: 0)

                    HStack(spacing: 5) {
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(palette.accent.color())
                            .frame(width: 15, height: 15)
                            .overlay(
                                Image(systemName: "sparkles")
                                    .font(.system(size: 7.5, weight: .bold))
                                    .foregroundStyle(palette.accentForeground.color())
                            )
                        Text(palette.isDark ? "Dark Track" : "Light Track")
                            .font(.system(size: 10.5, weight: .medium))
                            .foregroundStyle(fg2)
                    }
                }
                .padding(11)
                .frame(width: 146, alignment: .topLeading)
                .frame(maxHeight: .infinity)
                .background(palette.elevated.color())

                Rectangle()
                    .fill(border)
                    .frame(width: 1)

                // Miniature conversation + code + diff canvas
                VStack(alignment: .leading, spacing: 10) {
                    // User bubble
                    HStack {
                        Spacer(minLength: 24)
                        Text("Make dark mode pure black with emerald accent.")
                            .font(.system(size: 11.5))
                            .foregroundStyle(fg)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(
                                Color(nsColor: palette.userBubbleNSColor),
                                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                            )
                    }

                    // Assistant Markdown preview (heading, bullet, inline code, link, blockquote, hr)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text("Markdown Theme")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(palette.markdown.heading.color())
                            Spacer(minLength: 0)
                            Text("Apply")
                                .font(.system(size: 10.5, weight: .semibold))
                                .foregroundStyle(palette.accentForeground.color())
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3)
                                .background(palette.accent.color(), in: Capsule())
                        }

                        HStack(spacing: 5) {
                            Text(verbatim: "•")
                                .font(.system(size: 12, weight: .bold))
                                .foregroundStyle(palette.markdown.listBullet.color())
                            Text("Updated")
                                .font(.system(size: 11.5))
                                .foregroundStyle(fg)
                            Text(verbatim: "mdCode")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(palette.markdown.inlineCode.color())
                                .padding(.horizontal, 5)
                                .padding(.vertical, 1.5)
                                .background(
                                    palette.markdown.inlineCodeBg.color(),
                                    in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                                )
                            Text(verbatim: "ThemePalette.swift")
                                .font(.system(size: 11.5))
                                .foregroundStyle(palette.markdown.link.color())
                                .underline(true, color: palette.markdown.link.color(alpha: 0.55))
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }

                        HStack(spacing: 7) {
                            RoundedRectangle(cornerRadius: 1.5)
                                .fill(palette.markdown.quoteBorder.color())
                                .frame(width: 2.5, height: 14)
                            Text("Headings, quotes, links & inline code follow the active theme.")
                                .font(.system(size: 11))
                                .italic()
                                .foregroundStyle(palette.markdown.quote.color())
                                .lineLimit(1)
                        }

                        Rectangle()
                            .fill(palette.markdown.hr.color())
                            .frame(height: 1)
                    }

                    // Syntax-highlighted code card
                    Text(highlighted)
                        .font(Typography.codeBlockCompact)
                        .foregroundStyle(fg)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(10)
                        .background(
                            palette.codeBg.color(),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(border, lineWidth: 1)
                        )

                    // Diff preview lines
                    VStack(alignment: .leading, spacing: 0) {
                        HStack(spacing: 6) {
                            Text("−")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.diffRemoved.color())
                            Text("background = #171717")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(fg)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.diffRemoved.color(alpha: palette.isDark ? 0.15 : 0.10))

                        HStack(spacing: 6) {
                            Text("+")
                                .font(.system(size: 11, weight: .bold, design: .monospaced))
                                .foregroundStyle(palette.diffAdded.color())
                            Text("background = \(palette.background.displayHexString)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(fg)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(palette.diffAdded.color(alpha: palette.isDark ? 0.15 : 0.10))
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(border, lineWidth: 1)
                    )
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .topLeading)
                .background(palette.background.color())
            }
            .frame(minHeight: 204)
            .environment(\.colorScheme, palette.isDark ? .dark : .light)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(AppTheme.cardStroke.opacity(0.75), lineWidth: 1)
            )
            .padding(6)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(AppTheme.elevated)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
            )

            // WCAG Contrast Diagnostics Strip
            contrastStrip
        }
    }

    private func sidebarPill(title: String, active: Bool, fg: Color, fg2: Color) -> some View {
        let hoverFill = (palette.isDark ? ThemeColor.white : ThemeColor.black)
            .color(alpha: palette.isDark ? 0.09 : 0.06)
        return HStack(spacing: 5) {
            RoundedRectangle(cornerRadius: 2)
                .fill(active ? palette.accent.color() : fg2.opacity(0.4))
                .frame(width: 3, height: 11)
            Text(verbatim: title)
                .font(.system(size: 11, weight: active ? .medium : .regular))
                .foregroundStyle(active ? fg : fg2)
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(
            active ? hoverFill : Color.clear,
            in: RoundedRectangle(cornerRadius: 6, style: .continuous)
        )
    }

    @ViewBuilder
    private var contrastStrip: some View {
        let report = palette.contrast
        HStack(spacing: 10) {
            contrastBadge(
                label: L10n.string("Text"),
                ratio: report.textOnBackground,
                isWarning: report.isTextContrastLow
            )
            contrastBadge(
                label: L10n.string("Accent"),
                ratio: report.accentOnBackground,
                isWarning: report.isAccentContrastLow
            )

            if report.isTrackPolarityInverted {
                HStack(spacing: 4) {
                    HugeIcon(name: "alert-01", size: 11.5)
                    Text(
                        report.isDarkTrack
                            ? L10n.string("Background is very bright for Dark mode")
                            : L10n.string("Background is very dark for Light mode")
                    )
                    .font(.system(size: 11))
                    .lineLimit(1)
                }
                .foregroundStyle(.orange)
            } else if report.isTextContrastLow {
                HStack(spacing: 4) {
                    HugeIcon(name: "alert-01", size: 11.5)
                    Text("Low text contrast (< 4.5:1)")
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
                .foregroundStyle(.orange)
            }

            Spacer(minLength: 0)

            Text(verbatim: "\(palette.background.displayHexString) · \(palette.accent.displayHexString)")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
        }
    }

    private func contrastBadge(label: String, ratio: Double, isWarning: Bool) -> some View {
        HStack(spacing: 4.5) {
            Circle()
                .fill(isWarning ? Color.orange : Color.green)
                .frame(width: 6, height: 6)
            Text(verbatim: "\(label) \(String(format: "%.1f", ratio)):1")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(isWarning ? Color.orange : .secondary)
        }
        .padding(.horizontal, 8.5)
        .padding(.vertical, 3.5)
        .background(
            Capsule().fill(isWarning ? Color.orange.opacity(0.12) : AppTheme.sidebarRowHighlight)
        )
        .overlay(
            Capsule().strokeBorder(
                isWarning ? Color.orange.opacity(0.35) : AppTheme.cardStroke.opacity(0.55),
                lineWidth: 0.75
            )
        )
    }
}

// MARK: - Color Picker + Hex Editor Row

struct ThemeColorTokenControl: View {
    var title: LocalizedStringKey
    var detail: LocalizedStringKey? = nil
    var effectiveColor: ThemeColor
    var isOverridden: Bool
    var isDisabled: Bool = false
    var onChange: (ThemeColor) -> Void
    var onReset: () -> Void

    @State private var hexDraft: String = ""
    @FocusState private var isHexFocused: Bool

    var body: some View {
        SettingsRow(title, detail: detail) {
            HStack(spacing: 8) {
                if isOverridden {
                    Button {
                        onReset()
                    } label: {
                        HugeIcon(name: "refresh", size: 11.5)
                            .foregroundStyle(.secondary)
                            .frame(width: 24, height: 24)
                            .background(Circle().fill(AppTheme.sidebarRowHighlight))
                            .overlay(Circle().strokeBorder(AppTheme.cardStroke.opacity(0.65), lineWidth: 0.75))
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string("Reset this color to preset default"))
                    .disabled(isDisabled)
                }

                TextField("#RRGGBB", text: $hexDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12, design: .monospaced))
                    .multilineTextAlignment(.center)
                    .frame(width: 78)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .background(
                        Capsule()
                            .fill(AppTheme.background.opacity(0.75))
                    )
                    .overlay(
                        Capsule()
                            .strokeBorder(
                                isHexFocused ? AppTheme.accent : AppTheme.cardStroke.opacity(0.8),
                                lineWidth: isHexFocused ? 1.25 : 1
                            )
                    )
                    .focused($isHexFocused)
                    .disabled(isDisabled)
                    .onSubmit { commitHexDraft() }
                    .onChange(of: isHexFocused) { _, focused in
                        if !focused { commitHexDraft() }
                    }

                ColorPicker(
                    "",
                    selection: Binding(
                        get: { effectiveColor.color() },
                        set: { newSwiftUIColor in
                            let parsed = ThemeColor(swiftUIColor: newSwiftUIColor)
                            if parsed != effectiveColor {
                                hexDraft = parsed.displayHexString
                                onChange(parsed)
                            }
                        }
                    ),
                    supportsOpacity: false
                )
                .labelsHidden()
                .disabled(isDisabled)
            }
            .opacity(isDisabled ? 0.5 : 1)
        }
        .onAppear {
            hexDraft = effectiveColor.displayHexString
        }
        .onChange(of: effectiveColor) { _, newValue in
            if !isHexFocused {
                hexDraft = newValue.displayHexString
            }
        }
    }

    private func commitHexDraft() {
        if let parsed = ThemeColor(hex: hexDraft) {
            hexDraft = parsed.displayHexString
            if parsed != effectiveColor {
                onChange(parsed)
            }
        } else {
            hexDraft = effectiveColor.displayHexString
        }
    }
}

/// Compact token chip used inside the expandable Advanced Colors grid.
struct ThemeCompactTokenEditor: View {
    var label: LocalizedStringKey
    var effectiveColor: ThemeColor
    var isOverridden: Bool
    var onChange: (ThemeColor) -> Void
    var onReset: () -> Void

    @State private var hexDraft: String = ""
    @FocusState private var isHexFocused: Bool

    var body: some View {
        HStack(spacing: 8) {
            ColorPicker(
                "",
                selection: Binding(
                    get: { effectiveColor.color() },
                    set: { newColor in
                        let parsed = ThemeColor(swiftUIColor: newColor)
                        if parsed != effectiveColor {
                            hexDraft = parsed.displayHexString
                            onChange(parsed)
                        }
                    }
                ),
                supportsOpacity: false
            )
            .labelsHidden()

            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 4) {
                    Text(label)
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if isOverridden {
                        Circle()
                            .fill(AppTheme.accent)
                            .frame(width: 4.5, height: 4.5)
                    }
                }
                TextField("#RRGGBB", text: $hexDraft)
                    .textFieldStyle(.plain)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .focused($isHexFocused)
                    .onSubmit { commitHexDraft() }
                    .onChange(of: isHexFocused) { _, focused in
                        if !focused { commitHexDraft() }
                    }
            }

            Spacer(minLength: 4)

            if isOverridden {
                Button {
                    onReset()
                } label: {
                    HugeIcon(name: "refresh", size: 10.5)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .help(L10n.string("Reset to preset default"))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7.5)
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.background.opacity(0.65))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(
                    isHexFocused ? AppTheme.accent : AppTheme.cardStroke.opacity(0.7),
                    lineWidth: isHexFocused ? 1.25 : 1
                )
        )
        .onAppear {
            hexDraft = effectiveColor.displayHexString
        }
        .onChange(of: effectiveColor) { _, newValue in
            if !isHexFocused {
                hexDraft = newValue.displayHexString
            }
        }
    }

    private func commitHexDraft() {
        if let parsed = ThemeColor(hex: hexDraft) {
            hexDraft = parsed.displayHexString
            if parsed != effectiveColor {
                onChange(parsed)
            }
        } else {
            hexDraft = effectiveColor.displayHexString
        }
    }
}

/// Clickable circular swatch button for quick accent or canvas picking.
struct ThemeQuickSwatchButton: View {
    var color: ThemeColor
    var secondaryColor: ThemeColor? = nil
    var title: String
    var isSelected: Bool
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            ZStack {
                if let secondaryColor {
                    Circle()
                        .fill(color.color())
                        .overlay(
                            Circle()
                                .trim(from: 0, to: 0.5)
                                .fill(secondaryColor.color())
                                .rotationEffect(.degrees(-45))
                        )
                } else {
                    Circle()
                        .fill(color.color())
                }

                Circle()
                    .strokeBorder(
                        isSelected ? AppTheme.accent : Color.primary.opacity(0.14),
                        lineWidth: isSelected ? 2 : 0.75
                    )
            }
            .frame(width: 22, height: 22)
            .padding(2)
            .overlay(
                Circle()
                    .strokeBorder(isSelected ? AppTheme.accent.opacity(0.45) : .clear, lineWidth: 1.5)
            )
            .scaleEffect(isHovered ? 1.08 : 1.0)
            .animation(.spring(response: 0.2, dampingFraction: 0.75), value: isHovered)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}
