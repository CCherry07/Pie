//
//  PreferencesStore.swift
//  PiCode
//
//  PiCode-owned preferences. Nothing here changes Pi configuration: Pi settings
//  stay in `~/.pi/agent`.
//

import AppKit
import Foundation
import SwiftUI
import Observation

@Observable
@MainActor
final class PreferencesStore {
    enum Appearance: String, CaseIterable, Identifiable {
        case system
        case light
        case dark

        var id: String { rawValue }
        /// `nil` follows the system.
        var colorScheme: ColorScheme? {
            switch self {
            case .system: return nil
            case .light: return .light
            case .dark: return .dark
            }
        }
        var label: String {
            switch self {
            case .system: return L10n.string("System")
            case .light: return L10n.string("Light")
            case .dark: return L10n.string("Dark")
            }
        }
    }

    enum CodeFontFamily: String, CaseIterable, Identifiable, Sendable {
        case system
        case sfMono
        case menlo
        case monaco
        case jetbrainsMono

        var id: String { rawValue }

        var fontName: String? {
            switch self {
            case .system: return nil
            case .sfMono: return "SFMono-Regular"
            case .menlo: return "Menlo"
            case .monaco: return "Monaco"
            case .jetbrainsMono: return "JetBrains Mono"
            }
        }

        var isAvailable: Bool {
            guard let fontName else { return true }
            return NSFont(name: fontName, size: 13) != nil
        }

        var resolvedFontName: String? {
            guard let fontName, NSFont(name: fontName, size: 13) != nil else { return nil }
            return fontName
        }

        var label: String {
            switch self {
            case .system: return L10n.string("System Monospace")
            case .sfMono: return "SF Mono"
            case .menlo: return "Menlo"
            case .monaco: return "Monaco"
            case .jetbrainsMono: return "JetBrains Mono"
            }
        }
    }

    enum SyntaxPalette: String, CaseIterable, Identifiable, Sendable {
        case standard
        case tokyoNight
        case catppuccin
        case ayu
        case paper

        var id: String { rawValue }

        var label: String {
            switch self {
            case .standard: return L10n.string("Default")
            case .tokyoNight: return "Tokyo Night"
            case .catppuccin: return "Catppuccin"
            case .ayu: return "Ayu"
            case .paper: return "Paper"
            }
        }
    }

    enum TranscriptDensity: String, CaseIterable, Identifiable, Sendable {
        case comfortable
        case compact

        var id: String { rawValue }

        var rowSpacing: CGFloat {
            switch self {
            case .comfortable: return 20
            case .compact: return 12
            }
        }

        var label: String {
            switch self {
            case .comfortable: return L10n.string("Comfortable")
            case .compact: return L10n.string("Compact")
            }
        }
    }

    enum ThinkingDisplayMode: String, CaseIterable, Identifiable, Sendable {
        /// Streams reasoning live in a compact preview and folds to a single-line
        /// teaser once the thought finishes.
        case summary
        /// Keeps reasoning blocks expanded in the transcript (collapsible on click).
        case expanded
        /// Hides reasoning blocks from the transcript completely.
        case hidden

        var id: String { rawValue }

        var label: String {
            switch self {
            case .summary: return L10n.string("Collapsible preview")
            case .expanded: return L10n.string("Always expanded")
            case .hidden: return L10n.string("Hidden")
            }
        }
    }

    enum SendKey: String, CaseIterable, Identifiable {
        case returnKey
        case commandReturn

        var id: String { rawValue }
        var label: String {
            switch self {
            case .returnKey: return L10n.string("Return sends, Shift-Return adds a line")
            case .commandReturn: return L10n.string("Command-Return sends, Return adds a line")
            }
        }
    }

    var appearance: Appearance
    var readingFontSize: Int
    var codeFontFamily: CodeFontFamily
    var syntaxPalette: SyntaxPalette
    var editorTabWidth: Int
    var reduceTransparencyOverride: Bool
    var transcriptDensity: TranscriptDensity
    var thinkingDisplayMode: ThinkingDisplayMode
    var showTurnMetadata: Bool
    /// Incremented whenever visual typography or syntax palette settings change
    /// so open SwiftUI surfaces refresh immediately.
    private(set) var appearanceRevision: Int = 0

    static let readingFontSizeChoices = [12, 13, 14, 15, 16, 17, 18]
    static let editorTabWidthChoices = [2, 4, 8]
    static let gitMaxDiffKBChoices = [512, 1024, 2048, 5120, 10240]

    // MARK: - Git & Diff defaults

    /// Stored under the same key as `DiffReviewView`'s `@AppStorage("inspectorDiffLayoutMode")`.
    var diffLayoutMode: String
    /// Stored under the same key as `DiffReviewView`'s `@AppStorage("inspectorDiffIgnoreWhitespace")`.
    var diffIgnoreWhitespace: Bool
    /// Stored under the same key as `DiffReviewView`'s `@AppStorage("inspectorDiffShowRawHeaders")`.
    var diffShowRawHeaders: Bool
    /// Stored under the same key as `InspectorView`'s `@AppStorage("inspectorTextWrap")`.
    var inspectorTextWrap: Bool
    /// Optional custom path to the `git` binary. Empty uses auto-detected `/usr/bin/git`.
    var gitExecutablePath: String
    /// Maximum single-file diff preview size in kilobytes before truncation.
    var gitMaxDiffKB: Int
    /// Whether reverting a single unstaged hunk prompts for confirmation.
    var confirmBeforeRevertHunk: Bool

    var resolvedGitExecutableURL: URL {
        let trimmed = gitExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty {
            let expanded = (trimmed as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded)
        }
        return URL(fileURLWithPath: "/usr/bin/git")
    }

    var gitMaxDiffBytes: Int {
        max(gitMaxDiffKB, 128) * 1024
    }

    var language: AppLanguage {
        didSet { AppLocalization.setLanguage(language) }
    }
    var sendKey: SendKey
    var showInspector: Bool
    var showSidebar: Bool
    /// Whether the embedded terminal panel is open under the conversation.
    /// A window-level layout fact, so it is remembered like the two panels above.
    var showTerminal: Bool
    var defaultThinkingLevel: String?
    var defaultModelQualifiedID: String?
    /// Last model selected in each harness. Model identifiers are not portable:
    /// the same provider can expose different ids in Pi, OMP, or another agent.
    var defaultModelByHarness: [String: String]
    /// Harness new sessions use unless the project or the user chooses another.
    var defaultHarnessID: HarnessID
    var confirmBeforeDeletingSessions: Bool
    var notificationsEnabled: Bool
    /// Whether PiCode shows its native macOS 27 `MenuBarExtra` status item.
    var showMenuBarExtra: Bool
    /// Whether selecting text on readable surfaces shows the floating Liquid Glass action pill.
    var showSelectionActionPill: Bool
    /// Whether newly opened Sidecar threads include a read-only summary of the active main chat.
    var sidecarLinkMainContext: Bool
    /// Default Sidecar presentation when triggered from the main session (transcript, toolbar, shortcuts).
    var sidecarMainDefaultPresentation: SidecarDefaultPresentation
    /// Default Sidecar presentation when triggered from inside a right Inspector tab
    /// (Diff, Code Editor, Tool Output, Inspector Terminal, Browser, Subagent).
    var sidecarTabDefaultPresentation: SidecarDefaultPresentation
    /// Whether the popped-out standalone Sidecar window floats above other windows.
    var sidecarAlwaysOnTop: Bool
    /// Which clicked http(s) links open inside Pie's built-in browser panel.
    var browserLinkRoutingPolicy: BrowserLinkRoutingPolicy
    /// Default storage isolation mode for newly opened browser tabs.
    var browserDefaultProfileMode: BrowserProfileMode
    /// Whether the popped-out standalone Browser window floats above other windows.
    var browserAlwaysOnTop: Bool
    /// Whether PTY terminal and bash tool outputs sniff local dev-server URLs for one-click preview.
    var detectTerminalDevServerURLs: Bool
    var recordRPCPayloads: Bool
    var extraLaunchArguments: String
    var pinnedProjects: Set<String>
    var pinnedSessions: Set<String>
    /// Session ids whose sidebar entry was dismissed. Never deletes the file.
    var hiddenSessions: Set<String>
    /// Canonical paths of projects removed from the sidebar without deleting all
    /// underlying sessions. Re-adding the folder or restoring hidden projects clears it.
    var hiddenProjects: Set<String>
    /// Projects whose chats the sidebar shows. The sidebar starts as a list of
    /// projects — one is folded until the user opens it — so this stores the
    /// *expanded* set: an absent path means folded, and the empty default is every
    /// project closed. A decoration like a pin: it hides rows, it never touches a
    /// session file.
    var expandedProjects: Set<String>
    var lastProjectPath: String?
    /// Canonical paths of folders the user explicitly created or added in PiCode,
    /// mapped to the timestamp they were added so empty projects survive refreshes
    /// and app restarts without sinking below the 10-project sidebar cap.
    private(set) var addedProjectDates: [String: Date]
    /// Remembers the parent folder last chosen in the New Project sheet.
    var defaultNewProjectParentPath: String?
    var reducedMotionOverride: Bool?
    /// How many screens of transcript stay built above and below the viewport.
    /// Rows further away are swapped for empty space of the same height.
    var transcriptOffscreenScreens: Int
    static let transcriptOffscreenScreenChoices = [2, 3, 4, 5, 6, 8]
    /// PiCode-only per-project settings (name, launch folder, system prompt),
    /// keyed by canonical project path. Stored as JSON in `UserDefaults` rather
    /// than as three parallel arrays so the three fields can never drift apart.
    private(set) var projectSettingsByPath: [String: ProjectSettings]

    private let defaults: UserDefaults

    var effectiveLocale: Locale {
        _ = language
        return AppLocalization.effectiveLocale
    }

    /// Resolves a persisted harness identifier against the available runtimes,
    /// falling back to `.pi` for unknown or removed IDs.
    nonisolated static func resolvedHarnessID(_ stored: HarnessID?, available: [HarnessID]) -> HarnessID {
        HarnessID.resolved(stored, available: available)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        let storedFontSize = defaults.object(forKey: Keys.readingFontSize) as? Int ?? 14
        readingFontSize = min(max(storedFontSize, 12), 18)
        codeFontFamily = CodeFontFamily(rawValue: defaults.string(forKey: Keys.codeFontFamily) ?? "") ?? .system
        syntaxPalette = SyntaxPalette(rawValue: defaults.string(forKey: Keys.syntaxPalette) ?? "") ?? .standard
        let storedTabWidth = defaults.object(forKey: Keys.editorTabWidth) as? Int ?? 4
        editorTabWidth = Self.editorTabWidthChoices.contains(storedTabWidth) ? storedTabWidth : 4
        reduceTransparencyOverride = defaults.object(forKey: Keys.reduceTransparencyOverride) as? Bool ?? false
        transcriptDensity = TranscriptDensity(rawValue: defaults.string(forKey: Keys.transcriptDensity) ?? "") ?? .comfortable
        thinkingDisplayMode = ThinkingDisplayMode(rawValue: defaults.string(forKey: Keys.thinkingDisplayMode) ?? "") ?? .summary
        showTurnMetadata = defaults.object(forKey: Keys.showTurnMetadata) as? Bool ?? true
        diffLayoutMode = defaults.string(forKey: Keys.diffLayoutMode) ?? "unified"
        diffIgnoreWhitespace = defaults.object(forKey: Keys.diffIgnoreWhitespace) as? Bool ?? false
        diffShowRawHeaders = defaults.object(forKey: Keys.diffShowRawHeaders) as? Bool ?? false
        inspectorTextWrap = defaults.object(forKey: Keys.inspectorTextWrap) as? Bool ?? true
        gitExecutablePath = defaults.string(forKey: Keys.gitExecutablePath) ?? ""
        let storedMaxDiffKB = defaults.object(forKey: Keys.gitMaxDiffKB) as? Int ?? 2048
        gitMaxDiffKB = Self.gitMaxDiffKBChoices.contains(storedMaxDiffKB) ? storedMaxDiffKB : 2048
        confirmBeforeRevertHunk = defaults.object(forKey: Keys.confirmBeforeRevertHunk) as? Bool ?? true
        let storedLanguage = AppLanguage(rawValue: defaults.string(forKey: AppLocalization.preferenceKey) ?? "") ?? .system
        language = storedLanguage
        AppLocalization.setLanguage(storedLanguage)
        sendKey = SendKey(rawValue: defaults.string(forKey: Keys.sendKey) ?? "") ?? .returnKey
        showInspector = defaults.object(forKey: Keys.showInspector) as? Bool ?? true
        showSidebar = defaults.object(forKey: Keys.showSidebar) as? Bool ?? true
        showTerminal = defaults.object(forKey: Keys.showTerminal) as? Bool ?? false
        defaultThinkingLevel = defaults.string(forKey: Keys.defaultThinkingLevel)
        let legacyPiModel = defaults.string(forKey: Keys.defaultModel)
        defaultModelQualifiedID = legacyPiModel
        var storedModels = defaults.dictionary(forKey: Keys.defaultModelsByHarness) as? [String: String] ?? [:]
        if storedModels[HarnessID.pi.rawValue] == nil, let legacyPiModel {
            storedModels[HarnessID.pi.rawValue] = legacyPiModel
        }
        defaultModelByHarness = storedModels
        let availableHarnesses = HarnessDescriptor.all.map(\.id)
        let storedHarness = defaults.string(forKey: Keys.defaultHarness).map(HarnessID.init(rawValue:))
        defaultHarnessID = Self.resolvedHarnessID(storedHarness, available: availableHarnesses)
        confirmBeforeDeletingSessions = defaults.object(forKey: Keys.confirmDelete) as? Bool ?? true
        notificationsEnabled = defaults.object(forKey: Keys.notifications) as? Bool ?? false
        showMenuBarExtra = defaults.object(forKey: Keys.showMenuBarExtra) as? Bool ?? true
        showSelectionActionPill = defaults.object(forKey: Keys.showSelectionActionPill) as? Bool ?? true
        sidecarLinkMainContext = defaults.object(forKey: Keys.sidecarLinkMainContext) as? Bool ?? true
        sidecarMainDefaultPresentation = SidecarDefaultPresentation(
            rawValue: defaults.string(forKey: Keys.sidecarMainDefaultPresentation) ?? ""
        ) ?? .inspectorTab
        sidecarTabDefaultPresentation = SidecarDefaultPresentation(
            rawValue: defaults.string(forKey: Keys.sidecarTabDefaultPresentation) ?? ""
        ) ?? .capsule
        sidecarAlwaysOnTop = defaults.object(forKey: Keys.sidecarAlwaysOnTop) as? Bool ?? false
        browserLinkRoutingPolicy = BrowserLinkRoutingPolicy(
            rawValue: defaults.string(forKey: Keys.browserLinkRoutingPolicy) ?? ""
        ) ?? .localDevOnly
        browserDefaultProfileMode = BrowserProfileMode(
            rawValue: defaults.string(forKey: Keys.browserDefaultProfileMode) ?? ""
        ) ?? .projectIsolated
        browserAlwaysOnTop = defaults.object(forKey: Keys.browserAlwaysOnTop) as? Bool ?? false
        detectTerminalDevServerURLs = defaults.object(forKey: Keys.detectTerminalDevServerURLs) as? Bool ?? true
        recordRPCPayloads = defaults.bool(forKey: Keys.recordPayloads)
        extraLaunchArguments = defaults.string(forKey: Keys.extraArguments) ?? ""
        pinnedProjects = Set(defaults.stringArray(forKey: Keys.pinnedProjects) ?? [])
        pinnedSessions = Set(defaults.stringArray(forKey: Keys.pinnedSessions) ?? [])
        hiddenSessions = Set(defaults.stringArray(forKey: Keys.hiddenSessions) ?? [])
        hiddenProjects = Set((defaults.stringArray(forKey: Keys.hiddenProjects) ?? []).map(CanonicalPath.of))
        expandedProjects = Set(defaults.stringArray(forKey: Keys.expandedProjects) ?? [])
        lastProjectPath = defaults.string(forKey: Keys.lastProject)
        if let rawAdded = defaults.dictionary(forKey: Keys.addedProjectDates) as? [String: Double] {
            var restored: [String: Date] = [:]
            for (path, seconds) in rawAdded {
                restored[CanonicalPath.of(path)] = Date(timeIntervalSince1970: seconds)
            }
            addedProjectDates = restored
        } else {
            addedProjectDates = [:]
        }
        defaultNewProjectParentPath = defaults.string(forKey: Keys.defaultNewProjectParent)
        reducedMotionOverride = defaults.object(forKey: Keys.reducedMotion) as? Bool
        transcriptOffscreenScreens = defaults.object(forKey: Keys.transcriptOffscreenScreens) as? Int ?? 2
        if let data = defaults.data(forKey: Keys.projectSettings) {
            let decoded = (try? JSONDecoder.piCode.decode([String: ProjectSettings].self, from: data)) ?? [:]
            projectSettingsByPath = decoded.mapValues { settings in
                Self.normalizedProjectSettings(settings, available: availableHarnesses)
            }
        } else {
            projectSettingsByPath = [:]
        }
        if defaults === UserDefaults.standard {
            applyAppearanceSettings(bumpRevision: false)
        }
    }

    /// Synchronizes `Typography` and `SyntaxTheme` with this store's visual settings.
    func applyAppearanceSettings(bumpRevision: Bool = true) {
        Typography.configure(
            baseSize: CGFloat(readingFontSize),
            codeFontFamilyName: codeFontFamily.resolvedFontName
        )
        SyntaxTheme.setActive(id: syntaxPalette.rawValue)
        if bumpRevision {
            appearanceRevision &+= 1
        }
    }

    func persist() {
        defaults.set(appearance.rawValue, forKey: Keys.appearance)
        defaults.set(readingFontSize, forKey: Keys.readingFontSize)
        defaults.set(codeFontFamily.rawValue, forKey: Keys.codeFontFamily)
        defaults.set(syntaxPalette.rawValue, forKey: Keys.syntaxPalette)
        defaults.set(editorTabWidth, forKey: Keys.editorTabWidth)
        defaults.set(reduceTransparencyOverride, forKey: Keys.reduceTransparencyOverride)
        defaults.set(transcriptDensity.rawValue, forKey: Keys.transcriptDensity)
        defaults.set(thinkingDisplayMode.rawValue, forKey: Keys.thinkingDisplayMode)
        defaults.set(showTurnMetadata, forKey: Keys.showTurnMetadata)
        defaults.set(diffLayoutMode, forKey: Keys.diffLayoutMode)
        defaults.set(diffIgnoreWhitespace, forKey: Keys.diffIgnoreWhitespace)
        defaults.set(diffShowRawHeaders, forKey: Keys.diffShowRawHeaders)
        defaults.set(inspectorTextWrap, forKey: Keys.inspectorTextWrap)
        defaults.set(gitExecutablePath, forKey: Keys.gitExecutablePath)
        defaults.set(gitMaxDiffKB, forKey: Keys.gitMaxDiffKB)
        defaults.set(confirmBeforeRevertHunk, forKey: Keys.confirmBeforeRevertHunk)
        AppLocalization.apply(language, to: defaults)
        defaults.set(sendKey.rawValue, forKey: Keys.sendKey)
        defaults.set(showInspector, forKey: Keys.showInspector)
        defaults.set(showSidebar, forKey: Keys.showSidebar)
        defaults.set(showTerminal, forKey: Keys.showTerminal)
        defaults.set(defaultThinkingLevel, forKey: Keys.defaultThinkingLevel)
        defaults.set(defaultModelQualifiedID, forKey: Keys.defaultModel)
        defaults.set(defaultModelByHarness, forKey: Keys.defaultModelsByHarness)
        defaults.set(defaultHarnessID.rawValue, forKey: Keys.defaultHarness)
        defaults.set(confirmBeforeDeletingSessions, forKey: Keys.confirmDelete)
        defaults.set(notificationsEnabled, forKey: Keys.notifications)
        defaults.set(showMenuBarExtra, forKey: Keys.showMenuBarExtra)
        defaults.set(showSelectionActionPill, forKey: Keys.showSelectionActionPill)
        defaults.set(sidecarLinkMainContext, forKey: Keys.sidecarLinkMainContext)
        defaults.set(sidecarMainDefaultPresentation.rawValue, forKey: Keys.sidecarMainDefaultPresentation)
        defaults.set(sidecarTabDefaultPresentation.rawValue, forKey: Keys.sidecarTabDefaultPresentation)
        defaults.set(sidecarAlwaysOnTop, forKey: Keys.sidecarAlwaysOnTop)
        defaults.set(browserLinkRoutingPolicy.rawValue, forKey: Keys.browserLinkRoutingPolicy)
        defaults.set(browserDefaultProfileMode.rawValue, forKey: Keys.browserDefaultProfileMode)
        defaults.set(browserAlwaysOnTop, forKey: Keys.browserAlwaysOnTop)
        defaults.set(detectTerminalDevServerURLs, forKey: Keys.detectTerminalDevServerURLs)
        defaults.set(recordRPCPayloads, forKey: Keys.recordPayloads)
        defaults.set(extraLaunchArguments, forKey: Keys.extraArguments)
        defaults.set(Array(pinnedProjects), forKey: Keys.pinnedProjects)
        defaults.set(Array(pinnedSessions), forKey: Keys.pinnedSessions)
        defaults.set(Array(hiddenSessions), forKey: Keys.hiddenSessions)
        if hiddenProjects.isEmpty {
            defaults.removeObject(forKey: Keys.hiddenProjects)
        } else {
            defaults.set(Array(hiddenProjects), forKey: Keys.hiddenProjects)
        }
        defaults.set(Array(expandedProjects), forKey: Keys.expandedProjects)
        defaults.set(lastProjectPath, forKey: Keys.lastProject)
        if addedProjectDates.isEmpty {
            defaults.removeObject(forKey: Keys.addedProjectDates)
        } else {
            defaults.set(addedProjectDates.mapValues(\.timeIntervalSince1970), forKey: Keys.addedProjectDates)
        }
        defaults.set(defaultNewProjectParentPath, forKey: Keys.defaultNewProjectParent)
        defaults.set(transcriptOffscreenScreens, forKey: Keys.transcriptOffscreenScreens)
        defaults.set(reducedMotionOverride, forKey: Keys.reducedMotion)
        if projectSettingsByPath.isEmpty {
            defaults.removeObject(forKey: Keys.projectSettings)
        } else if let data = try? JSONEncoder.piCode.encode(projectSettingsByPath) {
            defaults.set(data, forKey: Keys.projectSettings)
        }
    }

    // MARK: - Per-project settings

    func projectSettings(for path: String) -> ProjectSettings {
        guard let settings = projectSettingsByPath[path] else { return ProjectSettings() }
        return Self.normalizedProjectSettings(settings, available: HarnessDescriptor.all.map(\.id))
    }

    private nonisolated static func normalizedProjectSettings(_ settings: ProjectSettings,
                                                            available: [HarnessID]) -> ProjectSettings {
        var copy = settings
        if let raw = copy.harnessID {
            copy.harness = resolvedHarnessID(HarnessID(rawValue: raw), available: available)
        }
        return copy
    }

    /// Replaces a project's settings. Empty settings are removed rather than
    /// stored as blanks, so “no settings” has one representation.
    func setProjectSettings(_ settings: ProjectSettings, for path: String) {
        if settings.isEmpty {
            projectSettingsByPath.removeValue(forKey: path)
        } else {
            projectSettingsByPath[path] = settings
        }
        persist()
    }

    func rememberAddedProject(_ path: String, at date: Date = Date()) {
        let canonical = CanonicalPath.of(path)
        hiddenProjects.remove(canonical)
        addedProjectDates[canonical] = date
        persist()
    }

    func forgetAddedProject(_ path: String) {
        let canonical = CanonicalPath.of(path)
        guard addedProjectDates.removeValue(forKey: canonical) != nil else { return }
        persist()
    }

    func persistAppearanceSettings() {
        persist()
        applyAppearanceSettings(bumpRevision: true)
    }

    func resetAppearanceDefaults() {
        appearance = .system
        readingFontSize = 14
        codeFontFamily = .system
        syntaxPalette = .standard
        editorTabWidth = 4
        reduceTransparencyOverride = false
        reducedMotionOverride = nil
        transcriptDensity = .comfortable
        thinkingDisplayMode = .summary
        showTurnMetadata = true
        persistAppearanceSettings()
    }

    private enum Keys {
        static let appearance = "appearance"
        static let readingFontSize = "readingFontSize"
        static let codeFontFamily = "codeFontFamily"
        static let syntaxPalette = "syntaxPalette"
        static let editorTabWidth = "editorTabWidth"
        static let reduceTransparencyOverride = "reduceTransparencyOverride"
        static let transcriptDensity = "transcriptDensity"
        static let thinkingDisplayMode = "thinkingDisplayMode"
        static let showTurnMetadata = "showTurnMetadata"
        static let diffLayoutMode = "inspectorDiffLayoutMode"
        static let diffIgnoreWhitespace = "inspectorDiffIgnoreWhitespace"
        static let diffShowRawHeaders = "inspectorDiffShowRawHeaders"
        static let inspectorTextWrap = "inspectorTextWrap"
        static let gitExecutablePath = "gitExecutablePath"
        static let gitMaxDiffKB = "gitMaxDiffKB"
        static let confirmBeforeRevertHunk = "confirmBeforeRevertHunk"
        static let sendKey = "sendKey"
        static let showInspector = "showInspector"
        static let showSidebar = "showSidebar"
        static let showTerminal = "showTerminal"
        static let defaultThinkingLevel = "defaultThinkingLevel"
        static let defaultModel = "defaultModel"
        static let defaultModelsByHarness = "defaultModelByHarness"
        static let defaultHarness = "defaultHarnessID"
        static let confirmDelete = "confirmBeforeDeletingSessions"
        static let notifications = "notificationsEnabled"
        static let showMenuBarExtra = "showMenuBarExtra"
        static let showSelectionActionPill = "showSelectionActionPill"
        static let sidecarLinkMainContext = "sidecarLinkMainContext"
        static let sidecarMainDefaultPresentation = "sidecarMainDefaultPresentation"
        static let sidecarTabDefaultPresentation = "sidecarTabDefaultPresentation"
        static let sidecarAlwaysOnTop = "sidecarAlwaysOnTop"
        static let browserLinkRoutingPolicy = "browserLinkRoutingPolicy"
        static let browserDefaultProfileMode = "browserDefaultProfileMode"
        static let browserAlwaysOnTop = "browserAlwaysOnTop"
        static let detectTerminalDevServerURLs = "detectTerminalDevServerURLs"
        static let recordPayloads = "recordRPCPayloads"
        static let extraArguments = "extraLaunchArguments"
        static let pinnedProjects = "pinnedProjects"
        static let pinnedSessions = "pinnedSessions"
        static let hiddenSessions = "hiddenSessions"
        static let hiddenProjects = "hiddenProjects"
        static let expandedProjects = "expandedProjects"
        static let lastProject = "lastProjectPath"
        static let addedProjectDates = "addedProjectDates"
        static let defaultNewProjectParent = "defaultNewProjectParentPath"
        static let reducedMotion = "reducedMotionOverride"
        static let transcriptOffscreenScreens = "transcriptKeptScreens"
        static let projectSettings = "projectSettings"
    }
}
