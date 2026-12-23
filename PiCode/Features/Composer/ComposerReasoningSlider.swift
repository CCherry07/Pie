//
//  ComposerReasoningSlider.swift
//  PiCode
//
//  A macOS 27 Liquid Glass stepped reasoning-effort control backed by native
//  `Slider` with `SliderTick` stops, plus the shared cognitive-intensity visual
//  language (color spectrum + 4-bar ascending signal meter) used by both the
//  composer model pill and the model picker popover.
//

import SwiftUI

/// Visual energy tier derived from a raw reasoning effort level so both the
/// composer pill and the reasoning slider express intensity along one coherent
/// spectrum: muted (off) → cool mist-slate (minimal/low) → cobalt (medium) →
/// royal violet (high) → vivid orchid-flame gradient (xhigh/max/ultra).
struct ReasoningEffortVisualStyle: Equatable {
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

    static func resolve(for rawLevel: String?) -> ReasoningEffortVisualStyle {
        let normalized = rawLevel?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""

        switch normalized {
        case "", "off", "none":
            return ReasoningEffortVisualStyle(
                tier: 0,
                litBars: 0,
                primaryTint: AppTheme.composerControlIcon,
                secondaryTint: AppTheme.composerControlIcon
            )
        case "minimal", "min", "low":
            return ReasoningEffortVisualStyle(
                tier: 1,
                litBars: 1,
                primaryTint: AppTheme.composerEffortMinimalTint,
                secondaryTint: AppTheme.composerEffortMinimalTint
            )
        case "medium", "med", "balanced":
            return ReasoningEffortVisualStyle(
                tier: 2,
                litBars: 2,
                primaryTint: AppTheme.composerEffortMediumTint,
                secondaryTint: AppTheme.composerEffortMediumTint
            )
        case "high":
            return ReasoningEffortVisualStyle(
                tier: 3,
                litBars: 3,
                primaryTint: AppTheme.composerEffortHighTint,
                secondaryTint: AppTheme.composerEffortHighTint
            )
        case "xhigh", "max", "ultra", "extreme":
            return ReasoningEffortVisualStyle(
                tier: 4,
                litBars: 4,
                primaryTint: AppTheme.composerEffortPeakTint,
                secondaryTint: AppTheme.composerEffortPeakAccent
            )
        default:
            return ReasoningEffortVisualStyle(
                tier: 2,
                litBars: 2,
                primaryTint: AppTheme.composerEffortMediumTint,
                secondaryTint: AppTheme.composerEffortMediumTint
            )
        }
    }
}

/// Compact 4-bar ascending cognitive intensity indicator (`▁▃▅▇`).
struct ReasoningIntensityBars: View {
    var style: ReasoningEffortVisualStyle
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
/// and localized label across the composer trigger and the reasoning slider.
struct ReasoningEffortBadge: View {
    var rawLevel: String?
    var label: String
    var showBars: Bool = true
    var isActive: Bool = false
    var size: BadgeSize = .compact

    enum BadgeSize {
        case compact
        case regular
    }

    private var style: ReasoningEffortVisualStyle {
        ReasoningEffortVisualStyle.resolve(for: rawLevel)
    }

    var body: some View {
        let horizontalPadding: CGFloat = size == .compact ? 5.5 : 8.5
        let verticalPadding: CGFloat = size == .compact ? 1.5 : 3
        let fontSize: CGFloat = size == .compact ? 10.5 : 11.5
        let barScale: CGFloat = size == .compact ? 0.92 : 1.05

        HStack(spacing: size == .compact ? 4 : 5) {
            if showBars && style.isActive {
                ReasoningIntensityBars(style: style, scale: barScale)
            }
            Text(verbatim: label)
                .font(.system(size: fontSize, weight: .semibold))
                .foregroundStyle(labelForeground)
                .lineLimit(1)
        }
        .padding(.horizontal, horizontalPadding)
        .padding(.vertical, verticalPadding)
        .background(
            Capsule()
                .fill(badgeBackground)
        )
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
            return AnyShapeStyle(AppTheme.popoverControlFill)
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
                    colors: [AppTheme.popoverCardStroke, AppTheme.popoverCardStroke.opacity(0.6)],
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

struct ComposerReasoningSlider: View {
    let levels: [String]
    let selectedLevel: String?
    let onSelect: (String) -> Void

    @State private var displayedIndex: Int
    @State private var isEditing = false

    init(
        levels: [String],
        selectedLevel: String?,
        onSelect: @escaping (String) -> Void
    ) {
        self.levels = levels
        self.selectedLevel = selectedLevel
        self.onSelect = onSelect
        self._displayedIndex = State(initialValue: levels.firstIndex(of: selectedLevel ?? "") ?? 0)
    }

    private var activeLevel: String? {
        if levels.indices.contains(displayedIndex) {
            return levels[displayedIndex]
        }
        return selectedLevel
    }

    private var activeLevelLabel: String {
        activeLevel?.localizedReasoningEffort ?? L10n.string("Default")
    }

    private var effortStyle: ReasoningEffortVisualStyle {
        ReasoningEffortVisualStyle.resolve(for: activeLevel)
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            if levels.isEmpty {
                HStack(spacing: 10) {
                    iconBadge(style: .resolve(for: nil), isUnavailable: true)
                    Text("Reasoning effort unavailable")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 10) {
                    iconBadge(style: effortStyle, isUnavailable: false)

                    Text("Reasoning effort")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    ReasoningEffortBadge(
                        rawLevel: activeLevel,
                        label: activeLevelLabel,
                        showBars: true,
                        isActive: true,
                        size: .regular
                    )
                    .animation(.easeOut(duration: 0.16), value: activeLevelLabel)
                }

                if levels.count >= 2 {
                    Slider(
                        value: sliderBinding,
                        in: 0...Double(levels.count - 1),
                        step: 1,
                        label: { Text("Reasoning effort") },
                        tick: { value in
                            let index = Int(value.rounded())
                            let isSelected = index == displayedIndex
                            let raw = levels.indices.contains(index) ? levels[index] : ""
                            let label = raw.isEmpty ? "" : raw.localizedReasoningEffort
                            let tickStyle = ReasoningEffortVisualStyle.resolve(for: raw)
                            return SliderTick(value) {
                                Text(verbatim: label)
                                    .font(.system(
                                        size: levels.count >= 6 ? 10 : 10.5,
                                        weight: isSelected ? .semibold : .regular
                                    ))
                                    .foregroundStyle(
                                        isSelected
                                            ? (tickStyle.isActive ? tickStyle.primaryTint : Color.primary)
                                            : Color.secondary
                                    )
                                    .lineLimit(1)
                            }
                        },
                        onEditingChanged: { editing in
                            isEditing = editing
                            if !editing {
                                commitSelection(at: displayedIndex)
                            }
                        }
                    )
                    .tint(effortStyle.isActive ? effortStyle.primaryTint : AppTheme.accent)
                    .labelsHidden()
                    .accessibilityLabel("Reasoning effort")
                    .accessibilityValue(activeLevelLabel)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .fill(AppTheme.popoverCardFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .stroke(AppTheme.popoverCardStroke, lineWidth: 0.5)
        )
        .onAppear(perform: synchronizeSelection)
        .onChange(of: levels) { _, _ in synchronizeSelection() }
        .onChange(of: selectedLevel) { _, _ in
            if !isEditing {
                synchronizeSelection()
            }
        }
    }

    private func iconBadge(style: ReasoningEffortVisualStyle, isUnavailable: Bool) -> some View {
        HugeIcon(name: "bulb", size: 13)
            .foregroundStyle(
                isUnavailable
                    ? AnyShapeStyle(.tertiary)
                    : (style.isPeak
                        ? AnyShapeStyle(style.gradient)
                        : (style.isActive ? AnyShapeStyle(style.primaryTint) : AnyShapeStyle(.secondary)))
            )
            .frame(width: 26, height: 26)
            .background(
                Circle()
                    .fill(
                        style.isActive
                            ? (style.isPeak
                                ? AnyShapeStyle(
                                    LinearGradient(
                                        colors: [style.primaryTint.opacity(0.18), style.secondaryTint.opacity(0.16)],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    )
                                )
                                : AnyShapeStyle(style.primaryTint.opacity(0.14)))
                            : AnyShapeStyle(AppTheme.popoverControlFill)
                    )
            )
            .animation(.easeOut(duration: 0.16), value: style)
    }

    private var sliderBinding: Binding<Double> {
        Binding(
            get: { Double(displayedIndex) },
            set: { newValue in
                guard !levels.isEmpty else { return }
                let clamped = min(max(Int(newValue.rounded()), 0), levels.count - 1)
                displayedIndex = clamped
                if !isEditing {
                    commitSelection(at: clamped)
                }
            }
        )
    }

    private func commitSelection(at index: Int) {
        guard levels.indices.contains(index) else { return }
        let level = levels[index]
        guard level != selectedLevel else { return }
        onSelect(level)
    }

    private func synchronizeSelection() {
        displayedIndex = levels.firstIndex(of: selectedLevel ?? "") ?? 0
    }
}
