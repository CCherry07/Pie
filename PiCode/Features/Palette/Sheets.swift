//
//  Sheets.swift
//  PiCode
//
//  Modal confirmations. Every sheet that changes state does so by asking Pi —
//  PiCode never edits a session file directly.
//

import SwiftUI

// MARK: - Rename

struct RenameSessionSheet: View {
    @Bindable var state: AppState
    /// The chat to rename. `nil` means the session on screen, which is how the
    /// palette command names the active one.
    var session: SessionRef?
    var currentName: String
    var onFinish: () -> Void

    @State private var name = ""
    @State private var isSaving = false
    @FocusState private var isFocused: Bool

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: "Rename Session",
            message: "Pi stores the name in the session file, so other Pi clients see it too.",
            primaryTitle: isSaving ? "Saving…" : "Rename",
            isPrimaryDisabled: name.trimmingCharacters(in: .whitespaces).isEmpty || isSaving,
            onCancel: onFinish
        ) {
            save()
        } content: {
            TextField("Session name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($isFocused)
                .onAppear {
                    name = currentName
                    isFocused = true
                }
                .onSubmit { save() }
        }
    }

    private func save() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        Task {
            isSaving = true
            if let session {
                // A chat picked in the sidebar: rename that one, whether or not it
                // is the session on screen.
                await state.rename(session: session, to: trimmed)
            } else {
                await state.activeController?.setSessionName(trimmed)
            }
            isSaving = false
            onFinish()
        }
    }
}

// MARK: - Compact

struct CompactSessionSheet: View {
    @Bindable var state: AppState
    var onFinish: () -> Void

    @State private var instructions = ""
    @State private var isRunning = false

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: "Compact with Instructions",
            message: "Pi summarizes the conversation, keeping what you describe here. Your existing messages stay in the session file.",
            primaryTitle: isRunning ? "Compacting…" : "Compact",
            isPrimaryDisabled: isRunning,
            onCancel: onFinish
        ) {
            Task {
                isRunning = true
                await state.activeController?.compact(customInstructions: instructions.trimmingCharacters(in: .whitespacesAndNewlines))
                isRunning = false
                onFinish()
            }
        } content: {
            TextEditor(text: $instructions)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 120)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
        }
    }
}

// MARK: - Fork

struct ForkSessionSheet: View {
    @Bindable var state: AppState
    var onFinish: () -> Void

    @State private var selectedId: String?
    @State private var isForking = false

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: "Fork Session",
            message: "Forking starts a new session from a message in this conversation. The original session is left untouched.",
            primaryTitle: isForking ? "Forking…" : "Fork",
            isPrimaryDisabled: selectedId == nil || isForking,
            onCancel: onFinish
        ) {
            guard let selectedId else { return }
            Task {
                isForking = true
                await state.activeController?.fork(fromEntryId: selectedId)
                isForking = false
                onFinish()
            }
        } content: {
            Group {
                if forkPoints.isEmpty {
                    Text("Pi has not reported any forkable messages yet. Send a message first.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(forkPoints) { point in
                                Button {
                                    selectedId = point.entryId
                                } label: {
                                    HStack(alignment: .top, spacing: 8) {
                                        HugeIcon(name: selectedId == point.entryId ? "radio-button" : "circle")
                                            .foregroundStyle(selectedId == point.entryId ? AppTheme.accent : Color.secondary)
                                            .padding(.top, 1)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(point.text.oneLinePreview(limit: 200))
                                                .font(.callout)
                                                .multilineTextAlignment(.leading)
                                            Text(point.entryId)
                                                .font(.caption2.monospaced())
                                                .foregroundStyle(.tertiary)
                                        }
                                        Spacer(minLength: 0)
                                    }
                                    .padding(6)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(
                                        RoundedRectangle(cornerRadius: 6)
                                            .fill(selectedId == point.entryId ? AppTheme.accent.opacity(0.12) : .clear)
                                    )
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(minHeight: 160, maxHeight: 280)
                }
            }
        }
        .task {
            await state.activeController?.refreshForkPoints()
        }
    }

    private var forkPoints: [PiForkPoint] {
        state.activeController?.forkPoints ?? []
    }
}

// MARK: - Delete

struct DeleteSessionSheet: View {
    @Bindable var state: AppState
    var session: SessionRef
    var onFinish: () -> Void

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: "Delete Session?",
            verbatimMessage: message,
            primaryTitle: "Delete",
            primaryRole: .destructive,
            isPrimaryDisabled: session.filePath == nil,
            onCancel: onFinish
        ) {
            // The answer is the decision, so nothing here waits on it: the row is
            // already out of the sidebar and the file is unlinked before the sheet
            // goes, and only the rescan runs behind the window. A failure has no
            // sheet left to appear in, so it reports itself in the window's banner
            // (`AppState.delete`).
            state.delete(session: session)
            onFinish()
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if let path = session.filePath {
                    Text(path.abbreviatingHomeDirectory)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .lineLimit(3)
                        .truncationMode(.middle)
                }
                Text("Deleting removes the session's `.jsonl` file from disk and cannot be undone.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var message: String {
        session.filePath == nil
            ? L10n.string("This session has not been written to disk yet. Close it instead of deleting it.")
            : L10n.string("This permanently deletes \(session.displayName) from Pi's session folder.")
    }
}

// MARK: - Delete project

struct DeleteProjectSheet: View {
    @Bindable var state: AppState
    var project: ProjectGroup
    var onFinish: () -> Void

    @State private var deleteSessions = false
    @State private var moveFolderToTrash = false
    @State private var isDeleting = false

    private var trashEligibility: ProjectTrashEligibility {
        ProjectDeletionPolicy.trashEligibility(for: project.path)
    }

    private var fileBackedSessionCount: Int {
        project.sessions.filter { $0.filePath != nil }.count
    }

    private var hasAnySessions: Bool {
        !project.sessions.isEmpty
    }

    private var isDestructiveAction: Bool {
        deleteSessions || moveFolderToTrash
    }

    private var primaryTitle: LocalizedStringKey {
        if isDeleting { return "Deleting…" }
        if moveFolderToTrash { return "Move to Trash" }
        if deleteSessions { return "Delete" }
        return "Remove"
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: project.isWorkspace ? "Remove Workspace?" : "Delete Project?",
            verbatimMessage: project.isWorkspace
                ? L10n.string("Remove “\(project.name)” from ~/.pi/agent/workspaces.json and the sidebar. Your repository folders stay untouched on disk.")
                : L10n.string("Remove “\(project.name)” from the sidebar. Your local files stay on disk unless you opt in below."),
            primaryTitle: primaryTitle,
            primaryRole: isDestructiveAction ? .destructive : nil,
            isPrimaryDisabled: isDeleting,
            onCancel: onFinish
        ) {
            Task {
                isDeleting = true
                let options = ProjectDeletionOptions(
                    deleteSessions: deleteSessions && hasAnySessions,
                    moveFolderToTrash: !project.isWorkspace && moveFolderToTrash && trashEligibility == .allowed
                )
                let didProceed = await state.delete(project: project, options: options)
                isDeleting = false
                if didProceed {
                    onFinish()
                }
            }
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    HugeIcon(name: project.isWorkspace ? "package" : "folder-02", size: 18)
                        .foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: project.name)
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text(verbatim: project.isMultiRoot
                            ? L10n.string("\(project.effectiveRoots.count) folders · primary: \(project.path.abbreviatingHomeDirectory)")
                            : project.path.abbreviatingHomeDirectory)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .lineLimit(2)
                            .truncationMode(.middle)
                    }
                    Spacer(minLength: 4)
                    Text(sessionCountLabel)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(AppTheme.sidebarRowHighlight, in: Capsule())
                        .fixedSize()
                }
                .padding(10)
                .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(AppTheme.cardStroke, lineWidth: 1)
                )

                VStack(alignment: .leading, spacing: 10) {
                    Toggle(isOn: $deleteSessions) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Also delete session history")
                                .font(.callout.weight(.medium))
                            Text(verbatim: sessionOptionDetail)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .toggleStyle(.checkbox)
                    .disabled(!hasAnySessions || isDeleting)

                    if !project.isWorkspace {
                        Toggle(isOn: $moveFolderToTrash) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Move local project folder to Trash")
                                    .font(.callout.weight(.medium))
                                Text(verbatim: trashOptionDetail)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        .toggleStyle(.checkbox)
                        .disabled(trashEligibility != .allowed || isDeleting)
                    }
                }

                if isDestructiveAction {
                    HStack(alignment: .top, spacing: 8) {
                        HugeIcon(name: "alert-01", size: 14)
                            .foregroundStyle(.orange)
                            .padding(.top, 1)
                        Text(verbatim: warningText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .piGlassSurface(
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                        interactive: false,
                        tint: Color.orange.opacity(0.14),
                        fallbackFill: AppTheme.elevated,
                        fallbackStroke: Color.orange.opacity(0.4)
                    )
                }
            }
        }
    }

    private var sessionCountLabel: String {
        if project.sessions.isEmpty {
            return L10n.string("No sessions")
        }
        return project.sessions.count == 1
            ? L10n.string("1 session")
            : L10n.string("\(project.sessions.count) sessions")
    }

    private var sessionOptionDetail: String {
        if !hasAnySessions {
            return L10n.string("This project has no saved sessions.")
        }
        if fileBackedSessionCount > 0 {
            return L10n.string("Permanently removes \(fileBackedSessionCount) session file(s) from Pi's session folder and cannot be undone.")
        }
        return L10n.string("Hides \(project.sessions.count) session(s) from this project.")
    }

    private var trashOptionDetail: String {
        switch trashEligibility {
        case .allowed:
            return L10n.string("Moves the folder on disk to Finder Trash. You can restore it from Trash later.")
        case .protectedPath:
            return L10n.string("Protected system or home folders cannot be moved to Trash.")
        case .missing, .notDirectory:
            return L10n.string("This folder no longer exists on disk.")
        }
    }

    private var warningText: String {
        switch (deleteSessions, moveFolderToTrash) {
        case (true, true):
            return L10n.string("Session files will be permanently deleted, and the local project folder will be moved to Finder Trash.")
        case (true, false):
            return L10n.string("Deleting session files removes their `.jsonl` history from disk and cannot be undone.")
        case (false, true):
            return L10n.string("Running terminals and sessions in this folder will be stopped before moving it to Finder Trash.")
        case (false, false):
            return ""
        }
    }
}

// MARK: - Project settings

/// Edits PiCode's own per-project choices: the name the sidebar shows, the folder
/// new chats start in, and a system prompt appended to Pi for new sessions.
///
/// Nothing here rewrites a session or Pi's configuration. The name is a PiCode
/// label; the folder only affects chats started *after* the change (Pi keeps every
/// session in the folder it actually ran in); the system prompt is handed to Pi as
/// `--append-system-prompt` on the next launch.
struct ProjectSettingsSheet: View {
    @Bindable var state: AppState
    var project: ProjectGroup
    var onFinish: () -> Void

    @State private var name = ""
    @State private var directory = ""
    @State private var systemPrompt = ""
    @State private var harnessID: HarnessID = .pi
    @State private var provider = ""
    @State private var model = ""
    @State private var isSaving = false
    @State private var cachedProviderOptions: [String] = []
    @State private var cachedCustomModelsByProvider: [String: [String]] = [:]
    @State private var hasAppendSystemPromptFile = false

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: "Project Settings",
            message: "Stored on this Mac only. PiCode never writes Pi's configuration or edits session files.",
            primaryTitle: isSaving ? "Saving…" : "Save",
            isPrimaryDisabled: isSaving,
            onCancel: onFinish
        ) {
            Task {
                isSaving = true
                var settings = state.projectSettings(for: project)
                settings.name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                settings.directory = directory.trimmingCharacters(in: .whitespacesAndNewlines)
                if selectedDescriptor.capabilities.contains(.cliSystemPromptAppend) {
                    settings.systemPrompt = systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
                }
                settings.harness = harnessID
                settings.providerID = provider.isEmpty ? nil : provider
                settings.modelID = model.isEmpty ? nil : model
                await state.updateProjectSettings(settings, for: project)
                isSaving = false
                onFinish()
            }
        } content: {
            VStack(alignment: .leading, spacing: 16) {
                field("Name", caption: "Shown in the sidebar and header. Blank uses the folder name.") {
                    TextField(URL(fileURLWithPath: project.path).lastPathComponent, text: $name)
                        .textFieldStyle(.roundedBorder)
                }

                if project.isWorkspace {
                    field("Repositories & Folders", caption: "Synced with ~/.pi/agent/workspaces.json and shared with pi CLI / pi-daemon.") {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(project.effectiveRoots) { root in
                                HStack(spacing: 6) {
                                    HugeIcon(name: root.isPrimary ? "package" : "folder-02", size: 12)
                                        .foregroundStyle(root.isPrimary ? AppTheme.accent : Color.secondary)
                                    Text(verbatim: root.name)
                                        .font(.caption.weight(.medium))
                                    if root.isPrimary {
                                        Text("Primary")
                                            .font(.system(size: 9.5, weight: .semibold))
                                            .foregroundStyle(AppTheme.accent)
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(AppTheme.accent.opacity(0.12), in: Capsule())
                                    }
                                    Spacer(minLength: 4)
                                    Text(verbatim: root.displayPath)
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                            HStack(spacing: 8) {
                                Button("Edit Workspace Roots…") {
                                    onFinish()
                                    state.presentEditWorkspace(for: project)
                                }
                                .buttonStyle(.settingsPill)
                                Button("Reveal workspaces.json") {
                                    WorkspaceLauncher.reveal(PiPaths.workspacesFile.path)
                                }
                                .buttonStyle(.settingsPill)
                            }
                            .padding(.top, 2)
                        }
                        .padding(10)
                        .background(AppTheme.settingsCard, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    }
                } else {
                    field("Folder", caption: "New chats start here. Existing sessions keep the folder they ran in.") {
                        HStack(spacing: 8) {
                            TextField(project.path.abbreviatingHomeDirectory, text: $directory)
                                .textFieldStyle(.roundedBorder)
                            Button("Choose…") {
                                if let chosen = WorkspaceLauncher.chooseDirectory(prompt: L10n.string("Choose a folder for new chats")) {
                                    directory = chosen
                                }
                            }
                            .buttonStyle(.settingsPill)
                        }
                    }

                    field("Multi-Repo Workspace", caption: "Combine multiple repositories into one workspace synced with ~/.pi/agent/workspaces.json.") {
                        Button {
                            onFinish()
                            state.presentEditWorkspace(for: project)
                        } label: {
                            Label("Add Repositories / Save as Workspace…", huge: "package")
                                .font(.caption)
                        }
                        .buttonStyle(.settingsPill)
                    }
                }

                if state.harnesses.usableHarnesses.count > 1 {
                    field("Harness", caption: "Agent runtime new chats in this project use.") {
                        Dropdown(
                            selection: $harnessID,
                            options: state.harnesses.usableHarnesses.map { .init(label: $0.displayName, value: $0.id) }
                        )
                    }
                }

                if harnessID == .pi {
                    field("Provider and model", caption: "Optional Pi configuration. Other harnesses own separate provider catalogs.") {
                        VStack(alignment: .leading, spacing: 6) {
                            Dropdown(
                                selection: $provider,
                                options: [.init(label: L10n.string("Automatic"), value: "")]
                                    + providerOptions.map { .init(label: $0, value: $0) }
                            )
                            if !modelOptions.isEmpty {
                                Dropdown(
                                    selection: $model,
                                    options: [.init(label: L10n.string("Automatic"), value: "")]
                                        + modelOptions.map { .init(label: $0, value: $0) }
                                )
                            } else {
                                TextField("Model", text: $model, prompt: Text("provider/model"))
                                    .textFieldStyle(.roundedBorder)
                                    .font(.system(.caption, design: .monospaced))
                            }
                        }
                    }
                } else if let descriptor = state.harnesses.usableHarnesses.first(where: { $0.id == harnessID }) {
                    field("Provider and model", caption: "Configured independently by \(descriptor.displayName).") {
                        Text("Choose from \(descriptor.displayName)'s reported model catalog after starting the chat.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                if selectedDescriptor.capabilities.contains(.cliSystemPromptAppend) {
                    field("System prompt", caption: "Appended to the agent's system prompt for new sessions in this project.") {
                        TextEditor(text: $systemPrompt)
                            .font(.system(.body, design: .monospaced))
                            .frame(minHeight: 110)
                            .overlay(RoundedRectangle(cornerRadius: 6).stroke(.separator))
                    }
                } else {
                    field("System prompt", caption: "Per-project system prompt flags are not supported by \(selectedDescriptor.displayName). Place instructions in .pi/APPEND_SYSTEM.md inside the project folder.") {
                        HStack(spacing: 8) {
                            Text(verbatim: ".pi/APPEND_SYSTEM.md")
                                .font(.system(.caption, design: .monospaced))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 0)
                            if hasAppendSystemPromptFile {
                                Button("Reveal in Finder") {
                                    WorkspaceLauncher.reveal(appendSystemPromptFile.path)
                                }
                                .buttonStyle(.settingsPill)
                            }
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
                    }
                }
            }
            .onAppear {
                let settings = state.projectSettings(for: project)
                name = settings.name
                directory = settings.directory
                systemPrompt = settings.systemPrompt
                harnessID = settings.harness ?? state.preferences.defaultHarnessID
                provider = settings.providerID ?? ""
                model = settings.modelID ?? ""
            }
            .task(id: project.path) {
                let appendPromptPath = appendSystemPromptFile.path
                let activeProviders = Set(state.activeController?.availableModels.map(\.provider) ?? [])
                let loaded = await Task.detached(priority: .userInitiated) {
                    var ids = Set(PiProviderService.credentials().map(\.provider))
                    var customModels: [String: [String]] = [:]
                    for custom in PiProviderService.customProviders() {
                        ids.insert(custom.id)
                        customModels[custom.id] = custom.models.map(\.id)
                    }
                    ids.formUnion(activeProviders)
                    let exists = FileManager.default.fileExists(atPath: appendPromptPath)
                    return (ids.sorted(), customModels, exists)
                }.value
                cachedProviderOptions = loaded.0
                cachedCustomModelsByProvider = loaded.1
                hasAppendSystemPromptFile = loaded.2
            }
        }
    }

    private var selectedDescriptor: HarnessDescriptor {
        state.harnesses.descriptor(for: harnessID)
    }

    private var appendSystemPromptFile: URL {
        URL(fileURLWithPath: project.launchDirectory)
            .appendingPathComponent(".pi", isDirectory: true)
            .appendingPathComponent("APPEND_SYSTEM.md")
    }

    private var providerOptions: [String] {
        cachedProviderOptions
    }

    private var modelOptions: [String] {
        guard !provider.isEmpty else { return [] }
        var ids = cachedCustomModelsByProvider[provider] ?? []
        if let controller = state.activeController {
            ids.append(contentsOf: controller.availableModels.filter { $0.provider == provider }.map(\.id))
        }
        return Array(Set(ids)).sorted()
    }

    @ViewBuilder
    private func field<Content: View>(
        _ title: LocalizedStringKey,
        caption: LocalizedStringKey,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title)
                .font(.callout.weight(.medium))
            content()
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Worktree Creation & Cleanup

struct NewWorktreeSessionSheet: View {
    @Bindable var state: AppState
    var project: ProjectGroup
    var onFinish: () -> Void

    @State private var branchName = ""
    @State private var baseRef = ""
    @State private var availableBranches: [String] = []
    @State private var defaultBaseRef = "HEAD"
    @State private var discoveredRepos: [GitRepositoryEntry] = []
    @State private var selectedRepoRoots: Set<String> = []
    @State private var baseRefByRepoRoot: [String: String] = [:]
    @State private var setupScripts: [ProjectScriptDefinition] = []
    @State private var isProjectTrustedForScripts = false
    @State private var runSetupScripts = true
    @State private var isLoading = true
    @State private var isCreating = false
    @State private var errorMessage: String?
    @FocusState private var isBranchFocused: Bool

    @Environment(\.locale) private var locale

    private var isMultiRepo: Bool {
        discoveredRepos.count > 1
    }

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: isMultiRepo ? "New Multi-Repo Worktree Session" : "New Worktree Session",
            message: isMultiRepo
                ? "Creates isolated Git worktrees for the selected repositories while keeping unselected repositories mounted at their existing paths."
                : "Creates an isolated Git worktree so this chat can edit files and run commands in parallel without touching your main checkout.",
            primaryTitle: isCreating ? "Creating…" : (isMultiRepo ? "Create Worktrees" : "Create Worktree"),
            isPrimaryDisabled: isCreating || (isMultiRepo && selectedRepoRoots.isEmpty),
            onCancel: onFinish
        ) {
            create()
        } content: {
            VStack(alignment: .leading, spacing: 12) {
                if isMultiRepo {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Repositories to isolate (\(selectedRepoRoots.count)/\(discoveredRepos.count))")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 4)
                            Button(selectedRepoRoots.count == discoveredRepos.count ? "Deselect All" : "Select All") {
                                if selectedRepoRoots.count == discoveredRepos.count {
                                    selectedRepoRoots.removeAll()
                                } else {
                                    selectedRepoRoots = Set(discoveredRepos.map(\.rootPath))
                                }
                            }
                            .buttonStyle(.plain)
                            .font(.caption)
                            .foregroundStyle(AppTheme.accent)
                        }

                        ScrollView {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(discoveredRepos) { repo in
                                    let isSelected = selectedRepoRoots.contains(repo.rootPath)
                                    HStack(spacing: 8) {
                                        Toggle(isOn: Binding(
                                            get: { isSelected },
                                            set: { checked in
                                                if checked {
                                                    selectedRepoRoots.insert(repo.rootPath)
                                                } else {
                                                    selectedRepoRoots.remove(repo.rootPath)
                                                }
                                            }
                                        )) {
                                            VStack(alignment: .leading, spacing: 1) {
                                                HStack(spacing: 5) {
                                                    Text(verbatim: repo.displayName)
                                                        .font(.callout.weight(.medium))
                                                    if let branch = repo.branch, !branch.isEmpty {
                                                        Text(verbatim: branch)
                                                            .font(.system(size: 10.5, design: .monospaced))
                                                            .foregroundStyle(.secondary)
                                                            .padding(.horizontal, 5)
                                                            .padding(.vertical, 1)
                                                            .background(Color.primary.opacity(0.06), in: Capsule())
                                                    }
                                                }
                                                if let base = baseRefByRepoRoot[repo.rootPath], !base.isEmpty {
                                                    Text("Base: \(base)")
                                                        .font(.caption2)
                                                        .foregroundStyle(.tertiary)
                                                }
                                            }
                                        }
                                        .toggleStyle(.checkbox)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                                }
                            }
                        }
                        .frame(maxHeight: 160)
                    }
                }

                VStack(alignment: .leading, spacing: 5) {
                    Text(isMultiRepo ? "Branch name for isolated repositories (optional)" : "Branch name (optional)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField(
                        "Branch name",
                        text: $branchName,
                        prompt: Text("pie/<auto-generated>")
                    )
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.callout, design: .monospaced))
                    .focused($isBranchFocused)
                    .onSubmit { create() }
                }

                if !isMultiRepo {
                    VStack(alignment: .leading, spacing: 5) {
                        Text("Base ref")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        HStack(spacing: 8) {
                            TextField(
                                "Base ref",
                                text: $baseRef,
                                prompt: Text(defaultBaseRef)
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.system(.callout, design: .monospaced))

                            if !availableBranches.isEmpty {
                                Menu {
                                    ForEach(availableBranches.prefix(20), id: \.self) { branch in
                                        Button(branch) { baseRef = branch }
                                    }
                                } label: {
                                    Label("Pick", huge: "git-branch")
                                        .font(.caption)
                                }
                                .menuStyle(.borderlessButton)
                                .fixedSize()
                            }
                        }
                    }
                }

                if !setupScripts.isEmpty {
                    let names = setupScripts.map(\.name).joined(separator: ", ")
                    VStack(alignment: .leading, spacing: 4) {
                        Toggle(
                            L10n.string("Run setup script after creating worktree (\(names))"),
                            isOn: $runSetupScripts
                        )
                        .toggleStyle(.checkbox)
                        .disabled(!isProjectTrustedForScripts)
                        if !isProjectTrustedForScripts {
                            Label("Project is not trusted yet — setup scripts will be skipped until trusted.", huge: "shield-01")
                                .font(.caption)
                                .foregroundStyle(.orange)
                        }
                    }
                }

                if let errorMessage {
                    Label(verbatim: errorMessage, huge: "alert-01")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .task {
                isLoading = true
                let service = state.worktreeService
                let gitService = GitStatusService(executable: state.preferences.resolvedGitExecutableURL)
                let discovery = GitRepositoryDiscoveryService(gitService: gitService)
                let workspaceState = await discovery.workspaceState(for: project.effectiveRoots)
                discoveredRepos = workspaceState.repositories

                if discoveredRepos.count > 1 {
                    selectedRepoRoots = Set(discoveredRepos.map(\.rootPath))
                    var resolvedBases: [String: String] = [:]
                    for repo in discoveredRepos {
                        resolvedBases[repo.rootPath] = await service.resolveDefaultBaseRef(in: repo.rootPath)
                    }
                    baseRefByRepoRoot = resolvedBases
                }

                let primaryRepoDir = discoveredRepos.first?.rootPath ?? project.launchDirectory
                async let resolvedBase = service.resolveDefaultBaseRef(in: primaryRepoDir)
                async let branches = gitService.branches(directory: primaryRepoDir)
                defaultBaseRef = await resolvedBase
                availableBranches = await branches
                let scriptsCfg = state.projectScriptsService.loadConfiguration(projectRoot: project.launchDirectory)
                setupScripts = scriptsCfg.worktree.autoRunSetup ? scriptsCfg.setupScripts : []
                isProjectTrustedForScripts = state.projectScriptsService.isTrustedToRunScripts(projectRoot: project.launchDirectory)
                runSetupScripts = isProjectTrustedForScripts && !setupScripts.isEmpty
                if baseRef.isEmpty {
                    baseRef = defaultBaseRef
                }
                isLoading = false
                isBranchFocused = true
            }
        }
    }

    private func create() {
        guard !isCreating else { return }
        isCreating = true
        errorMessage = nil
        let chosenBranch = branchName.trimmingCharacters(in: .whitespacesAndNewlines)
        let chosenBase = baseRef.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            let ok: Bool
            if isMultiRepo {
                let targets: [GitWorktreeService.MultiRepoWorktreeTarget] = discoveredRepos
                    .filter { selectedRepoRoots.contains($0.rootPath) }
                    .map { repo in
                        GitWorktreeService.MultiRepoWorktreeTarget(
                            repoDisplayName: repo.displayName,
                            repoDirectory: repo.rootPath,
                            branchName: chosenBranch.isEmpty ? nil : chosenBranch,
                            baseRef: baseRefByRepoRoot[repo.rootPath]
                        )
                    }
                let allRoots: [WorkspaceRootDescriptor] = project.isMultiRoot
                    ? project.effectiveRoots
                    : discoveredRepos.enumerated().map { idx, repo in
                        WorkspaceRootDescriptor(
                            id: idx == 0 ? "primary" : ProjectIdentity.sanitizeRootID(repo.displayName),
                            name: repo.displayName,
                            path: repo.rootPath,
                            isPrimary: idx == 0
                        )
                    }
                ok = await state.startNewMultiRepoWorktreeSession(
                    project: project,
                    targets: targets,
                    allProjectRoots: allRoots,
                    runSetupScripts: runSetupScripts
                )
            } else {
                let targetDir = discoveredRepos.first?.rootPath ?? project.launchDirectory
                ok = await state.startNewWorktreeSession(
                    projectPath: targetDir,
                    workspacePresetName: project.workspacePresetName,
                    workspaceRoots: project.effectiveRoots,
                    branchName: chosenBranch.isEmpty ? nil : chosenBranch,
                    baseRef: chosenBase.isEmpty ? nil : chosenBase,
                    runSetupScripts: runSetupScripts
                )
            }
            isCreating = false
            if ok {
                onFinish()
            } else if let banner = state.errorBanner {
                errorMessage = banner
            }
        }
    }
}

struct RemoveWorktreeSheet: View {
    @Bindable var state: AppState
    var session: SessionRef
    var onFinish: () -> Void

    @State private var safety: GitWorktreeRemovalSafety?
    @State private var groupRecord: WorktreeGroupRecord?
    @State private var groupSafeties: [WorktreeGroupMemberSafety] = []
    @State private var isAuditing = true
    @State private var deleteLocalBranch = false
    @State private var forceRemove = false
    @State private var cleanupScripts: [ProjectScriptDefinition] = []
    @State private var isProjectTrustedForScripts = false
    @State private var runCleanupScripts = true
    @State private var isRemoving = false
    @State private var errorMessage: String?

    @Environment(\.locale) private var locale

    private var isMultiMemberGroup: Bool {
        (groupRecord?.members.count ?? 0) > 1
    }

    private var needsForce: Bool {
        if isMultiMemberGroup {
            return groupSafeties.contains { $0.safety.existsOnDisk && !$0.safety.isClean }
        }
        guard let safety else { return false }
        return safety.existsOnDisk && !safety.isClean
    }

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: isMultiMemberGroup ? "Remove Worktree Group" : "Remove Worktree",
            message: isMultiMemberGroup
                ? "Deletes all linked Git worktree folders created for this multi-repo session. The session transcript remains in the sidebar unless you also delete the chat."
                : "Deletes the linked Git worktree folder on disk. The session transcript remains in the sidebar unless you also delete the chat.",
            primaryTitle: isRemoving ? "Removing…" : (isMultiMemberGroup ? "Remove All Worktrees" : "Remove Worktree"),
            primaryRole: .destructive,
            isPrimaryDisabled: isAuditing || isRemoving || (needsForce && !forceRemove),
            onCancel: onFinish
        ) {
            remove()
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if !isMultiMemberGroup {
                    Text(session.cwd.abbreviatingHomeDirectory)
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                if isAuditing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Inspecting worktree status…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if isMultiMemberGroup {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(groupSafeties) { entry in
                                HStack(spacing: 8) {
                                    HugeIcon(
                                        name: entry.safety.isClean ? "checkmark-circle-01" : "alert-01",
                                        size: 13
                                    )
                                    .foregroundStyle(entry.safety.isClean ? .green : .orange)
                                    VStack(alignment: .leading, spacing: 1) {
                                        HStack(spacing: 5) {
                                            Text(verbatim: entry.member.repoDisplayName)
                                                .font(.callout.weight(.medium))
                                            Text(verbatim: entry.member.branch)
                                                .font(.system(size: 10.5, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                        }
                                        if !entry.safety.existsOnDisk {
                                            Text("Missing on disk (will prune Git metadata)")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        } else if !entry.safety.isClean {
                                            Text(verbatim: L10n.string("Uncommitted: \(entry.safety.uncommittedFileCount) · Unpushed: \(entry.safety.unpushedCommitCount)"))
                                                .font(.caption2)
                                                .foregroundStyle(.orange)
                                        } else {
                                            Text("Clean")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                        }
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 8)
                                .padding(.vertical, 5)
                                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
                            }
                        }
                    }
                    .frame(maxHeight: 160)

                    if needsForce {
                        Toggle("Force remove all worktrees and discard uncommitted work", isOn: $forceRemove)
                            .toggleStyle(.checkbox)
                    }

                    Toggle("Also delete local worktree branches", isOn: $deleteLocalBranch)
                        .toggleStyle(.checkbox)
                } else if let safety {
                    if !safety.existsOnDisk {
                        Label("This worktree directory is already missing from disk. Proceeding will prune stale Git metadata.", huge: "alert-01")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    } else if safety.isClean {
                        Label("Worktree is clean — no uncommitted files or unpushed commits.", huge: "checkmark-circle-01")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        VStack(alignment: .leading, spacing: 6) {
                            Label(
                                verbatim: L10n.string("Uncommitted files: \(safety.uncommittedFileCount) · Unpushed commits: \(safety.unpushedCommitCount)"),
                                huge: "alert-01"
                            )
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.orange)

                            Toggle("Force remove and discard uncommitted work", isOn: $forceRemove)
                                .toggleStyle(.checkbox)
                        }
                    }

                    if let branch = safety.branch, !branch.isEmpty {
                        Toggle(L10n.string("Also delete local branch “\(branch)”"), isOn: $deleteLocalBranch)
                            .toggleStyle(.checkbox)
                    }

                    if safety.existsOnDisk, !cleanupScripts.isEmpty {
                        let names = cleanupScripts.map(\.name).joined(separator: ", ")
                        VStack(alignment: .leading, spacing: 4) {
                            Toggle(
                                L10n.string("Run cleanup script before removing (\(names))"),
                                isOn: $runCleanupScripts
                            )
                            .toggleStyle(.checkbox)
                            .disabled(!isProjectTrustedForScripts)
                            if !isProjectTrustedForScripts {
                                Label("Project is not trusted yet — cleanup scripts will be skipped.", huge: "shield-01")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                    }
                }

                if let errorMessage {
                    Label(verbatim: errorMessage, huge: "alert-01")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .task {
                isAuditing = true
                if let group = state.worktreeGroupStore.load(primaryWorktreePath: session.cwd),
                   group.members.count > 1 {
                    groupRecord = group
                    groupSafeties = await state.worktreeService.inspectGroupRemovalSafety(members: group.members)
                } else {
                    safety = await state.worktreeService.inspectRemovalSafety(worktreePath: session.cwd)
                }
                let mainRoot = session.mainRepositoryRoot ?? session.cwd
                let scriptsCfg = state.projectScriptsService.loadConfiguration(projectRoot: mainRoot)
                cleanupScripts = scriptsCfg.worktree.autoRunCleanup ? scriptsCfg.cleanupScripts : []
                isProjectTrustedForScripts = state.projectScriptsService.isTrustedToRunScripts(projectRoot: mainRoot)
                runCleanupScripts = isProjectTrustedForScripts && !cleanupScripts.isEmpty
                isAuditing = false
            }
        }
    }

    private func remove() {
        guard !isRemoving else { return }
        isRemoving = true
        errorMessage = nil
        Task {
            if let error = await state.removeWorktree(
                for: session,
                force: forceRemove,
                deleteBranch: deleteLocalBranch,
                runCleanupScripts: runCleanupScripts
            ) {
                errorMessage = error
                isRemoving = false
            } else {
                isRemoving = false
                onFinish()
            }
        }
    }
}

// MARK: - Turn Checkpoint Restore

struct RestoreCheckpointSheet: View {
    @Bindable var state: AppState
    var pending: AppState.PendingCheckpointRestore
    var onFinish: () -> Void

    @State private var preview: CheckpointRestorePreview?
    @State private var isLoading = true
    @State private var isRestoring = false
    @State private var forkConversation = false
    @State private var errorMessage: String?

    @Environment(\.locale) private var locale

    private var controller: PiSessionController? {
        state.controllers[pending.controllerKey] ?? state.activeController
    }

    var body: some View {
        let _ = locale
        SheetScaffold(
            title: "Restore Files to Checkpoint",
            message: "Restores workspace files to the exact snapshot captured before this turn. A safety snapshot is recorded automatically so you can undo immediately.",
            primaryTitle: isRestoring ? "Restoring…" : "Restore Files",
            primaryRole: .destructive,
            isPrimaryDisabled: isLoading || isRestoring || (preview?.isNoOp ?? true),
            onCancel: onFinish
        ) {
            performRestore()
        } content: {
            VStack(alignment: .leading, spacing: 10) {
                if !pending.checkpoint.promptPreview.isEmpty {
                    Text(verbatim: "“\(pending.checkpoint.promptPreview)”")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }

                if isLoading {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Computing workspace delta…")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                    }
                } else if let preview {
                    if preview.headChangedSinceCheckpoint {
                        Label(
                            "Git HEAD moved since this checkpoint. Restoring updates files on disk without resetting Git commits.",
                            huge: "alert-01"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if preview.concurrentActiveSessionCount > 0 {
                        Label(
                            verbatim: L10n.string("\(preview.concurrentActiveSessionCount) other active session(s) are running in this directory. Restoring will affect their files."),
                            huge: "alert-01"
                        )
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if !pending.checkpoint.skippedLargeUntrackedPaths.isEmpty {
                        Label(
                            verbatim: L10n.string("\(pending.checkpoint.skippedLargeUntrackedPaths.count) large untracked file(s) were skipped during capture and will not be touched."),
                            huge: "alert-01"
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    }

                    if preview.changes.isEmpty {
                        Label("Workspace files already match this checkpoint.", huge: "checkmark-circle-01")
                            .font(.callout)
                            .foregroundStyle(.green)
                    } else {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(preview.changes) { entry in
                                    HStack(spacing: 8) {
                                        Text(badgeText(for: entry.kind))
                                            .font(.system(size: 10, weight: .semibold, design: .monospaced))
                                            .foregroundStyle(badgeColor(for: entry.kind))
                                            .frame(width: 56, alignment: .leading)
                                        Text(verbatim: entry.displayPath)
                                            .font(.system(size: 12, design: .monospaced))
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .padding(8)
                        }
                        .frame(maxHeight: 190)
                        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 1))
                    }

                    if pending.checkpoint.forkEntryId != nil {
                        Toggle("Also fork conversation back to this message", isOn: $forkConversation)
                            .toggleStyle(.checkbox)
                    }
                }

                if let errorMessage {
                    Label(verbatim: errorMessage, huge: "alert-01")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .task {
                await loadPreview()
            }
        }
    }

    private func badgeText(for kind: CheckpointDiffEntry.ChangeKind) -> String {
        switch kind {
        case .recreate: return L10n.string("RESTORE")
        case .restore: return L10n.string("REVERT")
        case .remove: return L10n.string("DELETE")
        }
    }

    private func badgeColor(for kind: CheckpointDiffEntry.ChangeKind) -> Color {
        switch kind {
        case .recreate: return AppTheme.diffAddedAccent
        case .restore: return .orange
        case .remove: return AppTheme.diffRemovedAccent
        }
    }

    private func loadPreview() async {
        guard let controller else {
            errorMessage = L10n.string("Session is no longer active.")
            isLoading = false
            return
        }
        isLoading = true
        let concurrent = state.concurrentActiveSessions(
            sharingDirectories: pending.checkpoint.trackedDirectories,
            excluding: pending.controllerKey
        )
        do {
            preview = try await controller.previewRestore(
                checkpoint: pending.checkpoint,
                concurrentActiveSessionCount: concurrent
            )
        } catch {
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func performRestore() {
        guard let controller, !isRestoring else { return }
        isRestoring = true
        errorMessage = nil
        Task {
            do {
                let result = try await controller.restoreFiles(
                    to: pending.checkpoint,
                    forkConversation: forkConversation
                )
                isRestoring = false
                let count = result.allTouchedPaths.count
                state.showToast(
                    count == 1
                        ? L10n.string("Restored 1 file to checkpoint")
                        : L10n.string("Restored \(count) files to checkpoint"),
                    actionTitle: result.hasUndoSnapshot ? L10n.string("Undo") : nil
                ) { [weak controller, weak state] in
                    guard let controller else { return }
                    Task {
                        do {
                            let undone = try await controller.undoLastCheckpointRestore()
                            state?.showToast(
                                L10n.string("Undid checkpoint restore (\(undone.allTouchedPaths.count) file(s))")
                            )
                        } catch {
                            state?.present(error: error.localizedDescription)
                        }
                    }
                }
                onFinish()
            } catch {
                errorMessage = error.localizedDescription
                isRestoring = false
            }
        }
    }
}

// MARK: - Shared shell

/// A consistent sheet frame: title, explanation, content, cancel + confirm.
struct SheetScaffold<Content: View>: View {
    var title: DisplayText
    var message: DisplayText
    var primaryTitle: DisplayText
    var primaryRole: ButtonRole?
    var isPrimaryDisabled: Bool
    var onCancel: () -> Void
    var onPrimary: () -> Void
    @ViewBuilder var content: () -> Content

    init(
        title: LocalizedStringKey,
        message: LocalizedStringKey,
        primaryTitle: LocalizedStringKey,
        primaryRole: ButtonRole? = nil,
        isPrimaryDisabled: Bool = false,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = .localized(title)
        self.message = .localized(message)
        self.primaryTitle = .localized(primaryTitle)
        self.primaryRole = primaryRole
        self.isPrimaryDisabled = isPrimaryDisabled
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.content = content
    }

    init(
        title: LocalizedStringKey,
        verbatimMessage message: String,
        primaryTitle: LocalizedStringKey,
        primaryRole: ButtonRole? = nil,
        isPrimaryDisabled: Bool = false,
        onCancel: @escaping () -> Void,
        onPrimary: @escaping () -> Void,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = .localized(title)
        self.message = .verbatim(message)
        self.primaryTitle = .localized(primaryTitle)
        self.primaryRole = primaryRole
        self.isPrimaryDisabled = isPrimaryDisabled
        self.onCancel = onCancel
        self.onPrimary = onPrimary
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                title.text
                    .font(.title3.weight(.semibold))
                message.text
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            content()

            HStack {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel, action: onCancel)
                    .buttonStyle(.settingsPill)
                    .keyboardShortcut(.cancelAction)
                if primaryRole == .destructive {
                    Button(role: .destructive, action: onPrimary) { primaryTitle.text }
                        .buttonStyle(.settingsPillDestructive)
                        .disabled(isPrimaryDisabled)
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button(role: primaryRole, action: onPrimary) { primaryTitle.text }
                        .buttonStyle(.settingsPillProminent)
                        .disabled(isPrimaryDisabled)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 420, maxWidth: 520)
    }
}
