//
//  AppearanceSettingsView.swift
//  PiCode
//
//  Visual appearance, syntax palette, typography, editor indentation,
//  transcript density, and macOS 27 Liquid Glass / motion accessibility overrides.
//

import SwiftUI

struct AppearanceSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    private static let previewSnippet = """
    // Live syntax & typography preview
    struct SessionConfig {
        let model: String = "claude-sonnet-4"
        var maxTokens: Int = 8192
    }
    """

    private var availableCodeFonts: [PreferencesStore.CodeFontFamily] {
        PreferencesStore.CodeFontFamily.allCases.filter {
            $0.isAvailable || $0 == state.preferences.codeFontFamily
        }
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision

        SettingsPage {
            SettingsSection("Theme & Syntax") {
                SettingsRow("Appearance", detail: "Match the system or force a light or dark window.") {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.appearance },
                            set: {
                                state.preferences.appearance = $0
                                state.preferences.persistAppearanceSettings()
                            }
                        ),
                        values: PreferencesStore.Appearance.allCases,
                        label: { $0.label }
                    )
                }

                SettingsRow("Syntax theme", detail: "Color palette for code blocks, diffs, and the built-in code editor.") {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.syntaxPalette },
                            set: {
                                state.preferences.syntaxPalette = $0
                                state.preferences.persistAppearanceSettings()
                            }
                        ),
                        values: PreferencesStore.SyntaxPalette.allCases,
                        label: { $0.label }
                    )
                }

                SettingsBlock {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Preview")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        let highlighted = SyntaxHighlighter.highlight(
                            Self.previewSnippet,
                            language: SyntaxLanguage(identifier: "swift"),
                            theme: SyntaxTheme.theme(forID: state.preferences.syntaxPalette.rawValue)
                        )
                        Text(highlighted)
                            .font(Typography.codeBlock)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(12)
                            .background(AppTheme.background, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .stroke(AppTheme.cardStroke.opacity(0.75), lineWidth: 1)
                            )
                            .padding(6)
                            .piGlassSurface(
                                in: RoundedRectangle(cornerRadius: 15, style: .continuous),
                                interactive: false,
                                fallbackFill: AppTheme.elevated,
                                fallbackStroke: AppTheme.cardStroke
                            )
                    }
                }
            }

            SettingsSection("Typography & Layout") {
                SettingsRow(
                    "Reading font size",
                    detail: "Base size for messages, sidebar items, and code surfaces."
                ) {
                    PiGlassMorphContainer(spacing: 8) {
                        HStack(spacing: 8) {
                            Button {
                                adjustFontSize(by: -1)
                            } label: {
                                Text("A−")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .buttonStyle(.settingsPill)
                            .disabled(state.preferences.readingFontSize <= (PreferencesStore.readingFontSizeChoices.first ?? 12))

                            Dropdown(
                                selection: Binding(
                                    get: { state.preferences.readingFontSize },
                                    set: {
                                        state.preferences.readingFontSize = $0
                                        state.preferences.persistAppearanceSettings()
                                    }
                                ),
                                values: PreferencesStore.readingFontSizeChoices,
                                label: { "\($0) pt" }
                            )

                            Button {
                                adjustFontSize(by: 1)
                            } label: {
                                Text("A+")
                                    .font(.system(size: 12, weight: .medium))
                            }
                            .buttonStyle(.settingsPill)
                            .disabled(state.preferences.readingFontSize >= (PreferencesStore.readingFontSizeChoices.last ?? 18))
                        }
                    }
                }

                SettingsRow(
                    "Code font",
                    detail: "Monospace font used in fenced code blocks, diffs, code editor, and terminal."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.codeFontFamily },
                            set: {
                                state.preferences.codeFontFamily = $0
                                state.preferences.persistAppearanceSettings()
                            }
                        ),
                        values: availableCodeFonts,
                        label: { $0.label }
                    )
                }

                SettingsRow(
                    "Editor tab width",
                    detail: "Number of spaces inserted for indentation in the built-in code editor."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.editorTabWidth },
                            set: {
                                state.preferences.editorTabWidth = $0
                                state.preferences.persistAppearanceSettings()
                            }
                        ),
                        values: PreferencesStore.editorTabWidthChoices,
                        label: { L10n.string("\($0) spaces") }
                    )
                }

                SettingsRow(
                    "Transcript density",
                    detail: "Vertical spacing between conversation rows."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.transcriptDensity },
                            set: {
                                state.preferences.transcriptDensity = $0
                                state.preferences.persistAppearanceSettings()
                            }
                        ),
                        values: PreferencesStore.TranscriptDensity.allCases,
                        label: { $0.label }
                    )
                }
            }

            SettingsSection("Conversation") {
                SettingsRow(
                    "Thinking display",
                    detail: "Control how model reasoning appears in the chat transcript."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.thinkingDisplayMode },
                            set: {
                                state.preferences.thinkingDisplayMode = $0
                                state.preferences.persistAppearanceSettings()
                            }
                        ),
                        values: PreferencesStore.ThinkingDisplayMode.allCases,
                        label: { $0.label }
                    )
                }

                SettingsRow(
                    "Turn metadata & file summary",
                    detail: "Show subtle model, duration, token count, and modified file chips at the end of completed turns."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.showTurnMetadata },
                        set: {
                            state.preferences.showTurnMetadata = $0
                            state.preferences.persistAppearanceSettings()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSection("Materials & Motion") {
                SettingsRow(
                    "Reduce transparency",
                    detail: "Render floating Liquid Glass panels and pills as high-contrast solid surfaces inside PiCode."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.reduceTransparencyOverride },
                        set: {
                            state.preferences.reduceTransparencyOverride = $0
                            state.preferences.persistAppearanceSettings()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsRow(
                    "Reduce motion",
                    detail: "Overrides the system setting for PiCode's animations only."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.reducedMotionOverride ?? false },
                        set: {
                            state.preferences.reducedMotionOverride = $0
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSection("Reset") {
                SettingsRow(
                    "Restore default appearance",
                    detail: "Reset theme, syntax palette, font size, monospace font, density, and material overrides."
                ) {
                    Button("Reset Defaults") {
                        state.preferences.resetAppearanceDefaults()
                    }
                    .buttonStyle(.settingsPill)
                }
            }
        }
    }

    private func adjustFontSize(by delta: Int) {
        let minSize = PreferencesStore.readingFontSizeChoices.first ?? 12
        let maxSize = PreferencesStore.readingFontSizeChoices.last ?? 18
        let next = min(max(state.preferences.readingFontSize + delta, minSize), maxSize)
        guard next != state.preferences.readingFontSize else { return }
        state.preferences.readingFontSize = next
        state.preferences.persistAppearanceSettings()
    }
}
