//
//  ProjectInsightsService.swift
//  PiCode
//
//  Off-main-thread analyzer powering Settings → Projects ("项目").
//  Inspects a project folder, named multi-root workspace, or individual repository
//  inside a workspace for:
//   1. Sessions: counts, total messages, `.jsonl` disk footprint, worktree/multi-root
//      breakdowns, and recent/largest session rankings.
//   2. Initialization Context Footprint: faithful static accounting aligned with `pi-rs`
//      (`AGENTS.override.md` / `AGENTS.md` / `CLAUDE.md`, `.pi/SYSTEM.md`,
//      `.pi/APPEND_SYSTEM.md`, `workspaces.json` `instructions` / `instructionsFile`,
//      Pie custom project prompt, model-visible `<available_skills>` XML catalog,
//      and configured MCP servers) using `pi-rs`'s `bytes.div_ceil(4)` token estimator.
//   3. Skills: active model-visible, manual-only, project-local, global, shadowed,
//      untrusted, and per-skill prompt token cost across one or all workspace roots.
//

import Foundation

// MARK: - Models

enum InitContextCategory: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case memoryFiles
    case systemPrompt
    case skillsCatalog
    case mcpConfig

    var id: String { rawValue }

    var label: String {
        switch self {
        case .memoryFiles: return L10n.string("Instructions & Memory")
        case .systemPrompt: return L10n.string("System Prompts")
        case .skillsCatalog: return L10n.string("Skills Catalog")
        case .mcpConfig: return L10n.string("MCP Config")
        }
    }
}

struct InitContextItem: Identifiable, Equatable, Sendable {
    enum Scope: String, Equatable, Hashable, Sendable {
        case global
        case workspace
        case repository
        case pieProject

        var badgeLabel: String {
            switch self {
            case .global: return L10n.string("Global")
            case .workspace: return L10n.string("Workspace")
            case .repository: return L10n.string("Repo")
            case .pieProject: return "Pie"
            }
        }
    }

    var id: String
    var category: InitContextCategory
    var title: String
    var subtitle: String
    var filePath: String?
    var rootName: String?
    var scope: Scope
    var bytes: Int
    var lineCount: Int
    var estimatedTokens: Int
    var isActive: Bool
    var inactiveReason: String?
}

struct SkillInsightItem: Identifiable, Equatable, Sendable {
    var id: String { "\(rootPath ?? "global")::\(skill.filePath)" }
    var skill: PiSkillsService.SkillItem
    var rootName: String?
    var rootPath: String?
    /// Exact UTF-8 bytes of the `<skill>` XML block injected into the startup prompt.
    var promptEntryBytes: Int
    /// Estimated prompt tokens using `pi-rs`'s `bytes.div_ceil(4)` rule.
    var estimatedPromptTokens: Int
    /// On-disk size of `SKILL.md` (loaded on demand when invoked, NOT at startup).
    var fileBytes: Int
    var isShadowed: Bool

    var isActiveInPrompt: Bool {
        skill.modelVisible && !skill.requiresTrust && !isShadowed
    }
}

struct MCPServerInsight: Identifiable, Equatable, Sendable {
    var id: String { "\(scope.rawValue)::\(sourcePath)::\(name)" }
    var name: String
    var scope: InitContextItem.Scope
    var sourcePath: String
    var rootName: String?
    var isActive: Bool
    var inactiveReason: String?
}

struct SessionInsightEntry: Identifiable, Equatable, Sendable {
    var id: String { session.id }
    var session: SessionRef
    var fileBytes: Int64
    var isRunning: Bool
}

struct SessionInsightSummary: Equatable, Sendable {
    var totalSessions: Int
    var runningSessions: Int
    var totalMessages: Int
    var totalBytes: Int64
    var worktreeSessions: Int
    var multiRootSessions: Int
    var pinnedSessions: Int
    var legacyV3Sessions: Int
    var sessionsLast7Days: Int
    var sessionsLast30Days: Int
    var lastActiveAt: Date?
    var recentEntries: [SessionInsightEntry]
    var largestEntries: [SessionInsightEntry]
}

struct RepositoryInsightSummary: Identifiable, Equatable, Sendable {
    var id: String { path }
    var name: String
    var path: String
    var isPrimary: Bool
    var isGitRepository: Bool
    var branch: String?
    var dirtyFileCount: Int
    var trustState: ProjectTrustState
    var effectiveTrusted: Bool
    var initContextTokens: Int
    var instructionFileCount: Int
    var projectSkillCount: Int
    var mcpServerCount: Int

    var displayPath: String {
        path.abbreviatingHomeDirectory
    }
}

struct ProjectInsightsReport: Equatable, Sendable {
    var projectID: String
    var projectName: String
    var projectPath: String
    var isWorkspace: Bool
    var workspacePresetName: String?
    /// `nil` means whole project / workspace; non-nil targets a single root or discovered repo.
    var focusedRepositoryPath: String?
    var focusedRepositoryName: String?
    var repositories: [RepositoryInsightSummary]
    var trustState: ProjectTrustState
    var effectiveTrusted: Bool
    var contextItems: [InitContextItem]
    var activeInitContextTokens: Int
    var tokensByCategory: [InitContextCategory: Int]
    var referenceContextWindow: Int
    var skills: [SkillInsightItem]
    var enableSkillCommands: Bool
    var mcpServers: [MCPServerInsight]
    var sessions: SessionInsightSummary
    var liveContextBudget: ContextBudgetSnapshot?
    var analyzedAt: Date

    var activeContextItems: [InitContextItem] {
        contextItems.filter(\.isActive)
    }

    var inactiveContextItems: [InitContextItem] {
        contextItems.filter { !$0.isActive }
    }

    var activeSkillsCount: Int {
        skills.filter(\.isActiveInPrompt).count
    }

    var manualOnlySkillsCount: Int {
        skills.filter { !$0.skill.modelVisible && !$0.skill.requiresTrust && !$0.isShadowed }.count
    }

    var projectSkillsCount: Int {
        skills.filter { $0.skill.origin.isWorkspaceOrProjectScoped }.count
    }

    /// Skills discovered inside repository directories (`.pi/skills`, ancestor `.agents/skills`,
    /// `<gitRoot>/.hermes/skills`), excluding `workspaces.json` `settings.skills`.
    var repoLocalSkillsCount: Int {
        skills.filter { $0.skill.origin.isProjectScoped }.count
    }

    var workspaceConfiguredSkillsCount: Int {
        skills.filter { $0.skill.origin == .workspaceConfigured }.count
    }

    var globalSkillsCount: Int {
        skills.filter { !$0.skill.origin.isWorkspaceOrProjectScoped }.count
    }

    var untrustedSkillsCount: Int {
        skills.filter { $0.skill.requiresTrust }.count
    }

    var shadowedSkillsCount: Int {
        skills.filter(\.isShadowed).count
    }

    var totalSkillsPromptTokens: Int {
        skills.filter(\.isActiveInPrompt).reduce(0) { $0 + $1.estimatedPromptTokens }
    }

    var initContextPercentOfWindow: Double {
        guard referenceContextWindow > 0 else { return 0 }
        return min(100, Double(activeInitContextTokens) / Double(referenceContextWindow) * 100.0)
    }
}

// MARK: - Analyzer

enum ProjectInsightsService {
    /// Context instruction filenames in exact `pi-rs` precedence order per directory.
    static let contextCandidates: [String] = [
        "AGENTS.override.md",
        "AGENTS.md",
        "AGENTS.MD",
        "CLAUDE.md",
        "CLAUDE.MD"
    ]

    /// Default reference context window when no live session reports a model window.
    static let defaultReferenceContextWindow = 200_000

    /// Exact `pi-rs` token estimation formula (`bytes.div_ceil(4)` in `pi-agent/src/context_usage.rs`).
    static func estimateTokens(utf8Bytes: Int) -> Int {
        guard utf8Bytes > 0 else { return 0 }
        return (utf8Bytes + 3) / 4
    }

    static func estimateTokens(text: String) -> Int {
        estimateTokens(utf8Bytes: text.utf8.count)
    }

    /// Exact XML `<skill>` prompt entry rendered by `pi-plugin-skills` (`format_skills_for_prompt`).
    static func renderedSkillPromptEntry(name: String, description: String, filePath: String) -> String {
        "  <skill>\n    <name>\(escapeXML(name))</name>\n    <description>\(escapeXML(description))</description>\n    <location>\(escapeXML(filePath))</location>\n  </skill>\n"
    }

    /// Runs a full read-only project or workspace analysis off the calling thread.
    static func analyze(
        project: ProjectGroup,
        workspacePreset: WorkspacePreset? = nil,
        projectSettings: ProjectSettings = ProjectSettings(),
        focusedRepositoryPath: String? = nil,
        runningSessionKeys: Set<String> = [],
        liveContextBudget: ContextBudgetSnapshot? = nil,
        gitExecutable: URL = URL(fileURLWithPath: "/usr/bin/git"),
        agentDirectory: URL = PiPaths.agentDirectory,
        homeDirectory: URL = PiPaths.home
    ) async -> ProjectInsightsReport {
        let trustService = ProjectTrustService(agentDirectory: agentDirectory)
        let gitService = GitStatusService(executable: gitExecutable)
        let discovery = GitRepositoryDiscoveryService(gitService: gitService)
        let gitWorkspace = await discovery.workspaceState(for: project.effectiveRoots)

        // Build unified list of roots/repositories to present & inspect.
        struct TargetRoot {
            var name: String
            var path: String
            var isPrimary: Bool
            var gitEntry: GitRepositoryEntry?
        }

        let targetRoots: [TargetRoot] = {
            if project.isMultiRoot {
                return project.effectiveRoots.map { root in
                    let canonical = CanonicalPath.of(root.path)
                    let gitEntry = gitWorkspace.repository(containingPath: canonical)
                        ?? gitWorkspace.repository(forRoot: canonical)
                    return TargetRoot(
                        name: root.name,
                        path: canonical,
                        isPrimary: root.isPrimary,
                        gitEntry: gitEntry
                    )
                }
            } else if gitWorkspace.isMultiRepository {
                // Non-Git parent folder with shallow-discovered child Git repos:
                // expose every child repo individually!
                return gitWorkspace.repositories.enumerated().map { idx, repo in
                    TargetRoot(
                        name: repo.displayName,
                        path: repo.rootPath,
                        isPrimary: idx == 0,
                        gitEntry: repo
                    )
                }
            } else {
                let primaryCanonical = CanonicalPath.of(project.launchDirectory)
                let gitEntry = gitWorkspace.activeRepository
                let label = gitEntry?.displayName ?? project.name
                return [
                    TargetRoot(
                        name: label,
                        path: primaryCanonical,
                        isPrimary: true,
                        gitEntry: gitEntry
                    )
                ]
            }
        }()

        let normalizedFocus = focusedRepositoryPath.map(CanonicalPath.of)
        let focusedTarget = normalizedFocus.flatMap { focus in
            targetRoots.first(where: { $0.path == focus })
        }

        let workspaceTrustAlways = workspacePreset?.settings?["defaultProjectTrust"]?.stringValue == "always"
        let workspaceSkillPaths = workspacePreset.map {
            PiSkillsService.configuredSkillPaths(from: $0, agentDirectory: agentDirectory)
        } ?? []

        // Compute per-repository summary cards for the workspace comparison table.
        var repoSummaries: [RepositoryInsightSummary] = []
        repoSummaries.reserveCapacity(targetRoots.count)
        for root in targetRoots {
            let repoTrustState = trustService.state(for: root.path)
            let repoTrusted = workspaceTrustAlways || trustService.effectiveTrust(cwd: root.path)
            let localItems = collectSingleRootContextItems(
                rootPath: root.path,
                rootName: root.name,
                rootTrusted: repoTrusted,
                includeGlobal: false,
                customProjectSystemPrompt: root.isPrimary ? projectSettings.systemPrompt : "",
                agentDirectory: agentDirectory
            )
            let localSkills = discoverSkillsAcrossRoots(
                roots: [(name: root.name, path: root.path, trusted: repoTrusted)],
                workspaceSkillPaths: [],
                hasWorkspacePreset: workspacePreset != nil,
                includeGlobal: false,
                agentDirectory: agentDirectory,
                homeDirectory: homeDirectory
            ).skills
            let localSkillTokens = localSkills.filter(\.isActiveInPrompt).reduce(0) { $0 + $1.estimatedPromptTokens }
            let localContextTokens = localItems.filter(\.isActive).reduce(0) { $0 + $1.estimatedTokens } + localSkillTokens
            let localMCP = readMCPServers(
                roots: [(name: root.name, path: root.path, trusted: repoTrusted)],
                includeGlobal: false,
                agentDirectory: agentDirectory
            )

            repoSummaries.append(RepositoryInsightSummary(
                name: root.name,
                path: root.path,
                isPrimary: root.isPrimary,
                isGitRepository: root.gitEntry != nil,
                branch: root.gitEntry?.branch,
                dirtyFileCount: root.gitEntry?.changedFileCount ?? 0,
                trustState: repoTrustState,
                effectiveTrusted: repoTrusted,
                initContextTokens: localContextTokens,
                instructionFileCount: localItems.filter { $0.category == .memoryFiles }.count,
                projectSkillCount: localSkills.count,
                mcpServerCount: localMCP.count
            ))
        }

        // Determine active scope (either focused single repo or whole workspace/project).
        let primaryPath = focusedTarget?.path ?? CanonicalPath.of(project.launchDirectory)
        let primaryTrustState = trustService.state(for: primaryPath)
        let primaryTrusted = workspaceTrustAlways || trustService.effectiveTrust(cwd: primaryPath)

        let activeScopeRoots: [(name: String, path: String, trusted: Bool)]
        if let focusedTarget {
            activeScopeRoots = [(focusedTarget.name, focusedTarget.path, primaryTrusted)]
        } else {
            activeScopeRoots = targetRoots.map { root in
                (root.name, root.path, workspaceTrustAlways || trustService.effectiveTrust(cwd: root.path))
            }
        }

        // 1. Collect initialization context items (memory/instruction files + prompts).
        var contextItems = collectScopeContextItems(
            primaryPath: primaryPath,
            primaryName: focusedTarget?.name ?? project.name,
            primaryTrusted: primaryTrusted,
            allScopeRoots: activeScopeRoots,
            workspacePreset: focusedTarget == nil ? workspacePreset : nil,
            customProjectSystemPrompt: projectSettings.systemPrompt,
            agentDirectory: agentDirectory
        )

        // 2. Discover skills across the active scope (workspace settings.skills + project roots + global).
        let skillScan = discoverSkillsAcrossRoots(
            roots: activeScopeRoots,
            workspaceSkillPaths: workspaceSkillPaths,
            hasWorkspacePreset: workspacePreset != nil,
            includeGlobal: true,
            agentDirectory: agentDirectory,
            homeDirectory: homeDirectory
        )
        let activeSkillItems = skillScan.skills.filter(\.isActiveInPrompt)
        if !activeSkillItems.isEmpty {
            let totalBytes = activeSkillItems.reduce(0) { $0 + $1.promptEntryBytes }
            let totalTokens = activeSkillItems.reduce(0) { $0 + $1.estimatedPromptTokens }
            let workspaceCount = activeSkillItems.filter { $0.skill.origin == .workspaceConfigured }.count
            let repoCount = activeSkillItems.filter { $0.skill.origin.isProjectScoped }.count
            let globalCount = activeSkillItems.count - workspaceCount - repoCount
            let subtitle: String
            if workspaceCount > 0 {
                subtitle = L10n.string("\(workspaceCount) workspace · \(repoCount) project · \(globalCount) global (model-visible)")
            } else {
                subtitle = L10n.string("\(repoCount) project · \(globalCount) global (model-visible)")
            }
            contextItems.append(InitContextItem(
                id: "skills-catalog-summary",
                category: .skillsCatalog,
                title: L10n.string("Skills Catalog (\(activeSkillItems.count) active)"),
                subtitle: subtitle,
                filePath: nil,
                rootName: nil,
                scope: (workspaceCount + repoCount) > 0 ? .workspace : .global,
                bytes: totalBytes,
                lineCount: activeSkillItems.count * 5,
                estimatedTokens: totalTokens,
                isActive: true,
                inactiveReason: nil
            ))
        }

        // 3. Collect MCP server declarations.
        let mcpServers = readMCPServers(
            roots: activeScopeRoots,
            includeGlobal: true,
            agentDirectory: agentDirectory
        )

        // Sort context items: active first, then largest estimated token footprint descending.
        contextItems.sort { lhs, rhs in
            if lhs.isActive != rhs.isActive { return lhs.isActive && !rhs.isActive }
            if lhs.estimatedTokens != rhs.estimatedTokens { return lhs.estimatedTokens > rhs.estimatedTokens }
            return lhs.title.localizedStandardCompare(rhs.title) == .orderedAscending
        }

        var tokensByCategory: [InitContextCategory: Int] = [:]
        var activeTotalTokens = 0
        for item in contextItems where item.isActive {
            tokensByCategory[item.category, default: 0] += item.estimatedTokens
            activeTotalTokens += item.estimatedTokens
        }

        // 4. Analyze sessions belonging to this project (filtered when focused on a specific repo if applicable).
        let sessionsSummary = analyzeSessions(
            project.sessions,
            focusedRepositoryPath: focusedTarget?.path,
            runningSessionKeys: runningSessionKeys
        )

        let refWindow = liveContextBudget?.contextWindow ?? defaultReferenceContextWindow

        return ProjectInsightsReport(
            projectID: project.id,
            projectName: project.name,
            projectPath: project.path,
            isWorkspace: project.isWorkspace,
            workspacePresetName: project.workspacePresetName,
            focusedRepositoryPath: focusedTarget?.path,
            focusedRepositoryName: focusedTarget?.name,
            repositories: repoSummaries,
            trustState: primaryTrustState,
            effectiveTrusted: primaryTrusted,
            contextItems: contextItems,
            activeInitContextTokens: activeTotalTokens,
            tokensByCategory: tokensByCategory,
            referenceContextWindow: refWindow,
            skills: skillScan.skills,
            enableSkillCommands: skillScan.enableSkillCommands,
            mcpServers: mcpServers,
            sessions: sessionsSummary,
            liveContextBudget: liveContextBudget,
            analyzedAt: Date()
        )
    }

    // MARK: - Instruction & Prompt Context Collection

    private static func collectSingleRootContextItems(
        rootPath: String,
        rootName: String,
        rootTrusted: Bool,
        includeGlobal: Bool,
        customProjectSystemPrompt: String,
        agentDirectory: URL
    ) -> [InitContextItem] {
        collectScopeContextItems(
            primaryPath: rootPath,
            primaryName: rootName,
            primaryTrusted: rootTrusted,
            allScopeRoots: [(rootName, rootPath, rootTrusted)],
            workspacePreset: nil,
            customProjectSystemPrompt: customProjectSystemPrompt,
            agentDirectory: agentDirectory,
            includeGlobal: includeGlobal
        )
    }

    private static func collectScopeContextItems(
        primaryPath: String,
        primaryName: String,
        primaryTrusted: Bool,
        allScopeRoots: [(name: String, path: String, trusted: Bool)],
        workspacePreset: WorkspacePreset?,
        customProjectSystemPrompt: String,
        agentDirectory: URL,
        includeGlobal: Bool = true
    ) -> [InitContextItem] {
        var items: [InitContextItem] = []
        var seenCanonicalFiles: Set<String> = []

        // A. Global instruction file (~/.pi/agent/AGENTS.md etc.)
        if includeGlobal, let globalContext = firstContextFile(in: agentDirectory) {
            let canonical = CanonicalPath.of(globalContext.url.path)
            if seenCanonicalFiles.insert(canonical).inserted {
                let rendered = "<project_instructions path=\"\(globalContext.url.path)\">\n\(globalContext.content)\n</project_instructions>"
                items.append(InitContextItem(
                    id: "mem::\(canonical)",
                    category: .memoryFiles,
                    title: globalContext.url.lastPathComponent,
                    subtitle: globalContext.url.path.abbreviatingHomeDirectory,
                    filePath: globalContext.url.path,
                    rootName: nil,
                    scope: .global,
                    bytes: rendered.utf8.count,
                    lineCount: countLines(globalContext.content),
                    estimatedTokens: estimateTokens(text: rendered),
                    isActive: true,
                    inactiveReason: nil
                ))
            }
        }

        // B. Ancestor chain from filesystem root (or git root) down to primaryPath
        for ancestorURL in ancestorChain(endingAt: URL(fileURLWithPath: primaryPath)) {
            guard let found = firstContextFile(in: ancestorURL) else { continue }
            let canonical = CanonicalPath.of(found.url.path)
            guard seenCanonicalFiles.insert(canonical).inserted else { continue }
            let rendered = "<project_instructions path=\"\(found.url.path)\">\n\(found.content)\n</project_instructions>"
            let isInPrimary = CanonicalPath.of(ancestorURL.path) == CanonicalPath.of(primaryPath)
            items.append(InitContextItem(
                id: "mem::\(canonical)",
                category: .memoryFiles,
                title: found.url.lastPathComponent,
                subtitle: found.url.path.abbreviatingHomeDirectory,
                filePath: found.url.path,
                rootName: isInPrimary ? primaryName : ancestorURL.lastPathComponent,
                scope: .repository,
                bytes: rendered.utf8.count,
                lineCount: countLines(found.content),
                estimatedTokens: estimateTokens(text: rendered),
                isActive: true,
                inactiveReason: nil
            ))
        }

        // C. Top-level instruction files in every supplemental / child root
        for root in allScopeRoots {
            let rootURL = URL(fileURLWithPath: root.path)
            guard let found = firstContextFile(in: rootURL) else { continue }
            let canonical = CanonicalPath.of(found.url.path)
            guard seenCanonicalFiles.insert(canonical).inserted else { continue }
            let rendered = "<project_instructions path=\"\(found.url.path)\">\n\(found.content)\n</project_instructions>"
            items.append(InitContextItem(
                id: "mem::\(canonical)",
                category: .memoryFiles,
                title: found.url.lastPathComponent,
                subtitle: found.url.path.abbreviatingHomeDirectory,
                filePath: found.url.path,
                rootName: root.name,
                scope: .repository,
                bytes: rendered.utf8.count,
                lineCount: countLines(found.content),
                estimatedTokens: estimateTokens(text: rendered),
                isActive: true,
                inactiveReason: nil
            ))
        }

        // D. Workspace preset inline instructions & instructionsFile (`workspaces.json`)
        if let preset = workspacePreset {
            if let inline = preset.instructions?.trimmingCharacters(in: .whitespacesAndNewlines), !inline.isEmpty {
                let rendered = "<workspace_instructions path=\"workspaces.json\">\n\(inline)\n</workspace_instructions>"
                items.append(InitContextItem(
                    id: "ws-inline::\(preset.name)",
                    category: .memoryFiles,
                    title: L10n.string("Workspace Instructions (workspaces.json)"),
                    subtitle: PiPaths.workspacesFile.path.abbreviatingHomeDirectory,
                    filePath: PiPaths.workspacesFile.path,
                    rootName: preset.name,
                    scope: .workspace,
                    bytes: rendered.utf8.count,
                    lineCount: countLines(inline),
                    estimatedTokens: estimateTokens(text: rendered),
                    isActive: true,
                    inactiveReason: nil
                ))
            }
            if let rawFile = preset.instructionsFile?.trimmingCharacters(in: .whitespacesAndNewlines), !rawFile.isEmpty {
                let resolvedPrimary = preset.resolvedPrimaryRoot(agentDirectory: agentDirectory)
                let expanded = rawFile.expandedTildePath
                let fileURL = expanded.isAbsolutePath
                    ? URL(fileURLWithPath: expanded)
                    : URL(fileURLWithPath: resolvedPrimary).appendingPathComponent(expanded)
                if let content = readTrimmedUTF8(at: fileURL) {
                    let rendered = "<workspace_instructions path=\"\(fileURL.path)\">\n\(content)\n</workspace_instructions>"
                    items.append(InitContextItem(
                        id: "ws-file::\(CanonicalPath.of(fileURL.path))",
                        category: .memoryFiles,
                        title: fileURL.lastPathComponent,
                        subtitle: fileURL.path.abbreviatingHomeDirectory,
                        filePath: fileURL.path,
                        rootName: preset.name,
                        scope: .workspace,
                        bytes: rendered.utf8.count,
                        lineCount: countLines(content),
                        estimatedTokens: estimateTokens(text: rendered),
                        isActive: true,
                        inactiveReason: nil
                    ))
                }
            }
        }

        // E. Prompt files: SYSTEM.md & APPEND_SYSTEM.md (project overrides global when trusted)
        for promptFileName in ["SYSTEM.md", "APPEND_SYSTEM.md"] {
            let projectFile = URL(fileURLWithPath: primaryPath)
                .appendingPathComponent(".pi", isDirectory: true)
                .appendingPathComponent(promptFileName)
            let globalFile = agentDirectory.appendingPathComponent(promptFileName)

            let projectContent = readTrimmedUTF8(at: projectFile)
            let globalContent = includeGlobal ? readTrimmedUTF8(at: globalFile) : nil

            let projectActive = projectContent != nil && primaryTrusted
            if let projectContent {
                items.append(InitContextItem(
                    id: "prompt-proj::\(CanonicalPath.of(projectFile.path))",
                    category: .systemPrompt,
                    title: ".pi/\(promptFileName)",
                    subtitle: projectFile.path.abbreviatingHomeDirectory,
                    filePath: projectFile.path,
                    rootName: primaryName,
                    scope: .repository,
                    bytes: projectContent.utf8.count,
                    lineCount: countLines(projectContent),
                    estimatedTokens: estimateTokens(text: projectContent),
                    isActive: projectActive,
                    inactiveReason: projectActive ? nil : L10n.string("Skipped until project is trusted")
                ))
            }
            if let globalContent {
                let shadowedByProject = projectActive
                items.append(InitContextItem(
                    id: "prompt-global::\(CanonicalPath.of(globalFile.path))",
                    category: .systemPrompt,
                    title: promptFileName,
                    subtitle: globalFile.path.abbreviatingHomeDirectory,
                    filePath: globalFile.path,
                    rootName: nil,
                    scope: .global,
                    bytes: globalContent.utf8.count,
                    lineCount: countLines(globalContent),
                    estimatedTokens: estimateTokens(text: globalContent),
                    isActive: !shadowedByProject,
                    inactiveReason: shadowedByProject ? L10n.string("Overridden by project .pi/\(promptFileName)") : nil
                ))
            }
        }

        // F. Pie per-project appended system prompt (`--append-system-prompt`)
        let customPrompt = customProjectSystemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !customPrompt.isEmpty {
            items.append(InitContextItem(
                id: "pie-custom-prompt::\(primaryPath)",
                category: .systemPrompt,
                title: L10n.string("Project System Prompt (Pie)"),
                subtitle: L10n.string("Passed via --append-system-prompt on new chats"),
                filePath: nil,
                rootName: primaryName,
                scope: .pieProject,
                bytes: customPrompt.utf8.count,
                lineCount: countLines(customPrompt),
                estimatedTokens: estimateTokens(text: customPrompt),
                isActive: true,
                inactiveReason: nil
            ))
        }

        return items
    }

    // MARK: - Multi-Root Skills Discovery

    private static func discoverSkillsAcrossRoots(
        roots: [(name: String, path: String, trusted: Bool)],
        workspaceSkillPaths: [String],
        hasWorkspacePreset: Bool,
        includeGlobal: Bool,
        agentDirectory: URL,
        homeDirectory: URL
    ) -> (skills: [SkillInsightItem], enableSkillCommands: Bool) {
        var result: [SkillInsightItem] = []
        var seenCanonicalFiles: Set<String> = []
        var seenActiveNames: Set<String> = []
        var enableSkillCommands = true

        // Pass 1 (Rank 0 — `SkillPrecedenceTier::ProjectConfig`):
        // Named workspace preset `settings.skills` paths (`workspaces.json`).
        if !workspaceSkillPaths.isEmpty {
            let wsScan = PiSkillsService.discover(
                projectPath: nil,
                projectTrusted: true,
                workspaceSkillPaths: workspaceSkillPaths,
                includeGlobal: false,
                agentDirectory: agentDirectory,
                homeDirectory: homeDirectory
            )
            enableSkillCommands = wsScan.enableSkillCommands
            for item in wsScan.skills where item.origin == .workspaceConfigured {
                let canonical = CanonicalPath.of(item.filePath)
                guard seenCanonicalFiles.insert(canonical).inserted else { continue }
                let shadowed = !seenActiveNames.insert(item.name).inserted
                result.append(makeSkillInsight(
                    skill: item,
                    rootName: nil,
                    rootPath: nil,
                    isShadowed: shadowed
                ))
            }
        }

        // Pass 2 (Rank 1 — `SkillPrecedenceTier::ProjectAuto`):
        // Project-scoped skills across each root in workspace order
        // (`.pi/skills`, ancestor `.agents/skills`, enclosing `<gitRoot>/.hermes/skills`).
        for root in roots {
            let discovered = PiSkillsService.discover(
                projectPath: root.path,
                projectTrusted: root.trusted,
                workspaceSkillPaths: [],
                includeGlobal: false,
                agentDirectory: agentDirectory,
                homeDirectory: homeDirectory
            )
            enableSkillCommands = discovered.enableSkillCommands
            for item in discovered.skills where item.origin.isProjectScoped {
                let canonical = CanonicalPath.of(item.filePath)
                guard seenCanonicalFiles.insert(canonical).inserted else { continue }
                let shadowed = item.requiresTrust ? false : !seenActiveNames.insert(item.name).inserted
                result.append(makeSkillInsight(
                    skill: item,
                    rootName: root.name,
                    rootPath: root.path,
                    isShadowed: shadowed
                ))
            }
        }

        // Pass 3 (Rank 2/3 — `UserConfig` & `UserAuto`):
        // Global and settings.json configured skills (deduplicated against workspace/project skills).
        if includeGlobal {
            let primary = roots.first
            let globalScan = PiSkillsService.discover(
                projectPath: hasWorkspacePreset ? nil : primary?.path,
                projectTrusted: primary?.trusted ?? false,
                workspaceSkillPaths: [],
                includeGlobal: true,
                agentDirectory: agentDirectory,
                homeDirectory: homeDirectory
            )
            enableSkillCommands = globalScan.enableSkillCommands
            for item in globalScan.skills where !item.origin.isWorkspaceOrProjectScoped {
                let canonical = CanonicalPath.of(item.filePath)
                guard seenCanonicalFiles.insert(canonical).inserted else { continue }
                let shadowed = !seenActiveNames.insert(item.name).inserted
                result.append(makeSkillInsight(
                    skill: item,
                    rootName: nil,
                    rootPath: nil,
                    isShadowed: shadowed
                ))
            }
        }

        return (result, enableSkillCommands)
    }

    private static func makeSkillInsight(
        skill: PiSkillsService.SkillItem,
        rootName: String?,
        rootPath: String?,
        isShadowed: Bool
    ) -> SkillInsightItem {
        let promptEntry = renderedSkillPromptEntry(
            name: skill.name,
            description: skill.description,
            filePath: skill.filePath
        )
        let entryBytes = promptEntry.utf8.count
        let fileSize = (try? FileManager.default.attributesOfItem(atPath: skill.filePath)[.size] as? NSNumber)?.intValue ?? 0
        return SkillInsightItem(
            skill: skill,
            rootName: rootName,
            rootPath: rootPath,
            promptEntryBytes: entryBytes,
            estimatedPromptTokens: estimateTokens(utf8Bytes: entryBytes),
            fileBytes: fileSize,
            isShadowed: isShadowed
        )
    }

    // MARK: - MCP Config Discovery (Read-Only)

    private static func readMCPServers(
        roots: [(name: String, path: String, trusted: Bool)],
        includeGlobal: Bool,
        agentDirectory: URL
    ) -> [MCPServerInsight] {
        var found: [MCPServerInsight] = []
        var seenFiles: Set<String> = []

        func loadMCPFile(_ url: URL, scope: InitContextItem.Scope, rootName: String?, active: Bool, reason: String?) {
            let canonical = CanonicalPath.of(url.path)
            guard seenFiles.insert(canonical).inserted,
                  let data = try? Data(contentsOf: url),
                  let json = try? JSONCoding.decode(data) else { return }
            let serversObj = json.object("mcpServers")?.objectValue
                ?? json.object("servers")?.objectValue
                ?? [:]
            for name in serversObj.keys.sorted() {
                found.append(MCPServerInsight(
                    name: name,
                    scope: scope,
                    sourcePath: url.path,
                    rootName: rootName,
                    isActive: active,
                    inactiveReason: reason
                ))
            }
        }

        for root in roots {
            let fileURL = URL(fileURLWithPath: root.path).appendingPathComponent(".pi/mcp.json")
            loadMCPFile(
                fileURL,
                scope: .repository,
                rootName: root.name,
                active: root.trusted,
                reason: root.trusted ? nil : L10n.string("Skipped until project is trusted")
            )
        }

        if includeGlobal {
            loadMCPFile(
                agentDirectory.appendingPathComponent("mcp.json"),
                scope: .global,
                rootName: nil,
                active: true,
                reason: nil
            )
        }
        return found
    }

    // MARK: - Session Aggregation

    private static func analyzeSessions(
        _ sessions: [SessionRef],
        focusedRepositoryPath: String?,
        runningSessionKeys: Set<String>
    ) -> SessionInsightSummary {
        let filtered: [SessionRef]
        if let focus = focusedRepositoryPath {
            let canonicalFocus = CanonicalPath.of(focus)
            let prefix = canonicalFocus.hasSuffix("/") ? canonicalFocus : canonicalFocus + "/"
            let matched = sessions.filter { session in
                let cwd = CanonicalPath.of(session.cwd)
                if cwd == canonicalFocus || cwd.hasPrefix(prefix) { return true }
                if let main = session.mainRepositoryRoot.map(CanonicalPath.of),
                   main == canonicalFocus { return true }
                return session.workspaceRoots.contains { CanonicalPath.of($0.path) == canonicalFocus }
            }
            // Fall back to all project sessions if no sessions carry repo-specific cwd/roots.
            filtered = matched.isEmpty ? sessions : matched
        } else {
            filtered = sessions
        }

        let now = Date()
        let cutoff7d = now.addingTimeInterval(-7 * 24 * 3600)
        let cutoff30d = now.addingTimeInterval(-30 * 24 * 3600)
        let fm = FileManager.default

        var entries: [SessionInsightEntry] = []
        entries.reserveCapacity(filtered.count)

        var totalMessages = 0
        var totalBytes: Int64 = 0
        var worktreeCount = 0
        var multiRootCount = 0
        var pinnedCount = 0
        var legacyV3Count = 0
        var runningCount = 0
        var count7d = 0
        var count30d = 0
        var lastActive: Date?

        for session in filtered {
            let bytes: Int64 = {
                if session.fileSize > 0 { return session.fileSize }
                if let path = session.filePath,
                   let attrs = try? fm.attributesOfItem(atPath: path),
                   let size = attrs[.size] as? NSNumber {
                    return size.int64Value
                }
                return 0
            }()
            let isRunning = runningSessionKeys.contains(session.controllerKey)
            if isRunning { runningCount += 1 }
            totalMessages += session.messageCount
            totalBytes += bytes
            if session.isWorktreeSession { worktreeCount += 1 }
            if session.isMultiRootSession { multiRootCount += 1 }
            if session.isPinned { pinnedCount += 1 }
            if session.formatVersion == .legacyV3 { legacyV3Count += 1 }
            if session.updatedAt >= cutoff7d { count7d += 1 }
            if session.updatedAt >= cutoff30d { count30d += 1 }
            if let existing = lastActive {
                if session.updatedAt > existing { lastActive = session.updatedAt }
            } else {
                lastActive = session.updatedAt
            }

            entries.append(SessionInsightEntry(
                session: session,
                fileBytes: bytes,
                isRunning: isRunning
            ))
        }

        let recent = entries.sorted { $0.session.updatedAt > $1.session.updatedAt }
        let largest = entries.sorted {
            if $0.fileBytes != $1.fileBytes { return $0.fileBytes > $1.fileBytes }
            return $0.session.messageCount > $1.session.messageCount
        }

        return SessionInsightSummary(
            totalSessions: filtered.count,
            runningSessions: runningCount,
            totalMessages: totalMessages,
            totalBytes: totalBytes,
            worktreeSessions: worktreeCount,
            multiRootSessions: multiRootCount,
            pinnedSessions: pinnedCount,
            legacyV3Sessions: legacyV3Count,
            sessionsLast7Days: count7d,
            sessionsLast30Days: count30d,
            lastActiveAt: lastActive,
            recentEntries: recent,
            largestEntries: largest
        )
    }

    // MARK: - File Helpers

    private static func ancestorChain(endingAt directory: URL) -> [URL] {
        var chain: [URL] = []
        var cursor = directory.standardizedFileURL
        while true {
            chain.append(cursor)
            let parent = cursor.deletingLastPathComponent().standardizedFileURL
            if parent.path == cursor.path || parent.path.isEmpty { break }
            cursor = parent
        }
        chain.reverse()
        return chain
    }

    private static func firstContextFile(in directory: URL) -> (url: URL, content: String)? {
        for name in contextCandidates {
            let url = directory.appendingPathComponent(name)
            if let content = readTrimmedUTF8(at: url) {
                return (url, content)
            }
        }
        return nil
    }

    private static func readTrimmedUTF8(at url: URL) -> String? {
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir),
              !isDir.boolValue,
              let data = try? Data(contentsOf: url),
              let raw = String(data: data, encoding: .utf8) else {
            return nil
        }
        let withoutBOM = raw.hasPrefix("\u{feff}") ? String(raw.dropFirst()) : raw
        let trimmed = withoutBOM.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func countLines(_ text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var count = 1
        for ch in text where ch == "\n" {
            count += 1
        }
        return count
    }

    private static func escapeXML(_ text: String) -> String {
        text
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
