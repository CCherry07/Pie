//
//  ProjectsSettingsView.swift
//  PiCode
//
//  Settings → Projects ("项目"):
//  Per-project and per-workspace analytics for:
//   - Sessions (count, messages, `.jsonl` disk footprint, worktree/multi-root split, rankings)
//   - Initialization Context Footprint (AGENTS.md / CLAUDE.md, SYSTEM.md / APPEND_SYSTEM.md,
//     workspaces.json instructions, custom Pie prompt, model-visible Skills XML catalog,
//     plus live session ContextBudget comparison when running)
//   - Skills inventory (active prompt tokens, model-visible vs manual-only, workspace vs project
//     vs global, shadowed / untrusted diagnostics)
//   - Per-repository comparison & one-click drill-down inside multi-repo workspaces or
//     non-Git parent folders with shallow-discovered child repositories.
//
//  Scroll performance architecture:
//   - Outer `SettingsPage(lazy: true)` + inner `SettingsLazySection` (`LazyVStack`) so off-screen
//     rows are never materialized eagerly.
//   - Every interactive row is an isolated subview with local hover state so pointer movement
//     during scrolling never invalidates the parent view or sibling rows.
//   - In-row controls use flat non-glass `.settingsRowIcon` / `.settingsRowPill` styles instead
//     of live Liquid Glass surfaces, eliminating Metal backdrop-blur overhead during scrolling.
//   - Filtered skills are cached on `(report, skillFilter, skillQuery)` and byte/token strings
//     use zero-allocation Swift formatting.
//

import AppKit
import SwiftUI

struct ProjectsSettingsView: View {
    private enum SessionSortMode: String, CaseIterable, Identifiable {
        case recent
        case largest

        var id: String { rawValue }
        var label: String {
            switch self {
            case .recent: return L10n.string("Recent")
            case .largest: return L10n.string("Largest")
            }
        }
    }

    private enum SkillFilter: String, CaseIterable, Identifiable {
        case all
        case workspace
        case project
        case global
        case modelVisible
        case issues

        var id: String { rawValue }
        var label: String {
            switch self {
            case .all: return L10n.string("All")
            case .workspace: return L10n.string("Workspace")
            case .project: return L10n.string("Project")
            case .global: return L10n.string("Global")
            case .modelVisible: return L10n.string("Model-Visible")
            case .issues: return L10n.string("Issues")
            }
        }
    }

    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.settingsLayoutTier) private var layoutTier

    @State private var selectedProjectID: String = ""
    @State private var focusedRepositoryPath: String? = nil
    @State private var report: ProjectInsightsReport?
    @State private var cachedFilteredSkills: [SkillInsightItem] = []
    @State private var isAnalyzing = false
    @State private var refreshNonce = 0
    @State private var sessionSort: SessionSortMode = .recent
    @State private var showsAllSessions = false
    @State private var skillFilter: SkillFilter = .all
    @State private var skillQuery = ""
    @State private var showsAllSkills = false
    @State private var showsAllContextItems = false
    @State private var trustActionError: String?
    @State private var previewTarget: SettingsFilePreviewTarget?
    @FocusState private var isSkillSearchFocused: Bool

    private var selectedProject: ProjectGroup? {
        if let match = state.projects.first(where: { $0.id == selectedProjectID }) {
            return match
        }
        return state.selectedProject ?? state.projects.first
    }

    private var reloadTaskKey: String {
        "\(selectedProject?.id ?? "")::\(focusedRepositoryPath ?? "__all__")::\(state.projects.count)::\(state.workspacePresets.count)::\(refreshNonce)"
    }

    var body: some View {
        let _ = locale
        SettingsPage(lazy: true) {
            if state.projects.isEmpty {
                emptyProjectsCard
            } else {
                projectSelectorHeader

                if let report {
                    kpiGrid(report)
                    initContextSection(report)
                    if report.focusedRepositoryPath == nil && report.repositories.count > 1 {
                        repositoriesComparisonSection(report)
                    }
                    sessionsSection(report)
                    skillsSection(report)
                    if !report.mcpServers.isEmpty {
                        mcpSection(report)
                    }
                } else {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("Analyzing project sessions, initialization context, and skills…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 36)
                }
            }
        }
        .onAppear {
            syncInitialProjectSelection()
        }
        .onChange(of: state.settingsInspectedProjectID) { _, requested in
            guard let requested, !requested.isEmpty else { return }
            if selectedProjectID != requested {
                selectedProjectID = requested
                focusedRepositoryPath = nil
                showsAllSessions = false
                showsAllSkills = false
                showsAllContextItems = false
                skillFilter = .all
            }
            state.settingsInspectedProjectID = nil
        }
        .onChange(of: skillFilter) { _, _ in
            recomputeFilteredSkills()
        }
        .onChange(of: skillQuery) { _, _ in
            recomputeFilteredSkills()
        }
        .task(id: reloadTaskKey) {
            await analyzeCurrentSelection()
        }
        .sheet(item: $previewTarget) { target in
            SettingsFilePreviewSheet(target: target, state: state)
        }
    }

    // MARK: - Header & Scope Switcher

    private var emptyProjectsCard: some View {
        SettingsSection("Projects & Workspaces") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    HugeIcon(name: "folder-02", size: 16)
                        .foregroundStyle(.secondary)
                    Text("No projects or workspaces yet")
                        .font(.system(size: 13.5, weight: .semibold))
                }
                Text("Open a repository folder or create a multi-repo workspace to inspect its sessions, startup context footprint, and skills.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    Button {
                        Task { await state.addProject() }
                    } label: {
                        Label("Open Project Folder…", huge: "folder-02")
                    }
                    .buttonStyle(.settingsPill)

                    Button {
                        state.run(.createWorkspace)
                    } label: {
                        Label("New Multi-Repo Workspace…", huge: "package")
                    }
                    .buttonStyle(.settingsPillProminent)
                }
                .padding(.top, 2)
            }
            .padding(16)
        }
    }

    private var projectSelectorHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingsAdaptiveBar(horizontalSpacing: 10, verticalSpacing: 8) {
                HStack(spacing: 10) {
                    HugeIcon(
                        name: (selectedProject?.isWorkspace == true) ? "package" : "folder-02",
                        size: 16
                    )
                    .foregroundStyle(selectedProject?.isWorkspace == true ? AppTheme.accent : Color.secondary)

                    Dropdown(
                        selection: Binding(
                            get: { selectedProject?.id ?? "" },
                            set: { newID in
                                guard newID != selectedProjectID else { return }
                                selectedProjectID = newID
                                focusedRepositoryPath = nil
                                showsAllSessions = false
                                showsAllSkills = false
                                showsAllContextItems = false
                                skillFilter = .all
                                trustActionError = nil
                            }
                        ),
                        options: state.projects.map { project in
                            let suffix = project.isMultiRoot
                                ? L10n.string(" (\(project.effectiveRoots.count) folders)")
                                : ""
                            return .init(label: "\(project.name)\(suffix)", value: project.id)
                        }
                    )

                    if let project = selectedProject, project.isWorkspace {
                        ProjectBadgeCapsule(text: L10n.string("Workspace"), tint: AppTheme.accent)
                    }
                }
            } trailing: {
                HStack(spacing: 6) {
                    if isAnalyzing {
                        ProgressView().controlSize(.small)
                    }

                    Button {
                        refreshNonce &+= 1
                    } label: {
                        HugeIcon(name: "refresh", size: 13)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.settingsRowIcon)
                    .help("Re-analyze project")

                    if let project = selectedProject {
                        let currentFolder = focusedRepositoryPath ?? project.launchDirectory
                        Button {
                            WorkspaceLauncher.open(currentFolder)
                        } label: {
                            HugeIcon(name: "folder-02", size: 13)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.settingsRowIcon)
                        .help("Open Folder in Finder")

                        if project.isWorkspace {
                            Button("Edit Workspace…") {
                                state.presentEditWorkspace(for: project)
                            }
                            .buttonStyle(.settingsRowPill)
                        }
                    }
                }
                .fixedSize()
            }

            if let project = selectedProject {
                let currentFolder = focusedRepositoryPath ?? project.launchDirectory
                ProjectHeaderPathButton(folderPath: currentFolder)
            }

            if let report, report.repositories.count > 1 {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        scopeChip(
                            title: L10n.string("Whole Workspace (\(report.repositories.count))"),
                            icon: "package",
                            isSelected: focusedRepositoryPath == nil,
                            trailingText: nil
                        ) {
                            focusedRepositoryPath = nil
                        }
                        ForEach(report.repositories) { repo in
                            scopeChip(
                                title: repo.name,
                                icon: repo.isGitRepository ? "git-branch" : "folder-02",
                                isSelected: focusedRepositoryPath == repo.path,
                                trailingText: repo.branch
                            ) {
                                focusedRepositoryPath = repo.path
                            }
                        }
                    }
                    .padding(.vertical, 1)
                }
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
        )
    }

    private func scopeChip(
        title: String,
        icon: String,
        isSelected: Bool,
        trailingText: String?,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                HugeIcon(name: icon, size: 11)
                    .foregroundStyle(isSelected ? AppTheme.accent : Color.secondary)
                Text(verbatim: title)
                    .font(.system(size: 12, weight: isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    .lineLimit(1)
                if let trailingText, !trailingText.isEmpty {
                    Text(verbatim: trailingText)
                        .font(.system(size: 10.5, design: .monospaced))
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(
                Capsule().fill(
                    isSelected
                        ? AppTheme.accent.opacity(0.14)
                        : AppTheme.background.opacity(0.75)
                )
            )
            .overlay(
                Capsule().stroke(
                    isSelected ? AppTheme.accent.opacity(0.45) : AppTheme.cardStroke.opacity(0.85),
                    lineWidth: 0.75
                )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }

    // MARK: - KPI Summary Grid

    @ViewBuilder
    private func kpiGrid(_ report: ProjectInsightsReport) -> some View {
        let initHeavy = report.activeInitContextTokens >= 12_000 || report.initContextPercentOfWindow >= 10
        let tileContext = kpiTile(
            icon: "chart-01",
            iconTint: initHeavy ? .orange : AppTheme.accent,
            label: L10n.string("Init Context"),
            value: ProjectInsightsFormat.tokens(report.activeInitContextTokens),
            detail: L10n.string("\(ProjectInsightsFormat.percent(report.initContextPercentOfWindow)) of \(ProjectInsightsFormat.window(report.referenceContextWindow))")
        )
        let tileSessions = kpiTile(
            icon: "message-multiple-01",
            iconTint: .blue,
            label: L10n.string("Sessions"),
            value: "\(report.sessions.totalSessions)",
            detail: L10n.string("\(report.sessions.totalMessages) msgs · \(ProjectInsightsFormat.bytes(report.sessions.totalBytes))")
        )
        let tileSkills = kpiTile(
            icon: "bulb",
            iconTint: .purple,
            label: L10n.string("Skills"),
            value: "\(report.activeSkillsCount) / \(report.skills.count)",
            detail: L10n.string("\(ProjectInsightsFormat.tokens(report.totalSkillsPromptTokens)) prompt")
        )
        let tileTrust = kpiTile(
            icon: "shield-01",
            iconTint: ProjectInsightsStyle.trustTint(report.trustState, effective: report.effectiveTrusted),
            label: report.repositories.count > 1 ? L10n.string("Repositories") : L10n.string("Project Trust"),
            value: report.repositories.count > 1 ? "\(report.repositories.count)" : ProjectInsightsStyle.trustTitle(report.trustState, effective: report.effectiveTrusted),
            detail: report.repositories.count > 1
                ? ProjectInsightsStyle.trustTitle(report.trustState, effective: report.effectiveTrusted)
                : (report.repositories.first?.branch ?? L10n.string("Local folder"))
        )

        if layoutTier.isCompact {
            VStack(spacing: 10) {
                HStack(spacing: 10) {
                    tileContext
                    tileSessions
                }
                HStack(spacing: 10) {
                    tileSkills
                    tileTrust
                }
            }
        } else {
            HStack(spacing: 10) {
                tileContext
                tileSessions
                tileSkills
                tileTrust
            }
        }
    }

    private func kpiTile(
        icon: String,
        iconTint: Color,
        label: String,
        value: String,
        detail: String
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 5) {
                HugeIcon(name: icon, size: 12)
                    .foregroundStyle(iconTint)
                Text(verbatim: label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Text(verbatim: value)
                .font(.system(size: 18, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Text(verbatim: detail)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.cardStroke.opacity(0.85), lineWidth: 1)
        )
    }

    // MARK: - Section 1: Initialization Context Footprint

    private func initContextSection(_ report: ProjectInsightsReport) -> some View {
        let caption: LocalizedStringKey = report.focusedRepositoryName == nil
            ? "Estimated startup prompt footprint (AGENTS.md / CLAUDE.md, system prompts, workspace instructions, and model-visible skills) using pi-rs's bytes/4 estimator."
            : "Estimated startup prompt footprint scoped to this repository, including inherited global instructions and model-visible skills."

        return SettingsLazySection("Initialization Context", caption: caption) {
            // Proportional stacked bar + legend
            VStack(alignment: .leading, spacing: 10) {
                SettingsAdaptiveBar(horizontalSpacing: 8, verticalSpacing: 6, alignment: .firstTextBaseline) {
                    SettingsFlowLayout(spacing: 6, rowSpacing: 4) {
                        Text(verbatim: L10n.string("~\(ProjectInsightsFormat.tokens(report.activeInitContextTokens)) tokens"))
                            .font(.system(size: 14, weight: .semibold).monospacedDigit())
                        Text(verbatim: L10n.string("(\(ProjectInsightsFormat.percent(report.initContextPercentOfWindow)) of \(ProjectInsightsFormat.window(report.referenceContextWindow)) window)"))
                            .font(.system(size: 12))
                            .foregroundStyle(.secondary)
                    }
                } trailing: {
                    if report.activeInitContextTokens >= 12_000 {
                        ProjectBadgeCapsule(text: L10n.string("High startup overhead"), tint: .orange)
                    }
                }

                contextStackedBar(report)

                SettingsFlowLayout(spacing: 14, rowSpacing: 6) {
                    ForEach([InitContextCategory.memoryFiles, .systemPrompt, .skillsCatalog]) { cat in
                        let tok = report.tokensByCategory[cat] ?? 0
                        let share = report.activeInitContextTokens > 0
                            ? Double(tok) / Double(report.activeInitContextTokens) * 100.0
                            : 0
                        HStack(spacing: 5) {
                            Circle()
                                .fill(ProjectInsightsStyle.categoryColor(cat))
                                .frame(width: 7, height: 7)
                            Text(verbatim: cat.label)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                            Text(verbatim: "\(ProjectInsightsFormat.tokens(tok)) (\(Int(share.rounded()))%)")
                                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                                .foregroundStyle(.primary)
                        }
                    }
                }

                if let live = report.liveContextBudget {
                    HStack(spacing: 8) {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 6, height: 6)
                        Text(verbatim: L10n.string("Live active session: \(ProjectInsightsFormat.tokens(live.usedTokens)) / \(ProjectInsightsFormat.window(live.contextWindow)) (\(live.roundedPercent)%) including runtime tools & conversation history."))
                            .font(.system(size: 11.5))
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }

                let blockedCount = report.inactiveContextItems.filter { $0.inactiveReason != nil }.count
                if !report.effectiveTrusted && (blockedCount > 0 || report.untrustedSkillsCount > 0) {
                    SettingsAdaptiveBar(horizontalSpacing: 10, verticalSpacing: 8) {
                        HStack(spacing: 8) {
                            HugeIcon(name: "alert-01", size: 13)
                                .foregroundStyle(.orange)
                            Text(verbatim: L10n.string("Some project prompts, MCP configs, or skills are skipped because this folder is not trusted yet."))
                                .font(.system(size: 12))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } trailing: {
                        Button("Trust Folder") {
                            trustCurrentScope(path: report.focusedRepositoryPath ?? report.projectPath)
                        }
                        .buttonStyle(.settingsRowPill)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(Color.orange.opacity(0.08), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(Color.orange.opacity(0.25), lineWidth: 0.75)
                    )
                }

                if let trustActionError {
                    Label(verbatim: trustActionError, huge: "alert-01")
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }
            .padding(16)

            SettingsRowDivider()

            // Itemized contributors
            if report.contextItems.isEmpty {
                HStack(spacing: 8) {
                    HugeIcon(name: "checkmark-circle-01", size: 14)
                        .foregroundStyle(.green)
                    Text("No custom instruction files, prompt overrides, or active skills found — minimal default startup context.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                let visibleItems = showsAllContextItems
                    ? report.contextItems
                    : Array(report.contextItems.prefix(10))
                let firstID = visibleItems.first?.id
                ForEach(visibleItems) { item in
                    if item.id != firstID {
                        SettingsRowDivider()
                    }
                    ProjectContextItemRow(
                        item: item,
                        totalActiveTokens: report.activeInitContextTokens,
                        onPreview: { path, title, badge in
                            previewFile(path: path, title: title, badge: badge)
                        },
                        onEdit: { openFileInEditor($0) }
                    )
                }
                if report.contextItems.count > 10 {
                    SettingsRowDivider()
                    HStack {
                        Button(showsAllContextItems
                               ? L10n.string("Show Fewer")
                               : L10n.string("Show All (\(report.contextItems.count) items)")) {
                            showsAllContextItems.toggle()
                        }
                        .buttonStyle(.settingsRowPill)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    private func contextStackedBar(_ report: ProjectInsightsReport) -> some View {
        let categories: [InitContextCategory] = [.memoryFiles, .systemPrompt, .skillsCatalog]
        let total = max(1, report.activeInitContextTokens)
        return GeometryReader { geo in
            let width = max(0, geo.size.width)
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(Color.primary.opacity(0.06))
                if report.activeInitContextTokens > 0 {
                    HStack(spacing: 1.5) {
                        ForEach(categories) { cat in
                            let tok = report.tokensByCategory[cat] ?? 0
                            if tok > 0 {
                                let ratio = CGFloat(tok) / CGFloat(total)
                                Rectangle()
                                    .fill(ProjectInsightsStyle.categoryColor(cat))
                                    .frame(width: max(4, width * ratio))
                            }
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
            }
        }
        .frame(height: 10)
    }

    // MARK: - Section 2: Per-Repository Breakdown (Multi-Repo)

    private func repositoriesComparisonSection(_ report: ProjectInsightsReport) -> some View {
        let firstID = report.repositories.first?.id
        return SettingsLazySection(
            "Repositories in Workspace",
            caption: "Local initialization context, instruction files, and project skills per repository. Click any repository to inspect it in detail."
        ) {
            ForEach(report.repositories) { repo in
                if repo.id != firstID {
                    SettingsRowDivider()
                }
                ProjectRepositoryInsightRow(repo: repo) {
                    focusedRepositoryPath = repo.path
                }
            }
        }
    }

    // MARK: - Section 3: Sessions Analysis

    private func sessionsSection(_ report: ProjectInsightsReport) -> some View {
        let s = report.sessions
        let ordered = sessionSort == .recent ? s.recentEntries : s.largestEntries
        let visibleEntries = showsAllSessions ? ordered : Array(ordered.prefix(8))

        return SettingsLazySection(
            "Sessions",
            caption: "Transcript activity, message volume, and local .jsonl storage footprint for this project."
        ) {
            // Summary strip
            SettingsAdaptiveBar(horizontalSpacing: 12, verticalSpacing: 10) {
                SettingsFlowLayout(spacing: 14, rowSpacing: 8) {
                    summaryMetric(L10n.string("Total"), value: "\(s.totalSessions)")
                    summaryMetric(L10n.string("Messages"), value: "\(s.totalMessages)")
                    summaryMetric(L10n.string("Disk"), value: ProjectInsightsFormat.bytes(s.totalBytes))
                    summaryMetric(L10n.string("Last 7d"), value: "\(s.sessionsLast7Days)")
                    if s.worktreeSessions > 0 {
                        summaryMetric(L10n.string("Worktrees"), value: "\(s.worktreeSessions)")
                    }
                    if s.runningSessions > 0 {
                        summaryMetric(L10n.string("Active"), value: "\(s.runningSessions)")
                    }
                }
            } trailing: {
                SettingsGlassSegmentedControl(
                    selection: $sessionSort,
                    options: SessionSortMode.allCases,
                    label: { $0.label }
                )
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SettingsRowDivider()

            if ordered.isEmpty {
                HStack(spacing: 8) {
                    HugeIcon(name: "message-multiple-01", size: 14)
                        .foregroundStyle(.secondary)
                    Text("No sessions recorded for this project yet.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                let firstID = visibleEntries.first?.id
                ForEach(visibleEntries) { entry in
                    if entry.id != firstID {
                        SettingsRowDivider()
                    }
                    ProjectSessionInsightRow(
                        entry: entry,
                        onOpenSession: {
                            Task { await state.open(session: entry.session) }
                        },
                        onPreviewFile: { path, title in
                            previewFile(path: path, title: title, badge: "JSONL")
                        }
                    )
                }
                if ordered.count > 8 {
                    SettingsRowDivider()
                    HStack {
                        Button(showsAllSessions
                               ? L10n.string("Show Fewer")
                               : L10n.string("Show All (\(ordered.count) sessions)")) {
                            showsAllSessions.toggle()
                        }
                        .buttonStyle(.settingsRowPill)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: - Section 4: Skills Analysis

    private func skillsSection(_ report: ProjectInsightsReport) -> some View {
        let hasWorkspaceSkills = report.workspaceConfiguredSkillsCount > 0
        let availableFilters: [SkillFilter] = hasWorkspaceSkills
            ? SkillFilter.allCases
            : SkillFilter.allCases.filter { $0 != .workspace }
        let filtered = cachedFilteredSkills
        let shouldShowAll = showsAllSkills || !skillQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let visibleSkills = shouldShowAll ? filtered : Array(filtered.prefix(25))

        return SettingsLazySection(
            "Skills",
            caption: "Skills discovered for this scope and their startup catalog token cost. Full SKILL.md bodies are only loaded on demand when invoked."
        ) {
            VStack(alignment: .leading, spacing: 10) {
                SettingsAdaptiveBar(horizontalSpacing: 12, verticalSpacing: 10) {
                    SettingsFlowLayout(spacing: 14, rowSpacing: 8) {
                        summaryMetric(L10n.string("Model-Visible"), value: "\(report.activeSkillsCount)")
                        summaryMetric(L10n.string("Manual-Only"), value: "\(report.manualOnlySkillsCount)")
                        if hasWorkspaceSkills {
                            summaryMetric(L10n.string("Workspace"), value: "\(report.workspaceConfiguredSkillsCount)")
                            summaryMetric(L10n.string("Project"), value: "\(report.repoLocalSkillsCount)")
                        } else {
                            summaryMetric(L10n.string("Project"), value: "\(report.projectSkillsCount)")
                        }
                        summaryMetric(L10n.string("Global"), value: "\(report.globalSkillsCount)")
                        if report.shadowedSkillsCount > 0 {
                            summaryMetric(L10n.string("Shadowed"), value: "\(report.shadowedSkillsCount)")
                        }
                        if report.untrustedSkillsCount > 0 {
                            summaryMetric(L10n.string("Untrusted"), value: "\(report.untrustedSkillsCount)")
                        }
                    }
                } trailing: {
                    Button("Manage Skills…") {
                        state.settingsTab = .skills
                    }
                    .buttonStyle(.settingsRowPill)
                }

                SettingsAdaptiveBar(horizontalSpacing: 8, verticalSpacing: 8) {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 5) {
                            ForEach(availableFilters) { option in
                                let active = skillFilter == option
                                Button {
                                    skillFilter = option
                                } label: {
                                    Text(verbatim: option.label)
                                        .font(.system(size: 11.5, weight: active ? .semibold : .medium))
                                        .foregroundStyle(active ? AppTheme.accent : Color.secondary)
                                        .padding(.horizontal, 9)
                                        .padding(.vertical, 4)
                                        .background(
                                            Capsule().fill(
                                                active ? AppTheme.accent.opacity(0.13) : Color.primary.opacity(0.05)
                                            )
                                        )
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } trailing: {
                    HStack(spacing: 6) {
                        HugeIcon(name: "search-01", size: 11.5)
                            .foregroundStyle(.tertiary)
                        TextField("Filter skills…", text: $skillQuery)
                            .textFieldStyle(.plain)
                            .font(.system(size: 12))
                            .focused($isSkillSearchFocused)
                        if !skillQuery.isEmpty {
                            Button { skillQuery = "" } label: {
                                HugeIcon(name: "cancel-circle", size: 11.5)
                                    .foregroundStyle(.tertiary)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4.5)
                    .frame(
                        minWidth: layoutTier.isCompact ? nil : 185,
                        idealWidth: layoutTier.isWide ? 240 : 195,
                        maxWidth: layoutTier.isCompact ? .infinity : (layoutTier.isWide ? 260 : 210)
                    )
                    .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .stroke(
                                isSkillSearchFocused ? AppTheme.accent.opacity(0.75) : AppTheme.cardStroke.opacity(0.8),
                                lineWidth: isSkillSearchFocused ? 1.25 : 0.75
                            )
                    )
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)

            SettingsRowDivider()

            if filtered.isEmpty {
                HStack(spacing: 8) {
                    HugeIcon(name: "bulb", size: 14)
                        .foregroundStyle(.secondary)
                    Text(report.skills.isEmpty
                         ? "No skills discovered for this project or global directory."
                         : "No skills match the active filter.")
                        .font(.system(size: 12.5))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
            } else {
                let firstID = visibleSkills.first?.id
                ForEach(visibleSkills) { entry in
                    if entry.id != firstID {
                        SettingsRowDivider()
                    }
                    ProjectSkillInsightRow(
                        item: entry,
                        onPreview: { path, title, badge in
                            previewFile(path: path, title: title, badge: badge)
                        },
                        onEdit: { openFileInEditor($0) }
                    )
                }
                if filtered.count > 25 && skillQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    SettingsRowDivider()
                    HStack {
                        Button(showsAllSkills
                               ? L10n.string("Show Fewer")
                               : L10n.string("Show All (\(filtered.count) skills)")) {
                            showsAllSkills.toggle()
                        }
                        .buttonStyle(.settingsRowPill)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                }
            }
        }
    }

    // MARK: - Section 5: MCP Config Summary

    private func mcpSection(_ report: ProjectInsightsReport) -> some View {
        SettingsSection(
            "Configured MCP Servers",
            caption: "MCP tool schemas also consume startup context once connected during an active session."
        ) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(verbatim: L10n.string("\(report.mcpServers.count) server(s) declared in mcp.json"))
                        .font(.system(size: 12.5, weight: .medium))
                    Spacer(minLength: 8)
                    Button("Open MCP Settings…") {
                        state.settingsTab = .mcp
                    }
                    .buttonStyle(.settingsRowPill)
                }

                SettingsFlowLayout(spacing: 6, rowSpacing: 6) {
                    ForEach(report.mcpServers) { server in
                        Button {
                            previewFile(
                                path: server.sourcePath,
                                title: server.name,
                                badge: server.rootName ?? server.scope.badgeLabel
                            )
                        } label: {
                            HStack(spacing: 5) {
                                Circle()
                                    .fill(server.isActive ? Color.green : Color.orange)
                                    .frame(width: 6, height: 6)
                                Text(verbatim: server.name)
                                    .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                                    .foregroundStyle(.primary)
                                Text(verbatim: server.rootName ?? server.scope.badgeLabel)
                                    .font(.system(size: 10))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(AppTheme.elevated, in: Capsule())
                            .overlay(Capsule().stroke(AppTheme.cardStroke.opacity(0.75), lineWidth: 0.75))
                        }
                        .buttonStyle(.plain)
                        .help("Click to preview mcp.json")
                        .contextMenu {
                            Button("Preview File") {
                                previewFile(
                                    path: server.sourcePath,
                                    title: server.name,
                                    badge: server.rootName ?? server.scope.badgeLabel
                                )
                            }
                            Button("Open in Editor") {
                                openFileInEditor(server.sourcePath)
                            }
                            Divider()
                            Button("Reveal in Finder") {
                                WorkspaceLauncher.reveal(server.sourcePath)
                            }
                            Button("Copy Path") {
                                WorkspaceLauncher.copyToPasteboard(server.sourcePath)
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
    }

    // MARK: - Helpers & Actions

    private func syncInitialProjectSelection() {
        if let requested = state.settingsInspectedProjectID, !requested.isEmpty,
           state.projects.contains(where: { $0.id == requested }) {
            selectedProjectID = requested
            state.settingsInspectedProjectID = nil
            return
        }
        if selectedProjectID.isEmpty || !state.projects.contains(where: { $0.id == selectedProjectID }) {
            selectedProjectID = state.selectedProject?.id ?? state.projects.first?.id ?? ""
        }
    }

    private func analyzeCurrentSelection() async {
        guard let project = selectedProject else {
            report = nil
            cachedFilteredSkills = []
            return
        }
        isAnalyzing = true
        let cachedPreset = project.workspacePresetName.flatMap { name in
            state.workspacePresets.first { $0.name == name }
        }
        let presetName = project.workspacePresetName
        let shouldReloadPreset = refreshNonce > 0 || (presetName != nil && cachedPreset == nil)
        let projSettings = state.projectSettings(for: project)
        let focusPath = focusedRepositoryPath
        let runningKeys = Set(state.controllers.keys)
        let matchingController = state.controllers.values.first(where: {
            $0.groupingProjectID == project.id && $0.contextBudgetSnapshot != nil
        })
        let liveBudget = matchingController?.contextBudgetSnapshot
        let gitExec = state.preferences.resolvedGitExecutableURL

        let computed = await Task.detached(priority: .userInitiated) {
            let preset: WorkspacePreset?
            if let presetName, shouldReloadPreset {
                preset = PiWorkspacesService.loadBestEffort().document.workspaces.first { $0.name == presetName }
                    ?? cachedPreset
            } else {
                preset = cachedPreset
            }
            return await ProjectInsightsService.analyze(
                project: project,
                workspacePreset: preset,
                projectSettings: projSettings,
                focusedRepositoryPath: focusPath,
                runningSessionKeys: runningKeys,
                liveContextBudget: liveBudget,
                gitExecutable: gitExec
            )
        }.value

        guard !Task.isCancelled else { return }
        report = computed
        if skillFilter == .workspace && computed.workspaceConfiguredSkillsCount == 0 {
            skillFilter = .all
        }
        recomputeFilteredSkills()
        isAnalyzing = false
    }

    private func recomputeFilteredSkills() {
        guard let report else {
            cachedFilteredSkills = []
            return
        }
        let needle = skillQuery.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let hasWorkspaceSkills = report.workspaceConfiguredSkillsCount > 0
        cachedFilteredSkills = report.skills.filter { item in
            switch skillFilter {
            case .all: break
            case .workspace:
                if item.skill.origin != .workspaceConfigured { return false }
            case .project:
                if hasWorkspaceSkills {
                    if !item.skill.origin.isProjectScoped { return false }
                } else {
                    if !item.skill.origin.isWorkspaceOrProjectScoped { return false }
                }
            case .global:
                if item.skill.origin.isWorkspaceOrProjectScoped { return false }
            case .modelVisible:
                if !item.isActiveInPrompt { return false }
            case .issues:
                if !item.isShadowed && !item.skill.requiresTrust && item.skill.diagnostic == nil { return false }
            }
            guard !needle.isEmpty else { return true }
            return item.skill.name.lowercased().contains(needle)
                || item.skill.description.lowercased().contains(needle)
                || item.skill.origin.shortBadge.lowercased().contains(needle)
                || (item.rootName?.lowercased().contains(needle) ?? false)
        }
    }

    private func previewFile(path: String, title: String? = nil, badge: String? = nil) {
        previewTarget = SettingsFilePreviewTarget(path: path, title: title, badge: badge)
    }

    private func openFileInEditor(_ path: String) {
        if state.activeController != nil {
            state.openInspectorTab(.file(path: path), line: nil)
            state.isInspectorVisible = true
            state.sceneRouter.showMainWindow()
        } else {
            WorkspaceLauncher.open(path)
        }
    }

    private func trustCurrentScope(path: String) {
        trustActionError = nil
        do {
            _ = try ProjectTrustService().setDecision(cwd: path, decision: true)
            refreshNonce &+= 1
        } catch {
            trustActionError = error.localizedDescription
        }
    }

    private func summaryMetric(_ label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(verbatim: value)
                .font(.system(size: 13.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
            Text(verbatim: label)
                .font(.system(size: 10.5))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Isolated Row Subviews (Local Hover, Zero Parent Invalidation)

private struct ProjectHeaderPathButton: View {
    let folderPath: String
    @State private var isHovered = false

    var body: some View {
        let displayPath = folderPath.abbreviatingHomeDirectory
        Button {
            WorkspaceLauncher.open(folderPath)
        } label: {
            HStack(spacing: 5) {
                Text(verbatim: displayPath)
                    .font(.system(size: 11.5, design: .monospaced))
                    .foregroundStyle(isHovered ? AppTheme.accent : Color.secondary)
                    .underline(isHovered)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HugeIcon(name: "arrow-up-right-01", size: 10.5)
                    .foregroundStyle(isHovered ? AppTheme.accent : Color.secondary.opacity(0.65))
            }
        }
        .buttonStyle(.plain)
        .help("Open Folder in Finder")
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Open Folder in Finder") {
                WorkspaceLauncher.open(folderPath)
            }
            Button("Reveal in Finder") {
                WorkspaceLauncher.reveal(folderPath)
            }
            Button("Copy Path") {
                WorkspaceLauncher.copyToPasteboard(folderPath)
            }
        }
    }
}

private struct ProjectContextItemRow: View {
    let item: InitContextItem
    let totalActiveTokens: Int
    let onPreview: (String, String, String) -> Void
    let onEdit: (String) -> Void

    @State private var isHovered = false

    var body: some View {
        let share = (item.isActive && totalActiveTokens > 0)
            ? Double(item.estimatedTokens) / Double(totalActiveTokens) * 100.0
            : 0
        let hoverActive = isHovered && item.filePath != nil

        let mainContent = HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(item.isActive ? ProjectInsightsStyle.categoryColor(item.category) : Color.secondary.opacity(0.35))
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: item.title)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(hoverActive ? AppTheme.accent : (item.isActive ? Color.primary : Color.secondary))
                        .lineLimit(1)
                    ProjectBadgeCapsule(text: item.scope.badgeLabel, tint: ProjectInsightsStyle.scopeTint(item.scope))
                    if let rootName = item.rootName, !rootName.isEmpty, item.scope == .repository {
                        ProjectBadgeCapsule(text: rootName, tint: .secondary)
                    }
                    if !item.isActive {
                        ProjectBadgeCapsule(text: L10n.string("Inactive"), tint: .orange)
                    }
                }
                Text(verbatim: item.inactiveReason ?? item.subtitle)
                    .font(.system(size: 11.5, design: item.inactiveReason == nil ? .monospaced : .default))
                    .foregroundStyle(item.inactiveReason == nil ? Color.secondary : Color.orange)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 8)

            VStack(alignment: .trailing, spacing: 2) {
                Text(verbatim: "~\(ProjectInsightsFormat.tokens(item.estimatedTokens))")
                    .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(item.isActive ? Color.primary : Color.secondary)
                if item.isActive {
                    Text(verbatim: "\(item.lineCount)L · \(ProjectInsightsFormat.bytes(Int64(item.bytes))) · \(Int(share.rounded()))%")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                } else {
                    Text(verbatim: "\(item.lineCount)L · \(ProjectInsightsFormat.bytes(Int64(item.bytes)))")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                }
            }
        }
        .contentShape(Rectangle())

        HStack(alignment: .center, spacing: 6) {
            if let filePath = item.filePath {
                Button {
                    onPreview(filePath, item.title, item.scope.badgeLabel)
                } label: {
                    mainContent
                }
                .buttonStyle(.plain)
                .help("Click to preview file")

                Button {
                    onPreview(filePath, item.title, item.scope.badgeLabel)
                } label: {
                    HugeIcon(name: "view", size: 12)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.settingsRowIcon)
                .help("Preview File")

                Button {
                    WorkspaceLauncher.reveal(filePath)
                } label: {
                    HugeIcon(name: "folder-02", size: 12)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.settingsRowIcon)
                .help("Reveal in Finder")
            } else {
                mainContent
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(hoverActive ? Color.primary.opacity(0.03) : Color.clear)
        .onHover { hovering in
            guard item.filePath != nil else { return }
            isHovered = hovering
        }
        .contextMenu {
            if let filePath = item.filePath {
                Button("Preview File") {
                    onPreview(filePath, item.title, item.scope.badgeLabel)
                }
                Button("Open in Editor") {
                    onEdit(filePath)
                }
                Divider()
                Button("Reveal in Finder") {
                    WorkspaceLauncher.reveal(filePath)
                }
                Button("Copy Path") {
                    WorkspaceLauncher.copyToPasteboard(filePath)
                }
            }
        }
    }
}

private struct ProjectRepositoryInsightRow: View {
    let repo: RepositoryInsightSummary
    let onInspect: () -> Void

    @Environment(\.settingsLayoutTier) private var layoutTier
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onInspect) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        HugeIcon(
                            name: repo.isGitRepository ? "git-branch" : "folder-02",
                            size: 14
                        )
                        .foregroundStyle(repo.isPrimary ? AppTheme.accent : Color.secondary)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(verbatim: repo.name)
                                    .font(.system(size: 13, weight: .semibold))
                                    .foregroundStyle(isHovered ? AppTheme.accent : Color.primary)
                                    .lineLimit(1)
                                if repo.isPrimary {
                                    ProjectBadgeCapsule(text: L10n.string("Primary"), tint: AppTheme.accent)
                                }
                                if let branch = repo.branch, !branch.isEmpty {
                                    Text(verbatim: branch)
                                        .font(.system(size: 10.5, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(Color.primary.opacity(0.06), in: Capsule())
                                }
                                if repo.dirtyFileCount > 0 {
                                    ProjectBadgeCapsule(text: L10n.string("\(repo.dirtyFileCount) dirty"), tint: .orange)
                                }
                            }
                            Text(verbatim: repo.displayPath)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }

                        Spacer(minLength: 8)

                        if !layoutTier.isCompact {
                            statsStrip(alignment: .trailing)
                        }

                        HugeIcon(name: "arrow-right-01", size: 12)
                            .foregroundStyle(.tertiary)
                    }

                    if layoutTier.isCompact {
                        statsStrip(alignment: .leading)
                            .padding(.leading, 24)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            Button {
                WorkspaceLauncher.open(repo.path)
            } label: {
                HugeIcon(name: "folder-02", size: 12)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.settingsRowIcon)
            .help("Open Folder in Finder")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(isHovered ? Color.primary.opacity(0.03) : Color.clear)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Inspect Repository", action: onInspect)
            Button("Open Folder in Finder") {
                WorkspaceLauncher.open(repo.path)
            }
            Button("Reveal in Finder") {
                WorkspaceLauncher.reveal(repo.path)
            }
            Button("Copy Path") {
                WorkspaceLauncher.copyToPasteboard(repo.path)
            }
        }
    }

    private func statsStrip(alignment: HorizontalAlignment) -> some View {
        HStack(spacing: 14) {
            miniStat(value: "~\(ProjectInsightsFormat.tokens(repo.initContextTokens))", caption: L10n.string("Context"), alignment: alignment)
            miniStat(value: "\(repo.instructionFileCount)", caption: L10n.string("Docs"), alignment: alignment)
            miniStat(value: "\(repo.projectSkillCount)", caption: L10n.string("Skills"), alignment: alignment)
        }
    }

    private func miniStat(value: String, caption: String, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(verbatim: value)
                .font(.system(size: 12.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
            Text(verbatim: caption)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
        }
        .frame(minWidth: 44, alignment: alignment == .trailing ? .trailing : .leading)
    }
}

private struct ProjectSessionInsightRow: View {
    let entry: SessionInsightEntry
    let onOpenSession: () -> Void
    let onPreviewFile: (String, String) -> Void

    @State private var isHovered = false

    var body: some View {
        let session = entry.session
        let hoverActive = isHovered && session.filePath != nil

        let infoView = HStack(alignment: .center, spacing: 10) {
            Circle()
                .fill(entry.isRunning ? Color.green : Color.secondary.opacity(0.3))
                .frame(width: 7, height: 7)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: session.displayName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(hoverActive ? AppTheme.accent : Color.primary)
                        .lineLimit(1)
                    if session.isPinned {
                        HugeIcon(name: "bookmark-02", size: 10.5)
                            .foregroundStyle(.secondary)
                    }
                    if let branch = session.worktreeBranch, !branch.isEmpty {
                        ProjectBadgeCapsule(text: branch, tint: .purple)
                    } else if session.isMultiRootSession {
                        ProjectBadgeCapsule(text: L10n.string("\(session.workspaceRoots.count) roots"), tint: AppTheme.accent)
                    }
                    if session.formatVersion == .legacyV3 {
                        ProjectBadgeCapsule(text: "v3", tint: .orange)
                    }
                }
                HStack(spacing: 8) {
                    Text(verbatim: L10n.string("\(session.messageCount) msgs"))
                    Text(verbatim: "·")
                    Text(verbatim: ProjectInsightsFormat.bytes(entry.fileBytes))
                    Text(verbatim: "·")
                    Text(verbatim: Format.relativeTime(session.updatedAt))
                }
                .font(.system(size: 11.5).monospacedDigit())
                .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)
        }
        .contentShape(Rectangle())

        HStack(alignment: .center, spacing: 6) {
            if let path = session.filePath {
                Button {
                    onPreviewFile(path, session.displayName)
                } label: {
                    infoView
                }
                .buttonStyle(.plain)
                .help("Click to preview session file")
            } else {
                infoView
            }

            Button("Open", action: onOpenSession)
                .buttonStyle(.settingsRowPill)

            if let path = session.filePath {
                Button {
                    onPreviewFile(path, session.displayName)
                } label: {
                    HugeIcon(name: "view", size: 12)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.settingsRowIcon)
                .help("Preview Session File")

                Button {
                    WorkspaceLauncher.reveal(path)
                } label: {
                    HugeIcon(name: "folder-02", size: 12)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.settingsRowIcon)
                .help("Reveal Session File")
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(hoverActive ? Color.primary.opacity(0.03) : Color.clear)
        .onHover { hovering in
            guard session.filePath != nil else { return }
            isHovered = hovering
        }
        .contextMenu {
            Button("Open Session", action: onOpenSession)
            if let path = session.filePath {
                Button("Preview Session File") {
                    onPreviewFile(path, session.displayName)
                }
                Button("Reveal Session File") {
                    WorkspaceLauncher.reveal(path)
                }
                Button("Copy Path") {
                    WorkspaceLauncher.copyToPasteboard(path)
                }
            }
        }
    }
}

private struct ProjectSkillInsightRow: View {
    let item: SkillInsightItem
    let onPreview: (String, String, String) -> Void
    let onEdit: (String) -> Void

    @State private var isHovered = false

    var body: some View {
        let skill = item.skill
        let originLabel = item.rootName.map { "\($0) · \(skill.origin.shortBadge)" } ?? skill.origin.shortBadge
        let badgeTint: Color = skill.origin == .workspaceConfigured
            ? .purple
            : (skill.origin.isProjectScoped ? AppTheme.accent : .secondary)

        HStack(alignment: .center, spacing: 6) {
            Button {
                onPreview(skill.filePath, skill.name, originLabel)
            } label: {
                HStack(alignment: .center, spacing: 10) {
                    HugeIcon(name: "bulb", size: 13.5)
                        .foregroundStyle(
                            item.isActiveInPrompt
                                ? Color.purple
                                : (skill.requiresTrust || item.isShadowed ? Color.orange : Color.secondary)
                        )

                    VStack(alignment: .leading, spacing: 2.5) {
                        HStack(spacing: 6) {
                            Text(verbatim: skill.name)
                                .font(.system(size: 13, weight: .medium))
                                .foregroundStyle(isHovered ? AppTheme.accent : Color.primary)
                                .lineLimit(1)
                            Text(verbatim: skill.slashCommand)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                            ProjectBadgeCapsule(text: originLabel, tint: badgeTint)
                            if !skill.modelVisible {
                                ProjectBadgeCapsule(text: L10n.string("Manual only"), tint: .secondary)
                            }
                            if skill.requiresTrust {
                                ProjectBadgeCapsule(text: L10n.string("Untrusted"), tint: .orange)
                            } else if item.isShadowed {
                                ProjectBadgeCapsule(text: L10n.string("Shadowed"), tint: .orange)
                            }
                        }
                        if !skill.description.isEmpty {
                            Text(verbatim: skill.description)
                                .font(.system(size: 11.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                        if let diag = skill.diagnostic, !diag.isEmpty {
                            Text(verbatim: diag)
                                .font(.system(size: 11))
                                .foregroundStyle(.orange)
                                .lineLimit(2)
                        }
                    }

                    Spacer(minLength: 8)

                    VStack(alignment: .trailing, spacing: 2) {
                        Text(verbatim: item.isActiveInPrompt ? "~\(item.estimatedPromptTokens) tok" : "0 tok")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(item.isActiveInPrompt ? Color.primary : Color.secondary)
                        Text(verbatim: L10n.string("File \(ProjectInsightsFormat.bytes(Int64(item.fileBytes)))"))
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Click to preview SKILL.md")

            Button {
                onPreview(skill.filePath, skill.name, originLabel)
            } label: {
                HugeIcon(name: "view", size: 12)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.settingsRowIcon)
            .help("Preview File")

            Button {
                WorkspaceLauncher.reveal(skill.filePath)
            } label: {
                HugeIcon(name: "folder-02", size: 12)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.settingsRowIcon)
            .help("Reveal in Finder")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 9)
        .background(isHovered ? Color.primary.opacity(0.03) : Color.clear)
        .onHover { isHovered = $0 }
        .contextMenu {
            Button("Preview File") {
                onPreview(skill.filePath, skill.name, originLabel)
            }
            Button("Open in Editor") {
                onEdit(skill.filePath)
            }
            Divider()
            Button("Reveal in Finder") {
                WorkspaceLauncher.reveal(skill.filePath)
            }
            Button("Copy Path") {
                WorkspaceLauncher.copyToPasteboard(skill.filePath)
            }
        }
    }
}

private struct ProjectBadgeCapsule: View, Equatable {
    let text: String
    let tint: Color

    var body: some View {
        Text(verbatim: text)
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(tint == .secondary ? Color.secondary : tint)
            .padding(.horizontal, 6)
            .padding(.vertical, 1.5)
            .background(
                (tint == .secondary ? Color.primary.opacity(0.06) : tint.opacity(0.12)),
                in: Capsule()
            )
            .fixedSize()
    }
}

// MARK: - Formatting & Style Helpers

private enum ProjectInsightsStyle {
    static func categoryColor(_ category: InitContextCategory) -> Color {
        switch category {
        case .memoryFiles: return AppTheme.accent
        case .systemPrompt: return Color.orange
        case .skillsCatalog: return Color.purple
        case .mcpConfig: return Color.teal
        }
    }

    static func scopeTint(_ scope: InitContextItem.Scope) -> Color {
        switch scope {
        case .global: return .secondary
        case .workspace: return .purple
        case .repository: return AppTheme.accent
        case .pieProject: return .teal
        }
    }

    static func trustTint(_ state: ProjectTrustState, effective: Bool) -> Color {
        switch state {
        case .trusted: return .green
        case .notRequired, .unknown: return .secondary
        case .asked, .untrusted: return effective ? .green : .orange
        }
    }

    static func trustTitle(_ state: ProjectTrustState, effective: Bool) -> String {
        switch state {
        case .trusted: return L10n.string("Trusted")
        case .notRequired, .unknown: return L10n.string("Standard")
        case .asked, .untrusted: return effective ? L10n.string("Trusted") : L10n.string("Untrusted")
        }
    }
}

private enum ProjectInsightsFormat {
    static func tokens(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.1fM", Double(count) / 1_000_000.0)
        }
        if count >= 10_000 {
            return String(format: "%.1fk", Double(count) / 1_000.0)
        }
        if count >= 1_000 {
            return String(format: "%.2fk", Double(count) / 1_000.0)
        }
        return "\(count)"
    }

    static func window(_ window: Int) -> String {
        if window >= 1_000_000 {
            return String(format: "%.0fM", Double(window) / 1_000_000.0)
        }
        return "\(window / 1_000)k"
    }

    static func percent(_ percent: Double) -> String {
        if percent > 0 && percent < 0.1 {
            return "<0.1%"
        }
        if percent < 10 {
            return String(format: "%.1f%%", percent)
        }
        return "\(Int(percent.rounded()))%"
    }

    /// Lightweight pure-Swift decimal byte formatter (avoids ObjC `ByteCountFormatter`
    /// allocations during scrolling across dozens of rows).
    static func bytes(_ raw: Int64) -> String {
        let value = max(0, raw)
        if value < 1_000 {
            return "\(value) B"
        }
        if value < 1_000_000 {
            let kb = Double(value) / 1_000.0
            return kb >= 100 ? "\(Int(kb.rounded())) KB" : String(format: "%.1f KB", kb)
        }
        if value < 1_000_000_000 {
            let mb = Double(value) / 1_000_000.0
            return mb >= 100 ? "\(Int(mb.rounded())) MB" : String(format: "%.1f MB", mb)
        }
        let gb = Double(value) / 1_000_000_000.0
        return String(format: "%.2f GB", gb)
    }
}
