//
//  DictationMicButton.swift
//  PiCode
//
//  Compact native voice dictation toggle button shared across Composer, Quick
//  Annotation, Diff Comment Composer, and Git Commit/PR sheets.
//

import SwiftUI

// MARK: - Environment Wiring

private struct SpeechDictationControllerKey: EnvironmentKey {
    static let defaultValue: SpeechDictationController? = nil
}

private struct SpeechDictationPreferOnDeviceKey: EnvironmentKey {
    static let defaultValue: Bool = true
}

private struct SpeechDictationLocaleKey: EnvironmentKey {
    static let defaultValue: String = SpeechDictationLocaleOption.auto.rawValue
}

private struct SpeechDictationErrorReporterKey: EnvironmentKey {
    static let defaultValue: (@MainActor (String) -> Void)? = nil
}

extension EnvironmentValues {
    var speechDictationController: SpeechDictationController? {
        get { self[SpeechDictationControllerKey.self] }
        set { self[SpeechDictationControllerKey.self] = newValue }
    }

    var speechDictationPreferOnDevice: Bool {
        get { self[SpeechDictationPreferOnDeviceKey.self] }
        set { self[SpeechDictationPreferOnDeviceKey.self] = newValue }
    }

    var speechDictationLocale: String {
        get { self[SpeechDictationLocaleKey.self] }
        set { self[SpeechDictationLocaleKey.self] = newValue }
    }

    var speechDictationErrorReporter: (@MainActor (String) -> Void)? {
        get { self[SpeechDictationErrorReporterKey.self] }
        set { self[SpeechDictationErrorReporterKey.self] = newValue }
    }
}

// MARK: - Formatting & Live Waveform

enum DictationDurationFormatter {
    static func format(elapsedSeconds: TimeInterval) -> String {
        let total = max(0, Int(elapsedSeconds.rounded(.down)))
        let minutes = total / 60
        let seconds = total % 60
        return String(format: "%d:%02d", minutes, seconds)
    }
}

private struct DictationWaveformView: View {
    var samples: [Float]
    var liveLevel: Float
    var barCount: Int
    var barWidth: CGFloat
    var barSpacing: CGFloat
    var minHeight: CGFloat
    var maxHeight: CGFloat
    var reduceMotion: Bool

    private static let envelope6: [CGFloat] = [0.52, 0.80, 1.0, 0.94, 0.76, 0.48]
    private static let envelope4: [CGFloat] = [0.58, 1.0, 0.88, 0.54]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0, paused: reduceMotion)) { timeline in
            let phase = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate * 4.4
            let envelope = barCount == 4 ? Self.envelope4 : Self.envelope6

            HStack(spacing: barSpacing) {
                ForEach(0..<barCount, id: \.self) { index in
                    let sampleIndex = sampleIndexForBar(index)
                    let sample = sampleIndex < samples.count ? CGFloat(samples[sampleIndex]) : 0
                    let weight = index < envelope.count ? envelope[index] : 0.7
                    let breath: CGFloat = reduceMotion
                        ? 0.22
                        : (0.14 + 0.14 * CGFloat((sin(phase + Double(index) * 0.95) + 1) * 0.5))
                    let reactive = max(sample, CGFloat(liveLevel) * 0.72)
                    let amplitude = min(1, max(breath, reactive * 0.96 + breath * 0.28)) * weight
                    let height = minHeight + (maxHeight - minHeight) * amplitude

                    Capsule(style: .continuous)
                        .fill(Color.white.opacity(0.84 + 0.16 * min(1, amplitude)))
                        .frame(width: barWidth, height: height)
                }
            }
            .frame(height: maxHeight)
            .animation(.easeOut(duration: 0.08), value: samples)
        }
    }

    private func sampleIndexForBar(_ index: Int) -> Int {
        guard !samples.isEmpty else { return 0 }
        if barCount >= samples.count {
            return min(index, samples.count - 1)
        }
        let offset = samples.count - barCount
        return max(0, offset + index)
    }
}

// MARK: - Button View

struct DictationMicButton: View {
    var targetID: String
    var controller: SpeechDictationController
    @Binding var text: String
    var insertionUTF16Offset: (() -> Int?)? = nil
    var preferOnDevice: Bool = true
    var localeIdentifier: String = SpeechDictationLocaleOption.auto.rawValue
    var iconSize: CGFloat = 14
    var controlSize: CGFloat = 24
    var compactPill: Bool = false
    var showsChrome: Bool = false
    var useLiquidGlass: Bool = false
    var registerShortcut: Bool = false
    var onError: (@MainActor (String) -> Void)? = nil

    @State private var isHovered = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var appLocale
    @Environment(\.piAppearanceRevision) private var appearanceRevision
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isListening: Bool { controller.isListening(for: targetID) }
    private var isRequesting: Bool { controller.isRequesting(for: targetID) }
    private var isOnDevice: Bool { isListening && controller.state.isOnDeviceListening }

    private var activeGradient: LinearGradient {
        if colorScheme == .dark {
            return LinearGradient(
                colors: isHovered
                    ? [Color(red: 1.0, green: 0.38, blue: 0.34), Color(red: 0.90, green: 0.19, blue: 0.25)]
                    : [Color(red: 1.0, green: 0.33, blue: 0.29), Color(red: 0.86, green: 0.16, blue: 0.22)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        return LinearGradient(
            colors: isHovered
                ? [Color(red: 1.0, green: 0.35, blue: 0.32), Color(red: 0.92, green: 0.21, blue: 0.27)]
                : [Color(red: 1.0, green: 0.30, blue: 0.27), Color(red: 0.89, green: 0.17, blue: 0.23)],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    private var activeGlowColor: Color {
        Color(red: 0.95, green: 0.22, blue: 0.27).opacity(
            colorScheme == .dark ? (isHovered ? 0.44 : 0.32) : (isHovered ? 0.32 : 0.22)
        )
    }

    var body: some View {
        let _ = appearanceRevision
        Button {
            toggleDictation()
        } label: {
            if isListening {
                listeningPill
            } else if isRequesting {
                requestingCircle
            } else {
                idleMicButton
            }
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.14), value: isHovered)
        .animation(reduceMotion ? nil : .spring(response: 0.26, dampingFraction: 0.82), value: isListening)
        .help(helpText)
        .accessibilityLabel(helpText)
        .onAppear {
            if registerShortcut {
                controller.registerShortcutTarget(id: targetID) {
                    toggleDictation()
                }
            }
        }
        .onDisappear {
            if registerShortcut {
                controller.unregisterShortcutTarget(id: targetID)
            } else {
                controller.stopIfActive(targetID: targetID)
            }
        }
    }

    @ViewBuilder
    private var listeningPill: some View {
        let stopDiameter = max(14, controlSize - 8)
        let stopSquareSize: CGFloat = compactPill ? 5.5 : 7
        let trailingInset = max(3, (controlSize - stopDiameter) / 2)

        let content = HStack(spacing: compactPill ? 6 : 8) {
            DictationWaveformView(
                samples: controller.audioSamples,
                liveLevel: controller.audioLevel,
                barCount: compactPill ? 4 : 6,
                barWidth: compactPill ? 2.0 : 2.2,
                barSpacing: compactPill ? 2.0 : 2.2,
                minHeight: compactPill ? 3.0 : 3.5,
                maxHeight: compactPill ? 10.5 : 13.5,
                reduceMotion: reduceMotion
            )

            if !compactPill {
                let startDate = controller.listeningStartedAt ?? Date()
                TimelineView(.periodic(from: startDate, by: 1.0)) { context in
                    Text(verbatim: DictationDurationFormatter.format(
                        elapsedSeconds: context.date.timeIntervalSince(startDate)
                    ))
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(Color.white.opacity(0.95))
                    .fixedSize()
                }
            }

            ZStack {
                Circle()
                    .fill(Color.white.opacity(isHovered ? 0.30 : 0.20))
                RoundedRectangle(cornerRadius: compactPill ? 1.4 : 1.8, style: .continuous)
                    .fill(Color.white)
                    .frame(width: stopSquareSize, height: stopSquareSize)
            }
            .frame(width: stopDiameter, height: stopDiameter)
        }
        .padding(.leading, compactPill ? 7 : 10)
        .padding(.trailing, trailingInset)
        .frame(height: controlSize)

        if useLiquidGlass {
            content
                .piGlassSurface(
                    in: Capsule(),
                    interactive: true,
                    tint: Color(red: 0.95, green: 0.22, blue: 0.27).opacity(isHovered ? 0.78 : 0.68),
                    fallbackFill: Color(red: 0.92, green: 0.20, blue: 0.26),
                    fallbackStroke: Color.white.opacity(0.24)
                )
                .shadow(color: activeGlowColor, radius: isHovered ? 7 : 4.5, y: 1.5)
                .scaleEffect(!reduceMotion && isHovered ? 1.02 : 1.0)
                .contentShape(Capsule())
        } else {
            content
                .background(activeGradient, in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(
                            LinearGradient(
                                colors: [Color.white.opacity(0.34), Color.white.opacity(0.06)],
                                startPoint: .top,
                                endPoint: .bottom
                            ),
                            lineWidth: 0.75
                        )
                )
                .shadow(color: activeGlowColor, radius: isHovered ? 7 : 4.5, y: 1.5)
                .scaleEffect(!reduceMotion && isHovered ? 1.02 : 1.0)
                .contentShape(Capsule())
        }
    }

    @ViewBuilder
    private var requestingCircle: some View {
        let spinner = ProgressView()
            .controlSize(.mini)
            .tint(Color(red: 0.94, green: 0.24, blue: 0.28))
            .frame(width: controlSize, height: controlSize)
        if useLiquidGlass {
            spinner
                .piGlassSurface(
                    in: Circle(),
                    interactive: false,
                    fallbackFill: Color(red: 0.95, green: 0.22, blue: 0.27).opacity(colorScheme == .dark ? 0.18 : 0.10),
                    fallbackStroke: Color(red: 0.95, green: 0.22, blue: 0.27).opacity(0.26)
                )
                .contentShape(Circle())
        } else {
            spinner
                .background {
                    Circle()
                        .fill(Color(red: 0.95, green: 0.22, blue: 0.27).opacity(colorScheme == .dark ? 0.18 : 0.10))
                        .overlay(
                            Circle()
                                .strokeBorder(
                                    Color(red: 0.95, green: 0.22, blue: 0.27).opacity(0.26),
                                    lineWidth: 0.75
                                )
                        )
                }
                .contentShape(Circle())
        }
    }

    @ViewBuilder
    private var idleMicButton: some View {
        let glyph = HugeIcon(name: "mic-01", size: iconSize)
            .foregroundStyle(
                isHovered ? AppTheme.composerControlText : AppTheme.composerControlIcon
            )
            .frame(width: controlSize, height: controlSize)
        if useLiquidGlass {
            glyph
                .piGlassSurface(
                    in: Circle(),
                    interactive: true,
                    fallbackFill: isHovered ? AppTheme.composerControlHoverFill : AppTheme.composerControlFill,
                    fallbackStroke: isHovered ? AppTheme.composerControlHoverStroke : AppTheme.composerControlStroke
                )
                .scaleEffect(!reduceMotion && isHovered ? 1.04 : 1.0)
                .contentShape(Circle())
        } else {
            glyph
                .background(
                    Circle()
                        .fill(
                            showsChrome
                                ? (isHovered ? AppTheme.composerControlHoverFill : AppTheme.composerControlFill)
                                : (isHovered ? AppTheme.composerGhostHoverFill : .clear)
                        )
                )
                .overlay {
                    if showsChrome {
                        Circle()
                            .strokeBorder(
                                LinearGradient(
                                    colors: isHovered
                                        ? [AppTheme.composerControlHoverStroke, AppTheme.composerControlHoverStroke]
                                        : [AppTheme.composerControlStrokeTop, AppTheme.composerControlStroke],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 0.75
                            )
                    }
                }
                .contentShape(Circle())
        }
    }

    private var helpText: String {
        if isListening {
            return isOnDevice
                ? L10n.string("Stop offline voice dictation (⇧⌘D)")
                : L10n.string("Stop voice dictation (⇧⌘D)")
        }
        return L10n.string("Voice dictation with Apple Speech (⇧⌘D)")
    }

    private func toggleDictation() {
        let offset = insertionUTF16Offset?()
        controller.toggle(
            targetID: targetID,
            initialText: text,
            insertionUTF16Offset: offset,
            preferOnDevice: preferOnDevice,
            localeIdentifier: localeIdentifier,
            appLocale: appLocale,
            onUpdate: { updated in
                text = updated
            },
            onError: onError
        )
    }
}
