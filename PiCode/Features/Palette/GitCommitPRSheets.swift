//
//  GitCommitPRSheets.swift
//  PiCode
//
//  Modal sheets for Stage 6D Git delivery workflows:
//  - `GitCommitPushPRSheet`: Stage, Commit (with hook output), Push, inspect
//    current branch PR & CI checks, and create a Draft/Ready GitHub PR via `gh`.
//  - `WorkOnPRSheet`: Browse open GitHub PRs and spin up an isolated Git
//    worktree session targeting the selected PR branch.
//

import AppKit
import SwiftUI

// MARK: - Commit / Push / PR Sheet

struct GitCommitPushPRSheet: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var onFinish: () -> Void

    @State private var selectedRepoRoot: String = ""
    @State private var commitMessage = ""
    @State private var stageAllChanges = true
    @State private var amendLastCommit = false
    @State private var isBusy = false
    @State private var lastOutput: String?
    @State private var errorMessage: String?

    @State private var aheadBehind = GitAheadBehind(ahead: 0, behind: 0, hasUpstream: false)
    @State private var currentPR: GitHubPullRequestSummary?
    @State private var ghEnv: GitHubEnvironmentInfo?
    @State private var isLoadingMetadata = true

    @State private var showsCreatePRForm = false
    @State private var prTitle = ""
    @State private var prBody = ""
    @State private var prBaseRef = ""
    @State private var prIsDraft = false
    @FocusState private var isCommitFieldFocused: Bool

    @Environment(\.locale) private var locale

    private var writeService: GitWriteService {
        GitWriteService(executable: state.preferences.resolvedGitExecutableURL)
    }

    private var ghService: GitHubCLIService {
        GitHubCLIService()
    }

    private var targetRepository: GitRepositoryEntry? {
        if !selectedRepoRoot.isEmpty,
           let match = controller.gitWorkspace.repository(forRoot: selectedRepoRoot) {
            return match
        }
        return controller.gitWorkspace.activeRepository
    }

    private var targetDirectory: String {
        targetRepository?.rootPath ?? controller.activeGitDirectory
    }

    private var targetGitState: GitRepositoryState {
        targetRepository?.state ?? controller.git
    }

    private var stagedCount: Int {
        targetGitState.changes.filter(\.hasStagedChanges).count
    }

    private var unstagedCount: Int {
        targetGitState.changes.filter { $0.hasUnstagedChanges || $0.status == .untracked }.count
    }

    private var isExternalRemote: Bool {
        controller.isExternalRemoteWorkspace
    }

    private var remoteHostDisplayName: String {
        controller.remoteTarget?.hostDisplayName ?? L10n.string("Remote")
    }

    private var canCommit: Bool {
        !isBusy
            && controller.canWriteGit
            && controller.workspaceCapabilities.contains(.gitCommit)
            && !commitMessage.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && (stageAllChanges ? !targetGitState.changes.isEmpty : stagedCount > 0 || (!isExternalRemote && amendLastCommit))
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 14) {
            headerSection

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    commitSection
                    if !isExternalRemote {
                        pushAndPRSection
                    }

                    if let lastOutput, !lastOutput.isEmpty {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("Output")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                            Text(verbatim: lastOutput)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }

                    if let errorMessage {
                        Label(verbatim: errorMessage, huge: "alert-01")
                            .font(.caption)
                            .foregroundStyle(.orange)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .frame(maxHeight: 460)

            HStack {
                Spacer(minLength: 0)
                Button("Done") { onFinish() }
                    .buttonStyle(.settingsPill)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 520)
        .task {
            if selectedRepoRoot.isEmpty {
                selectedRepoRoot = controller.activeGitDirectory
            }
            stageAllChanges = (stagedCount == 0)
            isCommitFieldFocused = true
            await refreshGitAndPRMetadata()
        }
        .onChange(of: selectedRepoRoot) { _, newRoot in
            guard !newRoot.isEmpty else { return }
            controller.selectGitRepository(newRoot)
            stageAllChanges = (stagedCount == 0)
            prBaseRef = ""
            lastOutput = nil
            errorMessage = nil
            Task { await refreshGitAndPRMetadata() }
        }
    }

    // MARK: - Sections

    private var headerSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 8) {
                        Text(isExternalRemote ? "Source Control" : "Source Control & Pull Request")
                            .font(.title3.weight(.semibold))
                        if isExternalRemote {
                            HStack(spacing: 4) {
                                HugeIcon(name: "globe", size: 10.5)
                                Text(L10n.string("Commit on \(remoteHostDisplayName)"))
                                    .font(.caption.weight(.medium))
                            }
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(AppTheme.elevated, in: Capsule())
                            .overlay(Capsule().stroke(AppTheme.cardStroke, lineWidth: 0.75))
                        }
                    }
                    HStack(spacing: 8) {
                        if let branch = targetGitState.branch, !branch.isEmpty {
                            Label {
                                Text(verbatim: branch)
                                    .font(.system(.caption, design: .monospaced))
                            } icon: {
                                HugeIcon(name: "git-branch", size: 11)
                            }
                            .foregroundStyle(.secondary)
                        }
                        if !isExternalRemote {
                            if aheadBehind.hasUpstream {
                                Text(verbatim: "↑\(aheadBehind.ahead) ↓\(aheadBehind.behind)")
                                    .font(.system(.caption, design: .monospaced))
                                    .foregroundStyle(.secondary)
                            } else if !isLoadingMetadata {
                                Text("No upstream")
                                    .font(.caption)
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                }
                Spacer(minLength: 0)
                if isLoadingMetadata || isBusy {
                    ProgressView().controlSize(.small)
                }
            }

            if controller.gitWorkspace.isMultiRepository {
                HStack(spacing: 8) {
                    Text("Repository")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Dropdown(
                        selection: $selectedRepoRoot,
                        options: controller.gitWorkspace.repositories.map { repo in
                            let suffix = repo.changedFileCount > 0 ? " (\(repo.changedFileCount))" : ""
                            let branchPart = repo.branch.map { " · \($0)" } ?? ""
                            return .init(label: "\(repo.displayName)\(branchPart)\(suffix)", value: repo.rootPath)
                        }
                    )
                }
            }
        }
    }

    private var commitSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Commit")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                Text(L10n.string("\(stagedCount) staged · \(unstagedCount) unstaged"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                DictationMicButton(
                    targetID: "git-commit-\(controller.projectPath)",
                    controller: state.speechDictation,
                    text: $commitMessage,
                    preferOnDevice: state.preferences.speechDictationPreferOnDevice,
                    localeIdentifier: state.preferences.speechDictationLocale,
                    iconSize: 13,
                    controlSize: 22,
                    compactPill: true,
                    registerShortcut: true,
                    onError: { message in
                        errorMessage = message
                    }
                )
            }

            TextEditor(text: $commitMessage)
                .font(.system(.body, design: .monospaced))
                .frame(minHeight: 74, maxHeight: 120)
                .padding(4)
                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 1))
                .focused($isCommitFieldFocused)

            HStack(spacing: 14) {
                Toggle("Stage all changes", isOn: $stageAllChanges)
                    .toggleStyle(.checkbox)
                    .font(.caption)
                if !isExternalRemote {
                    Toggle("Amend", isOn: $amendLastCommit)
                        .toggleStyle(.checkbox)
                        .font(.caption)
                }
                Spacer(minLength: 0)
                Button(isExternalRemote ? L10n.string("Commit on \(remoteHostDisplayName)") : L10n.string("Commit")) {
                    performCommit(andPush: false)
                }
                .buttonStyle(.settingsPillProminent)
                .disabled(!canCommit)
                if !isExternalRemote {
                    Button("Commit & Push") { performCommit(andPush: true) }
                        .buttonStyle(.settingsPill)
                        .disabled(!canCommit)
                }
            }
        }
    }

    private var pushAndPRSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Remote & Pull Request")
                    .font(.callout.weight(.semibold))
                Spacer(minLength: 0)
                Button("Fetch") { performFetch() }
                    .buttonStyle(.settingsPill)
                    .disabled(isBusy)
                Button(aheadBehind.hasUpstream ? "Push" : "Publish Branch") {
                    performPush()
                }
                .buttonStyle(.settingsPill)
                .disabled(isBusy)
            }

            if let pr = currentPR {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(verbatim: "#\(pr.number)")
                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                            .foregroundStyle(AppTheme.accent)
                        Text(verbatim: pr.title)
                            .font(.callout.weight(.medium))
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        if pr.isDraft {
                            Text("Draft")
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.secondary.opacity(0.16), in: Capsule())
                        }
                        Button("Open PR") {
                            if let url = URL(string: pr.url) {
                                state.openWebURL(url)
                            }
                        }
                        .buttonStyle(.settingsPill)
                    }

                    HStack(spacing: 8) {
                        Text(verbatim: "\(pr.headRefName) → \(pr.baseRefName)")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(.secondary)
                        if let badge = pr.checksBadgeText {
                            Text(verbatim: "· \(badge)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(
                                    pr.failingCheckCount > 0 ? Color.red
                                        : (pr.pendingCheckCount > 0 ? Color.orange : Color.green)
                                )
                        }
                    }

                    if !pr.checks.isEmpty {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(pr.checks.prefix(6)) { check in
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(checkColor(for: check.verdict))
                                        .frame(width: 6, height: 6)
                                    Text(verbatim: check.name)
                                        .font(.caption)
                                        .lineLimit(1)
                                    Spacer(minLength: 0)
                                    Text(verbatim: check.verdict.rawValue)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                        .padding(.top, 2)
                    }
                }
                .padding(10)
                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 1))
            } else if let ghEnv, !ghEnv.isReady {
                Label(
                    verbatim: ghEnv.error ?? L10n.string("Sign in with `gh auth login` to create and track Pull Requests."),
                    huge: "alert-01"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else if !isLoadingMetadata {
                if showsCreatePRForm {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 8) {
                            TextField("Pull request title", text: $prTitle)
                                .textFieldStyle(.roundedBorder)
                            DictationMicButton(
                                targetID: "git-pr-body-\(controller.projectPath)",
                                controller: state.speechDictation,
                                text: $prBody,
                                preferOnDevice: state.preferences.speechDictationPreferOnDevice,
                                localeIdentifier: state.preferences.speechDictationLocale,
                                iconSize: 13,
                                controlSize: 22,
                                compactPill: true,
                                onError: { message in
                                    errorMessage = message
                                }
                            )
                        }
                        TextEditor(text: $prBody)
                            .font(.system(.callout))
                            .frame(minHeight: 72, maxHeight: 110)
                            .padding(4)
                            .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 1))
                        HStack(spacing: 10) {
                            Text("Base:")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            TextField("main", text: $prBaseRef)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(.caption, design: .monospaced))
                                .frame(width: 130)
                            Toggle("Draft", isOn: $prIsDraft)
                                .toggleStyle(.checkbox)
                                .font(.caption)
                            Spacer(minLength: 0)
                            Button("Create PR") { performCreatePR() }
                                .buttonStyle(.settingsPillProminent)
                                .disabled(isBusy || prTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                } else {
                    HStack {
                        Text("No open Pull Request for this branch yet.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                        Button("Create Pull Request…") {
                            if prTitle.isEmpty {
                                prTitle = controller.sessionName ?? controller.git.branch ?? ""
                            }
                            showsCreatePRForm = true
                        }
                        .buttonStyle(.settingsPill)
                    }
                }
            }
        }
    }

    private func checkColor(for verdict: GitHubCheckRollupItem.Verdict) -> Color {
        switch verdict {
        case .passing: return .green
        case .failing: return .red
        case .pending: return .orange
        case .neutral: return .secondary
        }
    }

    // MARK: - Actions

    private func refreshGitAndPRMetadata() async {
        guard !isExternalRemote else {
            isLoadingMetadata = false
            return
        }
        isLoadingMetadata = true
        let dir = targetDirectory
        async let ab = writeService.aheadBehind(directory: dir)
        async let env = ghService.environmentInfo()
        async let base = controller.resolveDefaultBaseRef(in: dir)
        aheadBehind = await ab
        ghEnv = await env
        if prBaseRef.isEmpty {
            let resolved = await base
            prBaseRef = resolved.hasPrefix("origin/")
                ? String(resolved.dropFirst("origin/".count))
                : resolved
        }
        if ghEnv?.isReady == true {
            currentPR = await ghService.currentBranchPR(directory: dir)
        } else {
            currentPR = nil
        }
        isLoadingMetadata = false
    }

    private func performCommit(andPush: Bool) {
        guard canCommit else { return }
        isBusy = true
        errorMessage = nil
        let dir = targetDirectory
        let currentBranch = targetGitState.branch
        let msg = commitMessage
        let doStageAll = stageAllChanges
        let doAmend = amendLastCommit
        Task {
            if isExternalRemote {
                do {
                    let output = try await controller.commitChanges(
                        message: msg,
                        stageAll: doStageAll,
                        amend: false,
                        repositoryRoot: dir
                    )
                    lastOutput = output
                    commitMessage = ""
                } catch {
                    errorMessage = error.localizedDescription
                }
                isBusy = false
                return
            }
            let result = await writeService.commit(
                directory: dir,
                message: msg,
                amend: doAmend,
                stageAll: doStageAll
            )
            lastOutput = result.output.isEmpty ? nil : result.output
            guard result.success else {
                errorMessage = result.errorMessage
                isBusy = false
                return
            }
            commitMessage = ""
            await controller.refreshGit(immediately: true)
            if andPush {
                let pushResult = await writeService.push(
                    directory: dir,
                    branch: currentBranch,
                    setUpstream: !aheadBehind.hasUpstream
                )
                if !pushResult.output.isEmpty {
                    lastOutput = [lastOutput, pushResult.output].compactMap { $0 }.joined(separator: "\n")
                }
                if !pushResult.success {
                    errorMessage = pushResult.errorMessage
                } else {
                    state.showToast(L10n.string("Committed and pushed \(result.commitSHA ?? "")"))
                }
            } else {
                state.showToast(L10n.string("Committed \(result.commitSHA ?? "")"))
            }
            await refreshGitAndPRMetadata()
            isBusy = false
        }
    }

    private func performPush() {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        let dir = targetDirectory
        let currentBranch = targetGitState.branch
        Task {
            let res = await writeService.push(
                directory: dir,
                branch: currentBranch,
                setUpstream: !aheadBehind.hasUpstream
            )
            lastOutput = res.output.isEmpty ? nil : res.output
            if res.success {
                state.showToast(L10n.string("Pushed branch to origin"))
            } else {
                errorMessage = res.errorMessage
            }
            await refreshGitAndPRMetadata()
            isBusy = false
        }
    }

    private func performFetch() {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        let dir = targetDirectory
        Task {
            let res = await writeService.fetch(directory: dir)
            lastOutput = res.output.isEmpty ? nil : res.output
            if !res.success {
                errorMessage = res.errorMessage
            }
            await refreshGitAndPRMetadata()
            isBusy = false
        }
    }

    private func performCreatePR() {
        guard !isBusy else { return }
        isBusy = true
        errorMessage = nil
        let dir = targetDirectory
        let currentBranch = targetGitState.branch
        let title = prTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = prBody
        let base = prBaseRef.trimmingCharacters(in: .whitespacesAndNewlines)
        let draft = prIsDraft
        Task {
            // Ensure branch is pushed before opening a PR when no upstream exists.
            if !aheadBehind.hasUpstream || aheadBehind.ahead > 0 {
                let pushRes = await writeService.push(
                    directory: dir,
                    branch: currentBranch,
                    setUpstream: !aheadBehind.hasUpstream
                )
                if !pushRes.success {
                    errorMessage = pushRes.errorMessage
                    isBusy = false
                    return
                }
            }
            let prRes = await ghService.createPR(
                directory: dir,
                title: title,
                body: body,
                baseRef: base.isEmpty ? nil : base,
                draft: draft
            )
            if prRes.success {
                showsCreatePRForm = false
                if let url = prRes.url {
                    lastOutput = url
                }
                state.showToast(L10n.string("Pull Request created"))
            } else {
                errorMessage = prRes.errorMessage
            }
            await refreshGitAndPRMetadata()
            isBusy = false
        }
    }
}

// MARK: - Work on Pull Request Sheet

struct WorkOnPRSheet: View {
    @Bindable var state: AppState
    var project: ProjectGroup
    var onFinish: () -> Void

    @State private var discoveredRepos: [GitRepositoryDiscoveryService.CandidateCheckout] = []
    @State private var selectedRepoRoot: String = ""
    @State private var prs: [GitHubPullRequestSummary] = []
    @State private var query = ""
    @State private var isLoading = true
    @State private var launchingPRNumber: Int?
    @State private var errorMessage: String?

    @Environment(\.locale) private var locale

    private var targetRepoDirectory: String {
        selectedRepoRoot.isEmpty ? project.launchDirectory : selectedRepoRoot
    }

    private var filteredPRs: [GitHubPullRequestSummary] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return prs }
        return prs.filter {
            "#\($0.number)".contains(needle)
                || $0.title.lowercased().contains(needle)
                || $0.headRefName.lowercased().contains(needle)
                || ($0.authorLogin?.lowercased().contains(needle) ?? false)
        }
    }

    var body: some View {
        let _ = locale
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Work on Pull Request")
                    .font(.title3.weight(.semibold))
                Text("Fetches a pull request branch and opens a dedicated Git worktree session so you can review or push changes in isolation.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if discoveredRepos.count > 1 {
                HStack(spacing: 8) {
                    Text("Repository")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    Dropdown(
                        selection: $selectedRepoRoot,
                        options: discoveredRepos.map { candidate in
                            let label = URL(fileURLWithPath: candidate.rootPath).lastPathComponent
                            return .init(label: label, value: candidate.rootPath)
                        }
                    )
                }
            }

            TextField("Filter pull requests by #number, title, or branch…", text: $query)
                .textFieldStyle(.roundedBorder)

            if isLoading {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Loading open pull requests via gh…")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else if filteredPRs.isEmpty {
                VStack(spacing: 6) {
                    Text(prs.isEmpty ? "No open pull requests found." : "No matching pull requests.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, minHeight: 160)
            } else {
                ScrollView {
                    VStack(spacing: 6) {
                        ForEach(filteredPRs) { pr in
                            HStack(spacing: 10) {
                                VStack(alignment: .leading, spacing: 3) {
                                    HStack(spacing: 6) {
                                        Text(verbatim: "#\(pr.number)")
                                            .font(.system(.callout, design: .monospaced).weight(.semibold))
                                            .foregroundStyle(AppTheme.accent)
                                        Text(verbatim: pr.title)
                                            .font(.callout.weight(.medium))
                                            .lineLimit(1)
                                        if pr.isDraft {
                                            Text("Draft")
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.secondary.opacity(0.15), in: Capsule())
                                        }
                                    }
                                    HStack(spacing: 6) {
                                        Text(verbatim: "\(pr.headRefName) → \(pr.baseRefName)")
                                            .font(.system(.caption, design: .monospaced))
                                            .foregroundStyle(.secondary)
                                        if let author = pr.authorLogin {
                                            Text(verbatim: "· @\(author)")
                                                .font(.caption)
                                                .foregroundStyle(.tertiary)
                                        }
                                        if let badge = pr.checksBadgeText {
                                            Text(verbatim: "· \(badge)")
                                                .font(.caption)
                                                .foregroundStyle(pr.failingCheckCount > 0 ? Color.red : Color.secondary)
                                        }
                                    }
                                }
                                Spacer(minLength: 0)
                                Button(launchingPRNumber == pr.number ? "Opening…" : "Open Worktree") {
                                    openPRWorktree(pr)
                                }
                                .buttonStyle(.settingsPillProminent)
                                .disabled(launchingPRNumber != nil)
                            }
                            .padding(10)
                            .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 1))
                        }
                    }
                }
                .frame(maxHeight: 300)
            }

            if let errorMessage {
                Label(verbatim: errorMessage, huge: "alert-01")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer(minLength: 0)
                Button("Cancel", role: .cancel) { onFinish() }
                    .buttonStyle(.settingsPill)
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
        .task {
            let roots = project.effectiveRoots
            let candidates = await Task.detached(priority: .userInitiated) {
                GitRepositoryDiscoveryService().discoverCandidates(for: roots).candidates
            }.value
            discoveredRepos = candidates
            if selectedRepoRoot.isEmpty {
                selectedRepoRoot = candidates.first?.rootPath ?? project.launchDirectory
            }
            await loadPRs()
        }
        .onChange(of: selectedRepoRoot) { _, newValue in
            guard !newValue.isEmpty else { return }
            Task { await loadPRs() }
        }
    }

    private func loadPRs() async {
        isLoading = true
        errorMessage = nil
        let gh = GitHubCLIService()
        let env = await gh.environmentInfo()
        guard env.isReady else {
            errorMessage = env.error
            isLoading = false
            return
        }
        prs = await gh.listOpenPRs(directory: targetRepoDirectory, limit: 30)
        isLoading = false
    }

    private func openPRWorktree(_ pr: GitHubPullRequestSummary) {
        launchingPRNumber = pr.number
        errorMessage = nil
        let repoDir = targetRepoDirectory
        Task {
            let gh = GitHubCLIService()
            let fetchResult = await gh.fetchPRBranch(
                directory: repoDir,
                pr: pr,
                gitExecutable: state.preferences.resolvedGitExecutableURL
            )
            switch fetchResult {
            case .failure(let err):
                errorMessage = err.localizedDescription
                launchingPRNumber = nil
            case .success(let localBranch):
                let ok = await state.startNewWorktreeSession(
                    projectPath: repoDir,
                    workspacePresetName: project.workspacePresetName,
                    workspaceRoots: project.effectiveRoots,
                    branchName: localBranch,
                    baseRef: nil
                )
                launchingPRNumber = nil
                if ok {
                    if let ctx = GitHubReferenceItem.pullRequest(pr).toPromptContext() {
                        state.activeController?.appendComposerContext(ctx)
                    }
                    onFinish()
                } else if let banner = state.errorBanner {
                    errorMessage = banner
                }
            }
        }
    }
}
