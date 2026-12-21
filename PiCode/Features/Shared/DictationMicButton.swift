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
    var registerShortcut: Bool = false
    var onError: (@MainActor (String) -> Void)? = nil

    @Environment(\.locale) private var appLocale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isListening: Bool { controller.isListening(for: targetID) }
    private var isRequesting: Bool { controller.isRequesting(for: targetID) }
    private var isOnDevice: Bool { isListening && controller.state.isOnDeviceListening }

    var body: some View {
        Button {
            toggleDictation()
        } label: {
            if isListening {
                HStack(spacing: 5) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 6, height: 6)
                        .scaleEffect(reduceMotion ? 1 : (1 + CGFloat(controller.audioLevel) * 0.65))
                        .animation(.easeOut(duration: 0.08), value: controller.audioLevel)

                    HugeIcon(name: "stop")
                        .font(.system(size: max(9, iconSize - 4), weight: .bold))
                        .foregroundStyle(Color.red)

                    if !compactPill {
                        Text(isOnDevice ? "Offline" : "Listening")
                            .font(.system(size: 10.5, weight: .semibold))
                            .foregroundStyle(Color.red)
                    }
                }
                .padding(.horizontal, compactPill ? 6 : 8)
                .frame(height: controlSize)
                .background(Color.red.opacity(0.13), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(Color.red.opacity(0.32), lineWidth: 0.7)
                )
                .contentShape(Capsule())
            } else if isRequesting {
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: controlSize, height: controlSize)
            } else {
                HugeIcon(name: "mic-01")
                    .font(.system(size: iconSize, weight: .regular))
                    .foregroundStyle(.secondary)
                    .frame(width: controlSize, height: controlSize)
                    .contentShape(Rectangle())
            }
        }
        .buttonStyle(.plain)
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
