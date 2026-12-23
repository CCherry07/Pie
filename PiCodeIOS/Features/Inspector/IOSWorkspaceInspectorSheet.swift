//
//  IOSWorkspaceInspectorSheet.swift
//  PiCodeIOS
//
//  Mobile remote Workspace Inspector: Git status + colored unified diff viewer
//  + commit action (scope-gated) and root-confined remote file browser/viewer.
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

    let host: HostDescriptor
    let supervisor: RemoteConnectionSupervisor
    let cwd: String
    let projects: [RemoteProjectSummary]
    var onSendReviewComment: ((String) -> Void)? = nil

    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @State private var selectedTab: Tab = .git
    @State private var workspaceID: String?

    // Git state
    @State private var gitStatus: RemoteGitStatusResponse?
    @State private var diffScope: String = "uncommitted"
    @State private var selectedDiffFile: String?
    @State private var gitDiff: RemoteGitDiffResponse?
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
                if selectedTab == .git, host.scopes.contains(.gitWrite), gitStatus?.isGitRepo == true {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Commit") {
                            isCommitAlertPresented = true
                        }
                        .disabled((gitStatus?.files.isEmpty ?? true))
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
                await resolveWorkspaceAndLoad()
            }
        }
    }

    // MARK: - Git Tab

    private var gitInspectorBody: some View {
        List {
            if let status = gitStatus {
                Section("Repository") {
                    LabeledContent("Branch", value: status.branch ?? IOSL10n.string("(detached)"))
                    Picker("Diff Scope", selection: $diffScope) {
                        Text("Uncommitted").tag("uncommitted")
                        Text("Staged").tag("staged")
                    }
                    .pickerStyle(.segmented)
                    .onChange(of: diffScope) { _, _ in
                        Task { await loadGitDiff() }
                    }
                }

                Section(IOSL10n.string("Changed Files (\(status.files.count))")) {
                    if status.files.isEmpty {
                        Text("Working tree clean")
                            .foregroundStyle(.secondary)
                    } else {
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

                        ForEach(status.files, id: \.path) { file in
                            Button {
                                selectedDiffFile = file.path
                                Task { await loadGitDiff() }
                            } label: {
                                HStack {
                                    Text(file.indexStatus + file.worktreeStatus)
                                        .font(.system(.caption, design: .monospaced).weight(.bold))
                                        .foregroundStyle(.orange)
                                        .frame(width: 26, alignment: .leading)
                                    Text(file.path)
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

                if let diff = gitDiff {
                    Section(diff.truncated ? IOSL10n.string("Diff (Truncated)") : IOSL10n.string("Diff")) {
                        if diff.diff.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Text("No diff lines for this scope.")
                                .foregroundStyle(.secondary)
                        } else {
                            ScrollView(.horizontal) {
                                VStack(alignment: .leading, spacing: 1) {
                                    ForEach(Array(diff.diff.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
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

    // MARK: - Networking

    private func resolveWorkspaceAndLoad() async {
        isLoading = true
        defer { isLoading = false }

        if let match = projects.first(where: { cwd.hasPrefix($0.rootPath) }) ?? projects.first {
            workspaceID = match.id
        } else if let client = try? await supervisor.makeRestClient(),
                  let fetched = try? await client.listProjects() {
            workspaceID = (fetched.first(where: { cwd.hasPrefix($0.rootPath) }) ?? fetched.first)?.id
        }

        await loadGit()
        await loadFileTree()
    }

    private func loadGit() async {
        guard let workspaceID else { return }
        errorMessage = nil
        do {
            let client = try await supervisor.makeRestClient()
            gitStatus = try await client.gitStatus(workspaceID: workspaceID)
            await loadGitDiff()
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func loadGitDiff() async {
        guard let workspaceID else { return }
        do {
            let client = try await supervisor.makeRestClient()
            gitDiff = try await client.gitDiff(
                workspaceID: workspaceID,
                scope: diffScope,
                file: selectedDiffFile,
                maxBytes: 200_000
            )
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func commitAll() async {
        guard let workspaceID else { return }
        let msg = commitMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !msg.isEmpty else { return }
        do {
            let client = try await supervisor.makeRestClient()
            _ = try await client.gitCommit(workspaceID: workspaceID, message: msg, stageAll: true)
            commitMessage = ""
            await loadGit()
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func loadFileTree() async {
        guard let workspaceID else { return }
        do {
            let client = try await supervisor.makeRestClient()
            let tree = try await client.fileTree(
                workspaceID: workspaceID,
                path: currentRelPath.isEmpty ? nil : currentRelPath,
                maxDepth: 1,
                maxEntries: 200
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
        guard let workspaceID else { return }
        let q = fileSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else {
            fileSearchMatches = []
            return
        }
        do {
            let client = try await supervisor.makeRestClient()
            fileSearchMatches = try await client.searchFiles(workspaceID: workspaceID, query: q, limit: 50)
        } catch {
            errorMessage = IOSL10n.localizeError(error)
        }
    }

    private func openRemoteFile(path: String) async {
        guard let workspaceID else { return }
        do {
            let client = try await supervisor.makeRestClient()
            openedFile = try await client.fileContent(
                workspaceID: workspaceID,
                path: path,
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
