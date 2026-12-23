//
//  SessionInfoTabView.swift
//  PiCode
//
//  Right-inspector tab showcasing the active session's runtime state in
//  PiCode's macOS 27 Liquid Glass visual language:
//  - Stable macOS 27 Liquid Glass top header card (`piGlassSurface` over
//    `AppTheme.background` in a top-level `VStack`, matching `DiffReviewView`
//    and `InspectorTerminalTabView` with zero scroll-under glass refraction).
//  - Zero-`ViewThatFits` adaptive capsule switcher (`SessionInfoNavSwitcher`)
//    with per-pill isolated hover state and thumb-only spring physics.
//  - True flat `LazyVStack` virtualization via `FlatCardSlice` (no nested
//    `LazyVStack` inside `.clipShape`, so 100+ tools, 30+ skills, and long
//    prompts materialize only the ~10 visible rows on screen).
//  - Controller-cached `SessionInfoSnapshot` & UI selections so switching back
//    from other Inspector tabs is instantaneous with zero main-thread rebuild.
//

import AppKit
import SwiftUI

struct SessionInfoTabView: View {
    enum Section: String, CaseIterable, Identifiable {
        case overview
        case prompt
        case skills
        case tools
        case runtime

        var id: String { rawValue }

        var title: String {
            switch self {
            case .overview: return L10n.string("Overview")
            case .prompt: return L10n.string("Prompt")
            case .skills: return L10n.string("Skills")
            case .tools: return L10n.string("Tools")
            case .runtime: return L10n.string("Runtime")
            }
        }

        var icon: String {
            switch self {
            case .overview: return "chart-01"
            case .prompt: return "text-align-left"
            case .skills: return "bulb"
            case .tools: return "wrench-01"
            case .runtime: return "puzzle"
            }
        }
    }

    private enum PromptDisplayMode: String, CaseIterable, Identifiable, Hashable {
        case sections
        case fullText
        var id: String { rawValue }
    }

    private enum SkillListFilter: String, CaseIterable, Identifiable, Hashable {
        case all
        case unused
        var id: String { rawValue }
    }

    private enum ToolInventoryFilter: String, CaseIterable, Identifiable, Hashable {
        case all
        case active
        case mcp
        case hidden
        var id: String { rawValue }
    }

    /// Lightweight O(1) signature triggering an async snapshot rebuild only when
    /// underlying session data changes (never on hover, scroll, or tab switch).
    private struct SnapshotSignature: Equatable {
        var sessionId: String?
        var sessionFile: String?
        var sessionName: String?
        var modelID: String?
        var thinkingLevel: String?
        var permissionMode: PiPermissionMode?
        var permissionRuleCount: Int
        var inspectUpdatedAt: Date?
        var statsMessages: Int
        var statsToolCalls: Int
        var statsTotalTokens: Int
        var statsContextTokens: Int?
        var commandsCount: Int
        var subagentsCount: Int
        var itemCount: Int
        var lastItemID: String?
        var isStreaming: Bool
        var isConnected: Bool

        var cacheKey: String {
            let ts = inspectUpdatedAt?.timeIntervalSinceReferenceDate ?? 0
            return "\(sessionId ?? "")|\(sessionFile ?? "")|\(sessionName ?? "")|\(modelID ?? "")|\(thinkingLevel ?? "")|\(permissionMode?.rawValue ?? "")|\(permissionRuleCount)|\(ts)|\(statsMessages)|\(statsToolCalls)|\(statsTotalTokens)|\(statsContextTokens ?? -1)|\(commandsCount)|\(subagentsCount)|\(itemCount)|\(lastItemID ?? "")|\(isConnected)"
        }
    }

    @Bindable var state: AppState
    var controller: PiSessionController

    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.piAppearanceRevision) private var appearanceRevision
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride

    @State private var selectedSection: Section
    @State private var snapshot: SessionInfoSnapshot?

    // Prompt state — restored from controller so switching tabs preserves context.
    @State private var promptDisplayMode: PromptDisplayMode
    @State private var promptSearchQuery = ""
    @State private var expandedPromptSections: Set<String>

    // Skills state
    @State private var skillSearchQuery = ""
    @State private var skillFilter: SkillListFilter = .all

    // Tools state
    @State private var toolSearchQuery = ""
    @State private var expandedToolUsage: Set<String> = []
    @State private var expandedToolCatalog: Set<String> = []
    @State private var toolInventoryFilter: ToolInventoryFilter = .all

    init(state: AppState, controller: PiSessionController) {
        self.state = state
        self.controller = controller
        _selectedSection = State(
            initialValue: Section(rawValue: controller.sessionInfoSelectedSectionRaw) ?? .overview
        )
        _promptDisplayMode = State(
            initialValue: PromptDisplayMode(rawValue: controller.sessionInfoPromptModeRaw) ?? .sections
        )
        _expandedPromptSections = State(initialValue: controller.sessionInfoExpandedPromptSections)
        _snapshot = State(initialValue: controller.cachedSessionInfoSnapshot)
    }

    private var usesSolidFallback: Bool {
        reduceTransparency || reduceTransparencyOverride
    }

    private var rpcRefreshKey: String {
        let modelID = controller.model?.qualifiedID ?? ""
        let thinking = controller.thinkingLevel ?? ""
        let session = controller.sessionId ?? controller.sessionFile ?? ""
        let connected = controller.connection.isConnected ? "1" : "0"
        return "\(connected)|\(session)|\(modelID)|\(thinking)"
    }

    private var snapshotSignature: SnapshotSignature {
        let rules = controller.supportsPermissions ? controller.permissionRules : controller.state?.permissionRules
        let ruleCount = (rules?.allow.count ?? 0) + (rules?.ask.count ?? 0) + (rules?.deny.count ?? 0)
        let items = controller.items
        return SnapshotSignature(
            sessionId: controller.sessionId ?? controller.state?.sessionId,
            sessionFile: controller.sessionFile ?? controller.state?.sessionFile,
            sessionName: controller.sessionName ?? controller.state?.sessionName,
            modelID: controller.model?.qualifiedID,
            thinkingLevel: controller.thinkingLevel,
            permissionMode: controller.supportsPermissions ? controller.permissionMode : controller.state?.permissionMode,
            permissionRuleCount: ruleCount,
            inspectUpdatedAt: controller.sessionInspectUpdatedAt,
            statsMessages: controller.stats?.totalMessages ?? 0,
            statsToolCalls: controller.stats?.toolCalls ?? 0,
            statsTotalTokens: controller.stats?.tokens.totalTokens ?? 0,
            statsContextTokens: controller.stats?.contextUsage?.tokens,
            commandsCount: controller.commands.count,
            subagentsCount: controller.subagentsByID.count,
            itemCount: items.count,
            lastItemID: items.last?.id,
            isStreaming: controller.isStreaming,
            isConnected: controller.connection.isConnected
        )
    }

    private var activeSnapshot: SessionInfoSnapshot {
        if let snapshot {
            return snapshot
        }
        if let warm = controller.cachedSessionInfoSnapshot {
            return warm
        }
        // Lightweight header-only placeholder until the async build finishes (< 1 frame).
        return SessionInfoSnapshot.build(
            inspect: controller.sessionInspect,
            state: controller.state,
            stats: controller.stats,
            budget: controller.contextBudgetSnapshot,
            commands: [],
            items: [],
            subagents: [],
            projectPath: controller.projectPath,
            fallbackSessionId: controller.sessionId,
            fallbackSessionFile: controller.sessionFile,
            fallbackSessionName: controller.sessionName,
            modelDisplayName: controller.model?.displayName,
            permissionMode: controller.supportsPermissions ? controller.permissionMode : controller.state?.permissionMode,
            permissionRules: controller.supportsPermissions ? controller.permissionRules : controller.state?.permissionRules
        )
    }

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
        let current = activeSnapshot

        VStack(spacing: 0) {
            headerChrome(snapshot: current)
                .fixedSize(horizontal: false, vertical: true)

            contentArea(snapshot: current)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transaction { $0.animation = nil }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
        .onChange(of: selectedSection) { _, newValue in
            controller.sessionInfoSelectedSectionRaw = newValue.rawValue
        }
        .onChange(of: promptDisplayMode) { _, newValue in
            controller.sessionInfoPromptModeRaw = newValue.rawValue
        }
        .onChange(of: expandedPromptSections) { _, newValue in
            controller.sessionInfoExpandedPromptSections = newValue
        }
        .task(id: rpcRefreshKey) {
            await refreshAll(force: false)
        }
        .task(id: snapshotSignature) {
            await rebuildSnapshotAsync(for: snapshotSignature)
        }
    }

    @ViewBuilder
    private func contentArea(snapshot current: SessionInfoSnapshot) -> some View {
        if selectedSection == .prompt && promptDisplayMode == .fullText {
            rawPromptBody(snapshot: current)
        } else {
            ScrollViewReader { scrollProxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        Color.clear
                            .frame(height: 1)
                            .id("sessionInfoTopAnchor")

                        switch selectedSection {
                        case .overview:
                            overviewContent(snapshot: current)
                        case .prompt:
                            promptSectionsContent(snapshot: current)
                        case .skills:
                            skillsContent(snapshot: current)
                        case .tools:
                            toolsContent(snapshot: current)
                        case .runtime:
                            runtimeContent(snapshot: current)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 6)
                    .padding(.bottom, 24)
                }
                .onChange(of: selectedSection) { _, _ in
                    scrollProxy.scrollTo("sessionInfoTopAnchor", anchor: .top)
                }
            }
        }
    }

    // MARK: - Async Snapshot Building & RPC Refresh

    private func rebuildSnapshotAsync(for sig: SnapshotSignature) async {
        let key = sig.cacheKey
        if controller.cachedSessionInfoSignature == key,
           let cached = controller.cachedSessionInfoSnapshot {
            if snapshot != cached {
                snapshot = cached
            }
            return
        }

        if controller.isStreaming && snapshot != nil {
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
        }

        let inspect = controller.sessionInspect
        let sessionState = controller.state
        let stats = controller.stats
        let budget = controller.contextBudgetSnapshot
        let commands = controller.commands
        let items = controller.items
        let subagents = Array(controller.subagentsByID.values)
        let projectPath = controller.projectPath
        let fallbackSessionId = controller.sessionId
        let fallbackSessionFile = controller.sessionFile
        let fallbackSessionName = controller.sessionName
        let modelDisplayName = controller.model?.displayName
        let permissionMode = controller.supportsPermissions ? controller.permissionMode : sessionState?.permissionMode
        let permissionRules = controller.supportsPermissions ? controller.permissionRules : sessionState?.permissionRules

        let built: SessionInfoSnapshot
        if items.count > 24 || commands.count > 24 {
            built = await Task.detached(priority: .userInitiated) {
                SessionInfoSnapshot.build(
                    inspect: inspect,
                    state: sessionState,
                    stats: stats,
                    budget: budget,
                    commands: commands,
                    items: items,
                    subagents: subagents,
                    projectPath: projectPath,
                    fallbackSessionId: fallbackSessionId,
                    fallbackSessionFile: fallbackSessionFile,
                    fallbackSessionName: fallbackSessionName,
                    modelDisplayName: modelDisplayName,
                    permissionMode: permissionMode,
                    permissionRules: permissionRules
                )
            }.value
        } else {
            built = SessionInfoSnapshot.build(
                inspect: inspect,
                state: sessionState,
                stats: stats,
                budget: budget,
                commands: commands,
                items: items,
                subagents: subagents,
                projectPath: projectPath,
                fallbackSessionId: fallbackSessionId,
                fallbackSessionFile: fallbackSessionFile,
                fallbackSessionName: fallbackSessionName,
                modelDisplayName: modelDisplayName,
                permissionMode: permissionMode,
                permissionRules: permissionRules
            )
        }
        guard !Task.isCancelled else { return }
        controller.cachedSessionInfoSnapshot = built
        controller.cachedSessionInfoSignature = key
        if snapshot != built {
            snapshot = built
        }
    }

    private func refreshAll(force: Bool) async {
        guard controller.connection.isConnected else { return }
        if force {
            async let inspectTask: Void = controller.refreshSessionInspect(force: true)
            async let statsTask: Void = controller.refreshStats()
            async let commandsTask: Void = controller.refreshCommands()
            _ = await (inspectTask, statsTask, commandsTask)
        } else {
            // Only fetch missing/stale runtime metadata; switching back from
            // another inspector tab with warm data performs zero RPC work.
            await controller.refreshSessionInspect(force: false)
            if controller.stats == nil {
                await controller.refreshStats()
            }
            if controller.commands.isEmpty {
                await controller.refreshCommands()
            }
        }
    }

    // MARK: - macOS 27 Top Liquid Glass Header Chrome (matches DiffReviewView)

    private func headerChrome(snapshot: SessionInfoSnapshot) -> some View {
        let hasContextualControls = selectedSection == .prompt || selectedSection == .skills || selectedSection == .tools

        return VStack(alignment: .leading, spacing: 8) {
            // Row 1: Single-pass concentric capsule switcher + circular icon actions
            HStack(spacing: 8) {
                SessionInfoNavSwitcher(
                    selection: $selectedSection,
                    badges: SessionInfoNavBadges(
                        prompt: sectionBadge(for: .prompt, snapshot: snapshot),
                        skills: sectionBadge(for: .skills, snapshot: snapshot),
                        tools: sectionBadge(for: .tools, snapshot: snapshot),
                        runtime: sectionBadge(for: .runtime, snapshot: snapshot),
                        hasRuntimeWarning: snapshot.totalDiagnosticsCount > 0
                    ),
                    usesSolidFallback: usesSolidFallback
                )

                HStack(spacing: 3) {
                    DiffCircularIconButton(
                        iconName: "copy-01",
                        iconSize: 12,
                        diameter: 24,
                        help: "Copy session summary"
                    ) {
                        state.copyToPasteboard(markdownSummary(for: snapshot))
                        state.showToast(L10n.string("Copied session summary"))
                    }

                    if controller.isLoadingSessionInspect {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.75)
                            .frame(width: 24, height: 24)
                    } else {
                        DiffCircularIconButton(
                            iconName: "refresh",
                            iconSize: 12,
                            diameter: 24,
                            isDisabled: !controller.connection.isConnected,
                            help: "Refresh session info"
                        ) {
                            Task { await refreshAll(force: true) }
                        }
                    }
                }
                .fixedSize()
                .layoutPriority(1)
            }

            // Row 2: Contextual controls (instant mount/swap — never glass-resize-animated)
            if hasContextualControls {
                contextualControlsRow(snapshot: snapshot)
            }
        }
        .animation(nil, value: selectedSection)
        .animation(nil, value: promptDisplayMode)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            interactive: false,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    @ViewBuilder
    private func contextualControlsRow(snapshot: SessionInfoSnapshot) -> some View {
        switch selectedSection {
        case .prompt:
            VStack(alignment: .leading, spacing: 7) {
                HStack(spacing: 8) {
                    DiffSegmentedControl(
                        selection: $promptDisplayMode,
                        options: [
                            DiffSegmentedOption(value: .sections, title: "Sections"),
                            DiffSegmentedOption(value: .fullText, title: "Full Text")
                        ],
                        style: .embedded
                    )

                    if snapshot.inspect?.prompt.isOverridden == true {
                        tagPill(L10n.string("Overridden"), tint: .orange)
                    }

                    Spacer(minLength: 6)

                    if let prompt = snapshot.inspect?.prompt, !prompt.text.isEmpty {
                        SessionInfoCapsuleActionButton(
                            title: L10n.string("Copy Prompt"),
                            hugeIcon: "copy-01",
                            embeddedInGlass: true
                        ) {
                            state.copyToPasteboard(prompt.text)
                            state.showToast(L10n.string("Copied full system prompt"))
                        }
                    }
                }

                if promptDisplayMode == .sections {
                    embeddedSearchCapsule(text: $promptSearchQuery, placeholder: L10n.string("Filter prompt sections…"))
                }
            }

        case .skills:
            HStack(spacing: 8) {
                embeddedSearchCapsule(text: $skillSearchQuery, placeholder: L10n.string("Filter skills…"))
                DiffSegmentedControl(
                    selection: $skillFilter,
                    options: [
                        DiffSegmentedOption(value: .all, title: "All"),
                        DiffSegmentedOption(value: .unused, title: "Unused only")
                    ],
                    style: .embedded
                )
            }

        case .tools:
            VStack(alignment: .leading, spacing: 7) {
                embeddedSearchCapsule(text: $toolSearchQuery, placeholder: L10n.string("Filter tools or MCP servers…"))
                HStack(spacing: 8) {
                    DiffSegmentedControl(
                        selection: $toolInventoryFilter,
                        options: [
                            DiffSegmentedOption(value: .all, title: "All"),
                            DiffSegmentedOption(value: .active, title: "Active"),
                            DiffSegmentedOption(value: .mcp, title: "MCP"),
                            DiffSegmentedOption(value: .hidden, title: "Hidden")
                        ],
                        style: .embedded
                    )
                    Spacer(minLength: 0)
                }
            }

        case .overview, .runtime:
            EmptyView()
        }
    }

    private func embeddedSearchCapsule(text: Binding<String>, placeholder: String) -> some View {
        HStack(spacing: 6) {
            HugeIcon(name: "search-01", size: 11.5)
                .foregroundStyle(.secondary)
            TextField(placeholder, text: text)
                .textFieldStyle(.plain)
                .font(.system(size: 11.5))
            if !text.wrappedValue.isEmpty {
                Button {
                    text.wrappedValue = ""
                } label: {
                    HugeIcon(name: "cancel-circle", size: 11.5)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
        )
        .overlay(
            Capsule()
                .stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
        )
    }

    private func sectionBadge(for section: Section, snapshot: SessionInfoSnapshot) -> String? {
        switch section {
        case .overview:
            return nil
        case .prompt:
            if let sections = snapshot.inspect?.prompt.sections, !sections.isEmpty {
                return "\(sections.count)"
            }
            return nil
        case .skills:
            if !snapshot.usedSkills.isEmpty {
                return "\(snapshot.usedSkills.count)"
            }
            return snapshot.loadedSkills.isEmpty ? nil : "\(snapshot.loadedSkills.count)"
        case .tools:
            return snapshot.totalToolCallCount > 0 ? "\(snapshot.totalToolCallCount)" : nil
        case .runtime:
            return snapshot.totalDiagnosticsCount > 0 ? "\(snapshot.totalDiagnosticsCount)" : nil
        }
    }

    // MARK: - 1. Overview Section

    @ViewBuilder
    private func overviewContent(snapshot: SessionInfoSnapshot) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            // Bento KPI Metric Grid
            LazyVGrid(
                columns: [GridItem(.adaptive(minimum: 140), spacing: 10)],
                spacing: 10
            ) {
                bentoMetricCard(
                    title: L10n.string("Messages"),
                    value: "\(snapshot.userMessageCount + snapshot.assistantMessageCount)",
                    subtitle: L10n.string("\(snapshot.userMessageCount) user · \(snapshot.assistantMessageCount) assistant"),
                    icon: "message-01",
                    tint: ContextBudgetPalette.messages
                )
                bentoMetricCard(
                    title: L10n.string("Tool Calls"),
                    value: "\(snapshot.totalToolCallCount)",
                    subtitle: snapshot.failedToolCallCount > 0
                        ? L10n.string("\(snapshot.toolUsage.count) tools · \(snapshot.failedToolCallCount) failed")
                        : L10n.string("\(snapshot.toolUsage.count) unique tools"),
                    icon: "wrench-01",
                    tint: snapshot.failedToolCallCount > 0 ? .orange : ContextBudgetPalette.tools,
                    subtitleTint: snapshot.failedToolCallCount > 0 ? .orange : .secondary
                )
                bentoMetricCard(
                    title: L10n.string("Skills"),
                    value: "\(snapshot.usedSkills.count) / \(snapshot.loadedSkills.count)",
                    subtitle: snapshot.usedSkills.isEmpty
                        ? L10n.string("None used yet")
                        : L10n.string("\(snapshot.usedSkills.count) used in session"),
                    icon: "bulb",
                    tint: ContextBudgetPalette.skills
                )
                bentoMetricCard(
                    title: L10n.string("Usage"),
                    value: snapshot.cost > 0 ? Format.cost(snapshot.cost) : Format.tokens(snapshot.tokens.totalTokens),
                    subtitle: usageSubtitle(snapshot: snapshot),
                    icon: "chart-01",
                    tint: ContextBudgetPalette.memoryFiles
                )
            }

            // Isolated Context Window Card (concentric 16pt card)
            if let budget = snapshot.contextBudget {
                SessionInfoContextBudgetCard(
                    budget: budget,
                    categoryItems: snapshot.contextCategoryItems
                )
            }

            // Highlights: Used Skills & Top Tools
            if !snapshot.usedSkills.isEmpty || !snapshot.toolUsage.isEmpty {
                titledCardSection(title: L10n.string("Used in This Session")) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !snapshot.usedSkills.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Label {
                                        Text("Skills")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    } icon: {
                                        HugeIcon(name: "bulb", size: 12)
                                            .foregroundStyle(ContextBudgetPalette.skills)
                                    }
                                    Spacer()
                                    SessionInfoCapsuleActionButton(
                                        title: L10n.string("View all"),
                                        trailingSystemImage: "chevron.right"
                                    ) {
                                        selectedSection = .skills
                                    }
                                }
                                FlowChipWrap(spacing: 6) {
                                    ForEach(snapshot.usedSkills.prefix(8)) { skill in
                                        Button {
                                            if let path = skill.path, !path.isEmpty {
                                                openFileInInspector(path)
                                            } else {
                                                selectedSection = .skills
                                            }
                                        } label: {
                                            HStack(spacing: 5) {
                                                Text(verbatim: skill.name)
                                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                Text(verbatim: "×\(skill.invocationCount)")
                                                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                                    .foregroundStyle(ContextBudgetPalette.skills)
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                Capsule()
                                                    .fill(ContextBudgetPalette.skills.opacity(0.11))
                                                    .overlay(
                                                        Capsule()
                                                            .stroke(ContextBudgetPalette.skills.opacity(0.28), lineWidth: 0.75)
                                                    )
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(16)
                        }

                        if !snapshot.usedSkills.isEmpty && !snapshot.toolUsage.isEmpty {
                            SettingsRowDivider()
                        }

                        if !snapshot.toolUsage.isEmpty {
                            VStack(alignment: .leading, spacing: 9) {
                                HStack {
                                    Label {
                                        Text("Top Tools")
                                            .font(.system(size: 12, weight: .semibold))
                                            .foregroundStyle(.secondary)
                                    } icon: {
                                        HugeIcon(name: "wrench-01", size: 12)
                                            .foregroundStyle(ContextBudgetPalette.tools)
                                    }
                                    Spacer()
                                    SessionInfoCapsuleActionButton(
                                        title: L10n.string("View all"),
                                        trailingSystemImage: "chevron.right"
                                    ) {
                                        selectedSection = .tools
                                    }
                                }
                                FlowChipWrap(spacing: 6) {
                                    ForEach(snapshot.toolUsage.prefix(10)) { row in
                                        Button {
                                            expandedToolUsage.insert(row.name)
                                            selectedSection = .tools
                                        } label: {
                                            HStack(spacing: 5) {
                                                Text(verbatim: row.name)
                                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                                Text(verbatim: "×\(row.totalCallCount)")
                                                    .font(.system(size: 10.5).monospacedDigit())
                                                    .foregroundStyle(.secondary)
                                                if row.failureCount > 0 {
                                                    Text(verbatim: "!\(row.failureCount)")
                                                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                                                        .foregroundStyle(.red)
                                                }
                                            }
                                            .padding(.horizontal, 10)
                                            .padding(.vertical, 5)
                                            .background(
                                                Capsule()
                                                    .fill(AppTheme.elevated)
                                                    .overlay(
                                                        Capsule()
                                                            .stroke(AppTheme.cardStroke.opacity(0.75), lineWidth: 0.75)
                                                    )
                                            )
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }

            // Session Configuration Card
            titledCardSection(title: L10n.string("Session Configuration")) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 9) {
                        if let model = snapshot.modelName, !model.isEmpty {
                            let providerText = snapshot.providerName.map { " (\($0))" } ?? ""
                            infoKeyValueRow(label: L10n.string("Model"), value: "\(model)\(providerText)", monospaced: true)
                        }
                        if let thinking = snapshot.thinkingLevel, !thinking.isEmpty {
                            infoKeyValueRow(label: L10n.string("Thinking"), value: thinking, monospaced: true)
                        }
                        if let mode = snapshot.permissionMode {
                            let rulesSummary = permissionRulesSummary(snapshot.permissionRules)
                            infoKeyValueRow(
                                label: L10n.string("Permissions"),
                                value: rulesSummary.isEmpty ? mode.title : "\(mode.title) · \(rulesSummary)"
                            )
                        }
                        if let steering = snapshot.steeringMode, let followUp = snapshot.followUpMode {
                            infoKeyValueRow(
                                label: L10n.string("Queue Modes"),
                                value: L10n.string("Steering: \(steering) · Follow-up: \(followUp)")
                            )
                        }
                        if let autoCompact = snapshot.autoCompactionEnabled, let autoRetry = snapshot.autoRetryEnabled {
                            infoKeyValueRow(
                                label: L10n.string("Automation"),
                                value: L10n.string("Auto-compact: \(autoCompact ? L10n.string("On") : L10n.string("Off")) · Auto-retry: \(autoRetry ? L10n.string("On") : L10n.string("Off"))")
                            )
                        }
                        if let rt = snapshot.inspect?.runtime {
                            infoKeyValueRow(
                                label: L10n.string("Cache Warming"),
                                value: "\(rt.cacheWarmingMode) (\(rt.cacheWarmingState))",
                                monospaced: true
                            )
                        }
                    }
                    .padding(16)

                    SettingsRowDivider()

                    VStack(alignment: .leading, spacing: 9) {
                        if !snapshot.cwd.isEmpty {
                            infoPathRow(label: L10n.string("Working Dir"), path: snapshot.cwd, canOpenFile: false)
                        }
                        if let ws = snapshot.workspace, ws.roots.count > 1 {
                            VStack(alignment: .leading, spacing: 5) {
                                Text("Workspace Roots")
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                ForEach(ws.roots) { root in
                                    HStack(spacing: 6) {
                                        Text(verbatim: root.name)
                                            .font(.system(size: 11.5, weight: .medium))
                                        Text(verbatim: root.path.abbreviatingHomeDirectory)
                                            .font(.system(size: 11, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                        }
                        if let sid = snapshot.sessionId, !sid.isEmpty {
                            infoCopyableRow(label: L10n.string("Session ID"), value: sid)
                        }
                        if let file = snapshot.sessionFile, !file.isEmpty {
                            infoPathRow(label: L10n.string("Session File"), path: file, canOpenFile: false)
                        }
                    }
                    .padding(16)
                }
            }

            // Token Breakdown Card
            if snapshot.tokens.totalTokens > 0 || snapshot.cost > 0 {
                titledCardSection(title: L10n.string("Token Breakdown")) {
                    VStack(alignment: .leading, spacing: 9) {
                        infoKeyValueRow(label: L10n.string("Input"), value: Format.tokens(snapshot.tokens.input), monospaced: true)
                        infoKeyValueRow(label: L10n.string("Output"), value: Format.tokens(snapshot.tokens.output), monospaced: true)
                        infoKeyValueRow(label: L10n.string("Cache Read"), value: Format.tokens(snapshot.tokens.cacheRead), monospaced: true)
                        infoKeyValueRow(label: L10n.string("Cache Write"), value: Format.tokens(snapshot.tokens.cacheWrite), monospaced: true)
                        if let hit = snapshot.cacheHitPercent {
                            infoKeyValueRow(label: L10n.string("Cache Hit Rate"), value: "\(hit)%", monospaced: true)
                        }
                        if snapshot.cost > 0 {
                            infoKeyValueRow(label: L10n.string("Estimated Cost"), value: Format.cost(snapshot.cost), monospaced: true)
                        }
                    }
                    .padding(16)
                }
            }

            // Lifecycle & Subagents Card
            if !snapshot.subagents.isEmpty || !snapshot.compactions.isEmpty || snapshot.retryCount > 0 || snapshot.errorCount > 0 {
                titledCardSection(title: L10n.string("Lifecycle & Subagents")) {
                    VStack(alignment: .leading, spacing: 0) {
                        if !snapshot.compactions.isEmpty || snapshot.retryCount > 0 || snapshot.errorCount > 0 {
                            VStack(alignment: .leading, spacing: 10) {
                                FlowChipWrap(spacing: 8) {
                                    if !snapshot.compactions.isEmpty {
                                        compactPill(icon: "shrink", text: L10n.string("\(snapshot.compactions.count) compactions"), tint: .secondary)
                                    }
                                    if snapshot.retryCount > 0 {
                                        compactPill(icon: "refresh", text: L10n.string("\(snapshot.retryCount) retries"), tint: .orange)
                                    }
                                    if snapshot.errorCount > 0 {
                                        compactPill(icon: "alert-01", text: L10n.string("\(snapshot.errorCount) errors"), tint: .red)
                                    }
                                }
                                ForEach(snapshot.compactions) { comp in
                                    HStack(spacing: 6) {
                                        Text(comp.kind == .branch ? L10n.string("Branch Summary") : L10n.string("Compaction"))
                                            .font(.system(size: 12, weight: .medium))
                                        Spacer()
                                        if let before = comp.tokensBefore {
                                            Text(verbatim: L10n.string("from \(Format.tokens(before)) tokens"))
                                                .font(.system(size: 11.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        if let date = comp.timestamp {
                                            Text(verbatim: Format.clockTime(date))
                                                .font(.system(size: 11, design: .monospaced))
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                }
                            }
                            .padding(16)
                        }

                        if !snapshot.subagents.isEmpty {
                            if !snapshot.compactions.isEmpty || snapshot.retryCount > 0 || snapshot.errorCount > 0 {
                                SettingsRowDivider()
                            }
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Subagents")
                                    .font(.system(size: 12, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                ForEach(snapshot.subagents) { subagent in
                                    Button {
                                        state.openSubagentSession(subagent.id)
                                    } label: {
                                        HStack(spacing: 10) {
                                            Circle()
                                                .fill(subagentStatusColor(subagent))
                                                .frame(width: 7, height: 7)
                                            VStack(alignment: .leading, spacing: 2) {
                                                HStack(spacing: 6) {
                                                    Text(verbatim: subagent.profileName)
                                                        .font(.system(size: 12.5, weight: .medium))
                                                        .foregroundStyle(.primary)
                                                    if let tokens = subagent.totalTokens, tokens > 0 {
                                                        Text(verbatim: Format.tokens(tokens))
                                                            .font(.system(size: 11, design: .monospaced))
                                                            .foregroundStyle(.secondary)
                                                    }
                                                }
                                                if let task = subagent.task, !task.isEmpty {
                                                    Text(verbatim: task)
                                                        .font(.system(size: 11.5))
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                        .truncationMode(.tail)
                                                }
                                            }
                                            Spacer()
                                            HugeIcon(name: "arrow-up-right-01", size: 12)
                                                .foregroundStyle(.tertiary)
                                        }
                                        .padding(.vertical, 4)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(16)
                        }
                    }
                }
            }
        }
    }

    // MARK: - 2. Prompt Section (True Flat LazyVStack Virtualization)

    @ViewBuilder
    private func promptSectionsContent(snapshot: SessionInfoSnapshot) -> some View {
        let projectPrefix = normalizedProjectPrefix
        promptStatusBanners(snapshot: snapshot)

        // Context Files (flat virtualized card slices)
        if !snapshot.contextFiles.isEmpty {
            flatSectionHeading(L10n.string("Context Files (\(snapshot.contextFiles.count))"), topSpacing: 0)
            let total = snapshot.contextFiles.count
            ForEach(Array(snapshot.contextFiles.enumerated()), id: \.element.id) { idx, file in
                let slice = FlatCardSlice.position(index: idx, count: total)
                HStack(spacing: 10) {
                    FileTypeIcon(path: file.path.isEmpty ? file.name : file.path, size: 16)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(verbatim: file.name)
                                .font(.system(size: 12.5, weight: .medium))
                            if let scope = file.scope, !scope.isEmpty {
                                tagPill(scope)
                            }
                        }
                        if !file.path.isEmpty {
                            Text(verbatim: fastDisplayPath(file.path, prefix: projectPrefix))
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    Spacer()
                    if let tokens = file.estimatedTokens, tokens > 0 {
                        Text(verbatim: "~\(Format.tokens(tokens))")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                    if !file.path.isEmpty {
                        DiffCircularIconButton(
                            iconName: "arrow-up-right-01",
                            iconSize: 11.5,
                            diameter: 24,
                            help: "Open file"
                        ) {
                            openFileInInspector(file.path)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .flatCardSlice(slice)
                .id("ctx-file::\(file.id)")
            }
        }

        if let prompt = snapshot.inspect?.prompt, !prompt.text.isEmpty {
            let sections = filteredPromptSections(from: prompt)
            if !sections.isEmpty {
                let allExpanded = sections.allSatisfy { expandedPromptSections.contains($0.name) }

                HStack(alignment: .center, spacing: 8) {
                    Text(verbatim: L10n.string("\(sections.count) sections · ~\(Format.tokens(prompt.estimatedTokens)) tokens · \(prompt.charCount) chars"))
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 8)

                    // Matches Diff toolbar's exact Expand/Collapse All circular icon button
                    DiffCircularIconButton(
                        iconName: allExpanded ? "shrink" : "list-checks",
                        iconSize: 12,
                        diameter: 24,
                        help: allExpanded ? "Collapse all" : "Expand all"
                    ) {
                        if allExpanded {
                            expandedPromptSections.removeAll()
                        } else {
                            expandedPromptSections = Set(sections.map(\.name))
                        }
                    }
                }
                .padding(.horizontal, 4)
                .padding(.top, snapshot.contextFiles.isEmpty ? 2 : 16)
                .padding(.bottom, 8)

                // Every section header AND every 28-line chunk is a DIRECT child of the
                // single outer LazyVStack — expanding all sections only materializes the
                // ~4 chunks currently visible in the viewport.
                ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIdx, section in
                    let isExpanded = expandedPromptSections.contains(section.name)
                    let chunks = isExpanded ? section.contentChunks : []

                    if sectionIdx > 0 {
                        Color.clear.frame(height: 10)
                    }

                    promptSectionHeaderRow(section, isExpanded: isExpanded)
                        .flatCardSlice(chunks.isEmpty ? .single : .first, showTopDivider: false)
                        .id("prompt-hdr::\(section.id)")

                    if !chunks.isEmpty {
                        ForEach(Array(chunks.enumerated()), id: \.offset) { chunkIdx, chunk in
                            let isLastChunk = chunkIdx == chunks.count - 1
                            let slice: FlatCardSlice = isLastChunk ? .last : .middle
                            Text(verbatim: chunk)
                                .font(.system(size: 11.5, design: .monospaced))
                                .foregroundStyle(.primary.opacity(0.92))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 14)
                                .padding(.top, chunkIdx == 0 ? 11 : 0)
                                .padding(.bottom, isLastChunk ? 12 : 2)
                                .flatCardSlice(
                                    slice,
                                    showTopDivider: chunkIdx == 0,
                                    tintOverlay: AppTheme.codeBlockBackground.opacity(0.55)
                                )
                                .id("prompt-chunk::\(section.id)::\(chunkIdx)")
                        }
                    }
                }
            } else if !promptSearchQuery.isEmpty {
                emptyStateCard(
                    icon: "search-01",
                    title: L10n.string("No matching prompt sections"),
                    message: L10n.string("Try another keyword or switch to Full Text view.")
                )
                .padding(.top, 12)
            } else {
                let rawChunks = PiSessionInspect.chunkLines(prompt.text)
                flatSectionHeading(L10n.string("Effective System Prompt"), topSpacing: snapshot.contextFiles.isEmpty ? 0 : 18)
                ForEach(Array(rawChunks.enumerated()), id: \.offset) { idx, chunk in
                    let slice = FlatCardSlice.position(index: idx, count: rawChunks.count)
                    Text(verbatim: chunk)
                        .font(.system(size: 11.5, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.92))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 16)
                        .padding(.top, idx == 0 ? 12 : 0)
                        .padding(.bottom, idx == rawChunks.count - 1 ? 12 : 2)
                        .flatCardSlice(slice, showTopDivider: false)
                        .id("prompt-unsectioned::\(idx)")
                }
            }
        } else if !controller.isLoadingSessionInspect && !controller.isSessionInspectUnsupported {
            emptyStateCard(
                icon: "text-align-left",
                title: L10n.string("System prompt unavailable"),
                message: controller.connection.isConnected
                    ? L10n.string("Click Refresh to query the active session's assembled system prompt.")
                    : L10n.string("Connect or resume this session to inspect its effective system prompt.")
            )
            .padding(.top, 12)
        }
    }

    private func promptSectionHeaderRow(_ section: PiSessionInspect.PromptSection, isExpanded: Bool) -> some View {
        HStack(spacing: 8) {
            Button {
                if isExpanded {
                    expandedPromptSections.remove(section.name)
                } else {
                    expandedPromptSections.insert(section.name)
                }
            } label: {
                HStack(spacing: 7) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 12)
                    Text(verbatim: promptSectionDisplayName(section.name))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(verbatim: "<\(section.name)>")
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Spacer()

            Text(verbatim: "~\(Format.tokens(section.estimatedTokens)) tok")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(Capsule().fill(AppTheme.elevated))

            DiffCircularIconButton(
                iconName: "copy-01",
                iconSize: 11.5,
                diameter: 24,
                help: "Copy section"
            ) {
                state.copyToPasteboard(section.content)
                state.showToast(L10n.string("Copied section \(section.name)"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private func rawPromptBody(snapshot: SessionInfoSnapshot) -> some View {
        Group {
            if let prompt = snapshot.inspect?.prompt, !prompt.text.isEmpty {
                CodeViewer(
                    text: prompt.text,
                    language: SyntaxLanguage(family: .markdown, label: "Markdown"),
                    wrapsText: true,
                    state: state
                )
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
                )
                .padding(.horizontal, 14)
                .padding(.bottom, 14)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(spacing: 12) {
                        promptStatusBanners(snapshot: snapshot)
                        emptyStateCard(
                            icon: "text-align-left",
                            title: L10n.string("System prompt unavailable"),
                            message: L10n.string("Connect or refresh to inspect the full system prompt.")
                        )
                    }
                    .padding(14)
                }
            }
        }
    }

    @ViewBuilder
    private func promptStatusBanners(snapshot: SessionInfoSnapshot) -> some View {
        if controller.isLoadingSessionInspect && snapshot.inspect == nil {
            SettingsGlassBar {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Loading system prompt and runtime inventory…")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 12)
        } else if controller.isSessionInspectUnsupported {
            bannerNotice(
                icon: "information-circle",
                tint: .orange,
                title: L10n.string("Connected Pi runtime does not support prompt inspection"),
                message: L10n.string("Upgrade or rebuild pi-rs with `get_session_inspect` to view the full system prompt and tool catalog. Live stats, used skills, and tool calls remain available.")
            )
            .padding(.bottom, 12)
        } else if let error = controller.sessionInspectError, !error.isEmpty {
            bannerNotice(
                icon: "alert-01",
                tint: .orange,
                title: L10n.string("Could not load prompt inspection"),
                message: error
            )
            .padding(.bottom, 12)
        }
    }

    // MARK: - 3. Skills Section (True Flat LazyVStack Virtualization)

    @ViewBuilder
    private func skillsContent(snapshot: SessionInfoSnapshot) -> some View {
        let projectPrefix = normalizedProjectPrefix
        let trimmedQuery = skillSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredUsed = trimmedQuery.isEmpty
            ? snapshot.usedSkills
            : snapshot.usedSkills.filter { matchesTrimmedQuery(trimmedQuery, fields: [$0.name, $0.description, $0.path]) }

        flatSectionHeading(L10n.string("Used in This Session (\(filteredUsed.count))"), topSpacing: 0)
        if filteredUsed.isEmpty {
            flatEmptyCardRow(
                snapshot.usedSkills.isEmpty
                    ? L10n.string("No skills have been triggered in this session yet.")
                    : L10n.string("No used skills match your search.")
            )
        } else {
            let count = filteredUsed.count
            ForEach(Array(filteredUsed.enumerated()), id: \.element.id) { idx, skill in
                usedSkillRow(skill, projectPrefix: projectPrefix)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 11)
                    .flatCardSlice(FlatCardSlice.position(index: idx, count: count))
                    .id("used-skill::\(skill.id)")
            }
        }

        let filteredLoaded: [SessionLoadedSkill] = {
            if skillFilter == .all && trimmedQuery.isEmpty {
                return snapshot.loadedSkills
            }
            return snapshot.loadedSkills.filter { skill in
                if skillFilter == .unused && skill.isUsed { return false }
                if trimmedQuery.isEmpty { return true }
                return matchesTrimmedQuery(trimmedQuery, fields: [skill.name, skill.description, skill.path, skill.scope])
            }
        }()

        flatSectionHeading(L10n.string("Loaded & Available Skills (\(filteredLoaded.count))"), topSpacing: 18)
        if filteredLoaded.isEmpty {
            flatEmptyCardRow(
                snapshot.loadedSkills.isEmpty
                    ? L10n.string("No skills loaded for this session.")
                    : L10n.string("No available skills match the current filter.")
            )
        } else {
            let count = filteredLoaded.count
            ForEach(Array(filteredLoaded.enumerated()), id: \.element.id) { idx, skill in
                loadedSkillRow(skill, projectPrefix: projectPrefix)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .flatCardSlice(FlatCardSlice.position(index: idx, count: count))
                    .id("loaded-skill::\(skill.id)")
            }
        }
    }

    private func usedSkillRow(_ skill: SessionUsedSkill, projectPrefix: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 7) {
                iconBadge("bulb", tint: ContextBudgetPalette.skills, size: 22, iconSize: 11.5)
                Text(verbatim: skill.name)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                Text(verbatim: "×\(skill.invocationCount)")
                    .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ContextBudgetPalette.skills)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 1.5)
                    .background(Capsule().fill(ContextBudgetPalette.skills.opacity(0.15)))

                if skill.triggers.contains(.slashCommand) {
                    tagPill("/skill:", tint: AppTheme.accent)
                }
                if skill.triggers.contains(.modelRead) {
                    tagPill(L10n.string("Read SKILL.md"), tint: .secondary)
                }

                Spacer()

                if let path = skill.path, !path.isEmpty {
                    DiffCircularIconButton(
                        iconName: "arrow-up-right-01",
                        iconSize: 11.5,
                        diameter: 24,
                        help: "Open SKILL.md"
                    ) {
                        openFileInInspector(path)
                    }
                }
            }

            if let desc = skill.description, !desc.isEmpty {
                Text(verbatim: desc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .padding(.leading, 29)
            }

            if let path = skill.path, !path.isEmpty {
                Text(verbatim: fastDisplayPath(path, prefix: projectPrefix))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .padding(.leading, 29)
            }
        }
    }

    private func loadedSkillRow(_ skill: SessionLoadedSkill, projectPrefix: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Text(verbatim: skill.name)
                    .font(.system(size: 12, weight: .medium, design: .monospaced))
                if skill.isUsed {
                    tagPill(L10n.string("Used ×\(skill.usageCount)"), tint: ContextBudgetPalette.skills)
                }
                if let scope = skill.scope, !scope.isEmpty {
                    tagPill(scope)
                }
                Spacer()
                if let tokens = skill.estimatedTokens, tokens > 0 {
                    Text(verbatim: "~\(Format.tokens(tokens)) tok")
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                if let path = skill.path, !path.isEmpty {
                    DiffCircularIconButton(
                        iconName: "arrow-up-right-01",
                        iconSize: 11.5,
                        diameter: 24,
                        help: "Open SKILL.md"
                    ) {
                        openFileInInspector(path)
                    }
                }
            }

            if let desc = skill.description, !desc.isEmpty {
                Text(verbatim: desc)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let path = skill.path, !path.isEmpty {
                Text(verbatim: fastDisplayPath(path, prefix: projectPrefix))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
    }

    // MARK: - 4. Tools Section (True Flat LazyVStack Virtualization)

    @ViewBuilder
    private func toolsContent(snapshot: SessionInfoSnapshot) -> some View {
        let trimmedQuery = toolSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        let filteredUsage = trimmedQuery.isEmpty
            ? snapshot.toolUsage
            : snapshot.toolUsage.filter { matchesTrimmedQuery(trimmedQuery, fields: [$0.name, $0.namespace]) }

        flatSectionHeading(L10n.string("Used in This Session (\(filteredUsage.count))"), topSpacing: 0)
        if filteredUsage.isEmpty {
            flatEmptyCardRow(
                snapshot.toolUsage.isEmpty
                    ? L10n.string("No tools have been called in this session yet.")
                    : L10n.string("No used tools match your search.")
            )
        } else {
            let usageCount = filteredUsage.count
            ForEach(Array(filteredUsage.enumerated()), id: \.element.id) { idx, row in
                let isExpanded = expandedToolUsage.contains(row.name)
                let visibleCalls = isExpanded ? Array(row.calls.prefix(30)) : []
                let hasMoreRow = isExpanded && row.calls.count > 30
                let isFirstOverall = idx == 0
                let isLastRowGroup = idx == usageCount - 1
                let headerSlice: FlatCardSlice = {
                    if isFirstOverall && isLastRowGroup && visibleCalls.isEmpty { return .single }
                    if isFirstOverall { return .first }
                    if isLastRowGroup && visibleCalls.isEmpty { return .last }
                    return .middle
                }()

                toolUsageHeaderView(row, isExpanded: isExpanded)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .flatCardSlice(headerSlice, showTopDivider: idx > 0)
                    .id("tool-usage::\(row.id)")

                if isExpanded {
                    ForEach(Array(visibleCalls.enumerated()), id: \.element.id) { callIdx, call in
                        let isTailItem = isLastRowGroup && !hasMoreRow && callIdx == visibleCalls.count - 1
                        toolCallDetailRow(rowName: row.name, index: callIdx, call: call)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                            .padding(.bottom, (!hasMoreRow && callIdx == visibleCalls.count - 1) ? 10 : 4)
                            .flatCardSlice(isTailItem ? .last : .middle, showTopDivider: false)
                            .id("tool-call::\(row.id)::\(call.id)")
                    }
                    if hasMoreRow {
                        Text(verbatim: L10n.string("Showing first 30 of \(row.calls.count) calls"))
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.leading, 34)
                            .padding(.trailing, 16)
                            .padding(.top, 4)
                            .padding(.bottom, 10)
                            .flatCardSlice(isLastRowGroup ? .last : .middle, showTopDivider: false)
                            .id("tool-call-more::\(row.id)")
                    }
                }
            }
        }

        let filteredCatalog: [SessionToolCatalogItem] = {
            if toolInventoryFilter == .all && trimmedQuery.isEmpty {
                return snapshot.toolCatalog
            }
            return snapshot.toolCatalog.filter { entry in
                switch toolInventoryFilter {
                case .all: break
                case .active:
                    guard entry.status == .active else { return false }
                case .mcp:
                    guard entry.origin == .mcp else { return false }
                case .hidden:
                    guard entry.status == .hidden || entry.status == .undeclaredMcp || entry.status == .inactive else { return false }
                }
                if trimmedQuery.isEmpty { return true }
                return matchesTrimmedQuery(trimmedQuery, fields: [entry.name, entry.description, entry.namespace])
            }
        }()

        flatSectionHeading(L10n.string("Tool Inventory (\(filteredCatalog.count))"), topSpacing: 18)
        if filteredCatalog.isEmpty {
            flatEmptyCardRow(
                snapshot.toolCatalog.isEmpty
                    ? L10n.string("No tool inventory reported yet.")
                    : L10n.string("No tools match the current filter.")
            )
        } else {
            let count = filteredCatalog.count
            ForEach(Array(filteredCatalog.enumerated()), id: \.element.id) { idx, entry in
                toolCatalogRowView(entry)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .flatCardSlice(FlatCardSlice.position(index: idx, count: count))
                    .id("tool-cat::\(entry.id)")
            }
        }
    }

    private func toolUsageHeaderView(_ row: SessionToolUsageRow, isExpanded: Bool) -> some View {
        Button {
            if isExpanded {
                expandedToolUsage.remove(row.name)
            } else {
                expandedToolUsage.insert(row.name)
            }
        } label: {
            HStack(spacing: 7) {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .frame(width: 12)

                Text(verbatim: row.name)
                    .font(.system(size: 12.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)

                if row.origin == .mcp {
                    tagPill(row.namespace.map { "MCP:\($0)" } ?? "MCP", tint: ContextBudgetPalette.mcpTools)
                }
                if row.nestedCallCount > 0 && row.directCallCount == 0 {
                    tagPill(L10n.string("Nested"))
                }

                Spacer()

                if row.failureCount > 0 {
                    Text(verbatim: L10n.string("\(row.failureCount) failed"))
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.red)
                }
                if row.totalDurationSeconds > 0 {
                    Text(verbatim: Format.duration(row.totalDurationSeconds))
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Text(verbatim: "×\(row.totalCallCount)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(Capsule().fill(AppTheme.elevated))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func toolCallDetailRow(rowName: String, index: Int, call: SessionToolCallRef) -> some View {
        HStack(spacing: 7) {
            Circle()
                .fill(call.isFailure ? Color.red : (call.isRunning ? AppTheme.accent : Color.green.opacity(0.85)))
                .frame(width: 6, height: 6)
            Text(verbatim: "#\(index + 1)")
                .font(.system(size: 10.5, design: .monospaced))
                .foregroundStyle(.tertiary)
            Text(verbatim: call.summary ?? (call.nestedCallID != nil ? L10n.string("Nested call") : rowName))
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer()
            if let dur = call.durationSeconds {
                Text(verbatim: Format.duration(dur))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            if let date = call.timestamp {
                Text(verbatim: Format.clockTime(date))
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.tertiary)
            }
            if let path = call.filePath, !path.isEmpty {
                DiffCircularIconButton(
                    iconName: "file-01",
                    iconSize: 11,
                    diameter: 22,
                    help: "Open referenced file"
                ) {
                    openFileInInspector(path)
                }
            }
            if call.hasDiffCandidate {
                DiffCircularIconButton(
                    iconName: "edit-02",
                    iconSize: 11,
                    diameter: 22,
                    activeColor: AppTheme.accent,
                    help: "Open tool diff"
                ) {
                    state.openToolDiff(itemId: call.itemID, nestedCallId: call.nestedCallID)
                }
            }
        }
        .padding(.leading, 18)
    }

    private func toolCatalogRowView(_ entry: SessionToolCatalogItem) -> some View {
        let isExpanded = expandedToolCatalog.contains(entry.id)
        return VStack(alignment: .leading, spacing: 4) {
            Button {
                guard !entry.description.isEmpty else { return }
                if isExpanded {
                    expandedToolCatalog.remove(entry.id)
                } else {
                    expandedToolCatalog.insert(entry.id)
                }
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(toolStatusColor(entry.status))
                        .frame(width: 6.5, height: 6.5)
                    Text(verbatim: entry.name)
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary)
                    if entry.origin == .mcp {
                        tagPill(entry.namespace.map { "MCP:\($0)" } ?? "MCP", tint: ContextBudgetPalette.mcpTools)
                    }
                    if entry.status != .active {
                        tagPill(toolStatusLabel(entry.status))
                    }
                    if entry.usedCallCount > 0 {
                        tagPill("×\(entry.usedCallCount)", tint: AppTheme.accent)
                    }
                    Spacer()
                    if let tokens = entry.schemaEstimatedTokens, tokens > 0 {
                        Text(verbatim: "~\(Format.tokens(tokens)) tok")
                            .font(.system(size: 10.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if !entry.description.isEmpty {
                Text(verbatim: entry.description)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 2)
                    .padding(.leading, 14)
            }
        }
    }

    // MARK: - 5. Runtime Section (True Flat LazyVStack Virtualization)

    @ViewBuilder
    private func runtimeContent(snapshot: SessionInfoSnapshot) -> some View {
        let projectPrefix = normalizedProjectPrefix

        if snapshot.totalDiagnosticsCount > 0 {
            flatSectionHeading(L10n.string("Diagnostics & Warnings (\(snapshot.totalDiagnosticsCount))"), topSpacing: 0)
            let total = snapshot.totalDiagnosticsCount
            let invCount = snapshot.inventoryDiagnostics.count
            let plugCount = snapshot.pluginDiagnostics.count

            ForEach(Array(snapshot.inventoryDiagnostics.enumerated()), id: \.element.id) { idx, diag in
                diagnosticRow(
                    badge: diag.category.isEmpty ? "inventory" : diag.category,
                    tint: .orange,
                    message: diag.message,
                    detail: [diag.winner.map { "winner: \($0)" }, diag.loser.map { "loser: \($0)" }]
                        .compactMap { $0 }
                        .joined(separator: " · ")
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .flatCardSlice(FlatCardSlice.position(index: idx, count: total))
                .id("diag-inv::\(diag.id)")
            }
            ForEach(Array(snapshot.pluginDiagnostics.enumerated()), id: \.element.id) { idx, diag in
                diagnosticRow(
                    badge: "\(diag.pluginId):\(diag.hook)",
                    tint: .red,
                    message: diag.message,
                    detail: diag.sourcePath
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .flatCardSlice(FlatCardSlice.position(index: invCount + idx, count: total))
                .id("diag-plug::\(diag.id)")
            }
            ForEach(Array(snapshot.resourceDiagnostics.enumerated()), id: \.element.id) { idx, diag in
                diagnosticRow(
                    badge: diag.kind,
                    tint: .orange,
                    message: diag.message,
                    detail: diag.path ?? diag.source
                )
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .flatCardSlice(FlatCardSlice.position(index: invCount + plugCount + idx, count: total))
                .id("diag-res::\(diag.id)")
            }
        } else {
            flatSectionHeading(L10n.string("Diagnostics"), topSpacing: 0)
            HStack(spacing: 8) {
                iconBadge("checkmark-circle-01", tint: .green, size: 24, iconSize: 13)
                Text("No plugin or resource warnings for this session.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .flatCardSlice(.single)
        }

        if !snapshot.promptTemplates.isEmpty {
            flatSectionHeading(L10n.string("Prompt Templates (\(snapshot.promptTemplates.count))"), topSpacing: 18)
            let count = snapshot.promptTemplates.count
            ForEach(Array(snapshot.promptTemplates.enumerated()), id: \.element.id) { idx, tpl in
                HStack(spacing: 8) {
                    Text(verbatim: "/\(tpl.name)")
                        .font(.system(size: 12, weight: .medium, design: .monospaced))
                    if !tpl.scope.isEmpty {
                        tagPill(tpl.scope)
                    }
                    Spacer()
                    if !tpl.path.isEmpty {
                        DiffCircularIconButton(
                            iconName: "arrow-up-right-01",
                            iconSize: 11.5,
                            diameter: 24,
                            help: "Open template file"
                        ) {
                            openFileInInspector(tpl.path)
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .flatCardSlice(FlatCardSlice.position(index: idx, count: count))
                .id("tpl::\(tpl.id)")
            }
        }

        let plugins = snapshot.pluginOrder.isEmpty ? snapshot.nativePlugins : snapshot.pluginOrder
        flatSectionHeading(L10n.string("Plugins & Extensions (\(plugins.count + snapshot.jsExtensions.count))"), topSpacing: 18)

        if plugins.isEmpty && snapshot.jsExtensions.isEmpty {
            flatEmptyCardRow(L10n.string("No plugins or extensions reported."))
        } else {
            let hasJs = !snapshot.jsExtensions.isEmpty
            if !plugins.isEmpty {
                Text("Active Plugins (Execution Order)")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                    .flatCardSlice(.first, showTopDivider: false)

                ForEach(Array(plugins.enumerated()), id: \.offset) { idx, plugin in
                    let isTail = !hasJs && idx == plugins.count - 1
                    HStack(spacing: 10) {
                        Text(verbatim: "\(idx + 1)")
                            .font(.system(size: 11, design: .monospaced))
                            .foregroundStyle(.tertiary)
                            .frame(width: 22, alignment: .trailing)
                        Text(verbatim: plugin)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(.primary)
                        Spacer()
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .flatCardSlice(isTail ? .last : .middle, showTopDivider: idx > 0)
                    .id("plugin::\(idx)::\(plugin)")
                }
            }

            if hasJs {
                Text("JS Extensions")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.top, 12)
                    .padding(.bottom, 4)
                    .flatCardSlice(plugins.isEmpty ? .first : .middle, showTopDivider: !plugins.isEmpty)

                ForEach(Array(snapshot.jsExtensions.enumerated()), id: \.offset) { idx, ext in
                    let isTail = idx == snapshot.jsExtensions.count - 1
                    HStack(spacing: 8) {
                        Text(verbatim: fastDisplayPath(ext, prefix: projectPrefix))
                            .font(.system(size: 11.5, design: .monospaced))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        if ext.hasPrefix("/") {
                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 24,
                                help: "Open file"
                            ) {
                                openFileInInspector(ext)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 9)
                    .flatCardSlice(isTail ? .last : .middle, showTopDivider: idx > 0)
                    .id("jsext::\(idx)::\(ext)")
                }
            }
        }
    }

    // MARK: - macOS 27 Concentric Card Primitives

    private func flatSectionHeading(_ title: String, topSpacing: CGFloat) -> some View {
        Text(verbatim: title)
            .font(.system(size: 13.5, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 4)
            .padding(.top, topSpacing)
            .padding(.bottom, 8)
    }

    private func flatEmptyCardRow(_ message: String) -> some View {
        Text(verbatim: message)
            .font(.system(size: 12))
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16)
            .padding(.vertical, 14)
            .flatCardSlice(.single)
    }

    private func bentoMetricCard(
        title: String,
        value: String,
        subtitle: String,
        icon: String,
        tint: Color,
        subtitleTint: Color = .secondary
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 7) {
                iconBadge(icon, tint: tint, size: 24, iconSize: 12)
                Text(verbatim: title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            Text(verbatim: value)
                .font(.system(size: 19, weight: .semibold, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.75)
            Text(verbatim: subtitle)
                .font(.system(size: 11))
                .foregroundStyle(subtitleTint)
                .lineLimit(1)
                .truncationMode(.tail)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(13)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(AppTheme.settingsCard)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
        )
    }

    private func titledCardSection<Content: View>(
        title: String,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(.primary)
                .padding(.horizontal, 4)

            content()
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(AppTheme.settingsCard)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
                )
        }
    }

    private func iconBadge(_ name: String, tint: Color, size: CGFloat, iconSize: CGFloat) -> some View {
        HugeIcon(name: name, size: iconSize)
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(
                Circle()
                    .fill(tint.opacity(0.14))
            )
    }

    private func infoKeyValueRow(label: String, value: String, monospaced: Bool = false) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(verbatim: label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(minWidth: 92, alignment: .leading)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(monospaced ? .system(size: 12, design: .monospaced) : .system(size: 12))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.trailing)
        }
    }

    private func infoCopyableRow(label: String, value: String) -> some View {
        HStack(spacing: 8) {
            Text(verbatim: label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(minWidth: 92, alignment: .leading)
            Spacer(minLength: 8)
            Text(verbatim: value)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
            DiffCircularIconButton(
                iconName: "copy-01",
                iconSize: 11,
                diameter: 22,
                help: "Copy"
            ) {
                state.copyToPasteboard(value)
                state.showToast(L10n.string("Copied to clipboard"))
            }
        }
    }

    private func infoPathRow(label: String, path: String, canOpenFile: Bool) -> some View {
        HStack(spacing: 6) {
            Text(verbatim: label)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .frame(minWidth: 92, alignment: .leading)
            Spacer(minLength: 8)
            Text(verbatim: path.abbreviatingHomeDirectory)
                .font(.system(size: 11.5, design: .monospaced))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(path)
            DiffCircularIconButton(
                iconName: "copy-01",
                iconSize: 11,
                diameter: 22,
                help: "Copy path"
            ) {
                state.copyToPasteboard(path)
                state.showToast(L10n.string("Copied path"))
            }
            if !controller.isRemoteSession {
                DiffCircularIconButton(
                    iconName: "folder-02",
                    iconSize: 11,
                    diameter: 22,
                    help: "Reveal in Finder"
                ) {
                    WorkspaceLauncher.reveal(path)
                }
            }
            if canOpenFile {
                DiffCircularIconButton(
                    iconName: "arrow-up-right-01",
                    iconSize: 11,
                    diameter: 22,
                    help: "Open file"
                ) {
                    openFileInInspector(path)
                }
            }
        }
    }

    private func tagPill(_ text: String, tint: Color = .secondary) -> some View {
        Text(verbatim: text)
            .font(.system(size: 10.5, weight: .medium))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                Capsule()
                    .fill(tint == .secondary ? AppTheme.elevated : tint.opacity(0.14))
            )
    }

    private func compactPill(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 5) {
            HugeIcon(name: icon, size: 11.5)
                .foregroundStyle(tint)
            Text(verbatim: text)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(Capsule().fill(tint == .secondary ? AppTheme.elevated : tint.opacity(0.14)))
    }

    private func bannerNotice(icon: String, tint: Color, title: String, message: String) -> some View {
        SettingsGlassBar(tint: tint.opacity(0.10), cornerRadius: 16) {
            HStack(alignment: .top, spacing: 10) {
                iconBadge(icon, tint: tint, size: 26, iconSize: 13)
                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: title)
                        .font(.system(size: 12.5, weight: .semibold))
                        .foregroundStyle(.primary)
                    Text(verbatim: message)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func emptyStateCard(icon: String, title: String, message: String) -> some View {
        VStack(spacing: 8) {
            iconBadge(icon, tint: .secondary, size: 36, iconSize: 17)
            Text(verbatim: title)
                .font(.system(size: 13, weight: .semibold))
            Text(verbatim: message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .flatCardSlice(.single)
    }

    private func diagnosticRow(badge: String, tint: Color, message: String, detail: String?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                tagPill(badge, tint: tint)
                Spacer()
            }
            Text(verbatim: message)
                .font(.system(size: 12))
                .foregroundStyle(.primary)
            if let detail, !detail.isEmpty {
                Text(verbatim: detail)
                    .font(.system(size: 11, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }
        }
    }

    // MARK: - Formatting & Navigation Helpers

    private var normalizedProjectPrefix: String {
        guard !controller.projectPath.isEmpty else { return "" }
        return controller.projectPath.hasSuffix("/") ? controller.projectPath : (controller.projectPath + "/")
    }

    private func openFileInInspector(_ rawPath: String) {
        let resolved = InspectorPathHelper.absolutePath(for: rawPath, projectPath: controller.projectPath)
        state.openInInspector(path: resolved, line: nil)
    }

    private func fastDisplayPath(_ rawPath: String, prefix: String) -> String {
        if !prefix.isEmpty, rawPath.hasPrefix(prefix) {
            return String(rawPath.dropFirst(prefix.count))
        }
        return rawPath.abbreviatingHomeDirectory
    }

    private func matchesTrimmedQuery(_ trimmed: String, fields: [String?]) -> Bool {
        fields.contains { value in
            guard let value, !value.isEmpty else { return false }
            return value.localizedCaseInsensitiveContains(trimmed)
        }
    }

    private func filteredPromptSections(from prompt: PiSessionInspect.Prompt) -> [PiSessionInspect.PromptSection] {
        let trimmed = promptSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return prompt.sections }
        return prompt.sections.filter { section in
            matchesTrimmedQuery(trimmed, fields: [section.name, promptSectionDisplayName(section.name), section.content])
        }
    }

    private func promptSectionDisplayName(_ raw: String) -> String {
        switch raw {
        case "preamble": return L10n.string("Preamble")
        case "tools": return L10n.string("Tool Guidelines")
        case "rules": return L10n.string("Rules")
        case "docs": return L10n.string("Documentation")
        case "addendum": return L10n.string("Appended Instructions")
        case "project_context": return L10n.string("Project Context")
        case "skills": return L10n.string("Available Skills")
        case "cwd": return L10n.string("Working Directory")
        default:
            return raw.replacingOccurrences(of: "_", with: " ").capitalized
        }
    }

    private func usageSubtitle(snapshot: SessionInfoSnapshot) -> String {
        var parts: [String] = []
        if snapshot.tokens.totalTokens > 0 {
            parts.append("\(Format.tokens(snapshot.tokens.totalTokens)) tok")
        }
        if let hit = snapshot.cacheHitPercent {
            parts.append(L10n.string("\(hit)% cache"))
        }
        return parts.isEmpty ? L10n.string("No usage yet") : parts.joined(separator: " · ")
    }

    private func permissionRulesSummary(_ rules: PiPermissionRuleSet?) -> String {
        guard let rules else { return "" }
        let total = rules.allow.count + rules.ask.count + rules.deny.count
        guard total > 0 else { return "" }
        return L10n.string("\(rules.allow.count) allow · \(rules.ask.count) ask · \(rules.deny.count) deny")
    }

    private func subagentStatusColor(_ subagent: SubagentSessionSummary) -> Color {
        if subagent.isLive { return AppTheme.accent }
        if subagent.state.isFailure { return .red }
        return .green
    }

    private func toolStatusColor(_ status: SessionToolInventoryStatus) -> Color {
        switch status {
        case .active: return .green
        case .hidden: return .orange
        case .undeclaredMcp: return ContextBudgetPalette.mcpTools
        case .inactive: return .secondary.opacity(0.5)
        }
    }

    private func toolStatusLabel(_ status: SessionToolInventoryStatus) -> String {
        switch status {
        case .active: return L10n.string("Active")
        case .hidden: return L10n.string("Hidden")
        case .undeclaredMcp: return L10n.string("Deferred MCP")
        case .inactive: return L10n.string("Inactive")
        }
    }

    private func markdownSummary(for snapshot: SessionInfoSnapshot) -> String {
        var lines: [String] = []
        lines.append("# Session Info")
        if let name = snapshot.sessionName, !name.isEmpty { lines.append("- Name: \(name)") }
        if let id = snapshot.sessionId { lines.append("- Session ID: `\(id)`") }
        if let model = snapshot.modelName { lines.append("- Model: `\(model)`") }
        if let thinking = snapshot.thinkingLevel { lines.append("- Thinking: `\(thinking)`") }
        lines.append("- Working Dir: `\(snapshot.cwd)`")
        lines.append("- Messages: \(snapshot.userMessageCount) user, \(snapshot.assistantMessageCount) assistant")
        lines.append("- Tool Calls: \(snapshot.totalToolCallCount) (\(snapshot.failedToolCallCount) failed)")
        lines.append("- Tokens: \(snapshot.tokens.totalTokens) (cost: \(Format.cost(snapshot.cost)))")
        if let prompt = snapshot.inspect?.prompt {
            lines.append("- System Prompt: ~\(prompt.estimatedTokens) tokens (\(prompt.sections.count) sections)")
        }
        if !snapshot.usedSkills.isEmpty {
            lines.append("\n## Used Skills")
            for skill in snapshot.usedSkills {
                lines.append("- `\(skill.name)` ×\(skill.invocationCount)")
            }
        }
        if !snapshot.toolUsage.isEmpty {
            lines.append("\n## Tools Used")
            for tool in snapshot.toolUsage {
                lines.append("- `\(tool.name)` ×\(tool.totalCallCount)" + (tool.failureCount > 0 ? " (\(tool.failureCount) failed)" : ""))
            }
        }
        if !snapshot.contextFiles.isEmpty {
            lines.append("\n## Context Files")
            for file in snapshot.contextFiles {
                lines.append("- `\(file.path.isEmpty ? file.name : file.path)`")
            }
        }
        return lines.joined(separator: "\n")
    }
}

// MARK: - True Flat LazyVStack Card Slices (Zero Nested LazyVStack / Zero Offscreen Clip)

private enum FlatCardSlice {
    case single
    case first
    case middle
    case last

    static func position(index: Int, count: Int) -> FlatCardSlice {
        if count <= 1 { return .single }
        if index == 0 { return .first }
        if index >= count - 1 { return .last }
        return .middle
    }
}

private struct FlatCardSliceBorderShape: Shape {
    var slice: FlatCardSlice
    var cornerRadius: CGFloat = 16

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let inset: CGFloat = 0.5
        let minX = rect.minX + inset
        let maxX = rect.maxX - inset
        let minY = rect.minY + inset
        let maxY = rect.maxY - inset
        let r = min(cornerRadius, max(0, (maxX - minX) / 2), max(0, (maxY - minY) / 2))

        switch slice {
        case .single:
            path.addRoundedRect(in: CGRect(x: minX, y: minY, width: max(0, maxX - minX), height: max(0, maxY - minY)), cornerSize: CGSize(width: r, height: r))
        case .first:
            path.move(to: CGPoint(x: minX, y: rect.maxY))
            path.addArc(tangent1End: CGPoint(x: minX, y: minY), tangent2End: CGPoint(x: maxX, y: minY), radius: r)
            path.addArc(tangent1End: CGPoint(x: maxX, y: minY), tangent2End: CGPoint(x: maxX, y: rect.maxY), radius: r)
            path.addLine(to: CGPoint(x: maxX, y: rect.maxY))
        case .middle:
            path.move(to: CGPoint(x: minX, y: rect.minY))
            path.addLine(to: CGPoint(x: minX, y: rect.maxY))
            path.move(to: CGPoint(x: maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: maxX, y: rect.maxY))
        case .last:
            path.move(to: CGPoint(x: minX, y: rect.minY))
            path.addArc(tangent1End: CGPoint(x: minX, y: maxY), tangent2End: CGPoint(x: maxX, y: maxY), radius: r)
            path.addArc(tangent1End: CGPoint(x: maxX, y: maxY), tangent2End: CGPoint(x: maxX, y: rect.minY), radius: r)
            path.addLine(to: CGPoint(x: maxX, y: rect.minY))
        }
        return path
    }
}

private extension View {
    func flatCardSlice(
        _ slice: FlatCardSlice,
        showTopDivider: Bool = true,
        tintOverlay: Color? = nil
    ) -> some View {
        let topR: CGFloat = (slice == .single || slice == .first) ? 16 : 0
        let bottomR: CGFloat = (slice == .single || slice == .last) ? 16 : 0
        let fillShape = UnevenRoundedRectangle(
            topLeadingRadius: topR,
            bottomLeadingRadius: bottomR,
            bottomTrailingRadius: bottomR,
            topTrailingRadius: topR,
            style: .circular
        )
        return self
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                ZStack {
                    fillShape.fill(AppTheme.settingsCard)
                    if let tintOverlay {
                        fillShape.fill(tintOverlay)
                    }
                }
            }
            .overlay(alignment: .top) {
                if showTopDivider && (slice == .middle || slice == .last) {
                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.65))
                        .frame(height: 1)
                        .padding(.horizontal, 16)
                }
            }
            .overlay {
                FlatCardSliceBorderShape(slice: slice, cornerRadius: 16)
                    .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
                    .allowsHitTesting(false)
            }
    }
}

// MARK: - Isolated Context Budget Card (macOS 27 Concentric 16pt Card)

private struct SessionInfoContextBudgetCard: View {
    var budget: ContextBudgetSnapshot
    var categoryItems: [PiContextCategory: [PiContextUsageItem]]

    @State private var hoveredKind: ContextBudgetSegmentKind?
    @State private var showItemsDetail = false

    private static let orderedCategories: [PiContextCategory] = [
        .systemPrompt, .systemTools, .mcpTools, .skills, .memoryFiles, .messages
    ]

    var body: some View {
        let usedText = ContextBudgetSnapshot.formatCompactTokens(budget.usedTokens)
        let windowText = ContextBudgetSnapshot.formatCompactTokens(budget.contextWindow)
        let pctText = ContextBudgetSnapshot.formatPercent(budget.percent)

        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: L10n.string("Context Window"))
                    .font(.system(size: 13.5, weight: .semibold))
                    .foregroundStyle(.primary)
                Spacer(minLength: 8)
                Text(verbatim: L10n.string("\(usedText) of \(windowText)"))
                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                Text(verbatim: pctText)
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(ContextBudgetPalette.headlineTint(for: budget))
                    .padding(.horizontal, 7.5)
                    .padding(.vertical, 2)
                    .background(
                        Capsule()
                            .fill(ContextBudgetPalette.headlineTint(for: budget).opacity(0.14))
                    )
            }
            .padding(.horizontal, 4)

            VStack(alignment: .leading, spacing: 0) {
                VStack(alignment: .leading, spacing: 11) {
                    ContextBudgetSegmentedBar(
                        snapshot: budget,
                        hoveredKind: hoveredKind,
                        barHeight: 12,
                        onHoverKind: { hoveredKind = $0 }
                    )

                    ContextBudgetBreakdownList(
                        segments: budget.segments,
                        hoveredKind: $hoveredKind,
                        showItemCounts: true
                    )
                }
                .padding(16)

                if !categoryItems.isEmpty {
                    SettingsRowDivider()
                    VStack(alignment: .leading, spacing: 0) {
                        Button {
                            showItemsDetail.toggle()
                        } label: {
                            HStack(spacing: 6) {
                                Image(systemName: showItemsDetail ? "chevron.down" : "chevron.right")
                                    .font(.system(size: 10, weight: .semibold))
                                    .foregroundStyle(.secondary)
                                    .frame(width: 12)
                                Text("Per-item token breakdown")
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Spacer()
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 11)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)

                        if showItemsDetail {
                            VStack(alignment: .leading, spacing: 10) {
                                ForEach(Self.orderedCategories, id: \.self) { category in
                                    if let items = categoryItems[category], !items.isEmpty {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(categoryTitle(category))
                                                .font(.system(size: 11, weight: .semibold))
                                                .foregroundStyle(.secondary)
                                            ForEach(Array(items.sorted(by: { $0.tokens > $1.tokens }).enumerated()), id: \.offset) { _, item in
                                                HStack(spacing: 8) {
                                                    Text(verbatim: item.name)
                                                        .font(.system(size: 11.5, design: .monospaced))
                                                        .foregroundStyle(.primary)
                                                        .lineLimit(1)
                                                        .truncationMode(.middle)
                                                    Spacer(minLength: 8)
                                                    Text(verbatim: ContextBudgetSnapshot.formatCompactTokens(item.tokens))
                                                        .font(.system(size: 11, design: .monospaced))
                                                        .foregroundStyle(.secondary)
                                                }
                                                .padding(.vertical, 1.5)
                                            }
                                        }
                                    }
                                }
                            }
                            .padding(12)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(AppTheme.codeBlockBackground.opacity(0.5))
                            )
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                        }
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(AppTheme.settingsCard)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
            )
        }
    }

    private func categoryTitle(_ category: PiContextCategory) -> String {
        switch category {
        case .systemPrompt: return L10n.string("System prompt")
        case .systemTools: return L10n.string("Tools")
        case .mcpTools: return L10n.string("MCP tools")
        case .skills: return L10n.string("Skills")
        case .memoryFiles: return L10n.string("Memory files")
        case .messages: return L10n.string("Messages")
        }
    }
}

// MARK: - Single-Pass macOS 27 Navigation Switcher (Zero ViewThatFits, Thumb-Only Animation)

private struct SessionInfoNavBadges: Equatable {
    var prompt: String?
    var skills: String?
    var tools: String?
    var runtime: String?
    var hasRuntimeWarning: Bool

    func value(for section: SessionInfoTabView.Section) -> String? {
        switch section {
        case .overview: return nil
        case .prompt: return prompt
        case .skills: return skills
        case .tools: return tools
        case .runtime: return runtime
        }
    }
}

/// High-frequency 120Hz navigation control:
/// - Single `HStack` (NO `ViewThatFits`, NO duplicate `matchedGeometryEffect` IDs).
/// - Per-pill isolated hover state (`SessionInfoNavPill`) so pointer movement
///   only redraws the single hovered button.
/// - Thumb-only `.animation(...)` scoped strictly to the capsule track while
///   updating `$selection` without `withAnimation`, preventing spring animation
///   transactions from leaking into the glass header or content list below.
private struct SessionInfoNavSwitcher: View {
    private enum DisplayTier: Equatable {
        case wide
        case standard
        case compact
    }

    @Binding var selection: SessionInfoTabView.Section
    var badges: SessionInfoNavBadges
    var usesSolidFallback: Bool

    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var segmentNamespace
    @State private var tier: DisplayTier = .standard

    var body: some View {
        let showIcons = tier == .wide
        let showBadges = tier != .compact
        let hPad: CGFloat = tier == .wide ? 8.5 : (tier == .standard ? 7.5 : 6.5)

        HStack(spacing: 2) {
            ForEach(SessionInfoTabView.Section.allCases) { section in
                SessionInfoNavPill(
                    section: section,
                    isSelected: selection == section,
                    badge: showBadges ? badges.value(for: section) : nil,
                    isWarningBadge: section == .runtime && badges.hasRuntimeWarning,
                    showIcon: showIcons,
                    horizontalPadding: hPad,
                    usesSolidFallback: usesSolidFallback,
                    namespace: segmentNamespace
                ) {
                    guard selection != section else { return }
                    selection = section
                }
            }
        }
        .animation(.spring(response: 0.2, dampingFraction: 0.88), value: selection)
        .padding(2.5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.055))
        )
        .overlay(
            Capsule()
                .strokeBorder(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
        )
        .fixedSize(horizontal: true, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: DisplayTier.self) { proxy in
            let w = proxy.size.width
            if w >= 445 { return .wide }
            if w >= 355 { return .standard }
            return .compact
        } action: { newTier in
            if tier != newTier {
                tier = newTier
            }
        }
    }
}

private struct SessionInfoNavPill: View {
    var section: SessionInfoTabView.Section
    var isSelected: Bool
    var badge: String?
    var isWarningBadge: Bool
    var showIcon: Bool
    var horizontalPadding: CGFloat
    var usesSolidFallback: Bool
    var namespace: Namespace.ID
    var action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if showIcon {
                    HugeIcon(name: section.icon, size: 11)
                        .foregroundStyle(isSelected ? Color.primary : (isHovered ? Color.primary.opacity(0.85) : Color.secondary))
                }
                Text(verbatim: section.title)
                    .font(.system(size: 11.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(isSelected ? Color.primary : (isHovered ? Color.primary.opacity(0.88) : Color.secondary))
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if let badge {
                    Text(verbatim: badge)
                        .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isWarningBadge ? Color.orange : (isSelected ? Color.primary : Color.secondary))
                        .padding(.horizontal, 4.5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(
                                    isWarningBadge
                                        ? Color.orange.opacity(0.18)
                                        : Color.primary.opacity(colorScheme == .dark ? 0.12 : 0.08)
                                )
                        )
                } else if isWarningBadge {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.horizontal, horizontalPadding)
            .padding(.vertical, 4)
            .background {
                if isSelected {
                    DiffSlidingCapsuleThumb(
                        usesSolidFallback: usesSolidFallback,
                        isLiquidGlass: false
                    )
                    .matchedGeometryEffect(id: "sessionInfoNavSegment", in: namespace)
                } else if isHovered {
                    Capsule()
                        .fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.05))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
    }
}

// MARK: - macOS 27 Compact Capsule Action Button

private struct SessionInfoCapsuleActionButton: View {
    var title: String
    var hugeIcon: String? = nil
    var trailingSystemImage: String? = nil
    var embeddedInGlass: Bool = false
    var action: () -> Void

    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4.5) {
                if let hugeIcon {
                    HugeIcon(name: hugeIcon, size: 11)
                }
                Text(verbatim: title)
                    .font(.system(size: 11, weight: .medium))
                if let trailingSystemImage {
                    Image(systemName: trailingSystemImage)
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(isHovered ? Color.primary : Color.secondary)
            .padding(.horizontal, 9.5)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(fillColor)
            )
            .overlay(
                Capsule()
                    .strokeBorder(
                        AppTheme.cardStroke.opacity(isHovered ? 0.9 : 0.65),
                        lineWidth: 0.75
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }

    private var fillColor: Color {
        if embeddedInGlass {
            return Color.primary.opacity(
                isHovered
                    ? (colorScheme == .dark ? 0.14 : 0.085)
                    : (colorScheme == .dark ? 0.08 : 0.045)
            )
        }
        return isHovered ? AppTheme.sidebarRowHighlight : AppTheme.elevated
    }
}

// MARK: - Wrapping Flow Layout for Compact Chips (capped at ≤10 overview highlights)

private struct FlowChipWrap: Layout {
    var spacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxRowWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > maxWidth {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
            maxRowWidth = max(maxRowWidth, x - spacing)
        }
        return CGSize(width: maxWidth.isFinite ? maxWidth : maxRowWidth, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX
        var y = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            subview.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
