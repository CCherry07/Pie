//
//  GitSettingsView.swift
//  PiCode
//
//  Git environment configuration, consolidated Diff viewer defaults, hunk safety
//  confirmations, and active repository identity inspection.
//

import AppKit
import SwiftUI

struct GitSettingsView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale

    @State private var envInfo: GitEnvironmentInfo?
    @State private var isCheckingGit = false
    @State private var ghEnvInfo: GitHubEnvironmentInfo?
    @State private var isCheckingGH = false
    @State private var repoIdentity: GitRepositoryIdentity?
    @State private var discoveredRepos: [GitRepositoryDiscoveryService.CandidateCheckout] = []
    @State private var selectedRepoRoot: String = ""
    @State private var isLoadingRepo = false
    @State private var isEditingIdentity = false
    @State private var statusMessage: String?
    @State private var errorMessage: String?

    private var activeGitService: GitStatusService {
        GitStatusService(
            executable: state.preferences.resolvedGitExecutableURL,
            maxDiffBytes: state.preferences.gitMaxDiffBytes
        )
    }

    var body: some View {
        let _ = locale

        SettingsPage {
            worktreeAndCheckpointSection
            diffDefaultsSection
            safetySection
            gitEnvironmentSection
            gitHubCLISection
            currentRepositorySection

            if let statusMessage {
                Label(verbatim: statusMessage, huge: "checkmark-circle-01")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if let errorMessage {
                Label(verbatim: errorMessage, huge: "alert-01")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .textSelection(.enabled)
            }
        }
        .task {
            await refreshGitEnvironment()
            await refreshGitHubEnvironment()
            await refreshRepositoryIdentity()
        }
        .onChange(of: state.selectedProjectID) { _, _ in
            selectedRepoRoot = ""
            Task { await refreshRepositoryIdentity() }
        }
        .onChange(of: state.selectedProjectPath) { _, _ in
            selectedRepoRoot = ""
            Task { await refreshRepositoryIdentity() }
        }
        .onChange(of: selectedRepoRoot) { _, newValue in
            guard !newValue.isEmpty else { return }
            Task { await loadIdentity(for: newValue) }
        }
        .sheet(isPresented: $isEditingIdentity) {
            if let identity = repoIdentity {
                EditLocalGitIdentitySheet(
                    projectPath: identity.root,
                    identity: identity,
                    gitService: activeGitService
                ) { error in
                    if let error {
                        errorMessage = error
                        statusMessage = nil
                    } else {
                        errorMessage = nil
                        statusMessage = L10n.string("Updated local Git identity.")
                        Task { await loadIdentity(for: identity.root) }
                    }
                }
            }
        }
    }

    // MARK: - Sections

    private var worktreeAndCheckpointSection: some View {
        SettingsSection("Worktrees & Checkpoints") {
            SettingsRow(
                "Default workspace for new chats",
                detail: "Run new Git sessions directly in the project folder or isolate each chat in its own Git worktree."
            ) {
                Dropdown(
                    selection: Binding(
                        get: { state.preferences.defaultNewSessionWorkspaceMode },
                        set: {
                            state.preferences.defaultNewSessionWorkspaceMode = $0
                            state.preferences.persist()
                        }
                    ),
                    values: NewSessionWorkspaceMode.allCases,
                    label: { $0.label }
                )
            }

            SettingsRow(
                "Initialize submodules in new worktrees",
                detail: "Automatically run git submodule update --init --recursive when creating a session worktree."
            ) {
                Toggle("", isOn: Binding(
                    get: { state.preferences.worktreeCheckoutSubmodules },
                    set: {
                        state.preferences.worktreeCheckoutSubmodules = $0
                        state.preferences.persist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            SettingsRow(
                "Capture turn file checkpoints",
                detail: "Store hidden Git-ref snapshots before and after agent turns so you can restore files cleanly without touching git log."
            ) {
                Toggle("", isOn: Binding(
                    get: { state.preferences.checkpointEnabled },
                    set: {
                        state.preferences.checkpointEnabled = $0
                        state.preferences.persist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            SettingsRow(
                "Maximum untracked file size in checkpoints",
                detail: "Untracked files larger than this cap are skipped so large build artifacts or datasets never bloat .git/objects."
            ) {
                Dropdown(
                    selection: Binding(
                        get: { state.preferences.checkpointMaxUntrackedFileMB },
                        set: {
                            state.preferences.checkpointMaxUntrackedFileMB = $0
                            state.preferences.persist()
                        }
                    ),
                    values: PreferencesStore.checkpointMaxUntrackedFileMBChoices,
                    label: { "\($0) MB" }
                )
            }
            .disabled(!state.preferences.checkpointEnabled)

            if let selectedProject = state.selectedProject {
                let scriptsCfg = state.projectScriptsService.loadConfiguration(projectRoot: selectedProject.path)
                let isTrusted = state.projectScriptsService.isTrustedToRunScripts(projectRoot: selectedProject.path)
                SettingsRow(
                    "Project lifecycle scripts",
                    detail: "Configured in .pi/settings.json (with read-only t3.json fallback) and gated by Project Trust."
                ) {
                    HStack(spacing: 8) {
                        Text(
                            scriptsCfg.scripts.isEmpty
                                ? L10n.string("None configured")
                                : (isTrusted
                                    ? L10n.string("\(scriptsCfg.scripts.count) script(s) · Trusted")
                                    : L10n.string("\(scriptsCfg.scripts.count) script(s) · Untrusted"))
                        )
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        Button("Manage…") {
                            state.presentProjectScripts(for: selectedProject)
                        }
                        .buttonStyle(.settingsPill)
                    }
                }
            }
        }
    }

    private var diffDefaultsSection: some View {
        SettingsSection("Diff Viewer") {
            SettingsRow("Default diff layout", detail: "Show unified inline hunks or side-by-side split view.") {
                Dropdown(
                    selection: Binding(
                        get: { DiffLayoutMode(rawValue: state.preferences.diffLayoutMode) ?? .unified },
                        set: {
                            state.preferences.diffLayoutMode = $0.rawValue
                            state.preferences.persist()
                        }
                    ),
                    values: DiffLayoutMode.allCases,
                    label: { mode in
                        switch mode {
                        case .unified: return L10n.string("Unified")
                        case .split: return L10n.string("Split")
                        }
                    }
                )
            }

            SettingsRow("Ignore whitespace", detail: "Pass -w to git diff so indentation-only changes stay quiet.") {
                Toggle("", isOn: Binding(
                    get: { state.preferences.diffIgnoreWhitespace },
                    set: {
                        state.preferences.diffIgnoreWhitespace = $0
                        state.preferences.persist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            SettingsRow("Show raw diff headers", detail: "Display raw @@ hunk range headers alongside function context.") {
                Toggle("", isOn: Binding(
                    get: { state.preferences.diffShowRawHeaders },
                    set: {
                        state.preferences.diffShowRawHeaders = $0
                        state.preferences.persist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            SettingsRow("Wrap long lines", detail: "Soft-wrap long lines in diffs, files, and tool artifacts.") {
                Toggle("", isOn: Binding(
                    get: { state.preferences.inspectorTextWrap },
                    set: {
                        state.preferences.inspectorTextWrap = $0
                        state.preferences.persist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }

            SettingsRow(
                "Maximum diff preview size",
                detail: "Diffs larger than this cap are truncated in the Inspector to keep scrolling responsive."
            ) {
                Dropdown(
                    selection: Binding(
                        get: { state.preferences.gitMaxDiffKB },
                        set: {
                            state.preferences.gitMaxDiffKB = $0
                            state.preferences.persist()
                        }
                    ),
                    values: PreferencesStore.gitMaxDiffKBChoices,
                    label: { Self.formatKB($0) }
                )
            }
        }
    }

    private var safetySection: some View {
        SettingsSection("Safety") {
            SettingsRow(
                "Confirm before reverting a hunk",
                detail: "Ask for confirmation before discarding unstaged changes from a diff hunk."
            ) {
                Toggle("", isOn: Binding(
                    get: { state.preferences.confirmBeforeRevertHunk },
                    set: {
                        state.preferences.confirmBeforeRevertHunk = $0
                        state.preferences.persist()
                    }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
            }
        }
    }

    private var gitEnvironmentSection: some View {
        SettingsSection("Git Executable") {
            SettingsBlock {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        TextField(
                            "Git executable path",
                            text: Binding(
                                get: { state.preferences.gitExecutablePath },
                                set: {
                                    state.preferences.gitExecutablePath = $0
                                    state.preferences.persist()
                                }
                            ),
                            prompt: Text("/usr/bin/git")
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.callout, design: .monospaced))
                        .onSubmit {
                            Task {
                                await refreshGitEnvironment()
                                await refreshRepositoryIdentity()
                            }
                        }

                        HStack(spacing: 8) {
                            Button("Browse…") {
                                chooseGitExecutable()
                            }
                            .buttonStyle(.settingsPill)

                            if !state.preferences.gitExecutablePath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                                Button("Auto") {
                                    state.preferences.gitExecutablePath = ""
                                    state.preferences.persist()
                                    Task {
                                        await refreshGitEnvironment()
                                        await refreshRepositoryIdentity()
                                    }
                                }
                                .buttonStyle(.settingsPill)
                            }
                        }
                    }

                    HStack(spacing: 8) {
                        if isCheckingGit {
                            ProgressView().controlSize(.mini)
                            Text("Checking Git…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        } else if let envInfo {
                            if let version = envInfo.version {
                                StatusPill(verbatim: version, systemImage: "checkmark-circle-01", tint: .green)
                            } else if let error = envInfo.error {
                                Label(verbatim: error, huge: "alert-01")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                            }
                        }
                        Spacer(minLength: 0)
                        Button("Verify") {
                            Task {
                                await refreshGitEnvironment()
                                await refreshRepositoryIdentity()
                            }
                        }
                        .buttonStyle(.settingsPill)
                    }
                }
            }
        }
    }

    private var gitHubCLISection: some View {
        SettingsSection("GitHub CLI (gh)") {
            SettingsRow(
                "Pull Requests & Issues",
                detail: "Used for Commit / PR workflows, Work on PR worktrees, and # PR/Issue composer mentions. Uses your local `gh auth login` session."
            ) {
                HStack(spacing: 8) {
                    if isCheckingGH {
                        ProgressView().controlSize(.mini)
                    } else if let ghEnvInfo {
                        if ghEnvInfo.isReady {
                            StatusPill(
                                verbatim: ghEnvInfo.accountSummary.map { "@\($0)" } ?? L10n.string("Signed in"),
                                systemImage: "checkmark-circle-01",
                                tint: .green
                            )
                        } else if let error = ghEnvInfo.error {
                            Label(verbatim: error, huge: "alert-01")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .lineLimit(2)
                        }
                    }
                    Button("Verify") {
                        Task { await refreshGitHubEnvironment() }
                    }
                    .buttonStyle(.settingsPill)
                }
            }
        }
    }

    private var currentRepositorySection: some View {
        SettingsSection(discoveredRepos.count > 1 ? "Workspace Repositories" : "Current Repository") {
            if discoveredRepos.count > 1 {
                SettingsRow("Repository", detail: "Inspect branch, origin remote, and local commit identity for each repository.") {
                    Dropdown(
                        selection: $selectedRepoRoot,
                        options: discoveredRepos.map { candidate in
                            let label = URL(fileURLWithPath: candidate.rootPath).lastPathComponent
                            return .init(label: label, value: candidate.rootPath)
                        }
                    )
                }
            }

            if state.selectedProjectPath == nil {
                SettingsRow(
                    "No project selected",
                    detail: "Open a Git project in PiCode to inspect its branch, remote, and local commit identity."
                )
            } else if isLoadingRepo {
                SettingsRow("Loading repository details…") {
                    ProgressView().controlSize(.small)
                }
            } else if let identity = repoIdentity {
                SettingsRow("Repository root", verbatimDetail: identity.root.abbreviatingHomeDirectory) {
                    HStack(spacing: 8) {
                        CopyButton(text: identity.root, help: "Copy repository path")
                        Button("Reveal") { WorkspaceLauncher.reveal(identity.root) }
                            .buttonStyle(.settingsPill)
                    }
                }

                SettingsRow("Current branch", verbatimDetail: identity.branch)

                if let remote = identity.remoteURL {
                    SettingsRow("Origin remote", verbatimDetail: remote) {
                        CopyButton(text: remote, help: "Copy remote URL")
                    }
                }

                let authorSummary = formatAuthorSummary(identity)
                SettingsRow("Commit identity", verbatimDetail: authorSummary) {
                    Button("Edit Local…") {
                        isEditingIdentity = true
                    }
                    .buttonStyle(.settingsPill)
                }
            } else {
                SettingsRow(
                    "Not a Git repository",
                    verbatimDetail: state.selectedProjectPath?.abbreviatingHomeDirectory
                )
            }
        }
    }

    // MARK: - Helpers

    private func refreshGitEnvironment() async {
        isCheckingGit = true
        defer { isCheckingGit = false }
        envInfo = await activeGitService.environmentInfo()
    }

    private func refreshGitHubEnvironment() async {
        isCheckingGH = true
        defer { isCheckingGH = false }
        ghEnvInfo = await GitHubCLIService().environmentInfo()
    }

    private func refreshRepositoryIdentity() async {
        guard let projectPath = state.selectedProjectPath else {
            discoveredRepos = []
            repoIdentity = nil
            return
        }
        isLoadingRepo = true
        defer { isLoadingRepo = false }
        let roots = state.selectedProject?.effectiveRoots ?? [
            WorkspaceRootDescriptor(
                id: "primary",
                name: URL(fileURLWithPath: projectPath).lastPathComponent,
                path: CanonicalPath.of(projectPath),
                isPrimary: true
            )
        ]
        let candidates = await Task.detached(priority: .userInitiated) {
            GitRepositoryDiscoveryService().discoverCandidates(for: roots).candidates
        }.value
        discoveredRepos = candidates
        let target = (!selectedRepoRoot.isEmpty && candidates.contains(where: { $0.rootPath == selectedRepoRoot }))
            ? selectedRepoRoot
            : (candidates.first?.rootPath ?? projectPath)
        selectedRepoRoot = target
        repoIdentity = await activeGitService.repositoryIdentity(for: target)
    }

    private func loadIdentity(for repoPath: String) async {
        isLoadingRepo = true
        defer { isLoadingRepo = false }
        repoIdentity = await activeGitService.repositoryIdentity(for: repoPath)
    }

    private func chooseGitExecutable() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.showsHiddenFiles = true
        panel.directoryURL = URL(fileURLWithPath: "/usr/bin")
        panel.prompt = L10n.string("Select")
        if panel.runModal() == .OK, let url = panel.url {
            state.preferences.gitExecutablePath = url.path
            state.preferences.persist()
            Task {
                await refreshGitEnvironment()
                await refreshRepositoryIdentity()
            }
        }
    }

    private func formatAuthorSummary(_ identity: GitRepositoryIdentity) -> String {
        let name = identity.effectiveUserName ?? L10n.string("(not set)")
        let email = identity.effectiveUserEmail ?? L10n.string("(not set)")
        let scopeNote: String
        if identity.localUserName != nil || identity.localUserEmail != nil {
            scopeNote = L10n.string(" · local override")
        } else {
            scopeNote = L10n.string(" · global config")
        }
        return "\(name) <\(email)>\(scopeNote)"
    }

    private static func formatKB(_ kb: Int) -> String {
        if kb >= 1024 && kb % 1024 == 0 {
            return "\(kb / 1024) MB"
        }
        return "\(kb) KB"
    }
}

// MARK: - Local Identity Sheet

private struct EditLocalGitIdentitySheet: View {
    var projectPath: String
    var identity: GitRepositoryIdentity
    var gitService: GitStatusService
    var onFinished: (String?) -> Void

    @State private var userName: String = ""
    @State private var userEmail: String = ""
    @State private var isSaving = false
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Edit Local Git Identity")
                .font(.headline)

            Text("Overrides user.name and user.email in this repository's .git/config only. Leave blank to inherit your global Git configuration.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 6) {
                Text("Name")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(
                    "Author name",
                    text: $userName,
                    prompt: Text(identity.effectiveUserName ?? "Your Name")
                )
                .textFieldStyle(.roundedBorder)
            }

            VStack(alignment: .leading, spacing: 6) {
                Text("Email")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                TextField(
                    "Author email",
                    text: $userEmail,
                    prompt: Text(identity.effectiveUserEmail ?? "you@example.com")
                )
                .textFieldStyle(.roundedBorder)
            }

            HStack {
                Button("Clear Local Override") {
                    userName = ""
                    userEmail = ""
                    save()
                }
                .buttonStyle(.settingsPill)
                .disabled(isSaving)

                Spacer(minLength: 0)

                Button("Cancel") { dismiss() }
                    .buttonStyle(.settingsPill)
                    .disabled(isSaving)

                Button("Save") { save() }
                    .buttonStyle(.settingsPillProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(isSaving)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            userName = identity.localUserName ?? ""
            userEmail = identity.localUserEmail ?? ""
        }
    }

    private func save() {
        isSaving = true
        Task {
            let error = await gitService.setLocalIdentity(
                directory: projectPath,
                userName: userName,
                userEmail: userEmail
            )
            isSaving = false
            onFinished(error)
            dismiss()
        }
    }
}
