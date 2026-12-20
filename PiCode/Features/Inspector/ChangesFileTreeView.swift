//
//  ChangesFileTreeView.swift
//  PiCode
//
//  File tree presentation for the Review (`ChangesPane`) panel:
//  - Compact List / Tree switcher embedded in the glass header bar
//  - Compacted Changed-Files directory tree (strictly repository-local, non-temporary)
//  - Full Repository directory tree with live change badges, modified-folder dots,
//    hidden-file toggle, and async filename/path filtering
//

import AppKit
import SwiftUI

// MARK: - Compact List / Tree Icon Switcher

struct ChangesViewModeToggle: View {
    @Binding var selection: ChangesViewMode

    @Namespace private var selectionNamespace
    @State private var hoveredMode: ChangesViewMode?

    var body: some View {
        HStack(spacing: 2) {
            modeButton(.list, icon: "text-align-left", help: "List view")
            modeButton(.tree, icon: "folder-open", help: "File tree view")
        }
        .padding(2.5)
        .background(
            Capsule()
                .fill(Color.primary.opacity(0.065))
        )
        .overlay(
            Capsule()
                .stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
        )
        .fixedSize()
    }

    private func modeButton(
        _ mode: ChangesViewMode,
        icon: String,
        help: LocalizedStringKey
    ) -> some View {
        let isSelected = selection == mode
        let isHovered = hoveredMode == mode

        return Button {
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                selection = mode
            }
        } label: {
            HugeIcon(name: icon, size: 12)
                .foregroundStyle(
                    isSelected
                        ? Color.primary
                        : (isHovered ? Color.primary.opacity(0.88) : Color.secondary)
                )
                .frame(width: 24, height: 20)
                .background {
                    if isSelected {
                        DiffSlidingCapsuleThumb(usesSolidFallback: true)
                            .matchedGeometryEffect(id: "changesViewModeThumb", in: selectionNamespace)
                    } else if isHovered {
                        Capsule()
                            .fill(AppTheme.sidebarRowHighlight.opacity(0.5))
                    }
                }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { inside in
            if inside {
                hoveredMode = mode
            } else if hoveredMode == mode {
                hoveredMode = nil
            }
        }
        .help(help)
        .accessibilityLabel(help)
    }
}

// MARK: - Changed-Files Tree

struct ChangesTreeSection: Identifiable {
    var id: String
    var title: LocalizedStringKey?
    var source: DiffSource
    var result: ChangesFileTreeBuildResult
}

struct ChangesTreeSectionsView: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var sections: [ChangesTreeSection]
    var occurrences: [String: Int]
    @Binding var collapsedDirectoryIDs: Set<String>
    var onSwitchToList: () -> Void
    var onSwitchToAllFiles: () -> Void

    private var totalEligibleCount: Int {
        sections.reduce(0) { $0 + $1.result.eligibleCount }
    }

    private var totalExcludedCount: Int {
        sections.reduce(0) { $0 + $1.result.excludedChanges.count }
    }

    var body: some View {
        if totalEligibleCount == 0 && totalExcludedCount > 0 {
            VStack(spacing: 14) {
                EmptyStateView(
                    systemImage: "folder-02",
                    title: "No repository files in changes",
                    message: "Only actual non-temporary files inside this repository appear in the file tree."
                )
                HStack(spacing: 8) {
                    Button("View List", action: onSwitchToList)
                        .buttonStyle(.settingsPill)
                    Button("All Files", action: onSwitchToAllFiles)
                        .buttonStyle(.settingsPillProminent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(sections.enumerated()), id: \.element.id) { sectionIndex, section in
                        if !section.result.roots.isEmpty {
                            if let title = section.title {
                                HStack(spacing: 6) {
                                    Text(title)
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.secondary)
                                    Text(verbatim: "\(section.result.eligibleCount)")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 12)
                                .padding(.top, sectionIndex == 0 ? 10 : 14)
                                .padding(.bottom, 4)
                            }
                            ForEach(section.result.roots) { node in
                                ChangesTreeNodeRow(
                                    node: node,
                                    depth: 0,
                                    state: state,
                                    controller: controller,
                                    occurrences: occurrences,
                                    collapsedDirectoryIDs: $collapsedDirectoryIDs
                                )
                            }
                        }
                    }

                    if totalExcludedCount > 0 {
                        excludedNoticeFooter(count: totalExcludedCount)
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(AppTheme.background)
        }
    }

    private func excludedNoticeFooter(count: Int) -> some View {
        HStack(spacing: 6) {
            HugeIcon(name: "information-circle", size: 12)
                .foregroundStyle(.tertiary)
            Text("\(count) item(s) outside this repository or temporary are shown in List view.")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button("List", action: onSwitchToList)
                .buttonStyle(.borderless)
                .font(.caption2.weight(.medium))
                .foregroundStyle(Color.accentColor)
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 6)
    }
}

struct ChangesTreeNodeRow: View {
    var node: ChangesFileTreeNode
    var depth: Int
    @Bindable var state: AppState
    var controller: PiSessionController
    var occurrences: [String: Int]
    @Binding var collapsedDirectoryIDs: Set<String>

    @State private var isHovering = false

    var body: some View {
        switch node.kind {
        case .directory(let relativePath, let displayName, let children, let fileCount, let additions, let deletions):
            let isCollapsed = collapsedDirectoryIDs.contains(node.id)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        if isCollapsed {
                            collapsedDirectoryIDs.remove(node.id)
                        } else {
                            collapsedDirectoryIDs.insert(node.id)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        HugeIcon(name: isCollapsed ? "arrow-right-01" : "arrow-down-01", size: 10)
                            .foregroundStyle(.tertiary)
                            .frame(width: 12)
                        HugeIcon(name: isCollapsed ? "folder-02" : "folder-open", size: 14)
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                            .frame(width: 15)
                        Text(verbatim: displayName)
                            .font(.callout.weight(.medium))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: "\(fileCount)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                        Spacer(minLength: 4)
                        DiffStatView(additions: additions, deletions: deletions)
                    }
                    .padding(.leading, CGFloat(depth) * 14 + 10)
                    .padding(.trailing, 12)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovering ? AppTheme.sidebarRowHighlight.opacity(0.45) : .clear)
                        .padding(.horizontal, 6)
                )
                .onHover { isHovering = $0 }
                .help(relativePath)

                if !isCollapsed {
                    ForEach(children) { child in
                        ChangesTreeNodeRow(
                            node: child,
                            depth: depth + 1,
                            state: state,
                            controller: controller,
                            occurrences: occurrences,
                            collapsedDirectoryIDs: $collapsedDirectoryIDs
                        )
                    }
                }
            }

        case .file(let change, let eligibleFile, let source):
            let fileName = (eligibleFile.relativePath as NSString).lastPathComponent
            let isActive = state.activeInspectorWorkspace.activeTab == .diff(path: change.path, source: source)
            let count = occurrences[change.path] ?? 1
            let gitMatch = controller.git.changes.first { $0.path == change.path }

            HStack(spacing: 6) {
                Button {
                    state.openInspectorTab(.diff(path: change.path, source: source), line: nil)
                } label: {
                    HStack(spacing: 6) {
                        Text(change.status.rawValue)
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(Self.statusColor(for: change.status))
                            .frame(width: 14)
                        FileTypeIcon(path: eligibleFile.canonicalPath, size: 14)
                        Text(verbatim: fileName)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        DiffStatView(additions: change.additions, deletions: change.deletions)
                        if source == .staged {
                            HugeIcon(name: "seal", size: 11)
                                .foregroundStyle(.tertiary)
                                .help("Staged")
                        }
                        if count > 1 {
                            Text("×\(count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .help("Pi touched this file \(count) times this session")
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if change.status != .deleted {
                    DiffCircularIconButton(
                        iconName: "note-01",
                        iconSize: 12,
                        diameter: 22,
                        help: "Edit file"
                    ) {
                        state.openInspectorTab(.file(path: eligibleFile.canonicalPath), line: nil)
                    }
                    .opacity(isHovering || isActive ? 1 : 0.45)
                }
            }
            .padding(.leading, CGFloat(depth) * 14 + 22)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isActive ? AppTheme.sidebarRowHighlight : (isHovering ? AppTheme.sidebarRowHighlight.opacity(0.55) : .clear))
                    .padding(.horizontal, 6)
            )
            .onHover { isHovering = $0 }
            .help(eligibleFile.relativePath)
            .contextMenu {
                ChangedFileContextMenu(
                    change: change,
                    source: source,
                    gitMatch: gitMatch,
                    canonicalPath: eligibleFile.canonicalPath,
                    relativePath: eligibleFile.relativePath,
                    state: state,
                    controller: controller
                )
            }
        }
    }

    static func statusColor(for status: GitFileChange.Status) -> Color {
        switch status {
        case .added, .untracked: return AppTheme.diffAddedAccent
        case .deleted: return AppTheme.diffRemovedAccent
        case .conflicted: return .orange
        case .renamed, .copied: return .blue
        default: return .secondary
        }
    }
}

/// Shared context menu for changed-file rows across `ChangesPane` list and tree views.
struct ChangedFileContextMenu: View {
    var change: GitFileChange
    var source: DiffSource
    var gitMatch: GitFileChange?
    var canonicalPath: String
    var relativePath: String
    @Bindable var state: AppState
    var controller: PiSessionController

    var body: some View {
        if source == .sessionWrite {
            Button("View Session Diff") {
                state.openInspectorTab(.diff(path: change.path, source: .sessionWrite), line: nil)
            }
            if let gitMatch {
                if gitMatch.hasUnstagedChanges || gitMatch.status == .untracked {
                    Button("View Working Tree Diff") {
                        state.openInspectorTab(.diff(path: change.path, source: .workingTree), line: nil)
                    }
                }
                if gitMatch.hasStagedChanges {
                    Button("View Staged Diff") {
                        state.openInspectorTab(.diff(path: change.path, source: .staged), line: nil)
                    }
                }
            }
        } else {
            if change.hasUnstagedChanges || change.status == .untracked {
                Button("View Working Tree Diff") {
                    state.openInspectorTab(.diff(path: change.path, source: .workingTree), line: nil)
                }
            }
            if change.hasStagedChanges {
                Button("View Staged Diff") {
                    state.openInspectorTab(.diff(path: change.path, source: .staged), line: nil)
                }
            }
        }
        if change.status != .deleted {
            Button("Edit File") {
                state.openInspectorTab(.file(path: canonicalPath), line: nil)
            }
            Button("Reference in Composer") {
                controller.composerInsertion = "@" + relativePath + " "
            }
        }
        Divider()
        Button("Reveal in Finder") {
            WorkspaceLauncher.reveal(canonicalPath)
        }
        Button("Copy Relative Path") {
            state.copyToPasteboard(relativePath)
        }
    }
}

// MARK: - Full Repository File Tree ("All Files")

struct RepoFileChangeBadge {
    var change: GitFileChange
    var preferredSource: DiffSource
}

struct RepoAllFilesTreeView: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var repoRoot: String
    var includeHidden: Bool
    var searchQuery: String
    var refreshRevision: Int
    var changesByCanonicalPath: [String: RepoFileChangeBadge]
    var modifiedDirectoryPaths: Set<String>
    @Binding var expandedDirectories: Set<String>
    @Binding var selectedPreviewPath: String?
    @Binding var wrapsText: Bool

    @State private var rootChildren: [FileNode] = []
    @State private var searchResults: [FileNode] = []
    @State private var isSearching = false

    private var trimmedQuery: String {
        searchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var rootLoadKey: String {
        "\(repoRoot)::\(includeHidden)::\(refreshRevision)"
    }

    private var searchTaskKey: String {
        "\(repoRoot)::\(includeHidden)::\(refreshRevision)::\(trimmedQuery)"
    }

    var body: some View {
        Group {
            if let previewPath = selectedPreviewPath {
                VSplitView {
                    treeOrSearchPane
                        .frame(minHeight: 140, idealHeight: 230, maxHeight: .infinity)
                    RepoReadOnlyFilePreviewPane(
                        filePath: previewPath,
                        repoRoot: repoRoot,
                        refreshRevision: refreshRevision,
                        badge: changesByCanonicalPath[previewPath],
                        state: state,
                        controller: controller,
                        wrapsText: $wrapsText,
                        onClose: { selectedPreviewPath = nil }
                    )
                    .frame(minHeight: 180, maxHeight: .infinity)
                }
            } else {
                treeOrSearchPane
            }
        }
        .task(id: rootLoadKey) {
            let root = repoRoot
            let hidden = includeHidden
            let loaded = await Task.detached(priority: .userInitiated) {
                RepoFileTreePolicy.eligibleDirectoryChildren(
                    of: root,
                    repoRoot: root,
                    includeHidden: hidden
                )
            }.value
            guard !Task.isCancelled else { return }
            rootChildren = loaded
            if let current = selectedPreviewPath,
               !FileManager.default.fileExists(atPath: current) {
                selectedPreviewPath = nil
            }
        }
        .task(id: searchTaskKey) {
            let query = trimmedQuery
            guard !query.isEmpty else {
                searchResults = []
                isSearching = false
                return
            }
            isSearching = true
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled else { return }
            let root = repoRoot
            let hidden = includeHidden
            let found = await Task.detached(priority: .userInitiated) {
                RepoFileTreePolicy.searchEligibleFiles(
                    repoRoot: root,
                    query: query,
                    includeHidden: hidden,
                    limit: 250
                )
            }.value
            guard !Task.isCancelled else { return }
            searchResults = found
            isSearching = false
        }
    }

    @ViewBuilder
    private var treeOrSearchPane: some View {
        if !trimmedQuery.isEmpty {
            searchResultsList
        } else if rootChildren.isEmpty {
            EmptyStateView(
                systemImage: "folder-02",
                title: "Empty folder",
                message: "No eligible files were found inside this repository."
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(rootChildren) { node in
                        RepoDirectoryTreeRow(
                            node: node,
                            depth: 0,
                            repoRoot: repoRoot,
                            includeHidden: includeHidden,
                            refreshRevision: refreshRevision,
                            state: state,
                            controller: controller,
                            changesByCanonicalPath: changesByCanonicalPath,
                            modifiedDirectoryPaths: modifiedDirectoryPaths,
                            expandedDirectories: $expandedDirectories,
                            selectedPreviewPath: $selectedPreviewPath
                        )
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(AppTheme.background)
        }
    }

    @ViewBuilder
    private var searchResultsList: some View {
        if isSearching && searchResults.isEmpty {
            VStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Searching repository…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background)
        } else if searchResults.isEmpty {
            EmptyStateView(
                systemImage: "search-01",
                title: "No matching files",
                message: "Try a different filename or path filter."
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(searchResults) { node in
                        RepoSearchFileRow(
                            node: node,
                            repoRoot: repoRoot,
                            state: state,
                            controller: controller,
                            badge: changesByCanonicalPath[node.path],
                            selectedPreviewPath: $selectedPreviewPath
                        )
                    }
                }
                .padding(.vertical, 6)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
            .background(AppTheme.background)
        }
    }
}

private struct RepoDirectoryTreeRow: View {
    var node: FileNode
    var depth: Int
    var repoRoot: String
    var includeHidden: Bool
    var refreshRevision: Int
    @Bindable var state: AppState
    var controller: PiSessionController
    var changesByCanonicalPath: [String: RepoFileChangeBadge]
    var modifiedDirectoryPaths: Set<String>
    @Binding var expandedDirectories: Set<String>
    @Binding var selectedPreviewPath: String?

    @State private var children: [FileNode]?
    @State private var isHovering = false

    private var isExpanded: Bool {
        expandedDirectories.contains(node.path)
    }

    private var relativePath: String {
        ProjectFileTree.relativePath(of: node.path, from: repoRoot)
    }

    private var childLoadKey: String {
        "\(node.path)::\(isExpanded)::\(includeHidden)::\(refreshRevision)"
    }

    var body: some View {
        if node.isDirectory {
            let hasModifiedDescendants = modifiedDirectoryPaths.contains(node.path)
            VStack(alignment: .leading, spacing: 0) {
                Button {
                    withAnimation(.easeInOut(duration: 0.14)) {
                        if isExpanded {
                            expandedDirectories.remove(node.path)
                        } else {
                            expandedDirectories.insert(node.path)
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        HugeIcon(name: isExpanded ? "arrow-down-01" : "arrow-right-01", size: 10)
                            .foregroundStyle(.tertiary)
                            .frame(width: 12)
                        HugeIcon(name: isExpanded ? "folder-open" : "folder-02", size: 14)
                            .foregroundStyle(Color.accentColor.opacity(0.85))
                            .frame(width: 15)
                        Text(verbatim: node.name)
                            .font(.callout)
                            .foregroundStyle(hasModifiedDescendants ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if hasModifiedDescendants {
                            Circle()
                                .fill(Color.accentColor.opacity(0.85))
                                .frame(width: 5, height: 5)
                                .help("Contains modified files")
                        }
                    }
                    .padding(.leading, CGFloat(depth) * 14 + 10)
                    .padding(.trailing, 12)
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(isHovering ? AppTheme.sidebarRowHighlight.opacity(0.45) : .clear)
                        .padding(.horizontal, 6)
                )
                .onHover { isHovering = $0 }
                .help(relativePath)
                .contextMenu {
                    Button("Reveal in Finder") {
                        WorkspaceLauncher.reveal(node.path)
                    }
                    Button("Copy Relative Path") {
                        state.copyToPasteboard(relativePath)
                    }
                }

                if isExpanded, let children {
                    ForEach(children) { child in
                        RepoDirectoryTreeRow(
                            node: child,
                            depth: depth + 1,
                            repoRoot: repoRoot,
                            includeHidden: includeHidden,
                            refreshRevision: refreshRevision,
                            state: state,
                            controller: controller,
                            changesByCanonicalPath: changesByCanonicalPath,
                            modifiedDirectoryPaths: modifiedDirectoryPaths,
                            expandedDirectories: $expandedDirectories,
                            selectedPreviewPath: $selectedPreviewPath
                        )
                    }
                }
            }
            .task(id: childLoadKey) {
                guard isExpanded else {
                    children = nil
                    return
                }
                let dirPath = node.path
                let root = repoRoot
                let hidden = includeHidden
                let loaded = await Task.detached(priority: .userInitiated) {
                    RepoFileTreePolicy.eligibleDirectoryChildren(
                        of: dirPath,
                        repoRoot: root,
                        includeHidden: hidden
                    )
                }.value
                guard !Task.isCancelled else { return }
                children = loaded
            }
        } else {
            let badge = changesByCanonicalPath[node.path]
            let isSelected = selectedPreviewPath == node.path
            let isActiveFile: Bool = {
                if isSelected { return true }
                if case .file(let openPath) = state.activeInspectorWorkspace.activeTab {
                    return CanonicalPath.of(openPath) == node.path
                }
                if let badge,
                   state.activeInspectorWorkspace.activeTab == .diff(path: badge.change.path, source: badge.preferredSource) {
                    return true
                }
                return false
            }()

            HStack(spacing: 6) {
                Button {
                    selectedPreviewPath = node.path
                } label: {
                    HStack(spacing: 6) {
                        FileTypeIcon(path: node.path, size: 14)
                        Text(verbatim: node.name)
                            .font(.callout)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let badge {
                            DiffStatView(additions: badge.change.additions, deletions: badge.change.deletions)
                            Text(badge.change.status.rawValue)
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(ChangesTreeNodeRow.statusColor(for: badge.change.status))
                                .frame(width: 14)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if let badge {
                    DiffCircularIconButton(
                        iconName: "edit-02",
                        iconSize: 12,
                        diameter: 22,
                        help: "View Diff"
                    ) {
                        state.openInspectorTab(.diff(path: badge.change.path, source: badge.preferredSource), line: nil)
                    }
                    .opacity(isHovering || isActiveFile ? 1 : 0.45)
                }
            }
            .padding(.leading, CGFloat(depth) * 14 + 27)
            .padding(.trailing, 10)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isSelected ? Color.accentColor.opacity(0.14)
                          : (isActiveFile ? AppTheme.sidebarRowHighlight
                             : (isHovering ? AppTheme.sidebarRowHighlight.opacity(0.55) : .clear)))
                    .padding(.horizontal, 6)
            )
            .onHover { isHovering = $0 }
            .help(relativePath)
            .contextMenu {
                RepoFileContextMenu(
                    path: node.path,
                    relativePath: relativePath,
                    badge: badge,
                    state: state,
                    controller: controller,
                    selectedPreviewPath: $selectedPreviewPath
                )
            }
        }
    }
}

private struct RepoFileContextMenu: View {
    var path: String
    var relativePath: String
    var badge: RepoFileChangeBadge?
    @Bindable var state: AppState
    var controller: PiSessionController
    @Binding var selectedPreviewPath: String?

    var body: some View {
        Button("Preview File (Read-only)") {
            selectedPreviewPath = path
        }
        Button("Open in Editor Tab") {
            state.openInspectorTab(.file(path: path), line: nil)
        }
        if let badge {
            Button("View Diff") {
                state.openInspectorTab(.diff(path: badge.change.path, source: badge.preferredSource), line: nil)
            }
        }
        Button("Reference in Composer") {
            controller.composerInsertion = "@" + relativePath + " "
        }
        Divider()
        Button("Reveal in Finder") {
            WorkspaceLauncher.reveal(path)
        }
        Button("Copy Relative Path") {
            state.copyToPasteboard(relativePath)
        }
    }
}

private struct RepoSearchFileRow: View {
    var node: FileNode
    var repoRoot: String
    @Bindable var state: AppState
    var controller: PiSessionController
    var badge: RepoFileChangeBadge?
    @Binding var selectedPreviewPath: String?

    @State private var isHovering = false

    private var relativePath: String {
        ProjectFileTree.relativePath(of: node.path, from: repoRoot)
    }

    private var parentDirectory: String {
        let dir = (relativePath as NSString).deletingLastPathComponent
        return dir == "." ? "" : dir
    }

    var body: some View {
        let isSelected = selectedPreviewPath == node.path
        let isActiveFile: Bool = {
            if isSelected { return true }
            if case .file(let openPath) = state.activeInspectorWorkspace.activeTab {
                return CanonicalPath.of(openPath) == node.path
            }
            return false
        }()

        HStack(spacing: 6) {
            Button {
                selectedPreviewPath = node.path
            } label: {
                HStack(spacing: 7) {
                    FileTypeIcon(path: node.path, size: 14)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: node.name)
                            .font(.callout)
                            .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                            .lineLimit(1)
                        if !parentDirectory.isEmpty {
                            Text(verbatim: parentDirectory)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 4)
                    if let badge {
                        DiffStatView(additions: badge.change.additions, deletions: badge.change.deletions)
                        Text(badge.change.status.rawValue)
                            .font(.caption2.monospaced().weight(.semibold))
                            .foregroundStyle(ChangesTreeNodeRow.statusColor(for: badge.change.status))
                            .frame(width: 14)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if let badge {
                DiffCircularIconButton(
                    iconName: "edit-02",
                    iconSize: 12,
                    diameter: 22,
                    help: "View Diff"
                ) {
                    state.openInspectorTab(.diff(path: badge.change.path, source: badge.preferredSource), line: nil)
                }
                .opacity(isHovering || isActiveFile ? 1 : 0.45)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(isSelected ? Color.accentColor.opacity(0.14)
                      : (isActiveFile ? AppTheme.sidebarRowHighlight
                         : (isHovering ? AppTheme.sidebarRowHighlight.opacity(0.55) : .clear)))
                .padding(.horizontal, 6)
        )
        .onHover { isHovering = $0 }
        .help(relativePath)
        .contextMenu {
            RepoFileContextMenu(
                path: node.path,
                relativePath: relativePath,
                badge: badge,
                state: state,
                controller: controller,
                selectedPreviewPath: $selectedPreviewPath
            )
        }
    }
}

// MARK: - Inline Read-Only File Preview Pane

private struct RepoReadOnlyFilePreviewPane: View {
    var filePath: String
    var repoRoot: String
    var refreshRevision: Int
    var badge: RepoFileChangeBadge?
    @Bindable var state: AppState
    var controller: PiSessionController
    @Binding var wrapsText: Bool
    var onClose: () -> Void

    @State private var preview: FilePreview?
    @State private var previewImage: NSImage?
    @State private var imageByteSize: Int = 0
    @State private var isLoading = true
    @State private var loadsFullFile = false
    @State private var viewMode: FileViewMode = .preview

    private var relativePath: String {
        ProjectFileTree.relativePath(of: filePath, from: repoRoot)
    }

    private var fileName: String {
        (filePath as NSString).lastPathComponent
    }

    private var isImageFile: Bool {
        FileClassification.isImage(path: filePath)
    }

    private var renderKind: FileRenderKind? {
        FileRenderKind.detect(forPath: filePath)
    }

    private var canTogglePreview: Bool {
        !isImageFile && renderKind != nil && preview?.error == nil && !(preview?.text.isEmpty ?? true)
    }

    private var loadKey: String {
        "\(filePath)::\(refreshRevision)::\(loadsFullFile)"
    }

    var body: some View {
        let _ = state.preferences.appearanceRevision

        VStack(spacing: 0) {
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)

            headerBar

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.75))
                .frame(height: 1)

            previewBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(AppTheme.background)
        .onChange(of: filePath) { _, _ in
            loadsFullFile = false
            viewMode = .preview
        }
        .task(id: loadKey) {
            await loadPreview()
        }
    }

    private var headerBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                FileTypeIcon(path: filePath, size: 13)
                Text(verbatim: fileName)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Text("Read-only")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.sidebarRowHighlight, in: Capsule())
                    .fixedSize()

                if !isImageFile, let preview, preview.error == nil {
                    Text(verbatim: preview.language.label)
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .fixedSize()
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    if let badge {
                        DiffCircularIconButton(
                            iconName: "edit-02",
                            iconSize: 11,
                            diameter: 22,
                            help: "View Diff"
                        ) {
                            state.openInspectorTab(.diff(path: badge.change.path, source: badge.preferredSource), line: nil)
                        }
                    }

                    DiffCircularIconButton(
                        iconName: "task-add-01",
                        iconSize: 11,
                        diameter: 22,
                        help: "Reference this file in the composer as @path"
                    ) {
                        controller.composerInsertion = "@" + relativePath + " "
                    }

                    if !isImageFile, let preview, preview.error == nil {
                        if !canTogglePreview || viewMode == .raw {
                            DiffCircularIconButton(
                                iconName: "text-align-left",
                                iconSize: 11,
                                diameter: 22,
                                isActive: wrapsText,
                                help: "Text Wrap"
                            ) {
                                wrapsText.toggle()
                            }
                        }

                        CopyButton(text: preview.text, help: "Copy contents")
                    }

                    DiffCircularIconButton(
                        iconName: "arrow-up-right-01",
                        iconSize: 11,
                        diameter: 22,
                        help: "Open in Editor Tab"
                    ) {
                        state.openInspectorTab(.file(path: filePath), line: nil)
                    }

                    DiffCircularIconButton(
                        iconName: "folder-02",
                        iconSize: 11,
                        diameter: 22,
                        help: "Reveal in Finder"
                    ) {
                        WorkspaceLauncher.reveal(filePath)
                    }

                    DiffCircularIconButton(
                        iconName: "cancel-circle",
                        iconSize: 11,
                        diameter: 22,
                        help: "Close preview",
                        action: onClose
                    )
                }
            }

            HStack(spacing: 8) {
                Text(verbatim: relativePath)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .help(relativePath)

                if isImageFile {
                    if let image = previewImage {
                        Text(verbatim: "\(Int(image.size.width))×\(Int(image.size.height))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                    if imageByteSize > 0 {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(imageByteSize), countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                } else if let preview {
                    if preview.byteSize > 0 {
                        Text(verbatim: ByteCountFormatter.string(fromByteCount: Int64(preview.byteSize), countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                    if preview.truncated {
                        StatusPill(text: "preview truncated", tint: .orange)
                        Button("Show All") {
                            loadsFullFile = true
                        }
                        .buttonStyle(.borderless)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(Color.accentColor)
                    }
                }

                Spacer(minLength: 0)

                if canTogglePreview {
                    FileViewModeControl(selection: $viewMode)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.elevated)
    }

    @ViewBuilder
    private var previewBody: some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
        } else if isImageFile {
            RasterImageFilePreviewView(
                filePath: filePath,
                preloadedImage: previewImage,
                preloadedByteSize: imageByteSize,
                isCompact: true
            )
        } else if let preview {
            if let error = preview.error {
                VStack(spacing: 12) {
                    EmptyStateView(
                        systemImage: "file-01",
                        title: "Cannot preview this file",
                        verbatimMessage: error
                    )
                    Button("Reveal in Finder") {
                        WorkspaceLauncher.reveal(filePath)
                    }
                    .buttonStyle(.settingsPill)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
            } else if preview.text.isEmpty {
                EmptyStateView(
                    systemImage: "file-01",
                    title: "Empty file",
                    message: "This file has no content."
                )
            } else if let renderKind, viewMode == .preview {
                FileRenderPreviewView(
                    filePath: filePath,
                    kind: renderKind,
                    text: preview.text,
                    isCompact: true,
                    onSwitchToRaw: { viewMode = .raw }
                )
            } else {
                CodeViewer(
                    text: preview.text,
                    language: preview.language,
                    highlightLine: nil,
                    wrapsText: wrapsText
                )
                .annotationSurface(
                    .file(filePath: relativePath),
                    in: state.annotationSurfaces
                )
            }
        }
    }

    private func loadPreview() async {
        isLoading = true
        let targetPath = filePath
        let root = repoRoot
        let full = loadsFullFile

        let canonicalTarget = CanonicalPath.of(targetPath)
        let canonicalRoot = CanonicalPath.of(root)
        guard RepoFileTreePolicy.isStrictlyInsideDirectory(canonicalTarget, root: canonicalRoot),
              !RepoFileTreePolicy.isTemporaryLocation(canonicalTarget) else {
            preview = FilePreview(
                path: targetPath,
                text: "",
                truncated: false,
                byteSize: 0,
                modifiedAt: nil,
                error: L10n.string("Only actual non-temporary files inside this repository can be previewed.")
            )
            previewImage = nil
            isLoading = false
            return
        }

        if FileClassification.isImage(path: canonicalTarget) {
            let loaded = await Task.detached(priority: .userInitiated) { () -> (Data?, Int) in
                let attrs = try? FileManager.default.attributesOfItem(atPath: canonicalTarget)
                let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
                let data = try? Data(contentsOf: URL(fileURLWithPath: canonicalTarget))
                return (data, size)
            }.value
            guard !Task.isCancelled else { return }
            preview = nil
            imageByteSize = loaded.1
            previewImage = loaded.0.flatMap(NSImage.init(data:))
            isLoading = false
            return
        }

        let loaded = await Task.detached(priority: .userInitiated) { () -> FilePreview in
            full
                ? FilePreviewLoader.loadFully(path: canonicalTarget)
                : FilePreviewLoader.load(path: canonicalTarget)
        }.value
        guard !Task.isCancelled else { return }
        previewImage = nil
        imageByteSize = 0
        preview = loaded
        isLoading = false
    }
}
