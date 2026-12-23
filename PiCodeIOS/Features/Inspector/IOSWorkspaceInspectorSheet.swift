//
//  IOSWorkspaceInspectorSheet.swift
//  PiCodeIOS
//
//  Mobile remote Workspace Inspector backed directly by `PieCore.PiSessionController`
//  (`WorkspaceBackend`): Git status + Uncommitted / Staged / Branch unified diff
//  viewer + commit action (scope-gated) and root-confined remote file browser/viewer.
//

import PieCore
import SwiftUI
import UIKit

struct IOSWorkspaceInspectorSheet: View {
    enum Tab: String, CaseIterable, Identifiable {
        case git
        case files
        var id: String { rawValue }

        var title: String {
            switch self {
            case .git: return IOSL10n.string("Git Diff")
            case .files: return IOSL10n.string("Files")
            }
        }
    }

    enum DiffScope: String, CaseIterable, Identifiable {
        case uncommitted
        case staged
        case branch
        var id: String { rawValue }
    }

    let host: HostDescriptor
    @Bindable var controller: PiSessionController
    var onSendReviewComment: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var selectedTab: Tab = .git

    // Git state
    @State private var diffScope: DiffScope = .uncommitted
    @State private var availableBranches: [String] = []
    @State private var selectedBaseRef: String = ""
    @State private var branchChangedFiles: [GitFileChange] = []
    @State private var selectedDiffFile: String?
    @State private var diffText: String = ""
    @State private var commitMessage = ""
    @State private var isCommitAlertPresented = false
    @State private var annotatingDiffLine: String?
    @State private var annotationNote = ""

    // Files state
    @State private var currentRelPath: String = ""
    @State private var fileEntries: [RemoteFileEntry] = []
    @State private var fileSearchQuery: String = ""
    @State private var fileSearchMatches: [String] = []
    @State private var openedFile: RemoteFileContentResponse?

    @State private var isLoading = false
    @State private var errorMessage: String?

    private var supportsBranchReview: Bool {
        controller.workspaceCapabilities.contains(.gitBranchReview)
    }

    private var displayedGitFiles: [GitFileChange] {
        switch diffScope {
        case .uncommitted:
            return controller.git.changes
        case .staged:
            return controller.git.changes.filter(\.hasStagedChanges)
        case .branch:
            return branchChangedFiles
        }
    }

    var body: some View {
        let _ = locale
        NavigationStack {
            VStack(spacing: 0) {
                Picker("Inspector", selection: $selectedTab) {
                    ForEach(Tab.allCases) { tab in
                        Text(verbatim: tab.title).tag(tab)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)

                if let errorMessage {
                    Label(IOSL10n.localizeActionMessage(errorMessage), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 14)
                        .padding(.bottom, 6)
                }

                if selectedTab == .git {
                    gitInspectorBody
                } else {
                    filesInspectorBody
                }
            }
            .navigationTitle("Workspace Inspector")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                if selectedTab == .git,
                   controller.canWriteGit,
                   controller.workspaceCapabilities.contains(.gitCommit),
                   controller.git.isRepository {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Commit") {
                            isCommitAlertPresented = true
                        }
                        .disabled(controller.git.changes.isEmpty)
                    }
                }
            }
            .alert("Commit Changes", isPresented: $isCommitAlertPresented) {
                TextField("Commit message", text: $commitMessage)
                Button("Stage All & Commit") {
                    Task { await commitAll() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Stages tracked/untracked workspace changes and creates a commit on \(host.displayName).")
            }
            .alert(
                "Annotate Diff Line",
                isPresented: Binding(
                    get: { annotatingDiffLine != nil },
                    set: { if !$0 { annotatingDiffLine = nil; annotationNote = "" } }
                )
            ) {
                TextField("Comment for the agent…", text: $annotationNote)
                Button("Send to Chat") {
                    let line = annotatingDiffLine ?? ""
                    let note = annotationNote.trimmingCharacters(in: .whitespacesAndNewlines)
                    let filePrefix = selectedDiffFile.map { "In `\($0)`:\n" } ?? ""
                    let prompt = "\(filePrefix)```diff\n\(line)\n```\n\(note)"
                    annotatingDiffLine = nil
                    annotationNote = ""
                    onSendReviewComment?(prompt)
                    dismiss()
                }
                .disabled(annotationNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Cancel", role: .cancel) {
                    annotatingDiffLine = nil
                    annotationNote = ""
                }
            } message: {
                Text(annotatingDiffLine ?? "")
            }
            .sheet(item: Binding(
                get: { openedFile.map(OpenedRemoteFileItem.init) },
                set: { if $0 == nil { openedFile = nil } }
            )) { wrapper in
                IOSRemoteFileViewerSheet(file: wrapper.response)
            }
            .task {
                await initialLoad()
            }
        }
    }

    // MARK: - Git Tab

    private var gitInspectorBody: some View {
        List {
            if controller.git.isRepository {
                Section("Repository") {
                    LabeledContent("Branch", value: controller.git.branch ?? IOSL10n.string("(detached)"))
                    Picker("Diff Scope", selection: $diffScope) {
                        Text("Uncommitted").tag(DiffScope.uncommitted)
                        Text("Staged").tag(DiffScope.staged)
                        if supportsBranchReview {
                            Text("Branch").tag(DiffScope.branch)
                        }
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: diffScope) { _, next in
                        selectedDiffFile = nil
                        Task {
                            if next == .branch {
                                await loadBranchReview()
                            } else {
                                await loadGitDiff()
                            }
                        }
                    }

                    if diffScope == .branch && !availableBranches.isEmpty {
                        Picker("Base Branch", selection: $selectedBaseRef) {
                            ForEach(availableBranches, id: \.self) { ref in
                                Text(verbatim: ref).tag(ref)
                            }
                        }
                        .onChange(of: selectedBaseRef) { _, _ in
                            selectedDiffFile = nil
                            Task { await loadBranchChangesAndDiff() }
                        }
                    }
                }

                let files = displayedGitFiles
                Section(IOSL10n.string("Changed Files (\(files.count))")) {
                    if files.isEmpty {
                        Text("Working tree clean")
                            .foregroundStyle(.secondary)
                    } else {
                        if diffScope != .branch {
                            Button {
                                selectedDiffFile = nil
                                Task { await loadGitDiff() }
                            } label: {
                                HStack {
                                    Text("All Changed Files")
                                        .font(.subheadline.weight(.medium))
                                    Spacer()
                                    if selectedDiffFile == nil {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                        }

                        ForEach(files) { file in
                            Button {
                                selectedDiffFile = file.path
                                Task { await loadGitDiff() }
                            } label: {
                                HStack {
                                    Text(verbatim: file.status.rawValue)
                                        .font(.system(.caption, design: .monospaced).weight(.bold))
                                        .foregroundStyle(.orange)
                                        .frame(width: 26, alignment: .leading)
                                    Text(verbatim: file.path)
                                        .font(.system(.footnote, design: .monospaced))
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer()
                                    if selectedDiffFile == file.path {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(.blue)
                                    }
                                }
                            }
                            .tint(.primary)
                        }
                    }
                }

                Section(IOSL10n.string("Diff")) {
                    if diffText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        Text("No diff lines for this scope.")
                            .foregroundStyle(.secondary)
                    } else {
                        ScrollView(.horizontal) {
                            VStack(alignment: .leading, spacing: 1) {
                                ForEach(Array(diffText.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                                    let text = String(line)
                                    Text(text.isEmpty ? " " : text)
                                        .font(.system(size: 11, design: .monospaced))
                                        .foregroundStyle(diffLineColor(text))
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.horizontal, 4)
                                        .background(diffLineBackground(text))
                                        .contentShape(Rectangle())
                                        .onTapGesture {
                                            if onSendReviewComment != nil, !text.trimmingCharacters(in: .whitespaces).isEmpty {
                                                annotatingDiffLine = text
                                            }
                                        }
                                }
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
            } else if isLoading {
                ProgressView("Loading Git status…")
            } else {
                ContentUnavailableView(
                    "Git Unavailable",
                    systemImage: "arrow.triangle.branch",
                    description: Text("This workspace is not registered or is not a Git repository.")
                )
            }
        }
        .refreshable {
            await loadGit()
        }
    }

    // MARK: - Files Tab

    private var filesInspectorBody: some View {
        List {
            Section {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                    TextField("Search files in workspace…", text: $fileSearchQuery)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .onSubmit {
                            Task { await performFileSearch() }
                        }
                    if !fileSearchQuery.isEmpty {
                        Button("Clear") {
                            fileSearchQuery = ""
                            fileSearchMatches = []
                        }
                        .font(.caption)
                    }
                }
            }

            if !fileSearchMatches.isEmpty {
                Section(IOSL10n.string("Search Results (\(fileSearchMatches.count))")) {
                    ForEach(fileSearchMatches, id: \.self) { path in
                        Button {
                            Task { await openRemoteFile(path: path) }
                        } label: {
                            Label(path, systemImage: "doc.text")
                                .font(.system(.footnote, design: .monospaced))
                        }
                        .tint(.primary)
                    }
                }
            } else {
                Section(currentRelPath.isEmpty ? IOSL10n.string("Root") : currentRelPath) {
                    if !currentRelPath.isEmpty {
                        Button {
                            let parent = (currentRelPath as NSString).deletingLastPathComponent
                            currentRelPath = parent == "." ? "" : parent
                            Task { await loadFileTree() }
                        } label: {
                            Label("..", systemImage: "arrow.up.left")
                        }
                    }

                    ForEach(fileEntries) { entry in
                        Button {
                            if entry.isDir {
                                currentRelPath = entry.path
                                Task { await loadFileTree() }
                            } else {
                                Task { await openRemoteFile(path: entry.path) }
                            }
                        } label: {
                            HStack {
                                Image(systemName: entry.isDir ? "folder.fill" : "doc.text")
                                    .foregroundStyle(entry.isDir ? .blue : .secondary)
                                Text(verbatim: entry.name)
                                    .font(.system(.footnote, design: .monospaced))
                                Spacer()
                                if let bytes = entry.sizeBytes, !entry.isDir {
                                    Text(verbatim: IOSL10n.byteSize(Int64(bytes)))
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                            }
                        }
                        .tint(.primary)
                    }
                }
            }
        }
        .refreshable {
            await loadFileTree()
        }
    }

    // MARK: - Unified Controller Backend Operations

    private func initialLoad() async {
        isLoading = true
        defer { isLoading = false }
        await loadGit()
        await loadFileTree()
    }

    private func loadGit() async {
        errorMessage = nil
        await controller.refreshGit(immediately: true)
        if let gitErr = controller.git.error {
            errorMessage = gitErr
        }
        if diffScope == .branch {
            await loadBranchReview()
        } else {
            await loadGitDiff()
        }
    }

    private func loadBranchReview() async {
        let inventory = await controller.branchInventory()
        availableBranches = inventory.branches
        if selectedBaseRef.isEmpty || !availableBranches.contains(selectedBaseRef) {
            selectedBaseRef = inventory.defaultBaseRef ?? availableBranches.first ?? "main"
        }
        await loadBranchChangesAndDiff()
    }

    private func loadBranchChangesAndDiff() async {
        guard !selectedBaseRef.isEmpty else {
            branchChangedFiles = []
            diffText = ""
            return
        }
        branchChangedFiles = await controller.branchChanges(baseRef: selectedBaseRef)
        if selectedDiffFile == nil {
            selectedDiffFile = branchChangedFiles.first?.path
        }
        await loadGitDiff()
    }

    private func loadGitDiff() async {
        switch diffScope {
        case .branch:
            guard !selectedBaseRef.isEmpty, let filePath = selectedDiffFile else {
                diffText = ""
                return
            }
            diffText = await controller.branchDiff(baseRef: selectedBaseRef, path: filePath)

        case .uncommitted, .staged:
            let source: DiffSource = diffScope == .staged ? .staged : .workingTree
            if let filePath = selectedDiffFile,
               let change = displayedGitFiles.first(where: { $0.path == filePath }) {
                diffText = await controller.diff(for: change, source: source)
            } else if diffScope == .uncommitted {
                diffText = await controller.fullGitDiff()
            } else if let first = displayedGitFiles.first {
                selectedDiffFile = first.path
                diffText = await controller.diff(for: first, source: .staged)
            } else {
                diffText = ""
            }
        }
    }

    private func commitAll() async {
        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        errorMessage = nil
        do {
            _ = try await controller.commitChanges(message: msg, stageAll: true, amend: false)
            commitMessage = ""
            await loadGit()
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func loadFileTree() async {
        guard controller.canReadFiles else { return }
        do {
            let tree = try await controller.listFileTree(
                relativePath: currentRelPath.isEmpty ? nil : currentRelPath,
                depth: 1
            )
            fileEntries = tree.entries.sorted { (lhs: RemoteFileEntry, rhs: RemoteFileEntry) in
                if lhs.isDir != rhs.isDir { return lhs.isDir }
                return lhs.path.localizedStandardCompare(rhs.path) == .orderedAscending
            }
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func performFileSearch() async {
        let q = fileSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            fileSearchMatches = []
            return
        }
        let matches = await controller.searchWorkspaceFiles(query: q, limit: 50)
        fileSearchMatches = matches.map(\.relativePath)
    }

    private func openRemoteFile(path: String) async {
        do {
            openedFile = try await controller.readFileContent(
                relativePath: path,
                startLine: 1,
                endLine: 400,
                maxBytes: 150_000
            )
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func diffLineColor(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red }
        if line.hasPrefix("@@") { return .cyan }
        return .primary
    }

    private func diffLineBackground(_ line: String) -> Color {
        if line.hasPrefix("+") && !line.hasPrefix("+++") { return .green.opacity(0.10) }
        if line.hasPrefix("-") && !line.hasPrefix("---") { return .red.opacity(0.10) }
        if line.hasPrefix("@@") { return .cyan.opacity(0.08) }
        return .clear
    }
}

private struct OpenedRemoteFileItem: Identifiable {
    let response: RemoteFileContentResponse
    var id: String { response.path }
}

private struct IOSRemoteFileViewerSheet: View {
    let file: RemoteFileContentResponse
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                let lines = file.content.split(separator: "\n", omittingEmptySubsequences: false)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { idx, line in
                        HStack(alignment: .top, spacing: 10) {
                            Text("\(file.startLine + idx)")
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(.tertiary)
                                .frame(width: 36, alignment: .trailing)
                            Text(String(line))
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                        }
                    }
                }
                .padding(12)
            }
            .navigationTitle((file.path as NSString).lastPathComponent)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Done") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        UIPasteboard.general.string = file.content
                    } label: {
                        Label("Copy", systemImage: "doc.on.doc")
                    }
                }
            }
        }
    }
}
