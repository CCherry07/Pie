//
//  AppearanceSettingsView.swift
//  PiCode
//
//  Visual appearance (System / Light / Dark), built-in & custom theme presets
//  (including Pure Black OLED), dual-track Light/Dark Color Studio with WCAG
//  contrast feedback, JSON import/export, typography, and material overrides.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct AppearanceSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.settingsLayoutTier) private var layoutTier

    @State private var editingDarkTrack: Bool = true
    @State private var hasUserSelectedTrack = false
    @State private var showAllPresets = false
    @State private var showAdvancedTokens = false
    @State private var isSavingPreset = false
    @State private var customPresetNameDraft = ""
    @State private var themeStatusMessage: String?
    @State private var themeStatusIsError = false

    private enum EditingTrack: String, CaseIterable, Identifiable {
        case light
        case dark

        var id: String { rawValue }
        var label: String {
            switch self {
            case .light: return L10n.string("Light Mode")
            case .dark: return L10n.string("Dark Mode")
            }
        }
    }

    private var editingTrackBinding: Binding<EditingTrack> {
        Binding(
            get: { editingDarkTrack ? .dark : .light },
            set: { newTrack in
                editingDarkTrack = (newTrack == .dark)
                hasUserSelectedTrack = true
            }
        )
    }

    private enum PresetEntryID: Hashable {
        case builtIn(AppThemePreset)
        case custom(String)
    }

    private var allPresetEntryIDs: [PresetEntryID] {
        AppThemePreset.allCases.map(PresetEntryID.builtIn)
            + state.preferences.themeConfiguration.customPresets.map { .custom($0.id) }
    }

    private var activePresetEntryID: PresetEntryID {
        if let customID = state.preferences.themeConfiguration.selectedCustomPresetID,
           state.preferences.themeConfiguration.customPresets.contains(where: { $0.id == customID }) {
            return .custom(customID)
        }
        return .builtIn(state.preferences.themeConfiguration.preset)
    }

    private var availableCodeFonts: [PreferencesStore.CodeFontFamily] {
        PreferencesStore.CodeFontFamily.allCases.filter {
            $0.isAvailable || $0 == state.preferences.codeFontFamily
        }
    }

    private var activeEditingPalette: ResolvedThemePalette {
        state.preferences.resolvedTheme(isDark: editingDarkTrack)
    }

    private var activeOverrides: ThemeModeOverrides {
        state.preferences.themeConfiguration.overrides(isDark: editingDarkTrack)
    }

    private var presetColumns: [GridItem] {
        let count = layoutTier.isCompact ? 2 : (layoutTier.isWide ? 4 : 3)
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
    }

    private var advancedColumns: [GridItem] {
        let count = layoutTier.isCompact ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: 10), count: count)
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision

        SettingsPage {
            // MARK: - Appearance & Theme Presets
            SettingsSection("Theme & Appearance") {
                SettingsRow("Appearance", detail: "Match macOS or lock Pie to Light or Dark mode across all windows and panels.") {
                    SettingsGlassSegmentedControl(
                        selection: Binding(
                            get: { state.preferences.appearance },
                            set: { newAppearance in
                                state.preferences.appearance = newAppearance
                                state.preferences.persistAppearanceSettings()
                                syncEditingTrackToAppearance(newAppearance)
                            }
                        ),
                        options: PreferencesStore.Appearance.allCases,
                        label: { $0.label }
                    )
                }

                SettingsBlock {
                    ScrollViewReader { proxy in
                        VStack(alignment: .leading, spacing: 10) {
                            HStack(spacing: 8) {
                                Text("Theme Presets")
                                    .font(.system(size: 13, weight: .medium))

                                Text(verbatim: "\(allPresetEntryIDs.count)")
                                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .padding(.horizontal, 6.5)
                                    .padding(.vertical, 1.5)
                                    .background(AppTheme.sidebarRowHighlight, in: Capsule())

                                if state.preferences.themeConfiguration.hasAnyOverrides {
                                    Text("Customized")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(AppTheme.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.accentSoft, in: Capsule())
                                }

                                Spacer()

                                HStack(spacing: 6) {
                                    if !showAllPresets {
                                        HStack(spacing: 4) {
                                            Button {
                                                stepPreset(by: -1, proxy: proxy)
                                            } label: {
                                                Image(systemName: "chevron.left")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 24, height: 24)
                                                    .background(Circle().fill(AppTheme.composerControlFill))
                                                    .overlay(Circle().strokeBorder(AppTheme.cardStroke.opacity(0.7), lineWidth: 0.75))
                                                    .contentShape(Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(L10n.string("Previous theme"))

                                            Button {
                                                stepPreset(by: 1, proxy: proxy)
                                            } label: {
                                                Image(systemName: "chevron.right")
                                                    .font(.system(size: 10, weight: .semibold))
                                                    .foregroundStyle(.secondary)
                                                    .frame(width: 24, height: 24)
                                                    .background(Circle().fill(AppTheme.composerControlFill))
                                                    .overlay(Circle().strokeBorder(AppTheme.cardStroke.opacity(0.7), lineWidth: 0.75))
                                                    .contentShape(Circle())
                                            }
                                            .buttonStyle(.plain)
                                            .help(L10n.string("Next theme"))
                                        }
                                    }

                                    Button(showAllPresets ? "Collapse" : "Expand all") {
                                        withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                            showAllPresets.toggle()
                                        }
                                    }
                                    .buttonStyle(.settingsPill)
                                }
                            }

                            if showAllPresets {
                                LazyVGrid(columns: presetColumns, spacing: 10) {
                                    presetCardsContent(cardWidth: nil, proxy: proxy)
                                }
                            } else {
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 10) {
                                        presetCardsContent(cardWidth: 158, proxy: proxy)
                                    }
                                    .padding(.vertical, 2)
                                }
                                .onAppear {
                                    proxy.scrollTo(activePresetEntryID, anchor: .center)
                                }
                                .onChange(of: activePresetEntryID) { _, newID in
                                    withAnimation(.easeInOut(duration: 0.2)) {
                                        proxy.scrollTo(newID, anchor: .center)
                                    }
                                }
                            }
                        }
                    }
                }

                SettingsBlock {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsAdaptiveBar {
                            Text("Live Preview")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } trailing: {
                            SettingsGlassSegmentedControl(
                                selection: editingTrackBinding,
                                options: EditingTrack.allCases,
                                label: { $0.label }
                            )
                        }

                        ThemeLiveWorkspacePreview(palette: activeEditingPalette)
                            .equatable()
                    }
                }
            }

            // MARK: - Color Studio (User Custom Palette)
            SettingsSection(
                "Color Studio",
                caption: "Light and Dark tracks are customized independently so Automatic System appearance transitions cleanly."
            ) {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 10) {
                        SettingsAdaptiveBar {
                            HStack(spacing: 8) {
                                Text(editingDarkTrack ? "Editing Dark Mode" : "Editing Light Mode")
                                    .font(.system(size: 13, weight: .semibold))
                                if activeOverrides.overrideCount > 0 {
                                    Text("\(activeOverrides.overrideCount) modified")
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundStyle(AppTheme.accent)
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(AppTheme.accentSoft, in: Capsule())
                                }
                            }
                        } trailing: {
                            SettingsFlowLayout(spacing: 6, rowSpacing: 6) {
                                Button("Save Preset…") {
                                    customPresetNameDraft = "\(state.preferences.themeConfiguration.activeDisplayName) Custom"
                                    withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                        isSavingPreset.toggle()
                                    }
                                }
                                .buttonStyle(.settingsPill)

                                Button("Import…") {
                                    importThemeJSON()
                                }
                                .buttonStyle(.settingsPill)

                                Button("Export…") {
                                    exportThemeJSON()
                                }
                                .buttonStyle(.settingsPill)

                                if !activeOverrides.isEmpty {
                                    Button("Reset Track") {
                                        state.preferences.resetThemeOverrides(isDark: editingDarkTrack)
                                    }
                                    .buttonStyle(.settingsPill)
                                }
                            }
                        }

                        if isSavingPreset {
                            SettingsGlassBar(cornerRadius: 14) {
                                HStack(spacing: 8) {
                                    TextField("Preset name", text: $customPresetNameDraft)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 12.5))
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(AppTheme.background.opacity(0.75), in: Capsule())
                                        .overlay(
                                            Capsule()
                                                .strokeBorder(AppTheme.cardStroke.opacity(0.8), lineWidth: 1)
                                        )
                                        .onSubmit { commitSaveCustomPreset() }

                                    HStack(spacing: 6) {
                                        Button("Save") {
                                            commitSaveCustomPreset()
                                        }
                                        .buttonStyle(.settingsPillProminent)
                                        Button("Cancel") {
                                            withAnimation(.spring(response: 0.24, dampingFraction: 0.88)) {
                                                isSavingPreset = false
                                            }
                                        }
                                        .buttonStyle(.settingsPill)
                                    }
                                }
                            }
                        }

                        if let themeStatusMessage {
                            SettingsGlassBar(
                                tint: themeStatusIsError ? Color.orange.opacity(0.14) : nil,
                                cornerRadius: 12
                            ) {
                                HStack(spacing: 8) {
                                    HugeIcon(
                                        name: themeStatusIsError ? "alert-01" : "checkmark-circle-01",
                                        size: 13
                                    )
                                    .foregroundStyle(themeStatusIsError ? .orange : AppTheme.accent)
                                    Text(verbatim: themeStatusMessage)
                                        .font(.caption)
                                        .foregroundStyle(themeStatusIsError ? .orange : .secondary)
                                    Spacer(minLength: 0)
                                }
                            }
                        }
                    }
                }

                SettingsRow(
                    "Follow macOS accent color",
                    detail: "Use the system accent color from macOS Settings unless overridden below."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.themeConfiguration.followSystemAccent },
                        set: { enabled in
                            state.preferences.themeConfiguration.followSystemAccent = enabled
                            if enabled {
                                updateOverrides { $0.accent = nil }
                            } else {
                                state.preferences.persistAppearanceSettings()
                            }
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                // Accent color row + curated quick swatches
                VStack(alignment: .leading, spacing: 0) {
                    ThemeColorTokenControl(
                        title: "Accent color",
                        detail: "Buttons, active tabs, links, selection rings, and focus borders.",
                        effectiveColor: activeEditingPalette.accent,
                        isOverridden: activeOverrides.accent != nil,
                        onChange: { color in
                            state.preferences.themeConfiguration.followSystemAccent = false
                            updateOverrides { $0.accent = color }
                        },
                        onReset: {
                            updateOverrides { $0.accent = nil }
                        }
                    )
                    HStack(spacing: 6) {
                        ForEach(AppThemeConfiguration.accentSwatches, id: \.name) { swatch in
                            let swatchColor = editingDarkTrack ? swatch.dark : swatch.light
                            ThemeQuickSwatchButton(
                                color: swatchColor,
                                title: swatch.name,
                                isSelected: activeEditingPalette.accent == swatchColor,
                                action: {
                                    state.preferences.themeConfiguration.followSystemAccent = false
                                    updateOverrides { $0.accent = swatchColor }
                                }
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }

                // Canvas background + quick swatches (including Pure Black)
                VStack(alignment: .leading, spacing: 0) {
                    ThemeColorTokenControl(
                        title: "Canvas background",
                        detail: "Primary backdrop for conversations, code editor, diffs, and terminal.",
                        effectiveColor: activeEditingPalette.background,
                        isOverridden: activeOverrides.background != nil,
                        onChange: { color in
                            updateOverrides { $0.background = color }
                        },
                        onReset: {
                            updateOverrides { $0.background = nil }
                        }
                    )
                    HStack(spacing: 6) {
                        ForEach(AppThemeConfiguration.canvasSwatches(isDark: editingDarkTrack), id: \.name) { swatch in
                            ThemeQuickSwatchButton(
                                color: swatch.background,
                                secondaryColor: swatch.surface,
                                title: "\(swatch.name) (\(swatch.background.displayHexString))",
                                isSelected: activeEditingPalette.background == swatch.background
                                    && activeEditingPalette.elevated == swatch.surface,
                                action: {
                                    updateOverrides {
                                        $0.background = swatch.background
                                        $0.surface = swatch.surface
                                    }
                                }
                            )
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }

                ThemeColorTokenControl(
                    title: "Surface & cards",
                    detail: "Elevated layer for sidebar, inspector chrome, code cards, and settings panels.",
                    effectiveColor: activeEditingPalette.elevated,
                    isOverridden: activeOverrides.surface != nil,
                    onChange: { color in
                        updateOverrides { $0.surface = color }
                    },
                    onReset: {
                        updateOverrides { $0.surface = nil }
                    }
                )

                ThemeColorTokenControl(
                    title: "Primary text",
                    detail: "Main reading ink across transcripts, code blocks, and UI chrome.",
                    effectiveColor: activeEditingPalette.foreground,
                    isOverridden: activeOverrides.foreground != nil,
                    onChange: { color in
                        updateOverrides { $0.foreground = color }
                    },
                    onReset: {
                        updateOverrides { $0.foreground = nil }
                    }
                )

                // Expandable Advanced Token Editor
                SettingsBlock {
                    DisclosureGroup(isExpanded: $showAdvancedTokens) {
                        VStack(alignment: .leading, spacing: 14) {
                            advancedGroup("Markdown") {
                                ThemeCompactTokenEditor(
                                    label: "Heading",
                                    effectiveColor: activeEditingPalette.markdown.heading,
                                    isOverridden: activeOverrides.mdHeading != nil,
                                    onChange: { color in updateOverrides { $0.mdHeading = color } },
                                    onReset: { updateOverrides { $0.mdHeading = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Link",
                                    effectiveColor: activeEditingPalette.markdown.link,
                                    isOverridden: activeOverrides.mdLink != nil,
                                    onChange: { color in updateOverrides { $0.mdLink = color } },
                                    onReset: { updateOverrides { $0.mdLink = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Inline code",
                                    effectiveColor: activeEditingPalette.markdown.inlineCode,
                                    isOverridden: activeOverrides.mdCode != nil,
                                    onChange: { color in updateOverrides { $0.mdCode = color } },
                                    onReset: { updateOverrides { $0.mdCode = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Inline code bg",
                                    effectiveColor: activeEditingPalette.markdown.inlineCodeBg,
                                    isOverridden: activeOverrides.mdCodeBg != nil,
                                    onChange: { color in updateOverrides { $0.mdCodeBg = color } },
                                    onReset: { updateOverrides { $0.mdCodeBg = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Blockquote",
                                    effectiveColor: activeEditingPalette.markdown.quote,
                                    isOverridden: activeOverrides.mdQuote != nil,
                                    onChange: { color in updateOverrides { $0.mdQuote = color } },
                                    onReset: { updateOverrides { $0.mdQuote = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Quote border",
                                    effectiveColor: activeEditingPalette.markdown.quoteBorder,
                                    isOverridden: activeOverrides.mdQuoteBorder != nil,
                                    onChange: { color in updateOverrides { $0.mdQuoteBorder = color } },
                                    onReset: { updateOverrides { $0.mdQuoteBorder = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Divider",
                                    effectiveColor: activeEditingPalette.markdown.hr,
                                    isOverridden: activeOverrides.mdHr != nil,
                                    onChange: { color in updateOverrides { $0.mdHr = color } },
                                    onReset: { updateOverrides { $0.mdHr = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "List bullet",
                                    effectiveColor: activeEditingPalette.markdown.listBullet,
                                    isOverridden: activeOverrides.mdListBullet != nil,
                                    onChange: { color in updateOverrides { $0.mdListBullet = color } },
                                    onReset: { updateOverrides { $0.mdListBullet = nil } }
                                )
                            }

                            advancedGroup("Conversation & Diff") {
                                ThemeCompactTokenEditor(
                                    label: "User bubble",
                                    effectiveColor: activeEditingPalette.userBubble,
                                    isOverridden: activeOverrides.userBubble != nil,
                                    onChange: { color in updateOverrides { $0.userBubble = color } },
                                    onReset: { updateOverrides { $0.userBubble = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Diff added",
                                    effectiveColor: activeEditingPalette.diffAdded,
                                    isOverridden: activeOverrides.diffAdded != nil,
                                    onChange: { color in updateOverrides { $0.diffAdded = color } },
                                    onReset: { updateOverrides { $0.diffAdded = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Diff removed",
                                    effectiveColor: activeEditingPalette.diffRemoved,
                                    isOverridden: activeOverrides.diffRemoved != nil,
                                    onChange: { color in updateOverrides { $0.diffRemoved = color } },
                                    onReset: { updateOverrides { $0.diffRemoved = nil } }
                                )
                            }

                            advancedGroup("Syntax Highlighting") {
                                ThemeCompactTokenEditor(
                                    label: "Keyword",
                                    effectiveColor: activeEditingPalette.syntax.keyword,
                                    isOverridden: activeOverrides.syntaxKeyword != nil,
                                    onChange: { color in updateOverrides { $0.syntaxKeyword = color } },
                                    onReset: { updateOverrides { $0.syntaxKeyword = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Type",
                                    effectiveColor: activeEditingPalette.syntax.type,
                                    isOverridden: activeOverrides.syntaxType != nil,
                                    onChange: { color in updateOverrides { $0.syntaxType = color } },
                                    onReset: { updateOverrides { $0.syntaxType = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "String",
                                    effectiveColor: activeEditingPalette.syntax.string,
                                    isOverridden: activeOverrides.syntaxString != nil,
                                    onChange: { color in updateOverrides { $0.syntaxString = color } },
                                    onReset: { updateOverrides { $0.syntaxString = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Number",
                                    effectiveColor: activeEditingPalette.syntax.number,
                                    isOverridden: activeOverrides.syntaxNumber != nil,
                                    onChange: { color in updateOverrides { $0.syntaxNumber = color } },
                                    onReset: { updateOverrides { $0.syntaxNumber = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Comment",
                                    effectiveColor: activeEditingPalette.syntax.comment,
                                    isOverridden: activeOverrides.syntaxComment != nil,
                                    onChange: { color in updateOverrides { $0.syntaxComment = color } },
                                    onReset: { updateOverrides { $0.syntaxComment = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Function",
                                    effectiveColor: activeEditingPalette.syntax.function,
                                    isOverridden: activeOverrides.syntaxFunction != nil,
                                    onChange: { color in updateOverrides { $0.syntaxFunction = color } },
                                    onReset: { updateOverrides { $0.syntaxFunction = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Attribute",
                                    effectiveColor: activeEditingPalette.syntax.attribute,
                                    isOverridden: activeOverrides.syntaxAttribute != nil,
                                    onChange: { color in updateOverrides { $0.syntaxAttribute = color } },
                                    onReset: { updateOverrides { $0.syntaxAttribute = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Variable",
                                    effectiveColor: activeEditingPalette.syntax.variable,
                                    isOverridden: activeOverrides.syntaxVariable != nil,
                                    onChange: { color in updateOverrides { $0.syntaxVariable = color } },
                                    onReset: { updateOverrides { $0.syntaxVariable = nil } }
                                )
                            }

                            advancedGroup("Terminal Overrides") {
                                ThemeCompactTokenEditor(
                                    label: "Terminal background",
                                    effectiveColor: activeEditingPalette.terminalBackground,
                                    isOverridden: activeOverrides.terminalBackground != nil,
                                    onChange: { color in updateOverrides { $0.terminalBackground = color } },
                                    onReset: { updateOverrides { $0.terminalBackground = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Terminal text",
                                    effectiveColor: activeEditingPalette.terminalForeground,
                                    isOverridden: activeOverrides.terminalForeground != nil,
                                    onChange: { color in updateOverrides { $0.terminalForeground = color } },
                                    onReset: { updateOverrides { $0.terminalForeground = nil } }
                                )
                                ThemeCompactTokenEditor(
                                    label: "Terminal cursor",
                                    effectiveColor: activeEditingPalette.terminalCursor,
                                    isOverridden: activeOverrides.terminalCursor != nil,
                                    onChange: { color in updateOverrides { $0.terminalCursor = color } },
                                    onReset: { updateOverrides { $0.terminalCursor = nil } }
                                )
                            }
                        }
                        .padding(.top, 12)
                    } label: {
                        HStack(spacing: 6) {
                            Text("Advanced Tokens")
                                .font(.system(size: 13, weight: .medium))
                            Text("Markdown, Bubble, Diff, Syntax & Terminal")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            // MARK: - Typography & Layout
            SettingsSection("Typography & Layout") {
                SettingsRow(
                    "Reading font size",
                    detail: "Base size for messages, sidebar items, and code surfaces."
                ) {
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

            // MARK: - Conversation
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

            // MARK: - Materials & Motion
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

            // MARK: - Reset
            SettingsSection("Reset") {
                SettingsRow(
                    "Restore default appearance",
                    detail: "Reset theme, color overrides, font size, monospace font, density, and material overrides. Saved custom presets are kept."
                ) {
                    Button("Reset Defaults") {
                        state.preferences.resetAppearanceDefaults()
                        clearStatus()
                    }
                    .buttonStyle(.settingsPill)
                }
            }
        }
        .onAppear {
            if !hasUserSelectedTrack {
                editingDarkTrack = (state.preferences.resolvedColorScheme == .dark)
            }
        }
        .onChange(of: state.preferences.resolvedColorScheme) { _, newScheme in
            if !hasUserSelectedTrack {
                editingDarkTrack = (newScheme == .dark)
            }
        }
    }

    // MARK: - Helpers

    @ViewBuilder
    private func presetCardsContent(cardWidth: CGFloat?, proxy: ScrollViewProxy) -> some View {
        ForEach(AppThemePreset.allCases) { preset in
            let entryID = PresetEntryID.builtIn(preset)
            let isSelected = state.preferences.themeConfiguration.selectedCustomPresetID == nil
                && state.preferences.themeConfiguration.preset == preset
            ThemePresetCard(
                title: preset.label,
                subtitle: preset.subtitle,
                light: preset.lightPalette,
                dark: preset.darkPalette,
                isSelected: isSelected,
                isCustomized: isSelected && state.preferences.themeConfiguration.hasAnyOverrides,
                onSelect: {
                    state.preferences.selectThemePreset(preset)
                    clearStatus()
                    if !showAllPresets {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(entryID, anchor: .center)
                        }
                    }
                }
            )
            .frame(width: cardWidth)
            .id(entryID)
        }

        ForEach(state.preferences.themeConfiguration.customPresets) { custom in
            let entryID = PresetEntryID.custom(custom.id)
            let isSelected = state.preferences.themeConfiguration.selectedCustomPresetID == custom.id
            ThemePresetCard(
                title: custom.name,
                subtitle: "Custom preset",
                light: custom.light,
                dark: custom.dark,
                isSelected: isSelected,
                isCustomized: isSelected && state.preferences.themeConfiguration.hasAnyOverrides,
                onSelect: {
                    state.preferences.selectCustomTheme(id: custom.id)
                    clearStatus()
                    if !showAllPresets {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            proxy.scrollTo(entryID, anchor: .center)
                        }
                    }
                },
                onDelete: {
                    state.preferences.deleteCustomTheme(id: custom.id)
                }
            )
            .frame(width: cardWidth)
            .id(entryID)
        }
    }

    private func stepPreset(by delta: Int, proxy: ScrollViewProxy) {
        let entries = allPresetEntryIDs
        guard !entries.isEmpty else { return }
        let currentIndex = entries.firstIndex(of: activePresetEntryID) ?? 0
        let nextIndex = (currentIndex + delta + entries.count) % entries.count
        let target = entries[nextIndex]
        switch target {
        case .builtIn(let preset):
            state.preferences.selectThemePreset(preset)
        case .custom(let id):
            state.preferences.selectCustomTheme(id: id)
        }
        clearStatus()
        withAnimation(.easeInOut(duration: 0.2)) {
            proxy.scrollTo(target, anchor: .center)
        }
    }

    private func advancedGroup<Content: View>(
        _ title: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            LazyVGrid(columns: advancedColumns, spacing: 8) {
                content()
            }
        }
    }

    private func updateOverrides(_ mutate: (inout ThemeModeOverrides) -> Void) {
        var copy = state.preferences.themeConfiguration.overrides(isDark: editingDarkTrack)
        mutate(&copy)
        state.preferences.themeConfiguration.setOverrides(copy, isDark: editingDarkTrack)
        state.preferences.scheduleLiveAppearanceUpdate()
    }

    private func syncEditingTrackToAppearance(_ appearance: PreferencesStore.Appearance) {
        editingDarkTrack = (state.preferences.resolvedColorScheme == .dark)
        hasUserSelectedTrack = false
    }

    private func commitSaveCustomPreset() {
        let saved = state.preferences.saveCurrentThemeAsCustomPreset(name: customPresetNameDraft)
        isSavingPreset = false
        themeStatusIsError = false
        themeStatusMessage = L10n.string("Saved preset “\(saved.name)”.")
    }

    private func exportThemeJSON() {
        do {
            let data = try state.preferences.exportCurrentThemeJSON()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.json]
            panel.canCreateDirectories = true
            let slug = state.preferences.themeConfiguration.activeDisplayName
                .lowercased()
                .replacingOccurrences(of: " ", with: "-")
            panel.nameFieldStringValue = "\(slug).pie-theme.json"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            try data.write(to: url, options: .atomic)
            themeStatusIsError = false
            themeStatusMessage = L10n.string("Exported theme to \(url.lastPathComponent).")
        } catch {
            themeStatusIsError = true
            themeStatusMessage = error.localizedDescription
        }
    }

    private func importThemeJSON() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try Data(contentsOf: url)
            let imported = try state.preferences.importCustomThemeJSON(data)
            themeStatusIsError = false
            themeStatusMessage = L10n.string("Imported theme “\(imported.name)”.")
        } catch {
            themeStatusIsError = true
            themeStatusMessage = L10n.string("Invalid theme file: \(error.localizedDescription)")
        }
    }

    private func clearStatus() {
        themeStatusMessage = nil
        themeStatusIsError = false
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
