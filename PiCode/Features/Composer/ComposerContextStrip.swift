//
//  ComposerContextStrip.swift
//  PiCode
//
//  The strip tucked behind the top of an empty chat's composer: where the
//  prompt will run — the project folder and the git branch. Both are dropdowns.
//  (A "Local / cloud" chip belongs here once there is a cloud to pick.)
//

import SwiftUI

struct ComposerContextStrip: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    @State private var showsProjects = false
    @State private var showsBranches = false
    @State private var branches: [String] = []

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        HStack(spacing: 10) {
            chip(
                controller.isMultiRootWorkspace ? "package" : "folder-02",
                controller.projectName,
                help: controller.isMultiRootWorkspace
                    ? controller.effectiveWorkspaceRoots.map(\.displayPath).joined(separator: "\n")
                    : controller.projectPath.abbreviatingHomeDirectory
            ) {
                showsProjects.toggle()
            }
            .popover(isPresented: $showsProjects, arrowEdge: .top) { projectPicker }

            if controller.gitWorkspace.hasAnyRepository, let activeRepo = controller.gitWorkspace.activeRepository,
               let branch = activeRepo.branch {
                let branchLabel: String = {
                    if controller.isWorktreeSession {
                        return L10n.string("Worktree · \(branch)")
                    }
                    if controller.gitWorkspace.isMultiRepository {
                        return "\(activeRepo.displayName) · \(branch)"
                    }
                    return branch
                }()
                let branchHelp: String = {
                    if controller.isWorktreeSession {
                        return L10n.string("Isolated Git worktree at \(controller.projectPath.abbreviatingHomeDirectory)")
                    }
                    if controller.gitWorkspace.isMultiRepository {
                        return L10n.string("\(activeRepo.displayName) (\(activeRepo.displayPath)) · \(controller.gitWorkspace.repositories.count) repositories")
                    }
                    return L10n.string("Current git branch")
                }()
                chip("git-branch", branchLabel, help: branchHelp) {
                    showsBranches.toggle()
                }
                .popover(isPresented: $showsBranches, arrowEdge: .top) {
                    branchPicker(repo: activeRepo, current: branch)
                }

                if !controller.isWorktreeSession {
                    ComposerWorktreeModeToggle(isWorktree: Binding(
                        get: { controller.prefersWorktreeOnFirstSend },
                        set: { controller.prefersWorktreeOnFirstSend = $0 }
                    ))
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .frame(height: ComposerMetrics.contextStripHeight)
    }

    // MARK: - Projects

    /// Folders and named multi-root workspaces that already have a chat on this
    /// harness, plus the active project.
    private var projectItems: [ContextPickerItem] {
        let harnessID = controller.harness.id
        let currentID = controller.groupingProjectID
        return state.projects
            .filter { $0.id == currentID || $0.isWorkspace || $0.sessions.contains { $0.harnessID == harnessID } }
            .map { project in
                ContextPickerItem(
                    id: project.id,
                    title: project.name,
                    subtitle: project.isMultiRoot ? L10n.string("\(project.effectiveRoots.count) folders") : nil,
                    systemImage: project.isWorkspace ? "package" : "folder-02",
                    isSelected: project.id == currentID
                )
            }
    }

    private var projectPicker: some View {
        ContextPickerPopover(
            searchPrompt: L10n.string("Search projects"),
            heading: nil,
            items: projectItems,
            actions: [
                ContextPickerAction(title: L10n.string("New Project…"), systemImage: "folder-add") {
                    state.run(.createProject)
                },
                ContextPickerAction(title: L10n.string("New Multi-Repo Workspace…"), systemImage: "package") {
                    state.run(.createWorkspace)
                },
                ContextPickerAction(title: L10n.string("Open Project Folder…"), systemImage: "folder-02") {
                    Task { await state.addProject() }
                }
            ],
            onSelect: { item in
                guard item.id != controller.groupingProjectID else { return }
                Task { await state.startNewSession(projectPath: item.id, harnessOverride: controller.harness) }
            },
            onDismiss: { showsProjects = false }
        )
    }

    // MARK: - Branches

    @ViewBuilder
    private func branchPicker(repo: GitRepositoryEntry, current: String) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.gitWorkspace.isMultiRepository {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 5) {
                        ForEach(controller.gitWorkspace.repositories) { candidate in
                            let isSelected = candidate.rootPath == repo.rootPath
                            Button {
                                controller.selectGitRepository(candidate.rootPath)
                                Task { branches = await controller.branches(in: candidate.rootPath) }
                            } label: {
                                HStack(spacing: 4) {
                                    Text(verbatim: candidate.displayName)
                                        .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                                    if candidate.changedFileCount > 0 {
                                        Text(verbatim: "\(candidate.changedFileCount)")
                                            .font(.system(size: 9.5, weight: .semibold).monospacedDigit())
                                            .foregroundStyle(AppTheme.accent)
                                    }
                                }
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3.5)
                                .background(
                                    Capsule().fill(isSelected ? AppTheme.accent.opacity(0.14) : Color.primary.opacity(0.05))
                                )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
                }
                Divider().padding(.horizontal, 8)
            }

            let dirty = repo.changedFileCount
            let items = branches.map { name in
                let dirtySubtitle: String? = if name == current && dirty > 0 {
                    dirty == 1
                        ? L10n.string("Uncommitted: 1 file")
                        : L10n.string("Uncommitted: \(dirty) files")
                } else {
                    nil
                }
                return ContextPickerItem(
                    id: name, title: name,
                    subtitle: dirtySubtitle,
                    systemImage: "git-branch",
                    isSelected: name == current)
            }
            let actions: [ContextPickerAction] = {
                if controller.isWorktreeSession {
                    return [
                        ContextPickerAction(title: L10n.string("Reveal Worktree in Finder"), systemImage: "folder-02") {
                            WorkspaceLauncher.reveal(controller.projectPath)
                        },
                        ContextPickerAction(title: L10n.string("Remove Worktree…"), systemImage: "delete-01") {
                            state.run(.removeWorktree)
                        }
                    ]
                } else {
                    return [
                        ContextPickerAction(title: L10n.string("New Worktree Chat…"), systemImage: "git-branch") {
                            state.run(.newWorktreeSession)
                        }
                    ]
                }
            }()

            ContextPickerPopover(
                searchPrompt: L10n.string("Search \(repo.displayName) branches"),
                heading: L10n.string("Branches · \(repo.displayName)"),
                items: items,
                actions: actions,
                onSelect: { item in
                    guard item.id != current else { return }
                    Task {
                        if let error = await controller.switchBranch(to: item.id, in: repo.rootPath) {
                            state.present(error: L10n.string("Could not switch to \(item.id): \(error)"))
                        }
                    }
                },
                onDismiss: { showsBranches = false }
            )
        }
        .task(id: repo.rootPath) {
            branches = await controller.branches(in: repo.rootPath)
        }
    }

    private func chip(_ systemImage: String, _ title: String, help: String, action: @escaping () -> Void) -> some View {
        ComposerContextStripChip(
            systemImage: systemImage,
            title: title,
            help: help,
            action: action
        )
    }
}

private struct ComposerContextStripChip: View {
    var systemImage: String
    var title: String
    var help: String
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5.5) {
                HugeIcon(name: systemImage, size: 12.5)
                    .foregroundStyle(isHovered ? AppTheme.composerControlText : AppTheme.composerControlIcon)
                Text(title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(isHovered ? AppTheme.composerControlText : AppTheme.composerControlTextSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                HugeIcon(name: "arrow-down-01", size: 9.5)
                    .foregroundStyle(AppTheme.composerControlIconMuted)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(isHovered ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .help(help)
    }
}

/// Compact one-click `Local ⇄ Worktree` toggle rendered in an empty Git session's
/// context strip so the user can arm an isolated Git worktree lazily on first send.
private struct ComposerWorktreeModeToggle: View {
    @Binding var isWorktree: Bool
    @State private var isHovered = false

    var body: some View {
        Button {
            isWorktree.toggle()
        } label: {
            HStack(spacing: 5.5) {
                HugeIcon(name: isWorktree ? "git-branch" : "folder-02", size: 12.5)
                    .foregroundStyle((isHovered || isWorktree) ? AppTheme.composerControlText : AppTheme.composerControlIcon)
                Text(isWorktree ? LocalizedStringKey("Worktree") : LocalizedStringKey("Local"))
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle((isHovered || isWorktree) ? AppTheme.composerControlText : AppTheme.composerControlTextSecondary)
            }
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(
                Capsule()
                    .fill(isHovered ? AppTheme.sidebarRowHighlight : .clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .pointerStyle(.link)
        .animation(.easeOut(duration: 0.12), value: isHovered)
        .animation(.easeOut(duration: 0.14), value: isWorktree)
        .help(
            isWorktree
                ? L10n.string("Armed: creates an isolated Git worktree when you send the first message. Click to switch back to Local.")
                : L10n.string("Running directly in this repository. Click to isolate this session in a new Git worktree on first send.")
        )
    }
}
