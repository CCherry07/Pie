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
final class PreferencesStore: SessionPreferencesPort {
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
        /// `nil` follows the system appearance for AppKit panels, menus, and sheets.
        var nsAppearance: NSAppearance? {
            switch self {
            case .system: return nil
            case .light: return NSAppearance(named: .aqua)
            case .dark: return NSAppearance(named: .darkAqua)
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

        /// Cached once per process so Settings body re-evaluations never probe
        /// CoreText (`NSFont(name:size:)`) synchronously on every render.
        private static let cachedAvailability: [CodeFontFamily: Bool] = {
            var map: [CodeFontFamily: Bool] = [:]
            for family in CodeFontFamily.allCases {
                if let name = family.fontName {
                    map[family] = (NSFont(name: name, size: 13) != nil)
                } else {
                    map[family] = true
                }
            }
            return map
        }()

        var isAvailable: Bool {
            Self.cachedAvailability[self] ?? true
        }

        var resolvedFontName: String? {
            guard let fontName, isAvailable else { return nil }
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
    var themeConfiguration: AppThemeConfiguration
    var readingFontSize: Int
    var codeFontFamily: CodeFontFamily
    var editorTabWidth: Int
    var reduceTransparencyOverride: Bool
    var transcriptDensity: TranscriptDensity
    var thinkingDisplayMode: ThinkingDisplayMode
    var showTurnMetadata: Bool
    /// Incremented whenever visual typography or syntax palette settings change
    /// so open SwiftUI surfaces refresh immediately.
    private(set) var appearanceRevision: Int = 0
    @ObservationIgnored private var liveAppearanceSyncTask: Task<Void, Never>?
    @ObservationIgnored private var liveAppearancePersistTask: Task<Void, Never>?

    static let readingFontSizeChoices = [12, 13, 14, 15, 16, 17, 18]
    static let editorTabWidthChoices = [2, 4, 8]
    static let gitMaxDiffKBChoices = [512, 1024, 2048, 5120, 10240]
    static let checkpointMaxUntrackedFileMBChoices = [1, 2, 5, 10]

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
    /// Default workspace isolation strategy for newly started sessions in Git repositories.
    var defaultNewSessionWorkspaceMode: NewSessionWorkspaceMode
    /// Whether newly created session worktrees automatically initialize Git submodules.
    var worktreeCheckoutSubmodules: Bool
    /// Whether Pie captures hidden Git-ref workspace checkpoints before and after agent turns.
    var checkpointEnabled: Bool
    /// Maximum size (in MB) for an untracked file to be included in a turn checkpoint.
    var checkpointMaxUntrackedFileMB: Int
    /// Whether Apple Speech dictation should prefer offline on-device recognition when supported.
    var speechDictationPreferOnDevice: Bool
    /// Preferred Apple Speech dictation locale identifier (`"auto"` follows app/system language).
    var speechDictationLocale: String

    var checkpointMaxUntrackedFileBytes: Int {
        max(checkpointMaxUntrackedFileMB, 1) * 1024 * 1024
    }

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
    /// Whether new Pi sessions receive an authenticated loopback MCP bridge (`pie_browser`)
    /// so the agent can navigate, inspect, click, type, and capture screenshots in Pie's browser.
    var browserAgentAutomationEnabled: Bool
    /// Whether new sessions append a concise system prompt hint telling the assistant
    /// it may emit sandboxed ```visual / ```svg interactive demos directly.
    var visualRepliesPromptHintEnabled: Bool
    /// Whether new Pi sessions created from the macOS sidebar route through this
    /// Mac's local `pi-daemon` Remote Gateway so iPhone/iPad can join live.
    var syncNewSessionsViaLocalDaemon: Bool
    /// Persisted `hostId` of this Mac's local managed `pi-daemon` attachment so
    /// SSH-tunneled loopback remote hosts are never misclassified as local.
    var localManagedDaemonHostID: String?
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

    /// Snapshot of values last synchronized with `UserDefaults` so `persist()`
    /// only writes modified keys and avoids re-encoding `projectSettingsByPath`
    /// JSON on every unrelated sidebar fold or toggle.
    private struct PersistedSnapshot: Equatable {
        var appearance: Appearance
        var themeConfiguration: AppThemeConfiguration
        var readingFontSize: Int
        var codeFontFamily: CodeFontFamily
        var editorTabWidth: Int
        var reduceTransparencyOverride: Bool
        var transcriptDensity: TranscriptDensity
        var thinkingDisplayMode: ThinkingDisplayMode
        var showTurnMetadata: Bool
        var diffLayoutMode: String
        var diffIgnoreWhitespace: Bool
        var diffShowRawHeaders: Bool
        var inspectorTextWrap: Bool
        var gitExecutablePath: String
        var gitMaxDiffKB: Int
        var confirmBeforeRevertHunk: Bool
        var defaultNewSessionWorkspaceMode: NewSessionWorkspaceMode
        var worktreeCheckoutSubmodules: Bool
        var checkpointEnabled: Bool
        var checkpointMaxUntrackedFileMB: Int
        var speechDictationPreferOnDevice: Bool
        var speechDictationLocale: String
        var language: AppLanguage
        var sendKey: SendKey
        var showInspector: Bool
        var showSidebar: Bool
        var showTerminal: Bool
        var defaultThinkingLevel: String?
        var defaultModelQualifiedID: String?
        var defaultModelByHarness: [String: String]
        var defaultHarnessID: HarnessID
        var confirmBeforeDeletingSessions: Bool
        var notificationsEnabled: Bool
        var showMenuBarExtra: Bool
        var showSelectionActionPill: Bool
        var sidecarLinkMainContext: Bool
        var sidecarMainDefaultPresentation: SidecarDefaultPresentation
        var sidecarTabDefaultPresentation: SidecarDefaultPresentation
        var sidecarAlwaysOnTop: Bool
        var browserLinkRoutingPolicy: BrowserLinkRoutingPolicy
        var browserDefaultProfileMode: BrowserProfileMode
        var browserAlwaysOnTop: Bool
        var detectTerminalDevServerURLs: Bool
        var browserAgentAutomationEnabled: Bool
        var visualRepliesPromptHintEnabled: Bool
        var syncNewSessionsViaLocalDaemon: Bool
        var localManagedDaemonHostID: String?
        var recordRPCPayloads: Bool
        var extraLaunchArguments: String
        var pinnedProjects: Set<String>
        var pinnedSessions: Set<String>
        var hiddenSessions: Set<String>
        var hiddenProjects: Set<String>
        var expandedProjects: Set<String>
        var lastProjectPath: String?
        var addedProjectDates: [String: Date]
        var defaultNewProjectParentPath: String?
        var transcriptOffscreenScreens: Int
        var reducedMotionOverride: Bool?
        var projectSettingsByPath: [String: ProjectSettings]
    }

    @ObservationIgnored private var lastPersisted: PersistedSnapshot?
    @ObservationIgnored internal private(set) var lastPersistWriteCount: Int = 0

    /// Incremented whenever the macOS system locale changes while `language == .system`
    /// so SwiftUI views immediately re-evaluate `effectiveLocale`.
    private(set) var systemLocaleRevision: Int = 0
    /// Live snapshot of macOS's actual system appearance (unaffected by `NSApp.appearance` overrides)
    /// so switching from Light/Dark back to `.system` always hands SwiftUI a concrete `ColorScheme`
    /// instead of `.preferredColorScheme(nil)`, which macOS SwiftUI fails to reset on open windows.
    private(set) var systemIsDark: Bool
    @ObservationIgnored private var systemLocaleObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var systemColorsObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var systemThemeObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var appAppearanceObservation: NSKeyValueObservation?

    @MainActor
    static func detectSystemIsDark() -> Bool {
        if let app = NSApp, app.appearance == nil {
            return app.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        }
        CFPreferencesAppSynchronize(kCFPreferencesAnyApplication)
        if let style = CFPreferencesCopyAppValue(
            "AppleInterfaceStyle" as CFString,
            kCFPreferencesAnyApplication
        ) as? String {
            return style.caseInsensitiveCompare("dark") == .orderedSame
        }
        return false
    }

    /// Always-concrete effective `ColorScheme` for SwiftUI scenes.
    var resolvedColorScheme: ColorScheme {
        switch appearance {
        case .light: return .light
        case .dark: return .dark
        case .system: return systemIsDark ? .dark : .light
        }
    }

    internal func setSystemIsDarkForTesting(_ isDark: Bool) {
        systemIsDark = isDark
    }

    var effectiveLocale: Locale {
        _ = language
        _ = systemLocaleRevision
        return AppLocalization.effectiveLocale
    }

    /// Resolves a persisted harness identifier against the available runtimes,
    /// falling back to `.pi` for unknown or removed IDs.
    nonisolated static func resolvedHarnessID(_ stored: HarnessID?, available: [HarnessID]) -> HarnessID {
        HarnessID.resolved(stored, available: available)
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        systemIsDark = Self.detectSystemIsDark()
        appearance = Appearance(rawValue: defaults.string(forKey: Keys.appearance) ?? "") ?? .system
        if let themeData = defaults.data(forKey: Keys.themeConfiguration),
           let decodedTheme = try? JSONDecoder.piCode.decode(AppThemeConfiguration.self, from: themeData) {
            themeConfiguration = decodedTheme
        } else {
            themeConfiguration = AppThemeConfiguration()
        }
        let storedFontSize = defaults.object(forKey: Keys.readingFontSize) as? Int ?? 14
        readingFontSize = min(max(storedFontSize, 12), 18)
        codeFontFamily = CodeFontFamily(rawValue: defaults.string(forKey: Keys.codeFontFamily) ?? "") ?? .system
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
        defaultNewSessionWorkspaceMode = NewSessionWorkspaceMode(
            rawValue: defaults.string(forKey: Keys.defaultNewSessionWorkspaceMode) ?? ""
        ) ?? .local
        worktreeCheckoutSubmodules = defaults.object(forKey: Keys.worktreeCheckoutSubmodules) as? Bool ?? true
        checkpointEnabled = defaults.object(forKey: Keys.checkpointEnabled) as? Bool ?? true
        let storedMaxUntrackedMB = defaults.object(forKey: Keys.checkpointMaxUntrackedFileMB) as? Int ?? 2
        checkpointMaxUntrackedFileMB = Self.checkpointMaxUntrackedFileMBChoices.contains(storedMaxUntrackedMB)
            ? storedMaxUntrackedMB
            : 2
        speechDictationPreferOnDevice = defaults.object(forKey: Keys.speechDictationPreferOnDevice) as? Bool ?? true
        speechDictationLocale = defaults.string(forKey: Keys.speechDictationLocale) ?? SpeechDictationLocaleOption.auto.rawValue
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
        browserAgentAutomationEnabled = defaults.object(forKey: Keys.browserAgentAutomationEnabled) as? Bool ?? true
        visualRepliesPromptHintEnabled = defaults.object(forKey: Keys.visualRepliesPromptHintEnabled) as? Bool ?? false
        syncNewSessionsViaLocalDaemon = defaults.object(forKey: Keys.syncNewSessionsViaLocalDaemon) as? Bool ?? false
        localManagedDaemonHostID = defaults.string(forKey: Keys.localManagedDaemonHostID)
        recordRPCPayloads = defaults.bool(forKey: Keys.recordPayloads)
        extraLaunchArguments = defaults.string(forKey: Keys.extraArguments) ?? ""
        pinnedProjects = Set(defaults.stringArray(forKey: Keys.pinnedProjects) ?? [])
        pinnedSessions = Set(defaults.stringArray(forKey: Keys.pinnedSessions) ?? [])
        hiddenSessions = Set(defaults.stringArray(forKey: Keys.hiddenSessions) ?? [])
        hiddenProjects = Set((defaults.stringArray(forKey: Keys.hiddenProjects) ?? []).map(ProjectIdentity.normalizeProjectKey))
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
            systemLocaleObserver = NotificationCenter.default.addObserver(
                forName: NSLocale.currentLocaleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    AppLocalization.invalidateSystemLocaleCache()
                    guard let self, self.language == .system else { return }
                    self.systemLocaleRevision &+= 1
                }
            }
            systemColorsObserver = NotificationCenter.default.addObserver(
                forName: NSColor.systemColorsDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    guard let self, self.themeConfiguration.followSystemAccent else { return }
                    self.applyAppearanceSettings(bumpRevision: true)
                }
            }
            systemThemeObserver = DistributedNotificationCenter.default().addObserver(
                forName: NSNotification.Name("AppleInterfaceThemeChangedNotification"),
                object: nil,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor [weak self] in
                    self?.handleSystemAppearanceChanged()
                }
            }
            installAppAppearanceObserverIfNeeded()
        }
        lastPersisted = currentSnapshot()
    }

    isolated deinit {
        if let systemLocaleObserver {
            NotificationCenter.default.removeObserver(systemLocaleObserver)
        }
        if let systemColorsObserver {
            NotificationCenter.default.removeObserver(systemColorsObserver)
        }
        if let systemThemeObserver {
            DistributedNotificationCenter.default().removeObserver(systemThemeObserver)
        }
        appAppearanceObservation?.invalidate()
    }

    private func installAppAppearanceObserverIfNeeded() {
        guard defaults === UserDefaults.standard,
              appAppearanceObservation == nil,
              let app = NSApp else { return }
        appAppearanceObservation = app.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                guard let self, self.appearance == .system else { return }
                self.handleSystemAppearanceChanged()
            }
        }
    }

    private func handleSystemAppearanceChanged() {
        let latest = Self.detectSystemIsDark()
        let changed = (systemIsDark != latest)
        if changed {
            systemIsDark = latest
        }
        if appearance == .system && changed {
            applyAppearanceSettings(bumpRevision: true)
        }
    }

    private func currentSnapshot() -> PersistedSnapshot {
        PersistedSnapshot(
            appearance: appearance,
            themeConfiguration: themeConfiguration,
            readingFontSize: readingFontSize,
            codeFontFamily: codeFontFamily,
            editorTabWidth: editorTabWidth,
            reduceTransparencyOverride: reduceTransparencyOverride,
            transcriptDensity: transcriptDensity,
            thinkingDisplayMode: thinkingDisplayMode,
            showTurnMetadata: showTurnMetadata,
            diffLayoutMode: diffLayoutMode,
            diffIgnoreWhitespace: diffIgnoreWhitespace,
            diffShowRawHeaders: diffShowRawHeaders,
            inspectorTextWrap: inspectorTextWrap,
            gitExecutablePath: gitExecutablePath,
            gitMaxDiffKB: gitMaxDiffKB,
            confirmBeforeRevertHunk: confirmBeforeRevertHunk,
            defaultNewSessionWorkspaceMode: defaultNewSessionWorkspaceMode,
            worktreeCheckoutSubmodules: worktreeCheckoutSubmodules,
            checkpointEnabled: checkpointEnabled,
            checkpointMaxUntrackedFileMB: checkpointMaxUntrackedFileMB,
            speechDictationPreferOnDevice: speechDictationPreferOnDevice,
            speechDictationLocale: speechDictationLocale,
            language: language,
            sendKey: sendKey,
            showInspector: showInspector,
            showSidebar: showSidebar,
            showTerminal: showTerminal,
            defaultThinkingLevel: defaultThinkingLevel,
            defaultModelQualifiedID: defaultModelQualifiedID,
            defaultModelByHarness: defaultModelByHarness,
            defaultHarnessID: defaultHarnessID,
            confirmBeforeDeletingSessions: confirmBeforeDeletingSessions,
            notificationsEnabled: notificationsEnabled,
            showMenuBarExtra: showMenuBarExtra,
            showSelectionActionPill: showSelectionActionPill,
            sidecarLinkMainContext: sidecarLinkMainContext,
            sidecarMainDefaultPresentation: sidecarMainDefaultPresentation,
            sidecarTabDefaultPresentation: sidecarTabDefaultPresentation,
            sidecarAlwaysOnTop: sidecarAlwaysOnTop,
            browserLinkRoutingPolicy: browserLinkRoutingPolicy,
            browserDefaultProfileMode: browserDefaultProfileMode,
            browserAlwaysOnTop: browserAlwaysOnTop,
            detectTerminalDevServerURLs: detectTerminalDevServerURLs,
            browserAgentAutomationEnabled: browserAgentAutomationEnabled,
            visualRepliesPromptHintEnabled: visualRepliesPromptHintEnabled,
            syncNewSessionsViaLocalDaemon: syncNewSessionsViaLocalDaemon,
            localManagedDaemonHostID: localManagedDaemonHostID,
            recordRPCPayloads: recordRPCPayloads,
            extraLaunchArguments: extraLaunchArguments,
            pinnedProjects: pinnedProjects,
            pinnedSessions: pinnedSessions,
            hiddenSessions: hiddenSessions,
            hiddenProjects: hiddenProjects,
            expandedProjects: expandedProjects,
            lastProjectPath: lastProjectPath,
            addedProjectDates: addedProjectDates,
            defaultNewProjectParentPath: defaultNewProjectParentPath,
            transcriptOffscreenScreens: transcriptOffscreenScreens,
            reducedMotionOverride: reducedMotionOverride,
            projectSettingsByPath: projectSettingsByPath
        )
    }

    /// Resolves the effective theme palette for this store without mutating global state.
    func resolvedTheme(isDark: Bool) -> ResolvedThemePalette {
        let sysAccent = themeConfiguration.followSystemAccent ? AppTheme.systemAccentColor(isDark: isDark) : nil
        return ResolvedThemePalette.resolve(
            configuration: themeConfiguration,
            isDark: isDark,
            systemAccent: sysAccent
        )
    }

    /// Synchronizes `NSApp.appearance` and every open `NSWindow.appearance` so native
    /// AppKit alerts, open/save panels, context menus, titlebars, and open scenes
    /// switch immediately — including when returning from Light/Dark back to `.system`.
    func syncApplicationAppearance() {
        if defaults === UserDefaults.standard, let app = NSApp {
            installAppAppearanceObserverIfNeeded()
            let target = appearance.nsAppearance
            if app.appearance?.name != target?.name {
                app.appearance = target
            }
            let latestSystemDark = Self.detectSystemIsDark()
            if systemIsDark != latestSystemDark {
                systemIsDark = latestSystemDark
            }
            for window in app.windows {
                if window.appearance?.name != target?.name {
                    window.appearance = target
                }
                window.contentView?.needsDisplay = true
            }
        } else {
            let latestSystemDark = Self.detectSystemIsDark()
            if systemIsDark != latestSystemDark {
                systemIsDark = latestSystemDark
            }
        }
    }

    /// Synchronizes `Typography`, `AppTheme`, `SyntaxTheme`, and `NSApp.appearance`
    /// with this store's visual settings.
    func applyAppearanceSettings(bumpRevision: Bool = true) {
        Typography.configure(
            baseSize: CGFloat(readingFontSize),
            codeFontFamilyName: codeFontFamily.resolvedFontName
        )
        if defaults === UserDefaults.standard {
            AppTheme.apply(configuration: themeConfiguration)
            SyntaxTheme.syncWithAppTheme()
            syncApplicationAppearance()
        }
        if bumpRevision {
            appearanceRevision &+= 1
        }
    }

    // MARK: - Theme Editing & Presets

    func selectThemePreset(_ preset: AppThemePreset) {
        themeConfiguration.preset = preset
        themeConfiguration.selectedCustomPresetID = nil
        themeConfiguration.lightOverrides = .init()
        themeConfiguration.darkOverrides = .init()
        persistAppearanceSettings()
    }

    func selectCustomTheme(id: String) {
        guard themeConfiguration.customPresets.contains(where: { $0.id == id }) else { return }
        themeConfiguration.selectedCustomPresetID = id
        themeConfiguration.lightOverrides = .init()
        themeConfiguration.darkOverrides = .init()
        persistAppearanceSettings()
    }

    @discardableResult
    func saveCurrentThemeAsCustomPreset(name rawName: String) -> SavedCustomTheme {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = trimmed.isEmpty ? L10n.string("Custom Theme") : trimmed
        let saved = SavedCustomTheme(
            name: finalName,
            light: themeConfiguration.effectiveModePalette(isDark: false),
            dark: themeConfiguration.effectiveModePalette(isDark: true)
        )
        themeConfiguration.customPresets.append(saved)
        themeConfiguration.selectedCustomPresetID = saved.id
        themeConfiguration.lightOverrides = .init()
        themeConfiguration.darkOverrides = .init()
        persistAppearanceSettings()
        return saved
    }

    func deleteCustomTheme(id: String) {
        themeConfiguration.customPresets.removeAll { $0.id == id }
        if themeConfiguration.selectedCustomPresetID == id {
            themeConfiguration.selectedCustomPresetID = nil
        }
        persistAppearanceSettings()
    }

    func resetThemeOverrides(isDark: Bool) {
        themeConfiguration.setOverrides(.init(), isDark: isDark)
        persistAppearanceSettings()
    }

    func resetAllThemeOverrides() {
        themeConfiguration.lightOverrides = .init()
        themeConfiguration.darkOverrides = .init()
        persistAppearanceSettings()
    }

    func exportCurrentThemeJSON(name: String? = nil) throws -> Data {
        let export = ExportedPieTheme(
            name: name ?? themeConfiguration.activeDisplayName,
            light: themeConfiguration.effectiveModePalette(isDark: false),
            dark: themeConfiguration.effectiveModePalette(isDark: true)
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(export)
    }

    @discardableResult
    func importCustomThemeJSON(_ data: Data) throws -> SavedCustomTheme {
        let decoded = try JSONDecoder().decode(ExportedPieTheme.self, from: data)
        let trimmed = decoded.name.trimmingCharacters(in: .whitespacesAndNewlines)
        let saved = SavedCustomTheme(
            name: trimmed.isEmpty ? L10n.string("Imported Theme") : trimmed,
            light: decoded.light,
            dark: decoded.dark
        )
        themeConfiguration.customPresets.append(saved)
        themeConfiguration.selectedCustomPresetID = saved.id
        themeConfiguration.lightOverrides = .init()
        themeConfiguration.darkOverrides = .init()
        persistAppearanceSettings()
        return saved
    }

    func persist() {
        let next = currentSnapshot()
        let prev = lastPersisted
        var writes = 0

        if prev?.appearance != next.appearance { defaults.set(next.appearance.rawValue, forKey: Keys.appearance); writes += 1 }
        if prev?.themeConfiguration != next.themeConfiguration {
            if let data = try? JSONEncoder.piCode.encode(next.themeConfiguration) {
                defaults.set(data, forKey: Keys.themeConfiguration)
            }
            writes += 1
        }
        if prev?.readingFontSize != next.readingFontSize { defaults.set(next.readingFontSize, forKey: Keys.readingFontSize); writes += 1 }
        if prev?.codeFontFamily != next.codeFontFamily { defaults.set(next.codeFontFamily.rawValue, forKey: Keys.codeFontFamily); writes += 1 }
        if prev?.editorTabWidth != next.editorTabWidth { defaults.set(next.editorTabWidth, forKey: Keys.editorTabWidth); writes += 1 }
        if prev?.reduceTransparencyOverride != next.reduceTransparencyOverride { defaults.set(next.reduceTransparencyOverride, forKey: Keys.reduceTransparencyOverride); writes += 1 }
        if prev?.transcriptDensity != next.transcriptDensity { defaults.set(next.transcriptDensity.rawValue, forKey: Keys.transcriptDensity); writes += 1 }
        if prev?.thinkingDisplayMode != next.thinkingDisplayMode { defaults.set(next.thinkingDisplayMode.rawValue, forKey: Keys.thinkingDisplayMode); writes += 1 }
        if prev?.showTurnMetadata != next.showTurnMetadata { defaults.set(next.showTurnMetadata, forKey: Keys.showTurnMetadata); writes += 1 }
        if prev?.diffLayoutMode != next.diffLayoutMode { defaults.set(next.diffLayoutMode, forKey: Keys.diffLayoutMode); writes += 1 }
        if prev?.diffIgnoreWhitespace != next.diffIgnoreWhitespace { defaults.set(next.diffIgnoreWhitespace, forKey: Keys.diffIgnoreWhitespace); writes += 1 }
        if prev?.diffShowRawHeaders != next.diffShowRawHeaders { defaults.set(next.diffShowRawHeaders, forKey: Keys.diffShowRawHeaders); writes += 1 }
        if prev?.inspectorTextWrap != next.inspectorTextWrap { defaults.set(next.inspectorTextWrap, forKey: Keys.inspectorTextWrap); writes += 1 }
        if prev?.gitExecutablePath != next.gitExecutablePath { defaults.set(next.gitExecutablePath, forKey: Keys.gitExecutablePath); writes += 1 }
        if prev?.gitMaxDiffKB != next.gitMaxDiffKB { defaults.set(next.gitMaxDiffKB, forKey: Keys.gitMaxDiffKB); writes += 1 }
        if prev?.confirmBeforeRevertHunk != next.confirmBeforeRevertHunk { defaults.set(next.confirmBeforeRevertHunk, forKey: Keys.confirmBeforeRevertHunk); writes += 1 }
        if prev?.defaultNewSessionWorkspaceMode != next.defaultNewSessionWorkspaceMode { defaults.set(next.defaultNewSessionWorkspaceMode.rawValue, forKey: Keys.defaultNewSessionWorkspaceMode); writes += 1 }
        if prev?.worktreeCheckoutSubmodules != next.worktreeCheckoutSubmodules { defaults.set(next.worktreeCheckoutSubmodules, forKey: Keys.worktreeCheckoutSubmodules); writes += 1 }
        if prev?.checkpointEnabled != next.checkpointEnabled { defaults.set(next.checkpointEnabled, forKey: Keys.checkpointEnabled); writes += 1 }
        if prev?.checkpointMaxUntrackedFileMB != next.checkpointMaxUntrackedFileMB { defaults.set(next.checkpointMaxUntrackedFileMB, forKey: Keys.checkpointMaxUntrackedFileMB); writes += 1 }
        if prev?.speechDictationPreferOnDevice != next.speechDictationPreferOnDevice { defaults.set(next.speechDictationPreferOnDevice, forKey: Keys.speechDictationPreferOnDevice); writes += 1 }
        if prev?.speechDictationLocale != next.speechDictationLocale { defaults.set(next.speechDictationLocale, forKey: Keys.speechDictationLocale); writes += 1 }
        if prev?.language != next.language { AppLocalization.apply(next.language, to: defaults); writes += 1 }
        if prev?.sendKey != next.sendKey { defaults.set(next.sendKey.rawValue, forKey: Keys.sendKey); writes += 1 }
        if prev?.showInspector != next.showInspector { defaults.set(next.showInspector, forKey: Keys.showInspector); writes += 1 }
        if prev?.showSidebar != next.showSidebar { defaults.set(next.showSidebar, forKey: Keys.showSidebar); writes += 1 }
        if prev?.showTerminal != next.showTerminal { defaults.set(next.showTerminal, forKey: Keys.showTerminal); writes += 1 }
        if prev?.defaultThinkingLevel != next.defaultThinkingLevel { defaults.set(next.defaultThinkingLevel, forKey: Keys.defaultThinkingLevel); writes += 1 }
        if prev?.defaultModelQualifiedID != next.defaultModelQualifiedID { defaults.set(next.defaultModelQualifiedID, forKey: Keys.defaultModel); writes += 1 }
        if prev?.defaultModelByHarness != next.defaultModelByHarness { defaults.set(next.defaultModelByHarness, forKey: Keys.defaultModelsByHarness); writes += 1 }
        if prev?.defaultHarnessID != next.defaultHarnessID { defaults.set(next.defaultHarnessID.rawValue, forKey: Keys.defaultHarness); writes += 1 }
        if prev?.confirmBeforeDeletingSessions != next.confirmBeforeDeletingSessions { defaults.set(next.confirmBeforeDeletingSessions, forKey: Keys.confirmDelete); writes += 1 }
        if prev?.notificationsEnabled != next.notificationsEnabled { defaults.set(next.notificationsEnabled, forKey: Keys.notifications); writes += 1 }
        if prev?.showMenuBarExtra != next.showMenuBarExtra { defaults.set(next.showMenuBarExtra, forKey: Keys.showMenuBarExtra); writes += 1 }
        if prev?.showSelectionActionPill != next.showSelectionActionPill { defaults.set(next.showSelectionActionPill, forKey: Keys.showSelectionActionPill); writes += 1 }
        if prev?.sidecarLinkMainContext != next.sidecarLinkMainContext { defaults.set(next.sidecarLinkMainContext, forKey: Keys.sidecarLinkMainContext); writes += 1 }
        if prev?.sidecarMainDefaultPresentation != next.sidecarMainDefaultPresentation { defaults.set(next.sidecarMainDefaultPresentation.rawValue, forKey: Keys.sidecarMainDefaultPresentation); writes += 1 }
        if prev?.sidecarTabDefaultPresentation != next.sidecarTabDefaultPresentation { defaults.set(next.sidecarTabDefaultPresentation.rawValue, forKey: Keys.sidecarTabDefaultPresentation); writes += 1 }
        if prev?.sidecarAlwaysOnTop != next.sidecarAlwaysOnTop { defaults.set(next.sidecarAlwaysOnTop, forKey: Keys.sidecarAlwaysOnTop); writes += 1 }
        if prev?.browserLinkRoutingPolicy != next.browserLinkRoutingPolicy { defaults.set(next.browserLinkRoutingPolicy.rawValue, forKey: Keys.browserLinkRoutingPolicy); writes += 1 }
        if prev?.browserDefaultProfileMode != next.browserDefaultProfileMode { defaults.set(next.browserDefaultProfileMode.rawValue, forKey: Keys.browserDefaultProfileMode); writes += 1 }
        if prev?.browserAlwaysOnTop != next.browserAlwaysOnTop { defaults.set(next.browserAlwaysOnTop, forKey: Keys.browserAlwaysOnTop); writes += 1 }
        if prev?.detectTerminalDevServerURLs != next.detectTerminalDevServerURLs { defaults.set(next.detectTerminalDevServerURLs, forKey: Keys.detectTerminalDevServerURLs); writes += 1 }
        if prev?.browserAgentAutomationEnabled != next.browserAgentAutomationEnabled { defaults.set(next.browserAgentAutomationEnabled, forKey: Keys.browserAgentAutomationEnabled); writes += 1 }
        if prev?.visualRepliesPromptHintEnabled != next.visualRepliesPromptHintEnabled { defaults.set(next.visualRepliesPromptHintEnabled, forKey: Keys.visualRepliesPromptHintEnabled); writes += 1 }
        if prev?.syncNewSessionsViaLocalDaemon != next.syncNewSessionsViaLocalDaemon { defaults.set(next.syncNewSessionsViaLocalDaemon, forKey: Keys.syncNewSessionsViaLocalDaemon); writes += 1 }
        if prev?.localManagedDaemonHostID != next.localManagedDaemonHostID { defaults.set(next.localManagedDaemonHostID, forKey: Keys.localManagedDaemonHostID); writes += 1 }
        if prev?.recordRPCPayloads != next.recordRPCPayloads { defaults.set(next.recordRPCPayloads, forKey: Keys.recordPayloads); writes += 1 }
        if prev?.extraLaunchArguments != next.extraLaunchArguments { defaults.set(next.extraLaunchArguments, forKey: Keys.extraArguments); writes += 1 }
        if prev?.pinnedProjects != next.pinnedProjects { defaults.set(Array(next.pinnedProjects), forKey: Keys.pinnedProjects); writes += 1 }
        if prev?.pinnedSessions != next.pinnedSessions { defaults.set(Array(next.pinnedSessions), forKey: Keys.pinnedSessions); writes += 1 }
        if prev?.hiddenSessions != next.hiddenSessions { defaults.set(Array(next.hiddenSessions), forKey: Keys.hiddenSessions); writes += 1 }
        if prev?.hiddenProjects != next.hiddenProjects {
            if next.hiddenProjects.isEmpty {
                defaults.removeObject(forKey: Keys.hiddenProjects)
            } else {
                defaults.set(Array(next.hiddenProjects), forKey: Keys.hiddenProjects)
            }
            writes += 1
        }
        if prev?.expandedProjects != next.expandedProjects { defaults.set(Array(next.expandedProjects), forKey: Keys.expandedProjects); writes += 1 }
        if prev?.lastProjectPath != next.lastProjectPath { defaults.set(next.lastProjectPath, forKey: Keys.lastProject); writes += 1 }
        if prev?.addedProjectDates != next.addedProjectDates {
            if next.addedProjectDates.isEmpty {
                defaults.removeObject(forKey: Keys.addedProjectDates)
            } else {
                defaults.set(next.addedProjectDates.mapValues(\.timeIntervalSince1970), forKey: Keys.addedProjectDates)
            }
            writes += 1
        }
        if prev?.defaultNewProjectParentPath != next.defaultNewProjectParentPath { defaults.set(next.defaultNewProjectParentPath, forKey: Keys.defaultNewProjectParent); writes += 1 }
        if prev?.transcriptOffscreenScreens != next.transcriptOffscreenScreens { defaults.set(next.transcriptOffscreenScreens, forKey: Keys.transcriptOffscreenScreens); writes += 1 }
        if prev?.reducedMotionOverride != next.reducedMotionOverride { defaults.set(next.reducedMotionOverride, forKey: Keys.reducedMotion); writes += 1 }
        if prev?.projectSettingsByPath != next.projectSettingsByPath {
            if next.projectSettingsByPath.isEmpty {
                defaults.removeObject(forKey: Keys.projectSettings)
            } else if let data = try? JSONEncoder.piCode.encode(next.projectSettingsByPath) {
                defaults.set(data, forKey: Keys.projectSettings)
            }
            writes += 1
        }

        lastPersisted = next
        lastPersistWriteCount = writes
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
        let canonical = ProjectIdentity.normalizeProjectKey(path)
        hiddenProjects.remove(canonical)
        addedProjectDates[canonical] = date
        persist()
    }

    func forgetAddedProject(_ path: String) {
        let canonical = ProjectIdentity.normalizeProjectKey(path)
        guard addedProjectDates.removeValue(forKey: canonical) != nil else { return }
        persist()
    }

    func persistAppearanceSettings() {
        liveAppearanceSyncTask?.cancel()
        liveAppearanceSyncTask = nil
        liveAppearancePersistTask?.cancel()
        liveAppearancePersistTask = nil
        persist()
        applyAppearanceSettings(bumpRevision: true)
    }

    /// Coalesced appearance update for high-frequency `ColorPicker` drags.
    /// Keeps the Appearance Live Preview instant while throttling global
    /// multi-window redraws (`appearanceRevision`) and debouncing `UserDefaults` writes.
    func scheduleLiveAppearanceUpdate() {
        if liveAppearanceSyncTask == nil {
            liveAppearanceSyncTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(60))
                guard let self, !Task.isCancelled else { return }
                self.liveAppearanceSyncTask = nil
                self.applyAppearanceSettings(bumpRevision: true)
            }
        }
        liveAppearancePersistTask?.cancel()
        liveAppearancePersistTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard let self, !Task.isCancelled else { return }
            self.liveAppearancePersistTask = nil
            self.persist()
        }
    }

    func resetAppearanceDefaults() {
        appearance = .system
        let preservedCustomPresets = themeConfiguration.customPresets
        themeConfiguration = AppThemeConfiguration(customPresets: preservedCustomPresets)
        readingFontSize = 14
        codeFontFamily = .system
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
        static let themeConfiguration = "themeConfigurationV2"
        static let readingFontSize = "readingFontSize"
        static let codeFontFamily = "codeFontFamily"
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
        static let defaultNewSessionWorkspaceMode = "defaultNewSessionWorkspaceMode"
        static let worktreeCheckoutSubmodules = "worktreeCheckoutSubmodules"
        static let checkpointEnabled = "checkpointEnabled"
        static let checkpointMaxUntrackedFileMB = "checkpointMaxUntrackedFileMB"
        static let speechDictationPreferOnDevice = "speechDictationPreferOnDevice"
        static let speechDictationLocale = "speechDictationLocale"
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
        static let browserAgentAutomationEnabled = "browserAgentAutomationEnabled"
        static let visualRepliesPromptHintEnabled = "visualRepliesPromptHintEnabled"
        static let syncNewSessionsViaLocalDaemon = "syncNewSessionsViaLocalDaemon"
        static let localManagedDaemonHostID = "localManagedDaemonHostID"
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
