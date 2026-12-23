//
//  IOSSettingsSheet.swift
//  PiCodeIOS
//
//  Lightweight native iOS preferences sheet for in-app language and appearance
//  selection, mirroring desktop Pie's General / Appearance controls.
//

import PieCore
import SwiftUI

struct IOSSettingsSheet: View {
    @Bindable var model: IOSAppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        NavigationStack {
            Form {
                Section {
                    Picker("Language", selection: $model.language) {
                        ForEach(IOSAppLanguage.allCases) { option in
                            Text(verbatim: option.displayName).tag(option)
                        }
                    }

                    Picker("Appearance", selection: $model.appearance) {
                        ForEach(IOSAppAppearance.allCases) { option in
                            Text(verbatim: option.label).tag(option)
                        }
                    }
                } header: {
                    Text("Interface")
                } footer: {
                    Text("Language changes take effect immediately across all screens.")
                }

                Section {
                    Picker("Thinking Process", selection: $model.thinkingDisplayMode) {
                        ForEach(RemoteThinkingDisplayMode.allCases) { mode in
                            Text(verbatim: mode.iosLabel).tag(mode)
                        }
                    }
                } header: {
                    Text("Conversation")
                } footer: {
                    Text("Fold reasoning traces and tool calls into a compact summary rail above each reply.")
                }

                Section {
                    Picker("Dictation Language", selection: $model.dictationLocale) {
                        ForEach(IOSSpeechLocaleOption.allCases) { option in
                            Text(verbatim: option.label).tag(option)
                        }
                    }

                    Toggle("Prefer On-Device Recognition", isOn: $model.dictationPreferOnDevice)
                } header: {
                    Text("Voice Input")
                } footer: {
                    Text("Uses Apple Speech Recognition to transcribe speech directly into the composer, keeping audio on-device whenever supported.")
                }
            }
            .navigationTitle("Settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
