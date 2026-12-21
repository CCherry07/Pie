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
        HStack(spacing: 22) {
            chip("folder-02", controller.projectName, help: controller.projectPath.abbreviatingHomeDirectory) {
                showsProjects.toggle()
            }
            .popover(isPresented: $showsProjects, arrowEdge: .top) { projectPicker }

            if controller.git.isRepository, let branch = controller.git.branch {
                let branchLabel = controller.isWorktreeSession
                    ? L10n.string("Worktree · \(branch)")
                    : branch
                let branchHelp = controller.isWorktreeSession
                    ? L10n.string("Isolated Git worktree at \(controller.projectPath.abbreviatingHomeDirectory)")
                    : L10n.string("Current git branch")
                chip("git-branch", branchLabel, help: branchHelp) {
                    showsBranches.toggle()
                }
                .popover(isPresented: $showsBranches, arrowEdge: .top) { branchPicker(current: branch) }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 16)
        .frame(height: ComposerMetrics.contextStripHeight)
    }

    // MARK: - Projects

    /// Folders that already have a chat on this chat's harness, plus the folder
    /// the chat is in.
    private var projectItems: [ContextPickerItem] {
        let harnessID = controller.harness.id
        let current = CanonicalPath.of(controller.projectPath)
        return state.projects
            .filter { $0.path == current || $0.sessions.contains { $0.harnessID == harnessID } }
            .map { ContextPickerItem(id: $0.path, title: $0.name, systemImage: "folder-02",
                                     isSelected: $0.path == current) }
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
                ContextPickerAction(title: L10n.string("Open Project Folder…"), systemImage: "folder-02") {
                    Task { await state.addProject() }
                }
            ],
            onSelect: { item in
                guard item.id != CanonicalPath.of(controller.projectPath) else { return }
                Task { await state.startNewSession(projectPath: item.id, harnessOverride: controller.harness) }
            },
            onDismiss: { showsProjects = false }
        )
    }

    // MARK: - Branches

    private func branchPicker(current: String) -> some View {
        let dirty = controller.git.changes.count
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
        let actions: [ContextPickerAction]
        if controller.isWorktreeSession {
            actions = [
                ContextPickerAction(title: L10n.string("Reveal Worktree in Finder"), systemImage: "folder-02") {
                    WorkspaceLauncher.reveal(controller.projectPath)
                },
                ContextPickerAction(title: L10n.string("Remove Worktree…"), systemImage: "delete-01") {
                    state.run(.removeWorktree)
                }
            ]
        } else {
            actions = [
                ContextPickerAction(title: L10n.string("New Worktree Chat…"), systemImage: "git-branch") {
                    state.run(.newWorktreeSession)
                }
            ]
        }
        return ContextPickerPopover(
            searchPrompt: L10n.string("Search \(controller.projectName) branches"),
            heading: L10n.string("Branches"),
            items: items,
            actions: actions,
            onSelect: { item in
                guard item.id != current else { return }
                Task {
                    if let error = await controller.switchBranch(to: item.id) {
                        state.present(error: L10n.string("Could not switch to \(item.id): \(error)"))
                    }
                }
            },
            onDismiss: { showsBranches = false }
        )
        .task { branches = await controller.branches() }
    }

    private func chip(_ systemImage: String, _ title: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                HugeIcon(name: systemImage)
                    .font(.system(size: 12.5, weight: .regular))
                Text(title)
                    .font(.system(size: 13.5))
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }
}
