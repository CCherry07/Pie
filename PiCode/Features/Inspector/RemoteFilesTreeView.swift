//
//  RemoteFilesTreeView.swift
//  PiCode
//
//  Read-only remote workspace file explorer backed by `PiSessionController.listFileTree`
//  (`GET /v1/workspaces/:id/files/tree`). Never touches the local host filesystem.
//

import PieCore
import SwiftUI

struct RemoteFilesTreeView: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    @State private var entriesByPath: [String: [RemoteFileEntry]] = [:]
    @State private var expandedDirectories: Set<String> = []
    @State private var loadingDirectories: Set<String> = []
    @State private var truncatedDirectories: Set<String> = []
    @State private var showHiddenFiles = false
    @State private var filterText = ""
    @State private var errorMessage: String?
    @State private var isLoadingRoot = false

    @Environment(\.locale) private var locale

    private var hostDisplayName: String {
        controller.remoteTarget?.hostDisplayName ?? L10n.string("Remote")
    }

    private var gitStatusByPath: [String: GitFileChange.Status] {
        var map: [String: GitFileChange.Status] = [:]
        for change in controller.git.changes {
            map[change.path] = change.status
        }
        return map
    }

    private var trimmedFilter: String {
        filterText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            toolbar
            Divider()
            content
        }
        .background(AppTheme.background)
        .task(id: "\(ObjectIdentifier(controller))::\(showHiddenFiles)") {
            await reloadRoot()
        }
    }

    private var toolbar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                HStack(spacing: 4) {
                    HugeIcon(name: "globe", size: 11)
                        .foregroundStyle(.secondary)
                    Text(L10n.string("Read-only · \(hostDisplayName)"))
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(AppTheme.elevated, in: Capsule())
                .overlay(Capsule().stroke(AppTheme.cardStroke, lineWidth: 0.75))

                Spacer(minLength: 4)

                Button {
                    showHiddenFiles.toggle()
                } label: {
                    Image(systemName: showHiddenFiles ? "eye" : "eye.slash")
                        .font(.system(size: 11))
                        .foregroundStyle(showHiddenFiles ? Color.accentColor : Color.secondary)
                }
                .buttonStyle(.borderless)
                .help(showHiddenFiles ? L10n.string("Hide hidden files") : L10n.string("Show hidden files"))

                Button {
                    expandedDirectories.removeAll()
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(expandedDirectories.isEmpty)
                .help(L10n.string("Collapse All"))

                Button {
                    Task { await reloadRoot() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(isLoadingRoot)
                .help(L10n.string("Refresh"))
            }

            HStack(spacing: 6) {
                Image(systemName: "magnifyingglass")
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
                TextField(L10n.string("Filter loaded files…"), text: $filterText)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12))
                if !filterText.isEmpty {
                    Button {
                        filterText = ""
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 0.75))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    @ViewBuilder
    private var content: some View {
        if !controller.canReadFiles {
            ContentUnavailableView {
                Label("Files Unavailable", systemImage: "lock.fill")
            } description: {
                Text("This device does not have permission to browse files on the remote host.")
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if isLoadingRoot && entriesByPath[""] == nil {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Loading remote files…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let errorMessage, entriesByPath[""] == nil {
            ContentUnavailableView {
                Label("Could Not Load Remote Files", systemImage: "exclamationmark.triangle")
            } description: {
                Text(verbatim: errorMessage)
            } actions: {
                Button("Retry") {
                    Task { await reloadRoot() }
                }
                .buttonStyle(.settingsPill)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            let rows = flattenedVisibleRows()
            if rows.isEmpty {
                ContentUnavailableView {
                    Label(trimmedFilter.isEmpty ? "No Files" : "No Matching Files", systemImage: "folder")
                } description: {
                    Text(trimmedFilter.isEmpty
                        ? "This remote workspace directory is empty."
                        : "Try a different filter or expand folders to load more files.")
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        ForEach(rows) { row in
                            fileRow(row)
                        }
                        if truncatedDirectories.contains("") {
                            Text("Directory listing truncated by remote host.")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                        }
                    }
                    .padding(.vertical, 6)
                }
            }
        }
    }

    private struct FlattenedEntry: Identifiable {
        var id: String { entry.path }
        let entry: RemoteFileEntry
        let depth: Int
    }

    private func flattenedVisibleRows() -> [FlattenedEntry] {
        var result: [FlattenedEntry] = []
        let filter = trimmedFilter
        func walk(parent: String, depth: Int) {
            let children = sortedEntries(entriesByPath[parent] ?? [])
            for child in children {
                let matchesFilter = filter.isEmpty
                    || child.name.lowercased().contains(filter)
                    || child.path.lowercased().contains(filter)
                if child.isDir {
                    let isExpanded = expandedDirectories.contains(child.path)
                    if filter.isEmpty {
                        result.append(FlattenedEntry(entry: child, depth: depth))
                        if isExpanded {
                            walk(parent: child.path, depth: depth + 1)
                        }
                    } else {
                        let startCount = result.count
                        if isExpanded {
                            walk(parent: child.path, depth: depth + 1)
                        }
                        if matchesFilter || result.count > startCount {
                            result.insert(FlattenedEntry(entry: child, depth: depth), at: startCount)
                        }
                    }
                } else if matchesFilter {
                    result.append(FlattenedEntry(entry: child, depth: depth))
                }
            }
        }
        walk(parent: "", depth: 0)
        return result
    }

    private func sortedEntries(_ list: [RemoteFileEntry]) -> [RemoteFileEntry] {
        list.sorted { lhs, rhs in
            if lhs.isDir != rhs.isDir { return lhs.isDir }
            return lhs.name.localizedStandardCompare(rhs.name) == .orderedAscending
        }
    }

    @ViewBuilder
    private func fileRow(_ row: FlattenedEntry) -> some View {
        let entry = row.entry
        let isExpanded = expandedDirectories.contains(entry.path)
        let isLoading = loadingDirectories.contains(entry.path)
        let gitStatus = gitStatusByPath[entry.path]

        Button {
            if entry.isDir {
                toggleDirectory(entry.path)
            } else {
                state.openInspectorTab(.file(path: entry.path), line: nil)
            }
        } label: {
            HStack(spacing: 6) {
                if entry.isDir {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                        .frame(width: 11)
                    Image(systemName: isExpanded ? "folder.fill" : "folder")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 15)
                } else {
                    Color.clear.frame(width: 11)
                    Image(systemName: "doc.text")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                        .frame(width: 15)
                }

                Text(verbatim: entry.name)
                    .font(.system(size: 12))
                    .foregroundStyle(gitStatus == .deleted ? .secondary : .primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 4)

                if isLoading {
                    ProgressView().controlSize(.mini)
                } else if let gitStatus {
                    Text(verbatim: gitStatus.rawValue)
                        .font(.system(size: 10, weight: .semibold, design: .monospaced))
                        .foregroundStyle(statusColor(for: gitStatus))
                } else if !entry.isDir, let size = entry.sizeBytes {
                    Text(verbatim: PieCoreFormat.byteSize(Int(min(size, UInt64(Int.max)))))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.tertiary)
                }
            }
            .padding(.leading, CGFloat(row.depth) * 14 + 10)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func statusColor(for status: GitFileChange.Status) -> Color {
        switch status {
        case .added, .untracked: return .green
        case .deleted: return .red
        case .conflicted: return .orange
        case .renamed, .copied: return .blue
        default: return .secondary
        }
    }

    private func reloadRoot() async {
        isLoadingRoot = true
        errorMessage = nil
        entriesByPath.removeAll()
        truncatedDirectories.removeAll()
        defer { isLoadingRoot = false }

        do {
            let response = try await controller.listFileTree(
                relativePath: nil,
                depth: 1,
                includeHidden: showHiddenFiles
            )
            entriesByPath[""] = response.entries
            if response.truncated { truncatedDirectories.insert("") }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func toggleDirectory(_ path: String) {
        if expandedDirectories.contains(path) {
            expandedDirectories.remove(path)
            return
        }
        expandedDirectories.insert(path)
        guard entriesByPath[path] == nil else { return }
        Task {
            loadingDirectories.insert(path)
            defer { loadingDirectories.remove(path) }
            do {
                let response = try await controller.listFileTree(
                    relativePath: path,
                    depth: 1,
                    includeHidden: showHiddenFiles
                )
                entriesByPath[path] = response.entries
                if response.truncated { truncatedDirectories.insert(path) }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}
