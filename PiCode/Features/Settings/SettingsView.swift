//
//  SettingsView.swift
//  PiCode
//
//  PiCode preferences, installed harness configuration, and third-party
//  provider definitions. Harness-owned accounts stay with their harness.
//

import AppKit
import SwiftUI
import UserNotifications

struct SettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.openWindow) private var openWindow
    @State private var detailLayoutTier: SettingsLayoutTier = .regular

    private var sidebarSelection: Binding<SettingsTab?> {
        Binding(
            get: { state.settingsTab },
            set: { newValue in
                if let newValue { state.settingsTab = newValue }
            }
        )
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        NavigationSplitView {
            List(selection: sidebarSelection) {
                ForEach(SettingsTab.Group.allCases) { group in
                    let tabs = SettingsTab.allCases.filter { $0.group == group }
                    if !tabs.isEmpty {
                        Section(group.title) {
                            ForEach(tabs) { tab in
                                Label(verbatim: tab.title, huge: tab.systemImage)
                                    .tag(tab)
                            }
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 180, ideal: 210, max: 248)
        } detail: {
            detailContent
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .background(AppTheme.background)
                .environment(\.settingsLayoutTier, detailLayoutTier)
                .environment(\.settingsMaxContentWidth, state.settingsTab.maxContentWidth)
                .onGeometryChange(for: SettingsLayoutTier.self) { proxy in
                    SettingsLayoutTier(detailWidth: proxy.size.width)
                } action: { newTier in
                    detailLayoutTier = newTier
                }
                .navigationTitle(state.settingsTab.title)
                .navigationSubtitle(state.settingsTab.subtitle)
                .toolbar {
                    if state.settingsTab == .pi && state.harnesses.descriptors.count > 1 {
                        ToolbarItem(placement: .primaryAction) {
                            UpdateAllHarnessesButton(state: state)
                        }
                    } else if state.settingsTab == .appearance {
                        ToolbarItemGroup(placement: .primaryAction) {
                            Menu {
                                ForEach(PreferencesStore.Appearance.allCases) { option in
                                    Button {
                                        state.preferences.appearance = option
                                        state.preferences.persistAppearanceSettings()
                                    } label: {
                                        if state.preferences.appearance == option {
                                            Label(option.label, systemImage: "checkmark")
                                        } else {
                                            Text(verbatim: option.label)
                                        }
                                    }
                                }
                            } label: {
                                Label(
                                    state.preferences.appearance.label,
                                    systemImage: state.preferences.appearance == .dark
                                        ? "moon.fill"
                                        : (state.preferences.appearance == .light ? "sun.max.fill" : "circle.lefthalf.filled")
                                )
                            }
                            .help(L10n.string("Appearance"))

                            if state.preferences.themeConfiguration.hasAnyOverrides {
                                Button {
                                    state.preferences.resetThemeOverrides(isDark: false)
                                    state.preferences.resetThemeOverrides(isDark: true)
                                } label: {
                                    Label(L10n.string("Reset Colors"), systemImage: "arrow.counterclockwise")
                                }
                                .help(L10n.string("Reset custom color overrides"))
                            }
                        }
                    }
                }
        }
        .onAppear {
            state.sceneRouter.registerOpenWindow(openWindow)
        }
    }

    @ViewBuilder
    private var detailContent: some View {
        switch state.settingsTab {
        case .general: GeneralSettings(state: state)
        case .appearance: AppearanceSettingsView(state: state)
        case .composer: ComposerSettings(state: state)
        case .shortcuts: ShortcutsSettingsView()
        case .features: FeaturesSettingsView(state: state)
        case .mcp: MCPSettingsView(state: state)
        case .skills: SkillsSettingsView(state: state)
        case .plugins: PluginsSettingsView(state: state)
        case .pi: PiSettingsTab(state: state)
        case .remoteHosts: RemoteHostsSettingsView(state: state)
        case .providers: ProvidersSettingsView(state: state)
        case .usageBudget: UsageBudgetSettingsView(state: state)
        case .projects: ProjectsSettingsView(state: state)
        case .git: GitSettingsView(state: state)
        case .permissions: PermissionsSettingsView(state: state)
        case .sessions: SessionSettings(state: state)
        }
    }
}

/// Tabs of the settings window, so the command palette can open a specific one
/// instead of dropping the user on General.
enum SettingsTab: String, CaseIterable, Identifiable, Hashable {
    case general
    case appearance
    case composer
    case shortcuts
    case features
    case mcp
    case skills
    case plugins
    case pi
    case remoteHosts
    case providers
    case usageBudget
    case projects
    case git
    case permissions
    case sessions

    var id: String { rawValue }

    /// Maximum comfortable content width for this tab on wide screens.
    /// Data-rich dashboards and catalogs expand wider than form-style preference sheets.
    var maxContentWidth: CGFloat {
        switch self {
        case .projects, .usageBudget, .skills, .mcp, .plugins:
            return 1080
        case .features, .remoteHosts:
            return 900
        case .general, .appearance, .composer, .shortcuts, .pi, .providers, .git, .permissions, .sessions:
            return 820
        }
    }

    /// The labelled clusters in the settings menu.
    enum Group: String, CaseIterable, Identifiable {
        case personal, extensions, integrations, coding

        var id: String { rawValue }
        var title: String {
            switch self {
            case .personal: return L10n.string("Personal")
            case .extensions: return L10n.string("Extensions")
            case .integrations: return L10n.string("Integrations")
            case .coding: return L10n.string("Coding")
            }
        }
    }

    var group: Group {
        switch self {
        case .general, .appearance, .composer, .shortcuts: return .personal
        case .features, .mcp, .skills, .plugins: return .extensions
        case .pi, .remoteHosts, .providers, .usageBudget: return .integrations
        case .projects, .git, .permissions, .sessions: return .coding
        }
    }

    var title: String {
        switch self {
        case .general: return L10n.string("General")
        case .appearance: return L10n.string("Appearance")
        case .composer: return L10n.string("Composer")
        case .shortcuts: return L10n.string("Shortcuts")
        case .features: return L10n.string("Features")
        case .mcp: return L10n.string("MCP")
        case .skills: return L10n.string("Skills")
        case .plugins: return L10n.string("Plugins")
        case .pi: return L10n.string("Pi")
        case .remoteHosts: return L10n.string("Devices & Remote")
        case .providers: return L10n.string("Providers")
        case .usageBudget: return L10n.string("Usage & Budget")
        case .projects: return L10n.string("Projects")
        case .git: return L10n.string("Git")
        case .permissions: return L10n.string("Permissions")
        case .sessions: return L10n.string("Sessions")
        }
    }

    var subtitle: String {
        switch self {
        case .general: return L10n.string("Language, notifications, menu bar & workspace defaults")
        case .appearance: return L10n.string("Themes, custom palette, typography & Liquid Glass materials")
        case .composer: return L10n.string("Input behavior, models, speech & visual replies")
        case .shortcuts: return L10n.string("Global and window keyboard bindings")
        case .features: return L10n.string("Runtime capabilities & experimental switches")
        case .mcp: return L10n.string("Model Context Protocol servers & tools")
        case .skills: return L10n.string("Reusable prompts, workflows & local skill folders")
        case .plugins: return L10n.string("Installed extensions, providers & hooks")
        case .pi: return L10n.string("Agent harnesses, versions & binary paths")
        case .remoteHosts: return L10n.string("Share this Mac with mobile & desktop devices, and connect to remote pi-daemon hosts")
        case .providers: return L10n.string("API keys, endpoints & custom model providers")
        case .usageBudget: return L10n.string("Token spend tracking, limits & billing cycles")
        case .projects: return L10n.string("Tracked repositories, workspaces & project rules")
        case .git: return L10n.string("Worktrees, diff viewer, safety & repository identity")
        case .permissions: return L10n.string("Tool approval policy & declarative allow/deny rules")
        case .sessions: return L10n.string("History retention, storage & transcript defaults")
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "settings-02"
        case .appearance: return "magic-wand-01"
        case .composer: return "edit-02"
        case .shortcuts: return "command"
        case .features: return "toggle-off"
        case .mcp: return "globe"
        case .skills: return "bulb"
        case .plugins: return "puzzle"
        case .pi: return "package"
        case .remoteHosts: return "globe"
        case .providers: return "key-01"
        case .usageBudget: return "chart-01"
        case .projects: return "folder-02"
        case .git: return "git-branch"
        case .permissions: return "shield-01"
        case .sessions: return "message-multiple-01"
        }
    }
}

// MARK: - General

struct GeneralSettings: View {
    @Bindable var state: AppState
    @State private var notificationAuthStatus: UNAuthorizationStatus = .notDetermined

    var body: some View {
        SettingsPage {
            SettingsSection("Interface") {
                SettingsRow("Language", detail: "Choose the interface language for PiCode.") {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.language },
                            set: { state.preferences.language = $0; state.preferences.persist() }
                        ),
                        values: AppLanguage.allCases,
                        label: { $0.displayName }
                    )
                }
                SettingsRow("Appearance & Typography", detail: "Theme, syntax palette, font size, monospace font, and glass materials.") {
                    Button("Customize…") {
                        state.settingsTab = .appearance
                    }
                    .buttonStyle(.settingsPill)
                }
                VStack(alignment: .leading, spacing: 0) {
                    SettingsRow("System notifications for background sessions") {
                        Toggle("", isOn: Binding(
                            get: { state.preferences.notificationsEnabled },
                            set: { enabled in
                                state.preferences.notificationsEnabled = enabled
                                state.preferences.persist()
                                if enabled {
                                    Task {
                                        _ = await state.systemNotifications.requestAuthorizationIfNeeded()
                                        notificationAuthStatus = await state.systemNotifications.authorizationStatus()
                                    }
                                }
                            }
                        ))
                        .labelsHidden()
                        .toggleStyle(.switch)
                    }
                    if state.preferences.notificationsEnabled && notificationAuthStatus == .denied {
                        HStack(spacing: 12) {
                            Text("Notifications are disabled in System Settings for PiCode.")
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button("Open System Settings") {
                                if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
                                    NSWorkspace.shared.open(url)
                                }
                            }
                            .buttonStyle(.settingsPill)
                        }
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                    }
                }
            }

            SettingsSection("Menu Bar") {
                SettingsRow(
                    "Show PiCode in Menu Bar",
                    detail: "Keep a compact status icon in the menu bar to monitor background sessions and jump back quickly."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.showMenuBarExtra },
                        set: { enabled in
                            state.preferences.showMenuBarExtra = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSection("Annotations & Sidecar") {
                SettingsRow(
                    "Sidecar from main chat",
                    detail: "Default presentation when starting Sidecar from the main conversation, toolbar, or shortcuts."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.sidecarMainDefaultPresentation },
                            set: { mode in
                                state.preferences.sidecarMainDefaultPresentation = mode
                                state.preferences.persist()
                            }
                        ),
                        values: SidecarDefaultPresentation.allCases,
                        label: { $0.label }
                    )
                }
                SettingsRow(
                    "Sidecar from right tabs",
                    detail: "Default presentation when starting Sidecar from a right tab such as Diff, Code, Terminal, Tool Output, or Browser."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.sidecarTabDefaultPresentation },
                            set: { mode in
                                state.preferences.sidecarTabDefaultPresentation = mode
                                state.preferences.persist()
                            }
                        ),
                        values: SidecarDefaultPresentation.allCases,
                        label: { $0.label }
                    )
                }
                SettingsRow(
                    "Floating selection actions",
                    detail: "Show quick Annotate, Sidecar, and Main actions when selecting text across Diff, Code, Transcript, Tool Artifacts, and Terminal."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.showSelectionActionPill },
                        set: { enabled in
                            state.preferences.showSelectionActionPill = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow(
                    "Link main session context in Sidecar",
                    detail: "Pass a compact summary of the active main conversation to Sidecar on its first message."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.sidecarLinkMainContext },
                        set: { enabled in
                            state.preferences.sidecarLinkMainContext = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow(
                    "Keep popped-out Sidecar window on top",
                    detail: "Float the popped-out Sidecar window above other windows while reviewing code."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.isSidecarAlwaysOnTop },
                        set: { enabled in
                            state.isSidecarAlwaysOnTop = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSection("Browser") {
                SettingsRow(
                    "Open links in built-in browser",
                    detail: "Choose which links clicked in conversations or the terminal open inside Pie's browser panel."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.browserLinkRoutingPolicy },
                            set: { policy in
                                state.preferences.browserLinkRoutingPolicy = policy
                                state.preferences.persist()
                            }
                        ),
                        values: BrowserLinkRoutingPolicy.allCases,
                        label: { $0.label }
                    )
                }
                SettingsRow(
                    "Default browser storage",
                    detail: "Keep cookies and logins isolated per project, or start every browser tab with temporary storage."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.browserDefaultProfileMode },
                            set: { mode in
                                state.preferences.browserDefaultProfileMode = mode
                                state.preferences.persist()
                            }
                        ),
                        values: BrowserProfileMode.allCases,
                        label: { $0.label }
                    )
                }
                SettingsRow(
                    "Detect local dev server URLs in terminal",
                    detail: "Surface one-click preview chips when the embedded terminal or bash tool prints a localhost URL."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.detectTerminalDevServerURLs },
                        set: { enabled in
                            state.preferences.detectTerminalDevServerURLs = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow(
                    "Keep popped-out Browser window on top",
                    detail: "Float the popped-out standalone Browser window above other windows."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.isBrowserAlwaysOnTop },
                        set: { enabled in
                            state.setBrowserAlwaysOnTop(enabled)
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow(
                    "Allow agent to control built-in browser",
                    detail: "Expose an authenticated local MCP bridge (pie_browser) to new Pi sessions for page navigation, snapshots, clicks, typing, and screenshots."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.browserAgentAutomationEnabled },
                        set: { enabled in
                            state.preferences.browserAgentAutomationEnabled = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSection("Workspace") {
                SettingsRow("Show inspector", detail: "The panel with Review, Terminal, Sidecar, Browser, and open files.") {
                    Toggle("", isOn: Binding(
                        get: { state.isInspectorVisible },
                        set: { state.setInspectorVisible($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow(
                    "Project folder",
                    verbatimDetail: state.selectedProjectPath?.abbreviatingHomeDirectory ?? L10n.string("No project is selected.")
                ) {
                    HStack(spacing: 8) {
                        if let path = state.selectedProjectPath {
                            CopyButton(text: path, help: "Copy project path")
                        }
                        Button("Open…") { Task { await state.addProject() } }
                            .buttonStyle(.settingsPill)
                    }
                }
            }
        }
        .task {
            notificationAuthStatus = await state.systemNotifications.authorizationStatus()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task {
                notificationAuthStatus = await state.systemNotifications.authorizationStatus()
            }
        }
    }
}

// MARK: - Composer

struct ComposerSettings: View {
    @Bindable var state: AppState

    var body: some View {
        SettingsPage {
            SettingsSection("Sending") {
                SettingsRow("Send key", detail: "The key that sends a message from the composer.") {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.sendKey },
                            set: { state.preferences.sendKey = $0; state.preferences.persist() }
                        ),
                        values: PreferencesStore.SendKey.allCases,
                        label: { $0.label }
                    )
                }
            }

            SettingsSection(
                "Voice Dictation",
                caption: "Uses native Apple Speech Recognition (⇧⌘D) in Composer, Quick Annotations, Diff Comments, and Commit/PR sheets."
            ) {
                let capability = state.speechDictation.capability(
                    localeIdentifier: state.preferences.speechDictationLocale,
                    appLocale: state.preferences.effectiveLocale
                )
                SettingsRow(
                    "Prefer offline on-device recognition",
                    detail: "Keep dictation audio on this Mac whenever Apple Speech provides an on-device model for the selected language."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.speechDictationPreferOnDevice },
                        set: {
                            state.preferences.speechDictationPreferOnDevice = $0
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow("Dictation language") {
                    Dropdown(
                        selection: Binding(
                            get: {
                                SpeechDictationLocaleOption(rawValue: state.preferences.speechDictationLocale) ?? .auto
                            },
                            set: {
                                state.preferences.speechDictationLocale = $0.rawValue
                                state.preferences.persist()
                            }
                        ),
                        values: SpeechDictationLocaleOption.allCases,
                        label: { $0.label }
                    )
                }
                SettingsRow("On-device availability") {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(capability.supportsOnDevice ? Color.green : (capability.isAvailable ? Color.orange : Color.secondary))
                            .frame(width: 7, height: 7)
                        Text(
                            capability.supportsOnDevice
                                ? L10n.string("Offline ready (\(capability.localeIdentifier))")
                                : (capability.isAvailable
                                    ? L10n.string("Online fallback (\(capability.localeIdentifier))")
                                    : L10n.string("Unavailable (\(capability.localeIdentifier))"))
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
            }

            SettingsSection("Defaults for new sessions") {
                SettingsRow("Thinking level") {
                    Dropdown(
                        selection: Binding(
                            get: { state.preferences.defaultThinkingLevel ?? "" },
                            set: { state.preferences.defaultThinkingLevel = $0.isEmpty ? nil : $0; state.preferences.persist() }
                        ),
                        values: ["", "off", "minimal", "low", "medium", "high", "xhigh", "max"],
                        label: { level in
                            switch level {
                            case "": return L10n.string("Pi's default")
                            case "off": return L10n.string("Off")
                            case "minimal": return L10n.string("Minimal")
                            case "low": return L10n.string("Low")
                            case "medium": return L10n.string("Medium")
                            case "high": return L10n.string("High")
                            case "xhigh": return L10n.string("Extra High")
                            case "max": return L10n.string("Max")
                            default: return level
                            }
                        }
                    )
                }
                if let controller = state.activeController, !controller.availableModels.isEmpty {
                    SettingsRow("\(controller.harness.displayName) model") {
                        Dropdown(
                            selection: Binding(
                                get: { state.preferences.defaultModelByHarness[controller.harness.id.rawValue] ?? "" },
                                set: {
                                    state.preferences.defaultModelByHarness[controller.harness.id.rawValue] = $0.isEmpty ? nil : $0
                                    if controller.harness.id == .pi {
                                        state.preferences.defaultModelQualifiedID = $0.isEmpty ? nil : $0
                                    }
                                    state.preferences.persist()
                                }
                            ),
                            options: [.init(label: L10n.string("\(controller.harness.displayName)'s default"), value: "")]
                                + controller.availableModels.map {
                                    .init(label: "\($0.provider)/\($0.id)", value: $0.qualifiedID)
                                }
                        )
                    }
                } else {
                    SettingsRow(
                        "Default model",
                        detail: "Open a session to choose a default model. The selected harness's own default is used until then."
                    )
                }
                SettingsRow(
                    "Encourage interactive visual demos",
                    detail: "Append a lightweight hint to new sessions so the assistant knows it can reply directly with sandboxed HTML/SVG demos when validating UI or flows."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.visualRepliesPromptHintEnabled },
                        set: { enabled in
                            state.preferences.visualRepliesPromptHintEnabled = enabled
                            state.preferences.persist()
                        }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }
        }
    }
}

// MARK: - Sessions

struct SessionSettings: View {
    @Bindable var state: AppState
    @State private var storedModes = PiAgentModesService.Modes()
    @State private var modeError: String?

    private var activeModes: PiAgentModesService.Modes {
        if let sessionState = state.activeController?.state {
            return PiAgentModesService.Modes(
                steeringMode: sessionState.steeringMode ?? storedModes.steeringMode,
                followUpMode: sessionState.followUpMode ?? storedModes.followUpMode,
                autoCompactionEnabled: sessionState.autoCompactionEnabled ?? storedModes.autoCompactionEnabled,
                autoRetryEnabled: sessionState.autoRetryEnabled ?? storedModes.autoRetryEnabled
            )
        }
        return storedModes
    }

    var body: some View {
        SettingsPage {
            SettingsSection(
                "Modes",
                caption: "Applies to the active session and saves as the default for new sessions."
            ) {
                SettingsRow(
                    "Steering",
                    detail: "How queued steering messages are delivered while Pi is running."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { activeModes.steeringMode },
                            set: { applySteeringMode($0) }
                        ),
                        options: [
                            .init(label: L10n.string("One at a time"), value: "one-at-a-time"),
                            .init(label: L10n.string("All"), value: "all")
                        ]
                    )
                }

                SettingsRow(
                    "Follow-up",
                    detail: "How queued follow-up messages are delivered after a turn completes."
                ) {
                    Dropdown(
                        selection: Binding(
                            get: { activeModes.followUpMode },
                            set: { applyFollowUpMode($0) }
                        ),
                        options: [
                            .init(label: L10n.string("One at a time"), value: "one-at-a-time"),
                            .init(label: L10n.string("All"), value: "all")
                        ]
                    )
                }

                SettingsRow(
                    "Auto-compaction",
                    detail: "Automatically summarize older conversation context near the model window limit."
                ) {
                    Toggle("", isOn: Binding(
                        get: { activeModes.autoCompactionEnabled },
                        set: { applyAutoCompaction($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                SettingsRow(
                    "Auto-retry",
                    detail: "Automatically retry transient provider or rate-limit errors."
                ) {
                    Toggle("", isOn: Binding(
                        get: { activeModes.autoRetryEnabled },
                        set: { applyAutoRetry($0) }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }

                if let modeError {
                    SettingsBlock {
                        Label(verbatim: modeError, huge: "alert-01")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            SettingsSection("Sessions") {
                SettingsRow("Ask before deleting a session") {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.confirmBeforeDeletingSessions },
                        set: { state.preferences.confirmBeforeDeletingSessions = $0; state.preferences.persist() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
                SettingsRow(
                    "Record RPC payloads",
                    detail: "Keeps the last \(PiDiagnosticsLog.shared.limit) RPC payloads in memory for troubleshooting. Nothing is written to disk."
                ) {
                    Toggle("", isOn: Binding(
                        get: { state.preferences.recordRPCPayloads },
                        set: { state.preferences.recordRPCPayloads = $0; state.preferences.persist() }
                    ))
                    .labelsHidden()
                    .toggleStyle(.switch)
                }
            }

            SettingsSection("Pi's session storage") {
                SettingsRow(
                    "Sessions folder",
                    detail: "\(PiPaths.sessionsDirectory.path.abbreviatingHomeDirectory)\nPiCode indexes these files read-only and never rewrites them."
                ) {
                    Button("Reveal") { WorkspaceLauncher.reveal(PiPaths.sessionsDirectory.path) }
                        .buttonStyle(.settingsPill)
                }
            }

            SettingsSection("Hidden and pinned") {
                SettingsRow(
                    "Hidden sessions",
                    detail: "\(state.preferences.pinnedSessions.count) pinned sessions, \(state.preferences.hiddenSessions.count) hidden sessions."
                ) {
                    Button("Forget Hidden Sessions") {
                        state.preferences.hiddenSessions = []
                        state.preferences.persist()
                        Task { await state.refreshIndex() }
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(state.preferences.hiddenSessions.isEmpty)
                }

                SettingsRow(
                    "Hidden projects",
                    detail: "\(state.preferences.hiddenProjects.count) hidden projects."
                ) {
                    Button("Restore Hidden Projects") {
                        Task { await state.restoreHiddenProjects() }
                    }
                    .buttonStyle(.settingsPill)
                    .disabled(state.preferences.hiddenProjects.isEmpty)
                }
            }
        }
        .task {
            storedModes = PiAgentModesService.load()
        }
    }

    private func applySteeringMode(_ value: String) {
        modeError = nil
        storedModes.steeringMode = value
        if let controller = state.activeController, controller.connection.isConnected {
            Task { await controller.setSteeringMode(value) }
        } else {
            persistStoredModes()
        }
    }

    private func applyFollowUpMode(_ value: String) {
        modeError = nil
        storedModes.followUpMode = value
        if let controller = state.activeController, controller.connection.isConnected {
            Task { await controller.setFollowUpMode(value) }
        } else {
            persistStoredModes()
        }
    }

    private func applyAutoCompaction(_ enabled: Bool) {
        modeError = nil
        storedModes.autoCompactionEnabled = enabled
        if let controller = state.activeController, controller.connection.isConnected {
            Task { await controller.setAutoCompaction(enabled) }
        } else {
            persistStoredModes()
        }
    }

    private func applyAutoRetry(_ enabled: Bool) {
        modeError = nil
        storedModes.autoRetryEnabled = enabled
        if let controller = state.activeController, controller.connection.isConnected {
            Task { await controller.setAutoRetry(enabled) }
        } else {
            persistStoredModes()
        }
    }

    private func persistStoredModes() {
        do {
            try PiAgentModesService.save(storedModes)
        } catch {
            modeError = error.localizedDescription
        }
    }
}

// MARK: - Pi

struct PiSettingsTab: View {
    @Bindable var state: AppState

    @State private var showsPayloadLog = false
    @State private var logHarness: HarnessID?
    @State private var trustedProjects: [(path: String, trusted: Bool)] = []
    @State private var trustError: String?

    private var descriptors: [HarnessDescriptor] {
        state.harnesses.descriptors
    }

    private var isSingleRuntime: Bool {
        descriptors.count <= 1
    }

    var body: some View {
        SettingsPage {
            if isSingleRuntime, let descriptor = descriptors.first {
                runtimeSection(descriptor, multiRuntime: false)

                SettingsSection("API credentials", caption: "Stored in auth.json inside Pi's agent folder.") {
                    SettingsBlock {
                        HarnessAPISettingsView(state: state, descriptor: descriptor)
                    }
                }
            } else {
                Text("Installed harnesses run coding sessions and keep their own API and account configuration.")
                    .font(.system(size: 13))
                    .foregroundStyle(.secondary)
                    .padding(.bottom, -14)

                ForEach(descriptors) { descriptor in
                    runtimeSection(descriptor, multiRuntime: true)
                }
            }

            SettingsSection("Launch arguments") {
                SettingsBlock {
                    VStack(alignment: .leading, spacing: 8) {
                        TextField("Extra arguments", text: Binding(
                            get: { state.preferences.extraLaunchArguments },
                            set: { state.preferences.extraLaunchArguments = $0; state.preferences.persist() }
                        ), prompt: Text("--verbose"))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                        Text("Appended to every `pi --mode rpc` launch. PiCode never writes to Pi's settings files.")
                            .font(.system(size: 13))
                            .foregroundStyle(.secondary)
                    }
                }
            }

            SettingsSection(
                "Trusted projects",
                caption: "Saved decisions in trust.json controlling whether project .pi resources (MCP, skills, extensions) load automatically."
            ) {
                if trustedProjects.isEmpty {
                    SettingsRow(
                        "No saved project trust decisions",
                        detail: "Trust choices appear here when you approve or decline a project's .pi resources."
                    )
                } else {
                    ForEach(trustedProjects, id: \.path) { entry in
                        SettingsRow(
                            verbatim: (entry.path as NSString).lastPathComponent,
                            verbatimDetail: entry.path.abbreviatingHomeDirectory
                        ) {
                            HStack(spacing: 8) {
                                StatusPill(
                                    text: entry.trusted ? "Trusted" : "Untrusted",
                                    systemImage: entry.trusted ? "checkmark-circle-01" : "lock",
                                    tint: entry.trusted ? .green : .orange
                                )
                                Button(entry.trusted ? "Untrust" : "Trust") {
                                    updateTrust(path: entry.path, decision: !entry.trusted)
                                }
                                .buttonStyle(.settingsPill)
                                Button("Forget") {
                                    updateTrust(path: entry.path, decision: nil)
                                }
                                .buttonStyle(.settingsPill)
                            }
                        }
                    }
                }
                if let trustError {
                    SettingsBlock {
                        Label(verbatim: trustError, huge: "alert-01")
                            .font(.caption)
                            .foregroundStyle(.orange)
                    }
                }
            }

            SettingsSection("Pi configuration") {
                ForEach(configFiles, id: \.path) { file in
                    SettingsRow(verbatim: file.lastPathComponent, verbatimDetail: file.path.abbreviatingHomeDirectory) {
                        if FileManager.default.fileExists(atPath: file.path) {
                            Button("Reveal") { WorkspaceLauncher.reveal(file.path) }
                                .buttonStyle(.settingsPill)
                        } else {
                            Text("missing").font(.caption).foregroundStyle(.tertiary)
                        }
                    }
                }
                SettingsRow("Pi's folder") {
                    Button("Open") { state.run(.revealPiDirectory) }
                        .buttonStyle(.settingsPill)
                }
            }

            SettingsSection("Diagnostics") {
                SettingsRow("Recorded payloads", detail: "\(PiDiagnosticsLog.shared.count) recorded") {
                    HStack(spacing: 8) {
                        Button("View Payload Log") { showsPayloadLog = true }
                            .buttonStyle(.settingsPill)
                        Button("Clear") { PiDiagnosticsLog.shared.clear() }
                            .buttonStyle(.settingsPill)
                    }
                }
            }
        }
        .task {
            reloadTrustedProjects()
            await state.checkHarnessUpdates()
        }
        .sheet(isPresented: $showsPayloadLog) {
            PayloadLogView()
        }
        .sheet(item: $logHarness) { id in
            InstallLogSheet(state: state, harnessID: id) { logHarness = nil }
        }
    }

    @ViewBuilder
    private func runtimeSection(_ descriptor: HarnessDescriptor, multiRuntime: Bool) -> some View {
        let sectionTitle = multiRuntime ? descriptor.displayName : L10n.string("\(descriptor.displayName) runtime")
        SettingsSection(verbatim: sectionTitle) {
            let installation = state.harnesses.installation(for: descriptor.id)
            let isDefault = state.preferences.defaultHarnessID == descriptor.id
            let note = descriptor.localizedSupportNote.flatMap { descriptor.isBuiltIn ? nil : $0 }

            if multiRuntime {
                SettingsRow(
                    verbatim: descriptor.displayName,
                    verbatimDetail: [descriptor.localizedTagline, note].compactMap { $0 }.joined(separator: "\n")
                ) {
                    HStack(spacing: 6) {
                        if descriptor.isBuiltIn { badge("Built-in") }
                        if isDefault && descriptor.hasAdapter { badge("Default") }
                        if !descriptor.hasAdapter { badge("Adapter planned") }
                        if installation != nil {
                            Text("Installed")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.green)
                        } else {
                            Text("Not installed")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
            }

            if let installation {
                SettingsRow(
                    "Version",
                    detail: installation.supportsInAppUpdate ? nil : "Managed outside PiCode. In-app updates are disabled."
                ) {
                    HStack(spacing: 8) {
                        installSourceBadge(installation.installSource)
                        if installation.supportsInAppUpdate {
                            updateStatus(for: descriptor.id)
                        }
                        Text(installation.version).foregroundStyle(.secondary)
                        if installation.supportsInAppUpdate,
                           case .available = state.harnessUpdates.status(for: descriptor.id) {
                            let isUpdating = state.updatingHarnesses.contains(descriptor.id) || state.installs.isInstalling(descriptor.id)
                            let updateLabel: LocalizedStringKey = isUpdating ? "Updating…" : "Update"
                            Button(updateLabel) {
                                Task { await state.updateHarness(descriptor) }
                            }
                            .buttonStyle(.settingsPillProminent)
                            .disabled(isUpdating)
                        }
                    }
                }

                SettingsRow("Path", verbatimDetail: pathDetail(for: installation)) {
                    Button("Reveal") { WorkspaceLauncher.reveal(installation.resolvedExecutableURL.path) }
                        .buttonStyle(.settingsPill)
                }
            } else {
                SettingsRow(
                    "Not found",
                    verbatimDetail: state.harnesses.missingDetail[descriptor.id]
                        ?? state.discoveryDetail
                        ?? L10n.string("No harness was found yet.")
                ) {
                    Button("Search Again") {
                        Task {
                            await state.retryDiscovery()
                            await state.checkHarnessUpdates()
                        }
                    }
                    .buttonStyle(.settingsPill)
                }

                if !descriptor.installMethods.isEmpty {
                    SettingsRow("Install", detail: "Install using a package manager or inspect the install log.") {
                        HStack(spacing: 8) {
                            ForEach(descriptor.installMethods) { method in
                                Button("Install with \(method.label)") {
                                    install(descriptor, method: method)
                                }
                                .buttonStyle(.settingsPillProminent)
                            }
                        }
                    }
                }
            }

            if multiRuntime || installation != nil || state.installs.run(for: descriptor.id) != nil || descriptor.isBuiltIn {
                SettingsRow("Actions") {
                    HStack(spacing: 8) {
                        if multiRuntime {
                            if descriptor.hasAdapter {
                                let defaultLabel: LocalizedStringKey = isDefault ? "Default Harness" : "Set as Default"
                                Button(defaultLabel) {
                                    state.preferences.defaultHarnessID = descriptor.id
                                    state.preferences.persist()
                                }
                                .buttonStyle(.settingsPill)
                                .disabled(isDefault)
                            } else {
                                Text("Session adapter not implemented")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        if installation != nil {
                            Button("Check Again") {
                                Task {
                                    await state.harnesses.refresh(descriptor.id)
                                    state.synchronizeProviders()
                                    await state.checkHarnessUpdates()
                                }
                            }
                            .buttonStyle(.settingsPill)
                        }

                        if state.installs.run(for: descriptor.id) != nil {
                            Button("View Log") { logHarness = descriptor.id }
                                .buttonStyle(.settingsPill)
                        }

                        if descriptor.isBuiltIn {
                            Button("Setup Help") { state.run(.showPiSetup) }
                                .buttonStyle(.settingsPill)
                        }
                    }
                }
            }

            if multiRuntime {
                SettingsBlock {
                    HarnessAPISettingsView(state: state, descriptor: descriptor)
                }
            }
        }
    }

    private func pathDetail(for installation: HarnessInstallation) -> String {
        if installation.resolvedExecutableURL.path != installation.executableURL.path {
            return "\(installation.displayPath) → \(installation.resolvedExecutableURL.path.abbreviatingHomeDirectory)"
        }
        return installation.displayPath
    }

    @ViewBuilder
    private func installSourceBadge(_ source: HarnessInstallation.InstallSource) -> some View {
        switch source {
        case .localBinary:
            badge("Local install")
        case .npm:
            badge(verbatim: "npm")
        case .bun:
            badge(verbatim: "bun")
        }
    }

    @ViewBuilder
    private func updateStatus(for id: HarnessID) -> some View {
        switch state.harnessUpdates.status(for: id) {
        case .checking:
            HStack(spacing: 6) {
                ProgressView().controlSize(.mini)
                Text("Checking for updates…").foregroundStyle(.secondary)
            }
            .font(.caption)
        case .available(let latest):
            Text("Update available: \(latest)")
                .font(.caption.weight(.medium))
                .foregroundStyle(.orange)
        case .upToDate:
            Text("Up to date").font(.caption).foregroundStyle(.secondary)
        case .localInstall:
            Text("Local install").font(.caption).foregroundStyle(.secondary)
        case .unknown, nil:
            EmptyView()
        }
    }

    private func install(_ descriptor: HarnessDescriptor, method: HarnessInstallMethod) {
        logHarness = descriptor.id
        Task {
            _ = await state.installs.install(descriptor, using: method)
            await state.harnesses.refresh(descriptor.id)
            state.synchronizeProviders()
            if case .needsPi = state.phase, !state.harnesses.usableHarnesses.isEmpty {
                await state.launch()
            }
            await state.checkHarnessUpdates()
        }
    }

    private func badge(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }

    private func badge(verbatim text: String) -> some View {
        Text(verbatim: text)
            .font(.caption2.weight(.medium))
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(.quaternary, in: Capsule())
    }

    private func reloadTrustedProjects() {
        let store = ProjectTrustService().trustStore()
        trustedProjects = store.keys.sorted().compactMap { key in
            store[key].map { (path: key, trusted: $0) }
        }
    }

    private func updateTrust(path: String, decision: Bool?) {
        trustError = nil
        do {
            _ = try ProjectTrustService().setDecision(cwd: path, decision: decision)
            reloadTrustedProjects()
        } catch {
            trustError = error.localizedDescription
        }
    }

    private var configFiles: [URL] {
        [PiPaths.settingsFile, PiPaths.mcpFile, PiPaths.trustFile, PiPaths.authFile,
         PiPaths.modelsFile, PiPaths.modelsStoreFile]
    }
}

struct PayloadLogView: View {
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("RPC payload log")
                    .font(.headline)
                Spacer(minLength: 0)
                CopyButton(text: text, help: "Copy log")
                Button("Refresh") { text = PiDiagnosticsLog.shared.text() }
                    .buttonStyle(.settingsPill)
                Button("Close") { dismiss() }
                    .buttonStyle(.settingsPill)
            }
            .padding(12)
            Divider()
            ScrollView {
                Group {
                    if text.isEmpty {
                        Text("Nothing recorded. Enable “Record RPC payloads” first.")
                    } else {
                        Text(verbatim: text)
                    }
                }
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
        }
        .frame(width: 640, height: 460)
        .onAppear { text = PiDiagnosticsLog.shared.text() }
    }

    @Environment(\.dismiss) private var dismiss
}

#if DEBUG
#Preview("Settings · 简体中文") {
    PreviewHost(
        state: PreviewFixtures.makeAppState(
            language: .simplifiedChinese,
            settingsTab: .general
        )
    ) { state in
        SettingsView(state: state)
    }
    .frame(width: 960, height: 640)
}

#Preview("Settings · English") {
    PreviewHost(
        state: PreviewFixtures.makeAppState(
            language: .english,
            settingsTab: .general
        )
    ) { state in
        SettingsView(state: state)
    }
    .frame(width: 960, height: 640)
}
#endif
