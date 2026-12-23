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

// MARK: - Compact Review Right File-Tree Sidebar

struct ReviewFileTreeItem: Identifiable, Equatable {
    var id: String { change.id }
    var path: String
    var change: GitFileChange
    var source: DiffSource
}

/// Compact right-hand changed-file tree sidebar paired with the left multi-file
/// diff accordion inside `Review` (`ChangesPane` & `TurnDiffReviewView`).
struct ReviewFileTreeSidebar: View {
    private enum FlattenedRow: Identifiable {
        case directory(id: String, relativePath: String, displayName: String, depth: Int)
        case file(
            id: String,
            itemKey: String,
            path: String,
            displayName: String,
            iconName: String,
            canonicalPath: String,
            change: GitFileChange,
            source: DiffSource,
            depth: Int
        )

        var id: String {
            switch self {
            case .directory(let id, _, _, _): return id
            case .file(let id, _, _, _, _, _, _, _, _): return id
            }
        }
    }

    private struct BuildTaskKey: Equatable {
        var projectPath: String
        var activeGitDir: String
        var gitRoot: String
        var isRepository: Bool
        var repoCount: Int
        var itemCount: Int
        var firstID: String?
        var lastID: String?
        var itemsDigest: Int
    }

    var items: [ReviewFileTreeItem]
    var selectedPath: String?
    @Binding var collapsedDirectoryIDs: Set<String>
    @Bindable var state: AppState
    var controller: PiSessionController
    var onSelectFile: (String) -> Void
    var onOpenStandaloneDiff: (String, DiffSource) -> Void

    @State private var builtTree: ChangesFileTreeBuildResult?
    @State private var flattenedRows: [FlattenedRow] = []
    @State private var hoverCoordinator = ReviewRowHoverCoordinator()

    private var buildTaskKey: BuildTaskKey {
        var hasher = Hasher()
        for item in items {
            hasher.combine(item.id)
            hasher.combine(item.change.status.rawValue)
            hasher.combine(item.source.rawValue)
        }
        return BuildTaskKey(
            projectPath: controller.projectPath,
            activeGitDir: controller.activeGitDirectory,
            gitRoot: controller.git.root ?? "",
            isRepository: controller.gitWorkspace.hasAnyRepository || controller.git.isRepository,
            repoCount: controller.gitWorkspace.repositories.count,
            itemCount: items.count,
            firstID: items.first?.id,
            lastID: items.last?.id,
            itemsDigest: hasher.finalize()
        )
    }

    private var sourceByItemID: [String: DiffSource] {
        Dictionary(items.map { ($0.id, $0.source) }, uniquingKeysWith: { first, _ in first })
    }

    private func standaloneDiffPath(for change: GitFileChange, canonicalPath: String? = nil) -> String {
        if let repoRoot = change.repositoryRoot,
           CanonicalPath.of(repoRoot) != CanonicalPath.of(controller.projectPath) {
            if let canonicalPath, !canonicalPath.isEmpty {
                return canonicalPath
            }
            return InspectorPathHelper.absolutePath(for: change.path, projectPath: repoRoot)
        }
        return change.path
    }

    private func rebuildFlattenedRows(from built: ChangesFileTreeBuildResult?) {
        guard let built, !built.roots.isEmpty else {
            flattenedRows = []
            return
        }
        let sources = sourceByItemID
        let collapsed = collapsedDirectoryIDs
        var rows: [FlattenedRow] = []
        rows.reserveCapacity(built.eligibleCount + built.directoryIDs.count)

        func walk(_ nodes: [ChangesFileTreeNode], depth: Int) {
            for node in nodes {
                switch node.kind {
                case .directory(let relativePath, let displayName, let children, _, _, _):
                    rows.append(.directory(id: node.id, relativePath: relativePath, displayName: displayName, depth: depth))
                    if !collapsed.contains(node.id) {
                        walk(children, depth: depth + 1)
                    }
                case .file(let change, let eligibleFile, let fallbackSource):
                    let resolvedSource = sources[change.id] ?? fallbackSource
                    rows.append(.file(
                        id: node.id,
                        itemKey: change.id,
                        path: change.path,
                        displayName: (eligibleFile.relativePath as NSString).lastPathComponent,
                        iconName: FileIconResolver.iconName(for: eligibleFile.relativePath),
                        canonicalPath: eligibleFile.canonicalPath,
                        change: change,
                        source: resolvedSource,
                        depth: depth
                    ))
                }
            }
        }
        walk(built.roots, depth: 0)
        flattenedRows = rows
        hoverCoordinator.prune(keeping: Set(rows.map(\.id)))
    }

    var body: some View {
        let built = builtTree
        let allDirIDs = built?.directoryIDs ?? []
        let allDirsCollapsed = !allDirIDs.isEmpty && allDirIDs.isSubset(of: collapsedDirectoryIDs)

        VStack(spacing: 0) {
            HStack(spacing: 6) {
                Text("Files")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)

                Spacer(minLength: 4)

                Text(verbatim: "\(items.count)")
                    .font(.system(size: 11.5).monospacedDigit())
                    .foregroundStyle(.tertiary)

                if !allDirIDs.isEmpty {
                    DiffCircularIconButton(
                        iconName: allDirsCollapsed ? "arrow-down-01" : "shrink",
                        iconSize: 10.5,
                        diameter: 20,
                        help: allDirsCollapsed ? "Expand all folders" : "Collapse all folders"
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            if allDirsCollapsed {
                                collapsedDirectoryIDs.subtract(allDirIDs)
                            } else {
                                collapsedDirectoryIDs.formUnion(allDirIDs)
                            }
                        }
                    }
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 1) {
                    if !flattenedRows.isEmpty {
                        ForEach(flattenedRows) { row in
                            switch row {
                            case .directory(let id, let relativePath, let displayName, let depth):
                                ReviewSidebarDirectoryRow(
                                    id: id,
                                    relativePath: relativePath,
                                    displayName: displayName,
                                    depth: depth,
                                    isCollapsed: collapsedDirectoryIDs.contains(id),
                                    hoverBox: hoverCoordinator.box(for: id),
                                    onHoverChanged: { hoverCoordinator.setHovering(id, hovering: $0) },
                                    onToggle: {
                                        withAnimation(.easeInOut(duration: 0.14)) {
                                            if collapsedDirectoryIDs.contains(id) {
                                                collapsedDirectoryIDs.remove(id)
                                            } else {
                                                collapsedDirectoryIDs.insert(id)
                                            }
                                        }
                                    }
                                )
                                .equatable()
                            case .file(let id, let itemKey, let path, let displayName, let iconName, let canonicalPath, let change, let source, let depth):
                                ReviewSidebarFileRow(
                                    path: path,
                                    displayName: displayName,
                                    iconName: iconName,
                                    status: change.status,
                                    depth: depth,
                                    isSelected: selectedPath == itemKey,
                                    hoverBox: hoverCoordinator.box(for: id),
                                    onHoverChanged: { hoverCoordinator.setHovering(id, hovering: $0) },
                                    onSelect: { onSelectFile(itemKey) },
                                    onOpenStandaloneDiff: {
                                        onOpenStandaloneDiff(standaloneDiffPath(for: change, canonicalPath: canonicalPath), source)
                                    }
                                )
                                .equatable()
                                .contextMenu {
                                    ChangedFileContextMenu(
                                        change: change,
                                        source: source,
                                        canonicalPath: canonicalPath,
                                        relativePath: path,
                                        state: state,
                                        controller: controller
                                    )
                                }
                            }
                        }
                    }

                    // Show external/non-repo or flat fallback items so every left-pane diff stays navigable.
                    let flatRemainder: [ReviewFileTreeItem] = {
                        guard let built else { return items }
                        let excludedIDs = Set(built.excludedChanges.map(\.id))
                        return items.filter { excludedIDs.contains($0.id) }
                    }()

                    if !flatRemainder.isEmpty {
                        if let built, !built.roots.isEmpty {
                            HStack(spacing: 6) {
                                Text("Other")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 10)
                            .padding(.top, 8)
                            .padding(.bottom, 2)
                        }
                        ForEach(flatRemainder) { item in
                            let rowID = "flat::\(item.id)"
                            ReviewSidebarFileRow(
                                path: item.path,
                                displayName: TurnDiffReviewView.FileDiffEntry.splitDisplayPath(item.path).fileName,
                                iconName: FileIconResolver.iconName(for: item.path),
                                status: item.change.status,
                                depth: 0,
                                isSelected: selectedPath == item.id,
                                hoverBox: hoverCoordinator.box(for: rowID),
                                onHoverChanged: { hoverCoordinator.setHovering(rowID, hovering: $0) },
                                onSelect: { onSelectFile(item.id) },
                                onOpenStandaloneDiff: {
                                    onOpenStandaloneDiff(standaloneDiffPath(for: item.change), item.source)
                                }
                            )
                            .equatable()
                            .contextMenu {
                                ChangedFileContextMenu(
                                    change: item.change,
                                    source: item.source,
                                    relativePath: item.path,
                                    state: state,
                                    controller: controller
                                )
                            }
                        }
                    }
                }
                .padding(.vertical, 4)
            }
            .onScrollPhaseChange { _, phase in
                hoverCoordinator.setScrolling(phase != .idle)
            }
            .scrollEdgeEffectStyle(.soft, for: .top)
        }
        .background(AppTheme.background)
        .task(id: buildTaskKey) {
            let projectPath = controller.projectPath
            let gitState = controller.git
            let workspace = controller.gitWorkspace
            let changes = items.map(\.change)
            let primarySource = items.first?.source ?? .workingTree
            let result = await Task.detached(priority: .userInitiated) { () -> ChangesFileTreeBuildResult? in
                var orderedRepoRoots: [String] = []
                var seenRepoRoots: Set<String> = []
                for change in changes {
                    if let root = change.repositoryRoot, !root.isEmpty, seenRepoRoots.insert(root).inserted {
                        orderedRepoRoots.append(root)
                    }
                }

                if orderedRepoRoots.count > 1 {
                    var combinedRoots: [ChangesFileTreeNode] = []
                    var totalEligible = 0
                    var combinedExcluded = changes.filter { ($0.repositoryRoot ?? "").isEmpty }
                    var combinedDirIDs: Set<String> = []

                    func prefixNodeIDs(_ nodes: [ChangesFileTreeNode], prefix: String, dirIDs: inout Set<String>) -> [ChangesFileTreeNode] {
                        nodes.map { node in
                            let newID = "\(prefix)::\(node.id)"
                            switch node.kind {
                            case .directory(let rel, let display, let children, let count, let add, let del):
                                dirIDs.insert(newID)
                                let prefixedChildren = prefixNodeIDs(children, prefix: prefix, dirIDs: &dirIDs)
                                return ChangesFileTreeNode(
                                    id: newID,
                                    kind: .directory(
                                        relativePath: rel,
                                        displayName: display,
                                        children: prefixedChildren,
                                        fileCount: count,
                                        totalAdditions: add,
                                        totalDeletions: del
                                    )
                                )
                            case .file:
                                return ChangesFileTreeNode(id: newID, kind: node.kind)
                            }
                        }
                    }

                    for repoRoot in orderedRepoRoots {
                        let repoChanges = changes.filter { $0.repositoryRoot == repoRoot }
                        let sub = ChangesFileTreeBuilder.build(
                            changes: repoChanges,
                            source: primarySource,
                            repoRoot: repoRoot,
                            projectPath: repoRoot
                        )
                        totalEligible += sub.eligibleCount
                        combinedExcluded.append(contentsOf: sub.excludedChanges)
                        guard !sub.roots.isEmpty else { continue }

                        let groupID = "repo-root:\(repoRoot)"
                        combinedDirIDs.insert(groupID)
                        let children = prefixNodeIDs(sub.roots, prefix: groupID, dirIDs: &combinedDirIDs)
                        let displayName = workspace.repository(forRoot: repoRoot)?.displayName
                            ?? URL(fileURLWithPath: repoRoot).lastPathComponent
                        combinedRoots.append(
                            ChangesFileTreeNode(
                                id: groupID,
                                kind: .directory(
                                    relativePath: repoRoot,
                                    displayName: displayName,
                                    children: children,
                                    fileCount: sub.eligibleCount,
                                    totalAdditions: nil,
                                    totalDeletions: nil
                                )
                            )
                        )
                    }

                    return ChangesFileTreeBuildResult(
                        roots: combinedRoots,
                        eligibleCount: totalEligible,
                        excludedChanges: combinedExcluded,
                        directoryIDs: combinedDirIDs
                    )
                }

                if let singleRepoRoot = orderedRepoRoots.first {
                    return ChangesFileTreeBuilder.build(
                        changes: changes,
                        source: primarySource,
                        repoRoot: singleRepoRoot,
                        projectPath: singleRepoRoot
                    )
                }

                guard let repoRoot = RepoFileTreePolicy.eligibleRepositoryRoot(
                    projectPath: projectPath,
                    gitState: gitState
                ) else { return nil }
                return ChangesFileTreeBuilder.build(
                    changes: changes,
                    source: primarySource,
                    repoRoot: repoRoot,
                    projectPath: projectPath
                )
            }.value
            guard !Task.isCancelled else { return }
            builtTree = result
            rebuildFlattenedRows(from: result)
        }
        .onChange(of: collapsedDirectoryIDs) { _, _ in
            rebuildFlattenedRows(from: builtTree)
        }
    }
}

private struct ReviewSidebarDirectoryRow: View, @MainActor Equatable {
    var id: String
    var relativePath: String
    var displayName: String
    var depth: Int
    var isCollapsed: Bool
    var hoverBox: ReviewRowHoverBox
    var onHoverChanged: (Bool) -> Void
    var onToggle: () -> Void

    static func == (lhs: ReviewSidebarDirectoryRow, rhs: ReviewSidebarDirectoryRow) -> Bool {
        lhs.id == rhs.id
            && lhs.relativePath == rhs.relativePath
            && lhs.displayName == rhs.displayName
            && lhs.depth == rhs.depth
            && lhs.isCollapsed == rhs.isCollapsed
            && lhs.hoverBox === rhs.hoverBox
    }

    var body: some View {
        let isHovering = hoverBox.isHovering
        Button(action: onToggle) {
            HStack(spacing: 5) {
                HugeIcon(name: isCollapsed ? "arrow-right-01" : "arrow-down-01", size: 9.5)
                    .foregroundStyle(.tertiary)
                    .frame(width: 11)
                Text(verbatim: displayName)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.primary.opacity(0.86))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Circle()
                    .fill(AppTheme.accent.opacity(0.55))
                    .frame(width: 5, height: 5)
            }
            .padding(.leading, CGFloat(depth) * 12 + 10)
            .padding(.trailing, 10)
            .frame(height: 24)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(isHovering ? AppTheme.sidebarRowHighlight.opacity(0.55) : .clear)
                .padding(.horizontal, 5)
        )
        .onHover(perform: onHoverChanged)
        .help(relativePath)
    }
}

private struct ReviewSidebarFileRow: View, @MainActor Equatable {
    var path: String
    var displayName: String
    var iconName: String
    var status: GitFileChange.Status
    var depth: Int
    var isSelected: Bool
    var hoverBox: ReviewRowHoverBox
    var onHoverChanged: (Bool) -> Void
    var onSelect: () -> Void
    var onOpenStandaloneDiff: () -> Void

    static func == (lhs: ReviewSidebarFileRow, rhs: ReviewSidebarFileRow) -> Bool {
        lhs.path == rhs.path
            && lhs.displayName == rhs.displayName
            && lhs.iconName == rhs.iconName
            && lhs.status == rhs.status
            && lhs.depth == rhs.depth
            && lhs.isSelected == rhs.isSelected
            && lhs.hoverBox === rhs.hoverBox
    }

    private var statusBadgeLetter: String {
        switch status {
        case .added, .untracked: return "A"
        case .modified: return "M"
        case .deleted: return "D"
        case .renamed: return "R"
        case .copied: return "C"
        case .typeChanged: return "T"
        case .conflicted: return "!"
        }
    }

    private var statusBadgeColor: Color {
        switch status {
        case .added, .untracked: return AppTheme.diffAddedAccent
        case .modified: return Color(nsColor: .systemTeal)
        case .deleted: return AppTheme.diffRemovedAccent
        case .renamed, .copied, .typeChanged: return AppTheme.accent
        case .conflicted: return .orange
        }
    }

    var body: some View {
        let isHovering = hoverBox.isHovering
        HStack(spacing: 6) {
            FileTypeIcon(iconName: iconName, size: 14)
                .frame(width: 15, alignment: .center)

            Text(verbatim: displayName)
                .font(.system(size: 12.5, weight: isSelected ? .medium : .regular))
                .foregroundStyle(isSelected ? Color.primary : Color.primary.opacity(0.88))
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer(minLength: 4)

            Text(verbatim: statusBadgeLetter)
                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                .foregroundStyle(statusBadgeColor)
                .frame(width: 13, alignment: .trailing)
        }
        .padding(.leading, CGFloat(depth) * 12 + (depth > 0 ? 18 : 10))
        .padding(.trailing, 10)
        .frame(maxWidth: .infinity, minHeight: 25, maxHeight: 25, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(
                    isSelected
                        ? AppTheme.sidebarRowHighlight
                        : (isHovering ? AppTheme.sidebarRowHighlight.opacity(0.5) : .clear)
                )
                .padding(.horizontal, 5)
        )
        .contentShape(Rectangle())
        .onTapGesture(count: 2) {
            onOpenStandaloneDiff()
        }
        .onTapGesture(count: 1) {
            onSelect()
        }
        .onHover(perform: onHoverChanged)
        .help(path)
    }
}

/// Native SwiftUI `Layout` pairing the left diff accordion, a 1px hairline
/// resize handle (with 7pt hit area), and the right changed-file tree sidebar.
/// Clamps the trailing width purely inside the layout pass so resizing the
/// inspector or dragging the splitter never forces parent `View.body` rebuilds.
private struct ReviewSplitPaneLayout: Layout {
    var trailingPreferredWidth: CGFloat
    var minTrailingWidth: CGFloat
    var maxTrailingWidth: CGFloat
    var maxTrailingFraction: CGFloat

    static func resolvedTrailingWidth(
        preferred: CGFloat,
        totalWidth: CGFloat,
        minWidth: CGFloat,
        maxWidth: CGFloat,
        maxFraction: CGFloat
    ) -> CGFloat {
        let fractionCap = max(minWidth, totalWidth * maxFraction)
        let upper = min(maxWidth, fractionCap)
        return min(max(preferred, minWidth), upper)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        CGSize(width: proposal.width ?? 0, height: proposal.height ?? 0)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 3 else { return }
        let trailingWidth = Self.resolvedTrailingWidth(
            preferred: trailingPreferredWidth,
            totalWidth: bounds.width,
            minWidth: minTrailingWidth,
            maxWidth: maxTrailingWidth,
            maxFraction: maxTrailingFraction
        )
        let dividerVisualWidth: CGFloat = 1
        let leadingWidth = max(0, bounds.width - trailingWidth - dividerVisualWidth)
        let handleHitWidth: CGFloat = 7

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: leadingWidth, height: bounds.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX + leadingWidth - (handleHitWidth - dividerVisualWidth) * 0.5, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: handleHitWidth, height: bounds.height)
        )
        subviews[2].place(
            at: CGPoint(x: bounds.minX + leadingWidth + dividerVisualWidth, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: trailingWidth, height: bounds.height)
        )
    }
}

@MainActor
private final class ReviewSplitContainerWidthBox {
    var width: CGFloat = 0
}

/// Resizable split container that keeps live drag width local (`@State`) and
/// commits to `committedTrailingWidth` (e.g. `@AppStorage`) only once on drag end.
/// Because `leading` and `trailing` are stored generic `View` properties, dragging
/// the splitter never re-evaluates `TurnDiffReviewView.body`, the diff `ForEach`,
/// or `ReviewFileTreeSidebar.body`.
struct ReviewResizableSplitView<Leading: View, Trailing: View>: View {
    var showsTrailing: Bool
    @Binding var committedTrailingWidth: Double
    var minTrailingWidth: Double = 160
    var maxTrailingWidth: Double = 340
    var maxTrailingFraction: Double = 0.44
    var leading: Leading
    var trailing: Trailing

    @State private var liveTrailingWidth: Double?
    @State private var containerWidthBox = ReviewSplitContainerWidthBox()

    init(
        showsTrailing: Bool,
        committedTrailingWidth: Binding<Double>,
        minTrailingWidth: Double = 160,
        maxTrailingWidth: Double = 340,
        maxTrailingFraction: Double = 0.44,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.showsTrailing = showsTrailing
        self._committedTrailingWidth = committedTrailingWidth
        self.minTrailingWidth = minTrailingWidth
        self.maxTrailingWidth = maxTrailingWidth
        self.maxTrailingFraction = maxTrailingFraction
        self.leading = leading()
        self.trailing = trailing()
    }

    private var effectiveTrailingWidth: Double {
        liveTrailingWidth ?? committedTrailingWidth
    }

    private func resolvedMaxWidth() -> Double {
        let total = containerWidthBox.width
        guard total > 0 else { return maxTrailingWidth }
        let fractionCap = max(minTrailingWidth, Double(total) * maxTrailingFraction)
        return min(maxTrailingWidth, fractionCap)
    }

    var body: some View {
        Group {
            if showsTrailing {
                ReviewSplitPaneLayout(
                    trailingPreferredWidth: CGFloat(effectiveTrailingWidth),
                    minTrailingWidth: CGFloat(minTrailingWidth),
                    maxTrailingWidth: CGFloat(maxTrailingWidth),
                    maxTrailingFraction: CGFloat(maxTrailingFraction)
                ) {
                    leading
                    ReviewPaneResizeHandle(
                        trailingWidth: Binding(
                            get: { effectiveTrailingWidth },
                            set: { next in
                                liveTrailingWidth = next
                            }
                        ),
                        minWidth: minTrailingWidth,
                        maxWidth: maxTrailingWidth,
                        maxWidthProvider: { resolvedMaxWidth() },
                        onCommit: { finalWidth in
                            committedTrailingWidth = finalWidth
                            liveTrailingWidth = nil
                        }
                    )
                    .zIndex(2)
                    trailing
                }
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    if newWidth.isFinite, newWidth > 0 {
                        containerWidthBox.width = newWidth
                    }
                }
            } else {
                leading
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Sleek 1px hairline vertical resize splitter between the left diff accordion
/// and the right changed-file tree sidebar.
struct ReviewPaneResizeHandle: View {
    @Binding var trailingWidth: Double
    var minWidth: Double = 160
    var maxWidth: Double = 340
    var maxWidthProvider: (() -> Double)? = nil
    var onCommit: ((Double) -> Void)? = nil

    @State private var dragStartWidth: Double?
    @State private var isHovering = false
    @State private var didPushCursor = false

    private var resolvedMaxWidth: Double {
        maxWidthProvider?() ?? maxWidth
    }

    var body: some View {
        ZStack {
            Rectangle()
                .fill(isHovering || dragStartWidth != nil ? AppTheme.accent.opacity(0.45) : AppTheme.cardStroke)
                .frame(width: 1)
        }
        .frame(width: 7)
        .frame(maxHeight: .infinity)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering && !didPushCursor {
                NSCursor.resizeLeftRight.push()
                didPushCursor = true
            } else if !hovering && didPushCursor {
                NSCursor.pop()
                didPushCursor = false
            }
        }
        .onDisappear {
            if didPushCursor {
                NSCursor.pop()
                didPushCursor = false
            }
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartWidth == nil {
                        dragStartWidth = trailingWidth
                    }
                    let start = dragStartWidth ?? trailingWidth
                    let upper = resolvedMaxWidth
                    let proposed = start - value.translation.width
                    trailingWidth = min(max(proposed, minWidth), upper)
                }
                .onEnded { value in
                    let upper = resolvedMaxWidth
                    let finalWidth: Double
                    if let start = dragStartWidth {
                        finalWidth = min(max(start - value.translation.width, minWidth), upper)
                    } else {
                        finalWidth = min(max(trailingWidth, minWidth), upper)
                    }
                    dragStartWidth = nil
                    trailingWidth = finalWidth
                    onCommit?(finalWidth)
                }
        )
        .zIndex(2)
    }
}

/// Shared status color mapping used across Review and Repo file trees.
enum ChangesFileStatusStyle {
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

/// Shared context menu for changed-file rows across `Review` and `Files` views.
/// Resolves `canonicalPath` and `gitMatch` lazily only when right-clicked / invoked
/// so scrolling large file lists never triggers `CanonicalPath.of` syscalls or
/// linear `git.changes` scans on `@MainActor`.
struct ChangedFileContextMenu: View {
    var change: GitFileChange
    var source: DiffSource
    var gitMatch: GitFileChange? = nil
    var canonicalPath: String? = nil
    var relativePath: String
    @Bindable var state: AppState
    var controller: PiSessionController

    private func resolveCanonicalPath() -> String {
        if let canonicalPath, !canonicalPath.isEmpty {
            return canonicalPath
        }
        let base = change.repositoryRoot ?? controller.projectPath
        let absPath = InspectorPathHelper.absolutePath(for: relativePath, projectPath: base)
        return CanonicalPath.of(absPath)
    }

    private var standaloneDiffPath: String {
        if let repoRoot = change.repositoryRoot,
           CanonicalPath.of(repoRoot) != CanonicalPath.of(controller.projectPath) {
            return resolveCanonicalPath()
        }
        return change.path
    }

    private var composerReferencePath: String {
        if let repoRoot = change.repositoryRoot,
           CanonicalPath.of(repoRoot) != CanonicalPath.of(controller.projectPath) {
            return resolveCanonicalPath()
        }
        return relativePath
    }

    private var resolvedGitMatch: GitFileChange? {
        if let gitMatch { return gitMatch }
        guard source == .sessionWrite else { return nil }
        let targetCanonical = resolveCanonicalPath()
        return controller.gitWorkspace.allChanges.first(where: { candidate in
            let base = candidate.repositoryRoot ?? controller.projectPath
            let abs = InspectorPathHelper.absolutePath(for: candidate.path, projectPath: base)
            return CanonicalPath.of(abs) == targetCanonical
        }) ?? controller.git.changes.first(where: { $0.path == relativePath })
    }

    var body: some View {
        if source == .sessionWrite {
            Button("View Session Diff") {
                state.openInspectorTab(.diff(path: standaloneDiffPath, source: .sessionWrite), line: nil)
            }
            if let resolvedGitMatch {
                if resolvedGitMatch.hasUnstagedChanges || resolvedGitMatch.status == .untracked {
                    Button("View Working Tree Diff") {
                        state.openInspectorTab(.diff(path: standaloneDiffPath, source: .workingTree), line: nil)
                    }
                }
                if resolvedGitMatch.hasStagedChanges {
                    Button("View Staged Diff") {
                        state.openInspectorTab(.diff(path: standaloneDiffPath, source: .staged), line: nil)
                    }
                }
            }
        } else {
            if change.hasUnstagedChanges || change.status == .untracked {
                Button("View Working Tree Diff") {
                    state.openInspectorTab(.diff(path: standaloneDiffPath, source: .workingTree), line: nil)
                }
            }
            if change.hasStagedChanges {
                Button("View Staged Diff") {
                    state.openInspectorTab(.diff(path: standaloneDiffPath, source: .staged), line: nil)
                }
            }
        }
        if change.status != .deleted {
            Button("Edit File") {
                state.openInspectorTab(.file(path: resolveCanonicalPath()), line: nil)
            }
            Button("Reference in Composer") {
                controller.composerInsertion = "@" + composerReferencePath + " "
            }
        }
        Divider()
        Button("Reveal in Finder") {
            WorkspaceLauncher.reveal(resolveCanonicalPath())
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
                            .foregroundStyle(AppTheme.accent.opacity(0.85))
                            .frame(width: 15)
                        Text(verbatim: node.name)
                            .font(.callout)
                            .foregroundStyle(hasModifiedDescendants ? Color.primary : Color.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if hasModifiedDescendants {
                            Circle()
                                .fill(AppTheme.accent.opacity(0.85))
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
                            .foregroundStyle(isSelected ? AppTheme.accent : Color.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 4)
                        if let badge {
                            DiffStatView(additions: badge.change.additions, deletions: badge.change.deletions)
                            Text(badge.change.status.rawValue)
                                .font(.caption2.monospaced().weight(.semibold))
                                .foregroundStyle(ChangesFileStatusStyle.statusColor(for: badge.change.status))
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
                    .fill(isSelected ? AppTheme.accent.opacity(0.14)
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
                            .foregroundStyle(isSelected ? AppTheme.accent : Color.primary)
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
                            .foregroundStyle(ChangesFileStatusStyle.statusColor(for: badge.change.status))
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
                .fill(isSelected ? AppTheme.accent.opacity(0.14)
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
                        iconName: "message-add-01",
                        iconSize: 11,
                        diameter: 22,
                        help: "Annotate selection or file"
                    ) {
                        annotatePreview()
                    }

                    DiffCircularIconButton(
                        iconName: "message-multiple-01",
                        iconSize: 11,
                        diameter: 22,
                        help: "Ask Sidecar about selection or file"
                    ) {
                        askSidecarAboutPreview()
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
                        .foregroundStyle(AppTheme.accent)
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
                relativePath: relativePath,
                state: state,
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
                    relativePath: relativePath,
                    kind: renderKind,
                    text: preview.text,
                    state: state,
                    isCompact: true,
                    onSwitchToRaw: { viewMode = .raw }
                )
            } else {
                CodeViewer(
                    text: preview.text,
                    language: preview.language,
                    highlightLine: nil,
                    wrapsText: wrapsText,
                    annotationFilePath: relativePath,
                    state: state
                )
            }
        }
    }

    private func annotatePreview() {
        if let active = state.captureActiveSelection(),
           active.source.filePath == relativePath {
            state.presentQuickAnnotation(for: active)
            return
        }
        let fallbackText: String = {
            if isImageFile {
                return "Image: \(relativePath)"
            }
            if let text = preview?.text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return String(text.prefix(1_200))
            }
            return relativePath
        }()
        let snapshot = TextSelectionSnapshot(
            source: .file(filePath: relativePath, startLine: 1, endLine: 1),
            selectedText: fallbackText,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
        state.presentQuickAnnotation(for: snapshot)
    }

    private func askSidecarAboutPreview() {
        if isImageFile {
            let path = filePath
            let rel = relativePath
            Task { await state.sendFileImage(filePath: path, relativePath: rel, to: .sidecar) }
            return
        }
        if let active = state.captureActiveSelection(),
           active.source.filePath == relativePath {
            Task { await state.sendSelection(active, note: nil, to: .sidecar) }
            return
        }
        let fallbackText = preview?.text.prefix(1_200).description ?? relativePath
        let snapshot = TextSelectionSnapshot(
            source: .file(filePath: relativePath, startLine: 1, endLine: 1),
            selectedText: fallbackText,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0,
            origin: .inspectorTab
        )
        Task { await state.sendSelection(snapshot, note: nil, to: .sidecar) }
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
