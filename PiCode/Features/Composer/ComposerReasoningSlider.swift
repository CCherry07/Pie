//
//  ComposerReasoningSlider.swift
//  PiCode
//
//  A macOS 27 Liquid Glass stepped reasoning-effort control backed by native
//  `Slider` with `SliderTick` stops so the thumb, ticks, track fill, keyboard
//  adjustment, and Reduce Transparency behavior follow the system directly.
//

import SwiftUI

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

    private var isEffortActive: Bool {
        guard let raw = activeLevel?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              !raw.isEmpty else {
            return false
        }
        return raw != "off" && raw != "none"
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 10) {
            if levels.isEmpty {
                HStack(spacing: 10) {
                    iconBadge(isHighlighted: false, isUnavailable: true)
                    Text("Reasoning effort unavailable")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
            } else {
                HStack(spacing: 10) {
                    iconBadge(isHighlighted: isEffortActive, isUnavailable: false)

                    Text("Reasoning effort")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.primary)

                    Spacer(minLength: 8)

                    Text(verbatim: activeLevelLabel)
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(isEffortActive ? Color.accentColor : Color.secondary)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(isEffortActive ? Color.accentColor.opacity(0.13) : AppTheme.popoverControlFill)
                        )
                        .lineLimit(1)
                        .fixedSize()
                        .animation(.easeOut(duration: 0.14), value: activeLevelLabel)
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
                            let label = levels.indices.contains(index)
                                ? levels[index].localizedReasoningEffort
                                : ""
                            return SliderTick(value) {
                                Text(verbatim: label)
                                    .font(.system(
                                        size: levels.count >= 6 ? 10 : 10.5,
                                        weight: isSelected ? .semibold : .regular
                                    ))
                                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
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

    private func iconBadge(isHighlighted: Bool, isUnavailable: Bool) -> some View {
        HugeIcon(name: "bulb", size: 13)
            .foregroundStyle(
                isUnavailable
                    ? AnyShapeStyle(.tertiary)
                    : (isHighlighted ? AnyShapeStyle(Color.accentColor) : AnyShapeStyle(.secondary))
            )
            .frame(width: 26, height: 26)
            .background(
                Circle()
                    .fill(isHighlighted ? Color.accentColor.opacity(0.14) : AppTheme.popoverControlFill)
            )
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
