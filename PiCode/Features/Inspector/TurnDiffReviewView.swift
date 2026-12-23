//
//  TurnDiffReviewView.swift
//  PiCode
//
//  Turn-scoped multi-file Review surface in the right Inspector:
//  - Flat header with turn scope chip ("For Turn" + prompt snippet + clear scope)
//    plus shared Diff Controls strip (Working Tree / Staged / Session Write,
//    Hunk stepper 1/N, Unified / Split layout) and scoped ⌘F inline Find bar
//  - True per-line lazy virtualization: every expanded file's diff lines sit
//    directly inside one outer `LazyVStack` (both Unified and Split), backed by
//    parallel diff fetching, off-main-thread parsing/word-diffing, cached
//    per-file render models, cached search index, and `Equatable` line rows
//

import AppKit
import SwiftUI

@MainActor
private final class ReviewWidthTracker {
    var width: CGFloat = 0
}

struct TurnDiffReviewView: View {
    enum Scope: Equatable {
        case workspace
        case turn(paths: [String], prompt: String?)
    }

    private enum WorkspaceTab: String, Hashable {
        case session
        case git
        case branch
        case commits
    }

    private enum GitFilter: String, Hashable {
        case all
        case workingTree
        case staged

        var title: LocalizedStringKey {
            switch self {
            case .all: return "All"
            case .workingTree: return "Working Tree"
            case .staged: return "Staged"
            }
        }
    }

    var scope: Scope
    var controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    init(
        scope: Scope,
        controller: PiSessionController,
        state: AppState,
        wrapsText: Binding<Bool>
    ) {
        self.scope = scope
        self.controller = controller
        self.state = state
        self._wrapsText = wrapsText
    }

    init(
        paths: [String],
        turnPrompt: String? = nil,
        controller: PiSessionController,
        state: AppState,
        wrapsText: Binding<Bool>
    ) {
        self.init(
            scope: .turn(paths: paths, prompt: turnPrompt),
            controller: controller,
            state: state,
            wrapsText: wrapsText
        )
    }

    private var turnPaths: [String] {
        if case .turn(let paths, _) = scope { return paths }
        return []
    }

    private var turnPrompt: String? {
        if case .turn(_, let prompt) = scope { return prompt }
        return nil
    }

    private var isWorkspaceScope: Bool {
        scope == .workspace
    }

    @State private var workspaceTab: WorkspaceTab = .session
    @State private var didResolveInitialWorkspaceTab = false
    @State private var showsAllRepositoriesInGit = true
    @State private var showsRepoPicker = false
    @State private var isHoveringRepoPill = false
    @State private var gitFilter: GitFilter = .all
    @State private var branchBaseRef: String = ""
    @State private var defaultBaseRef: String = ""
    @State private var availableBaseRefs: [String] = []
    @State private var branchFileChanges: [GitFileChange] = []
    @State private var recentCommits: [GitCommitSummary] = []
    @State private var selectedCommitSHA: String? = nil
    @State private var commitFileChanges: [GitFileChange] = []
    @State private var isLoadingScopeMetadata = false
    @State private var showsBranchPicker = false
    @State private var showsCommitPicker = false
    @State private var isHoveringBranchPill = false
    @State private var isHoveringCommitPill = false
    @State private var sessionTurnSelection: SessionTurnSelection = .all
    @State private var showsSessionTurnPicker = false
    @State private var isHoveringSessionTurnPill = false
    @State private var sessionCheckpointFileChanges: (range: ResolvedSessionTurnScope.RefRange, changes: [GitFileChange])? = nil
    @State private var selectedSource: DiffSource = .workingTree
    @State private var didResolveInitialSource = false
    @State private var entries: [FileDiffEntry] = []
    @State private var expandedPaths: Set<String> = []
    @State private var selectedPath: String?
    @State private var didInitializeExpansion = false
    @State private var expandedRangesByPath: [String: DiffExpandedRanges] = [:]
    @State private var renderedModelsByPath: [String: RenderedFileDiffModel] = [:]
    @State private var flattenedUnifiedRows: [FlattenedRow] = []
    @State private var flattenedSplitRows: [FlattenedRow] = []
    @State private var cachedHunkTargets: [TurnHunkTarget] = []
    @State private var cachedTotalAdditions: Int = 0
    @State private var cachedTotalDeletions: Int = 0
    @State private var cachedHasAnyDiffContent = false
    @State private var isLoading = true
    @State private var refreshGeneration = 0
    @State private var headerHoverCoordinator = ReviewRowHoverCoordinator()

    @AppStorage("inspectorReviewShowsFileTree") private var showsFileTree = true
    @AppStorage("inspectorReviewTreeWidth") private var fileTreeWidth: Double = 216
    @State private var collapsedTreeDirectoryIDs: Set<String> = []
    @State private var canShowFileTree = true
    @State private var isDiffTooNarrowForSplit = false
    @State private var totalWidthTracker = ReviewWidthTracker()

    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var currentMatchIndex = 0
    @State private var cachedSearchMatches: [TurnSearchMatch] = []
    @State private var cachedMatchCountsByPath: [String: Int] = [:]
    @State private var cachedMatchesByPathAndLine: [String: [Int: [DiffSearchMatch]]] = [:]
    @State private var searchTask: Task<Void, Never>?
    @State private var loadedFileLinesPaths: Set<String> = []
    @State private var currentHunkIndex = 0
    @State private var scrollTarget: DiffScrollTarget?
    @State private var scrollTargetNonce = 0
    @State private var scrollTargetUsesTopAnchor = false
    @State private var isHoveringMenu = false
    @State private var isHoveringScopeClear = false

    @State private var activeComposerScopePath: String?
    @State private var activeComposerAnchor: DiffCommentAnchor?
    @State private var composerDraft = ""
    @State private var editingCommentID: UUID?
    @State private var editingDraft = ""
    @State private var dragSelection: DiffDragSelection?
    @State private var lastAnchorScopePath: String?
    @State private var lastAnchorLineID: Int?
    @State private var lastAnchorSide: DiffReviewComment.Side?
    @State private var hoveredCommentScopePath: String?
    @State private var hoveredComment: DiffReviewComment?
    @State private var rowFrameTracker = DiffRowFrameTracker()

    nonisolated struct FileDiffEntry: Identifiable, Equatable, Sendable {
        var id: String { change.id }
        var path: String
        var repoDisplayName: String?
        var source: DiffSource
        var status: GitFileChange.Status
        var change: GitFileChange
        var fileName: String
        var directoryPrefix: String?
        var iconName: String
        var diffText: String
        var lines: [GitDiffLine]
        var hunks: [DiffHunk]
        var wordHighlights: [Int: [DiffUTF16Range]]
        var fileLines: [String]?
        var additions: Int
        var deletions: Int

        init(
            path: String,
            source: DiffSource,
            status: GitFileChange.Status,
            diffText: String,
            lines: [GitDiffLine],
            hunks: [DiffHunk],
            wordHighlights: [Int: [DiffUTF16Range]],
            fileLines: [String]?,
            additions: Int,
            deletions: Int,
            change: GitFileChange? = nil,
            repoDisplayName: String? = nil
        ) {
            self.path = path
            self.repoDisplayName = repoDisplayName
            self.source = source
            self.status = status
            self.change = change ?? GitFileChange(
                path: path,
                status: status,
                additions: additions,
                deletions: deletions
            )
            let split = Self.splitDisplayPath(path)
            self.fileName = split.fileName
            if let repoDisplayName, !repoDisplayName.isEmpty {
                self.directoryPrefix = split.directoryPrefix.map { "\(repoDisplayName)/\($0)" } ?? "\(repoDisplayName)/"
            } else {
                self.directoryPrefix = split.directoryPrefix
            }
            self.iconName = FileIconResolver.iconName(for: path)
            self.diffText = diffText
            self.lines = lines
            self.hunks = hunks
            self.wordHighlights = wordHighlights
            self.fileLines = fileLines
            self.additions = additions
            self.deletions = deletions
        }

        static func splitDisplayPath(_ path: String) -> (fileName: String, directoryPrefix: String?) {
            var end = path.endIndex
            while end > path.startIndex, path[path.index(before: end)] == "/" {
                end = path.index(before: end)
            }
            guard end > path.startIndex else {
                return (path, nil)
            }
            let trimmed = path[..<end]
            guard let slash = trimmed.lastIndex(of: "/") else {
                return (String(trimmed), nil)
            }
            let name = String(trimmed[trimmed.index(after: slash)...])
            let dirSlice = trimmed[..<slash]
            if dirSlice.isEmpty {
                return (name, "/")
            }
            if dirSlice == "." {
                return (name, nil)
            }
            return (name, "\(dirSlice)/")
        }

        var language: SyntaxLanguage {
            SyntaxLanguage(path: path)
        }

        var hunksByID: [Int: DiffHunk] {
            Dictionary(uniqueKeysWithValues: hunks.map { ($0.id, $0) })
        }

        func displayModel(expanded: DiffExpandedRanges) -> (
            items: [DiffDisplayItem],
            attachedSessionHunks: [Int: DiffHunk]
        ) {
            let raw = DiffContextExpander.buildDisplayItems(
                lines: lines,
                hunks: hunks,
                fileLines: fileLines,
                expanded: expanded,
                showRawHeaders: false
            )
            let merged = DiffSessionStepMerger.merge(
                rawItems: raw,
                hunksByID: hunksByID,
                source: source,
                showRawHeaders: false
            )
            let hasContextLines = (fileLines?.isEmpty == false) && !hunks.isEmpty
            var seenFirstHunk = false
            let filtered = merged.items.filter { item in
                guard case .line(let line) = item else { return true }
                if line.kind == .metadata {
                    return line.text.hasPrefix("diff --session ")
                }
                if line.kind == .hunk {
                    if hasContextLines {
                        // Context lines + expandable gap pills already delineate sections cleanly.
                        return false
                    }
                    if !seenFirstHunk {
                        seenFirstHunk = true
                        if let first = hunks.first, first.header.newStart <= 1 {
                            return false
                        }
                    }
                    return true
                }
                return true
            }
            return (filtered, merged.attachedByMetadataID)
        }

        func displayItems(expanded: DiffExpandedRanges) -> [DiffDisplayItem] {
            displayModel(expanded: expanded).items
        }

        static func initialExpandedRanges(
            hunks: [DiffHunk],
            fileLines: [String]?
        ) -> DiffExpandedRanges {
            var ranges = DiffExpandedRanges()
            guard let fileLines, !fileLines.isEmpty,
                  let firstHunk = hunks.first,
                  firstHunk.header.newStart > 12,
                  firstHunk.header.oldStart > 0 else {
                return ranges
            }
            let gapEnd = min(firstHunk.header.newStart - 1, fileLines.count)
            guard gapEnd > 12 else { return ranges }
            let leadingGap = DiffContextGap(
                position: .leading(beforeHunkID: firstHunk.id),
                newStartLine: 1,
                newEndLine: gapEnd,
                oldLineDelta: firstHunk.header.oldStart - firstHunk.header.newStart
            )
            // Show the top 3 file header lines above the first expandable gap.
            ranges.expandDown(gapID: leadingGap.id, by: 3)
            return ranges
        }
    }

    nonisolated struct RenderedFileDiffModel: Equatable, Sendable {
        var items: [DiffDisplayItem]
        var visibleLines: [GitDiffLine]
        var splitRows: [EnhancedSplitDiffRow]
        var hunksByID: [Int: DiffHunk]
        var attachedSessionHunks: [Int: DiffHunk]
        var hunkTargets: [TurnHunkTarget]
        var splitRowIDByLineID: [Int: String]

        static func build(
            for entry: FileDiffEntry,
            expanded: DiffExpandedRanges
        ) -> RenderedFileDiffModel {
            guard !entry.lines.isEmpty else {
                return RenderedFileDiffModel(
                    items: [],
                    visibleLines: [],
                    splitRows: [],
                    hunksByID: [:],
                    attachedSessionHunks: [:],
                    hunkTargets: [],
                    splitRowIDByLineID: [:]
                )
            }
            let model = entry.displayModel(expanded: expanded)
            let visibleLines: [GitDiffLine] = model.items.compactMap { item in
                guard case .line(let line) = item else { return nil }
                return line
            }
            let splitRows = EnhancedSplitDiffRow.build(from: model.items)
            let hunksByID = entry.hunksByID

            var splitLookup: [Int: String] = [:]
            splitLookup.reserveCapacity(splitRows.count * 2)
            for row in splitRows {
                switch row.kind {
                case .hunk(let line), .metadata(let line):
                    splitLookup[line.id] = row.id
                case .pair(let old, let new):
                    if let old { splitLookup[old.id] = row.id }
                    if let new { splitLookup[new.id] = row.id }
                case .expandGap:
                    break
                }
            }

            var targets: [TurnHunkTarget] = []
            if entry.hunks.isEmpty {
                if let firstLine = visibleLines.first {
                    targets.append(TurnHunkTarget(path: entry.id, lineID: firstLine.id))
                }
            } else {
                let sessionMetaLineByHunkID = Dictionary(
                    uniqueKeysWithValues: model.attachedSessionHunks.map { ($1.id, $0) }
                )
                let visibleNonMetadataLines = visibleLines.filter { $0.kind != .metadata }
                for hunk in entry.hunks {
                    if let metaID = sessionMetaLineByHunkID[hunk.id] {
                        targets.append(TurnHunkTarget(path: entry.id, lineID: metaID))
                    } else if let line = visibleNonMetadataLines.first(where: { $0.id >= hunk.id }) {
                        targets.append(TurnHunkTarget(path: entry.id, lineID: line.id))
                    }
                }
            }

            return RenderedFileDiffModel(
                items: model.items,
                visibleLines: visibleLines,
                splitRows: splitRows,
                hunksByID: hunksByID,
                attachedSessionHunks: model.attachedSessionHunks,
                hunkTargets: targets,
                splitRowIDByLineID: splitLookup
            )
        }
    }

    nonisolated struct TurnHunkTarget: Equatable, Sendable {
        var path: String
        var lineID: Int
    }

    nonisolated struct TurnSearchMatch: Equatable, Sendable {
        var path: String
        var match: DiffSearchMatch
    }

    /// Single-level row representation fed directly to the outer `LazyVStack`'s
    /// `ForEach` so `ScrollViewReader.scrollTo(_:anchor:)` can resolve and jump
    /// to any off-screen line across all expanded files.
    nonisolated enum FlattenedRow: Identifiable, Sendable {
        case fileHeader(entryIndex: Int, path: String)
        case fileTopDivider(path: String)
        case unifiedItem(entryIndex: Int, path: String, item: DiffDisplayItem)
        case splitRow(entryIndex: Int, path: String, row: EnhancedSplitDiffRow)
        case emptyPlaceholder(entryIndex: Int, path: String)
        case fileBottomDivider(path: String)

        var id: String {
            switch self {
            case .fileHeader(_, let path):
                return TurnDiffReviewView.fileAnchorID(for: path)
            case .fileTopDivider(let path):
                return "turn-topdiv-\(path)"
            case .unifiedItem(_, let path, let item):
                return TurnDiffReviewView.unifiedItemAnchorID(path: path, item: item)
            case .splitRow(_, let path, let row):
                return TurnDiffReviewView.splitRowAnchorID(path: path, rowID: row.id)
            case .emptyPlaceholder(_, let path):
                return "turn-empty-\(path)"
            case .fileBottomDivider(let path):
                return "turn-botdiv-\(path)"
            }
        }
    }

    nonisolated static func buildFlattenedRows(
        entries: [FileDiffEntry],
        modelsByPath: [String: RenderedFileDiffModel],
        expandedPaths: Set<String>
    ) -> (unified: [FlattenedRow], split: [FlattenedRow]) {
        var unified: [FlattenedRow] = []
        var split: [FlattenedRow] = []
        let estimatedCapacity = entries.count + expandedPaths.count * 24
        unified.reserveCapacity(estimatedCapacity)
        split.reserveCapacity(estimatedCapacity)

        for (index, entry) in entries.enumerated() {
            let entryKey = entry.id
            unified.append(.fileHeader(entryIndex: index, path: entryKey))
            split.append(.fileHeader(entryIndex: index, path: entryKey))

            if expandedPaths.contains(entryKey) {
                unified.append(.fileTopDivider(path: entryKey))
                split.append(.fileTopDivider(path: entryKey))

                if let model = modelsByPath[entryKey], !model.items.isEmpty {
                    for item in model.items {
                        unified.append(.unifiedItem(entryIndex: index, path: entryKey, item: item))
                    }
                    for row in model.splitRows {
                        split.append(.splitRow(entryIndex: index, path: entryKey, row: row))
                    }
                } else {
                    unified.append(.emptyPlaceholder(entryIndex: index, path: entryKey))
                    split.append(.emptyPlaceholder(entryIndex: index, path: entryKey))
                }

                unified.append(.fileBottomDivider(path: entryKey))
                split.append(.fileBottomDivider(path: entryKey))
            }
        }

        return (unified, split)
    }

    private enum GapExpandDirection {
        case down
        case up
        case all
    }

    private var layoutMode: DiffLayoutMode {
        DiffLayoutMode(rawValue: state.preferences.diffLayoutMode) ?? .unified
    }

    private var ignoreWhitespace: Bool {
        state.preferences.diffIgnoreWhitespace
    }

    private var ignoreWhitespaceBinding: Binding<Bool> {
        Binding(
            get: { state.preferences.diffIgnoreWhitespace },
            set: { newValue in
                guard state.preferences.diffIgnoreWhitespace != newValue else { return }
                state.preferences.diffIgnoreWhitespace = newValue
                state.preferences.persist()
            }
        )
    }

    private var layoutModeBinding: Binding<DiffLayoutMode> {
        Binding(
            get: { layoutMode },
            set: { newMode in
                if state.preferences.diffLayoutMode != newMode.rawValue {
                    state.preferences.diffLayoutMode = newMode.rawValue
                    state.preferences.persist()
                }
                if newMode == .split {
                    state.requestSplitDiffRoom()
                }
            }
        )
    }

    private var sourceBinding: Binding<DiffSource> {
        Binding(
            get: { selectedSource },
            set: { newSource in
                guard newSource != selectedSource else { return }
                didResolveInitialSource = true
                selectedSource = newSource
                expandedRangesByPath.removeAll()
                currentHunkIndex = 0
                currentMatchIndex = 0
            }
        )
    }

    private var resolvedEffectiveLayout: DiffLayoutMode {
        (layoutMode == .split && !isDiffTooNarrowForSplit) ? .split : .unified
    }

    private var trimmedFindQuery: String {
        findQuery.trimmingCharacters(in: .newlines)
    }

    private var allExpanded: Bool {
        !entries.isEmpty && expandedPaths.count >= entries.count
    }

    private var hasAnyDiffContent: Bool {
        cachedHasAnyDiffContent
    }

    private var hasAnyGitRepository: Bool {
        controller.gitWorkspace.hasAnyRepository || controller.git.isRepository
    }

    private var isViewingAllRepositoriesInGit: Bool {
        controller.gitWorkspace.isMultiRepository && showsAllRepositoriesInGit
    }

    private var activeGitChanges: [GitFileChange] {
        isViewingAllRepositoriesInGit ? controller.gitWorkspace.allChanges : controller.git.changes
    }

    private var hasStagedGitChanges: Bool {
        activeGitChanges.contains(where: \.hasStagedChanges)
    }

    private var resolvedSessionTurnScope: ResolvedSessionTurnScope {
        SessionTurnDiffBuilder.resolveScope(
            selection: sessionTurnSelection,
            allTurns: controller.sessionTurnSnapshots,
            isGitRepository: hasAnyGitRepository
        )
    }

    private var activeSessionCheckpointRange: ResolvedSessionTurnScope.RefRange? {
        guard isWorkspaceScope, workspaceTab == .session,
              let range = resolvedSessionTurnScope.checkpointRefRange,
              sessionCheckpointFileChanges?.range == range else {
            return nil
        }
        return range
    }

    private var sessionTurnSelectionKey: String {
        let resolved = resolvedSessionTurnScope
        let modePart: String
        switch sessionTurnSelection {
        case .all:
            modePart = "all"
        case .last(let n):
            modePart = "last:\(n)"
        case .custom:
            modePart = "custom:" + resolved.selectedTurns.map(\.id).joined(separator: ",")
        }
        if let range = activeSessionCheckpointRange {
            return "\(modePart)::cp:\(range.fromRef)..\(range.toRef)"
        }
        return modePart
    }

    private var activeReviewItems: [ReviewFileTreeItem] {
        switch scope {
        case .workspace:
            switch workspaceTab {
            case .session:
                let resolved = resolvedSessionTurnScope
                if let range = resolved.checkpointRefRange,
                   let cached = sessionCheckpointFileChanges,
                   cached.range == range {
                    return cached.changes.map {
                        ReviewFileTreeItem(path: $0.path, change: $0, source: .sessionWrite)
                    }
                }
                if sessionTurnSelection == .all {
                    return controller.sessionChanges.map {
                        ReviewFileTreeItem(path: $0.path, change: $0, source: .sessionWrite)
                    }
                }
                return SessionTurnDiffBuilder.mergedFileChanges(for: resolved.selectedTurns).map {
                    ReviewFileTreeItem(path: $0.path, change: $0, source: .sessionWrite)
                }
            case .git:
                let sourceChanges = activeGitChanges
                let filtered: [GitFileChange]
                switch gitFilter {
                case .all:
                    filtered = sourceChanges
                case .workingTree:
                    filtered = sourceChanges.filter {
                        $0.hasUnstagedChanges || $0.status == .untracked || (!$0.hasStagedChanges && !$0.hasUnstagedChanges)
                    }
                case .staged:
                    filtered = sourceChanges.filter(\.hasStagedChanges)
                }
                return filtered.map { change in
                    let src: DiffSource
                    switch gitFilter {
                    case .staged:
                        src = .staged
                    case .workingTree:
                        src = .workingTree
                    case .all:
                        src = (change.hasStagedChanges && !change.hasUnstagedChanges) ? .staged : .workingTree
                    }
                    return ReviewFileTreeItem(path: change.path, change: change, source: src)
                }
            case .branch:
                return branchFileChanges.map { change in
                    ReviewFileTreeItem(path: change.path, change: change, source: .branchDiff)
                }
            case .commits:
                return commitFileChanges.map { change in
                    ReviewFileTreeItem(path: change.path, change: change, source: .commitDiff)
                }
            }
        case .turn(let paths, _):
            return paths.map { path in
                ReviewFileTreeItem(path: path, change: resolvedGitChange(for: path), source: selectedSource)
            }
        }
    }

    private func resolvedTotalStats(reviewItems: [ReviewFileTreeItem]) -> (additions: Int?, deletions: Int?) {
        if !entries.isEmpty && (cachedTotalAdditions > 0 || cachedTotalDeletions > 0) {
            return (cachedTotalAdditions, cachedTotalDeletions)
        }
        var addTotal = 0
        var hasAdd = false
        var delTotal = 0
        var hasDel = false
        for item in reviewItems {
            if let a = item.change.additions { addTotal += a; hasAdd = true }
            if let d = item.change.deletions { delTotal += d; hasDel = true }
        }
        return (hasAdd ? addTotal : nil, hasDel ? delTotal : nil)
    }

    private struct LoadKey: Equatable {
        var controllerID: ObjectIdentifier
        var isWorkspace: Bool
        var tabRaw: String
        var filterRaw: String
        var extraScope: String
        var activeGitDirectory: String
        var showsAllRepos: Bool
        var sourcePart: String
        var itemCount: Int
        var firstID: String?
        var lastID: String?
        var itemsDigest: Int
        var ignoreWhitespace: Bool
        var refreshGeneration: Int
    }

    private func makeLoadKey(reviewItems: [ReviewFileTreeItem]) -> LoadKey {
        var hasher = Hasher()
        switch scope {
        case .workspace:
            for item in reviewItems {
                hasher.combine(item.id)
                hasher.combine(item.change.status.rawValue)
                hasher.combine(item.source.rawValue)
                hasher.combine(item.change.additions ?? -1)
                hasher.combine(item.change.deletions ?? -1)
            }
            let extraScope: String = switch workspaceTab {
            case .session:
                sessionTurnSelectionKey
            case .git:
                ""
            case .branch:
                branchBaseRef
            case .commits:
                selectedCommitSHA ?? ""
            }
            return LoadKey(
                controllerID: ObjectIdentifier(controller),
                isWorkspace: true,
                tabRaw: workspaceTab.rawValue,
                filterRaw: gitFilter.rawValue,
                extraScope: extraScope,
                activeGitDirectory: controller.activeGitDirectory,
                showsAllRepos: isViewingAllRepositoriesInGit,
                sourcePart: "",
                itemCount: reviewItems.count,
                firstID: reviewItems.first?.id,
                lastID: reviewItems.last?.id,
                itemsDigest: hasher.finalize(),
                ignoreWhitespace: ignoreWhitespace,
                refreshGeneration: refreshGeneration
            )
        case .turn(let paths, _):
            for path in paths {
                hasher.combine(path)
            }
            return LoadKey(
                controllerID: ObjectIdentifier(controller),
                isWorkspace: false,
                tabRaw: "",
                filterRaw: "",
                extraScope: "",
                activeGitDirectory: controller.activeGitDirectory,
                showsAllRepos: false,
                sourcePart: didResolveInitialSource ? selectedSource.rawValue : "auto",
                itemCount: paths.count,
                firstID: paths.first,
                lastID: paths.last,
                itemsDigest: hasher.finalize(),
                ignoreWhitespace: ignoreWhitespace,
                refreshGeneration: refreshGeneration
            )
        }
    }

    private var scopeIdentityKey: String {
        switch scope {
        case .workspace:
            let extraScope: String = switch workspaceTab {
            case .session:
                sessionTurnSelectionKey
            case .git:
                isViewingAllRepositoriesInGit ? "all-repos" : controller.activeGitDirectory
            case .branch:
                "\(controller.activeGitDirectory)::\(branchBaseRef)"
            case .commits:
                "\(controller.activeGitDirectory)::\(selectedCommitSHA ?? "")"
            }
            return "\(ObjectIdentifier(controller))::ws::\(workspaceTab.rawValue)::\(gitFilter.rawValue)::\(extraScope)"
        case .turn(let paths, _):
            return "\(ObjectIdentifier(controller))::\(paths.joined(separator: "|"))"
        }
    }

    private var workspaceMetadataKey: String {
        let sessionRangeKey: String
        if workspaceTab == .session, let range = resolvedSessionTurnScope.checkpointRefRange {
            sessionRangeKey = "\(range.fromRef)..\(range.toRef)"
        } else {
            sessionRangeKey = ""
        }
        return "\(ObjectIdentifier(controller))::\(controller.activeGitDirectory)::\(workspaceTab.rawValue)::\(branchBaseRef)::\(selectedCommitSHA ?? "")::\(sessionRangeKey)::\(controller.git.branch ?? "")::\(refreshGeneration)"
    }

    private var activeGlobalMatch: TurnSearchMatch? {
        guard !cachedSearchMatches.isEmpty else { return nil }
        let safeIndex = min(max(currentMatchIndex, 0), cachedSearchMatches.count - 1)
        return cachedSearchMatches[safeIndex]
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let reviewItems = activeReviewItems
        let currentLoadKey = makeLoadKey(reviewItems: reviewItems)
        let currentTotalStats = resolvedTotalStats(reviewItems: reviewItems)
        let treeVisible = showsFileTree && canShowFileTree && !reviewItems.isEmpty
        let minSplitWidth = AppState.minSplitDiffRenderWidth
        let effectiveLayout = resolvedEffectiveLayout
        let isSplitFallback = layoutMode == .split && isDiffTooNarrowForSplit
        let currentActiveMatch = activeGlobalMatch
        let showFindBadge = isFindVisible && !trimmedFindQuery.isEmpty
        let usesHorizontalScroll = effectiveLayout == .unified && !wrapsText && !expandedPaths.isEmpty
        let scrollAxes: Axis.Set = usesHorizontalScroll ? [.vertical, .horizontal] : .vertical

        VStack(spacing: 0) {
            topToolbar(
                stats: currentTotalStats,
                isSplitFallback: isSplitFallback,
                effectiveLayout: effectiveLayout,
                hunkTargets: cachedHunkTargets,
                hasItems: !reviewItems.isEmpty,
                treeVisible: treeVisible
            )

            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)

            ReviewResizableSplitView(
                showsTrailing: treeVisible,
                committedTrailingWidth: $fileTreeWidth,
                minTrailingWidth: 160,
                maxTrailingWidth: 340,
                maxTrailingFraction: 0.44
            ) {
                // Left column: stacked multi-file diff accordion
                VStack(spacing: 0) {
                    if isFindVisible {
                        DiffFindBarView(
                            query: $findQuery,
                            matchCount: cachedSearchMatches.count,
                            currentMatchIndex: min(currentMatchIndex, max(0, cachedSearchMatches.count - 1)),
                            onPrevious: {
                                stepSearchMatch(by: -1, layout: effectiveLayout)
                            },
                            onNext: {
                                stepSearchMatch(by: 1, layout: effectiveLayout)
                            },
                            onClose: closeFind
                        )
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(AppTheme.elevated)
                        .transition(.move(edge: .top).combined(with: .opacity))

                        Rectangle()
                            .fill(AppTheme.cardStroke.opacity(0.6))
                            .frame(height: 1)
                    }

                    diffAccordionBody(
                        reviewItems: reviewItems,
                        effectiveLayout: effectiveLayout,
                        scrollAxes: scrollAxes,
                        currentActiveMatch: currentActiveMatch,
                        showFindBadge: showFindBadge
                    )
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: Bool.self) { proxy in
                    proxy.size.width < minSplitWidth
                } action: { narrow in
                    if isDiffTooNarrowForSplit != narrow {
                        isDiffTooNarrowForSplit = narrow
                    }
                }
            } trailing: {
                ReviewFileTreeSidebar(
                    items: reviewItems,
                    selectedPath: selectedPath,
                    collapsedDirectoryIDs: $collapsedTreeDirectoryIDs,
                    state: state,
                    controller: controller,
                    onSelectFile: { path in
                        selectAndScrollToFile(path)
                    },
                    onOpenStandaloneDiff: { path, source in
                        state.openInspectorTab(.diff(path: path, source: source), line: nil)
                    }
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= 420
        } action: { canShow in
            if canShowFileTree != canShow {
                canShowFileTree = canShow
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            if newWidth.isFinite {
                totalWidthTracker.width = newWidth
            }
        }
        .safeAreaBar(edge: .bottom, spacing: 0) {
            if !controller.reviewAnnotations.isEmpty {
                commentPoolArea(effectiveLayout: effectiveLayout)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.14), value: isFindVisible)
        .animation(.easeInOut(duration: 0.16), value: controller.reviewAnnotations.count)
        .onChange(of: activeComposerAnchor) { _, _ in
            syncActiveDiffSelection()
        }
        .onChange(of: activeComposerScopePath) { _, _ in
            syncActiveDiffSelection()
        }
        .onDisappear {
            state.annotationSurfaces.activeDiffSelection = nil
        }
        .background(
            DiffFindShortcutMonitor(
                isFindVisible: isFindVisible,
                onTriggerFind: { toggleFind() },
                onNextMatch: { stepSearchMatch(by: 1, layout: effectiveLayout) },
                onPreviousMatch: { stepSearchMatch(by: -1, layout: effectiveLayout) },
                onCopySelection: { copyActiveSelectionIfAvailable() },
                onEscape: { dismissSelectionOrEmptyComposer() }
            )
        )
        .onChange(of: findQuery) { _, _ in
            currentMatchIndex = 0
            scheduleSearchIndexRebuild(scrollToFirstInLayout: effectiveLayout)
        }
        .onChange(of: isFindVisible) { _, _ in
            scheduleSearchIndexRebuild(scrollToFirstInLayout: nil)
        }
        .onChange(of: effectiveLayout) { _, _ in
            rowFrameTracker.reset()
        }
        .onAppear {
            resolveInitialWorkspaceTabIfNeeded()
        }
        .onChange(of: wrapsText) { _, _ in
            rowFrameTracker.reset()
        }
        .onChange(of: selectedSource) { _, _ in
            dismissInlineEditors()
            rowFrameTracker.reset()
        }
        .onChange(of: controller.projectPath) { _, _ in
            collapsedTreeDirectoryIDs.removeAll()
            didResolveInitialWorkspaceTab = false
            sessionTurnSelection = .all
            sessionCheckpointFileChanges = nil
            showsSessionTurnPicker = false
            dismissInlineEditors()
            rowFrameTracker.reset()
            resolveInitialWorkspaceTabIfNeeded()
        }
        .onChange(of: ObjectIdentifier(controller)) { _, _ in
            sessionTurnSelection = .all
            sessionCheckpointFileChanges = nil
            showsSessionTurnPicker = false
            showsAllRepositoriesInGit = true
            branchBaseRef = ""
            selectedCommitSHA = nil
            branchFileChanges = []
            commitFileChanges = []
            recentCommits = []
        }
        .onChange(of: controller.activeGitDirectory) { _, _ in
            branchBaseRef = ""
            defaultBaseRef = ""
            availableBaseRefs = []
            branchFileChanges = []
            recentCommits = []
            selectedCommitSHA = nil
            commitFileChanges = []
        }
        .onChange(of: scopeIdentityKey) { _, _ in
            didResolveInitialSource = false
            didInitializeExpansion = false
            expandedPaths.removeAll()
            selectedPath = nil
            expandedRangesByPath.removeAll()
            renderedModelsByPath.removeAll()
            flattenedUnifiedRows = []
            flattenedSplitRows = []
            cachedHunkTargets = []
            cachedTotalAdditions = 0
            cachedTotalDeletions = 0
            cachedHasAnyDiffContent = false
            headerHoverCoordinator.clear()
            clearSearchIndex()
            currentHunkIndex = 0
            currentMatchIndex = 0
            dismissInlineEditors()
            rowFrameTracker.reset()
        }
        .task(id: workspaceMetadataKey) {
            guard isWorkspaceScope else { return }
            await loadWorkspaceScopeMetadataIfNeeded()
        }
        .task(id: currentLoadKey) {
            resolveInitialWorkspaceTabIfNeeded()
            await loadAllDiffs()
        }
    }

    @ViewBuilder
    private func diffAccordionBody(
        reviewItems: [ReviewFileTreeItem],
        effectiveLayout: DiffLayoutMode,
        scrollAxes: Axis.Set,
        currentActiveMatch: TurnSearchMatch?,
        showFindBadge: Bool
    ) -> some View {
        if reviewItems.isEmpty {
            VStack(spacing: 14) {
                if isWorkspaceScope && workspaceTab == .session {
                    if sessionTurnSelection != .all {
                        EmptyStateView(
                            systemImage: "checkmark-circle-01",
                            title: "No changes in selected turns",
                            message: activeSessionCheckpointRange != nil
                                ? "Net workspace changes across the selected turns cancelled out to zero."
                                : "No files were modified during the selected turns."
                        )
                    } else {
                        EmptyStateView(
                            systemImage: "checkmark-circle-01",
                            title: "No files touched yet",
                            message: "Files Pi edits during this session appear here."
                        )
                    }
                } else if isWorkspaceScope && workspaceTab == .branch {
                    if isLoadingScopeMetadata {
                        ProgressView("Loading branch diff…")
                            .controlSize(.small)
                    } else {
                        EmptyStateView(
                            systemImage: "git-branch",
                            title: "No branch changes",
                            message: branchBaseRef.isEmpty
                                ? "Current branch has no committed differences from the base branch."
                                : "No committed differences between \(branchBaseRef) and HEAD."
                        )
                    }
                } else if isWorkspaceScope && workspaceTab == .commits {
                    if isLoadingScopeMetadata {
                        ProgressView("Loading commits…")
                            .controlSize(.small)
                    } else {
                        EmptyStateView(
                            systemImage: "clock-01",
                            title: "No commit changes",
                            message: "Select a commit to inspect its diff."
                        )
                    }
                } else if isWorkspaceScope {
                    EmptyStateView(
                        systemImage: "checkmark-circle-01",
                        title: "Working tree clean",
                        message: "Nothing to commit in this project."
                    )
                } else {
                    EmptyStateView(
                        systemImage: "note-01",
                        title: "No text diff",
                        message: emptySourceMessage
                    )
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background)
        } else if isLoading && entries.isEmpty {
            ProgressView("Loading diffs…")
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
        } else if entries.isEmpty || (!isWorkspaceScope && !hasAnyDiffContent) {
            EmptyStateView(
                systemImage: "note-01",
                title: "No text diff",
                message: emptySourceMessage
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background)
        } else {
            let activeRows = effectiveLayout == .split ? flattenedSplitRows : flattenedUnifiedRows
            let anchoredCommentsByPath = partitionAnchoredCommentsByPath()
            let hasHorizontalScroll = scrollAxes.contains(.horizontal)
            let hasReviewAnnotations = !controller.reviewAnnotations.isEmpty
            ScrollViewReader { proxy in
                DiffViewportScrollView(
                    scrollAxes,
                    onScrollPhaseChange: { _, phase in
                        headerHoverCoordinator.setScrolling(phase != .idle)
                    }
                ) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(activeRows) { row in
                            flattenedRowView(
                                row: row,
                                anchoredCommentsByPath: anchoredCommentsByPath,
                                currentActiveMatch: currentActiveMatch,
                                showFindBadge: showFindBadge,
                                hasHorizontalScroll: hasHorizontalScroll
                            )
                        }
                    }
                    .coordinateSpace(name: DiffInteractiveCanvas.coordinateSpaceName)
                    .padding(.bottom, 24)
                }
                .scrollEdgeEffectStyle(hasReviewAnnotations ? .soft : .automatic, for: [.bottom])
                .background(AppTheme.background)
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    let anchor: UnitPoint = scrollTargetUsesTopAnchor ? .top : DiffVisualMetrics.scrollAnchor
                    withAnimation(.easeInOut(duration: 0.16)) {
                        proxy.scrollTo(target.id, anchor: anchor)
                    }
                }
            }
        }
    }

    private func resolveInitialWorkspaceTabIfNeeded() {
        guard isWorkspaceScope, !didResolveInitialWorkspaceTab else { return }
        if !controller.sessionChanges.isEmpty {
            workspaceTab = .session
            didResolveInitialWorkspaceTab = true
        } else if !controller.gitWorkspace.allChanges.isEmpty || !controller.git.changes.isEmpty {
            workspaceTab = .git
            didResolveInitialWorkspaceTab = true
        }
    }

    // MARK: - Per-Row Lazy Builders (O(1) Lookup + Equatable Rows)

    @ViewBuilder
    private func flattenedRowView(
        row: FlattenedRow,
        anchoredCommentsByPath: [String: [DiffReviewComment]],
        currentActiveMatch: TurnSearchMatch?,
        showFindBadge: Bool,
        hasHorizontalScroll: Bool
    ) -> some View {
        switch row {
        case .fileHeader(let entryIndex, let entryKey):
            if entryIndex < entries.count {
                let entry = entries[entryIndex]
                let isExpanded = expandedPaths.contains(entryKey)
                let copyablePath = entry.repoDisplayName.map { "\($0)/\(entry.path)" } ?? entry.path
                TurnAccordionFileHeaderRow(
                    path: copyablePath,
                    fileName: entry.fileName,
                    directoryPrefix: entry.directoryPrefix,
                    iconName: entry.iconName,
                    status: entry.status,
                    additions: entry.additions,
                    deletions: entry.deletions,
                    isExpanded: isExpanded,
                    isSelected: selectedPath == entryKey,
                    showsBottomDivider: !isExpanded,
                    matchCount: cachedMatchCountsByPath[entryKey] ?? 0,
                    showMatchBadge: showFindBadge,
                    hoverBox: headerHoverCoordinator.box(for: entryKey),
                    onHoverChanged: { hovering in
                        headerHoverCoordinator.setHovering(entryKey, hovering: hovering)
                    },
                    onToggleExpand: {
                        selectedPath = entryKey
                        toggleExpanded(path: entryKey)
                    },
                    onCopyPath: { state.copyToPasteboard(copyablePath) },
                    onOpenSingleDiff: {
                        state.openInspectorTab(
                            .diff(path: standaloneDiffPath(for: entry.change), source: entry.source),
                            line: nil
                        )
                    },
                    onOpenFile: { openEntryFile(entry) }
                )
                .equatable()
                .contextMenu {
                    ChangedFileContextMenu(
                        change: entry.change,
                        source: entry.source,
                        relativePath: entry.path,
                        state: state,
                        controller: controller
                    )
                }
            }

        case .fileTopDivider:
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.45))
                .frame(maxWidth: .infinity, minHeight: 0.5, maxHeight: 0.5)

        case .unifiedItem(let entryIndex, let path, let item):
            if entryIndex < entries.count, let model = renderedModelsByPath[path] {
                let entry = entries[entryIndex]
                let fileMatchesByLine = cachedMatchesByPathAndLine[path] ?? [:]
                let activeFileMatch = (currentActiveMatch?.path == path) ? currentActiveMatch?.match : nil
                let fileAnchoredComments = anchoredCommentsByPath[path] ?? []
                unifiedItemView(
                    item: item,
                    entry: entry,
                    model: model,
                    anchoredComments: fileAnchoredComments,
                    matchesByLine: fileMatchesByLine,
                    activeFileMatch: activeFileMatch,
                    constrainCommentLaneToViewport: hasHorizontalScroll
                )
            }

        case .splitRow(let entryIndex, let path, let splitRow):
            if entryIndex < entries.count, let model = renderedModelsByPath[path] {
                let entry = entries[entryIndex]
                let fileMatchesByLine = cachedMatchesByPathAndLine[path] ?? [:]
                let activeFileMatch = (currentActiveMatch?.path == path) ? currentActiveMatch?.match : nil
                let fileAnchoredComments = anchoredCommentsByPath[path] ?? []
                splitRowView(
                    row: splitRow,
                    entry: entry,
                    model: model,
                    anchoredComments: fileAnchoredComments,
                    matchesByLine: fileMatchesByLine,
                    activeFileMatch: activeFileMatch
                )
            }

        case .emptyPlaceholder(let entryIndex, _):
            HStack(spacing: 8) {
                Text("No diff available for this file.")
                    .font(Typography.notice)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if entryIndex < entries.count {
                    Button("Open File") { openEntryFile(entries[entryIndex]) }
                        .buttonStyle(.light)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(AppTheme.background)

        case .fileBottomDivider:
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.65))
                .frame(maxWidth: .infinity, minHeight: 0.5, maxHeight: 0.5)
        }
    }

    @ViewBuilder
    private func unifiedItemView(
        item: DiffDisplayItem,
        entry: FileDiffEntry,
        model: RenderedFileDiffModel,
        anchoredComments: [DiffReviewComment],
        matchesByLine: [Int: [DiffSearchMatch]],
        activeFileMatch: DiffSearchMatch?,
        constrainCommentLaneToViewport: Bool
    ) -> some View {
        switch item {
        case .expandGap(let gap):
            DiffExpandGapRowView(
                gap: gap,
                gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                centerInRow: wrapsText,
                step: 10,
                onExpandDown: { expandGap(gap, in: entry, direction: .down) },
                onExpandUp: { expandGap(gap, in: entry, direction: .up) },
                onExpandAll: { expandGap(gap, in: entry, direction: .all) }
            )
            .frame(maxWidth: .infinity, alignment: .leading)

        case .line(let line) where line.kind == .metadata:
            DiffMetadataRowView(
                line: line,
                attachedHunk: model.attachedSessionHunks[line.id],
                gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                contentWidth: nil
            )
            .frame(maxWidth: .infinity, alignment: .leading)

        case .line(let line) where line.kind == .hunk:
            DiffHunkHeaderRowView(
                rawLine: line,
                hunk: model.hunksByID[line.id],
                source: entry.source,
                ignoreWhitespace: false,
                isApplying: false,
                gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                contentWidth: nil,
                onStageHunk: nil,
                onUnstageHunk: nil,
                onRevertHunk: nil
            )
            .frame(maxWidth: .infinity, alignment: .leading)

        case .line(let line):
            let scopePath = entry.id
            let isCommentable = DiffCommentAttachment.commentAnchor(for: line) != nil
            let lineComments = anchoredComments.isEmpty
                ? []
                : DiffCommentAttachment.commentsAttachedTo(line: line, in: anchoredComments)
            let showComposer: Bool = {
                guard activeComposerScopePath == scopePath, let anchor = activeComposerAnchor else { return false }
                return DiffCommentAttachment.composerMatchesLine(anchor, line: line, forcedSide: nil)
            }()
            let selectionSnapshot = resolvedSelectionSnapshot(for: scopePath, model: model, splitSide: nil)
            let lineSelectionRange = selectionSnapshot.charRange(for: line)
            let isRowSelected = selectionSnapshot.isRowHighlighted(lineID: line.id)
            let hasAccentSelection = isRowSelected || lineSelectionRange != nil
            let lineMatches = matchesByLine[line.id] ?? []
            let lineActive = (activeFileMatch?.lineID == line.id) ? activeFileMatch : nil

            VStack(alignment: .leading, spacing: 0) {
                InteractiveUnifiedDiffRowView(
                    line: line,
                    language: entry.language,
                    wordRanges: entry.wordHighlights[line.id] ?? [],
                    searchMatches: lineMatches,
                    activeSearchMatch: lineActive,
                    selectionRange: lineSelectionRange,
                    isCommentable: isCommentable,
                    isRowSelected: isRowSelected,
                    hasAccentSelection: hasAccentSelection,
                    wrapsText: wrapsText,
                    appearanceRevision: state.preferences.appearanceRevision,
                    onTextRectChanged: { rect in
                        rowFrameTracker.setUnifiedTextRect(lineID: line.id, scopeID: scopePath, rect: rect)
                    },
                    onGutterDragChanged: { locationY in
                        handleGutterDragChanged(scopePath: scopePath, startLineID: line.id, locationY: locationY, forcedSide: nil)
                    },
                    onGutterDragEnded: { locationY in
                        handleGutterDragEnded(scopePath: scopePath, model: model, startLineID: line.id, locationY: locationY, forcedSide: nil)
                    },
                    onCodeDragChanged: { startLocation, currentLocation in
                        handleCodeAreaDragChanged(
                            scopePath: scopePath,
                            model: model,
                            startLineID: line.id,
                            startLocation: startLocation,
                            currentLocation: currentLocation,
                            forcedSide: nil
                        )
                    },
                    onCodeDragEnded: { startLocation, endLocation in
                        handleCodeAreaDragEnded(
                            scopePath: scopePath,
                            model: model,
                            startLineID: line.id,
                            startLocation: startLocation,
                            endLocation: endLocation,
                            forcedSide: nil
                        )
                    },
                    onCodeDoubleTap: { tapLocation in
                        handleCodeDoubleTap(
                            scopePath: scopePath,
                            model: model,
                            line: line,
                            tapLocation: tapLocation,
                            forcedSide: nil
                        )
                    },
                    onCodeSingleTap: {
                        dismissEmptyComposerIfActive()
                    },
                    onQuickComment: {
                        handleGutterDragEnded(scopePath: scopePath, model: model, startLineID: line.id, locationY: 0, forcedSide: nil, forceSingleLine: true)
                    },
                    onAskSidecar: {
                        askSidecarForLine(line, entry: entry, forcedSide: nil)
                    },
                    onCopyLine: {
                        copySelectionOrLine(line, isSelected: hasAccentSelection)
                    }
                )
                .equatable()
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                    let rect = proxy.frame(in: .named(DiffInteractiveCanvas.coordinateSpaceName))
                    return rect.minY...max(rect.minY, rect.maxY)
                } action: { yRange in
                    rowFrameTracker.setUnified(lineID: line.id, scopeID: scopePath, yRange: yRange)
                }

                if !lineComments.isEmpty || showComposer {
                    commentThreadLane(
                        entry: entry,
                        comments: lineComments,
                        composerAnchor: showComposer ? activeComposerAnchor : nil,
                        constrainToViewport: constrainCommentLaneToViewport
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func splitRowView(
        row: EnhancedSplitDiffRow,
        entry: FileDiffEntry,
        model: RenderedFileDiffModel,
        anchoredComments: [DiffReviewComment],
        matchesByLine: [Int: [DiffSearchMatch]],
        activeFileMatch: DiffSearchMatch?
    ) -> some View {
        switch row.kind {
        case .expandGap(let gap):
            DiffExpandGapRowView(
                gap: gap,
                gutterWidth: 0,
                centerInRow: true,
                step: 10,
                onExpandDown: { expandGap(gap, in: entry, direction: .down) },
                onExpandUp: { expandGap(gap, in: entry, direction: .up) },
                onExpandAll: { expandGap(gap, in: entry, direction: .all) }
            )
            .frame(maxWidth: .infinity, alignment: .leading)

        case .metadata(let line):
            DiffMetadataRowView(
                line: line,
                attachedHunk: model.attachedSessionHunks[line.id],
                gutterWidth: 0,
                contentWidth: nil
            )

        case .hunk(let line):
            DiffHunkHeaderRowView(
                rawLine: line,
                hunk: model.hunksByID[line.id],
                source: entry.source,
                ignoreWhitespace: false,
                isApplying: false,
                gutterWidth: 0,
                contentWidth: nil,
                onStageHunk: nil,
                onUnstageHunk: nil,
                onRevertHunk: nil
            )

        case .pair(let oldLine, let newLine):
            let scopePath = entry.id
            let rowComments = anchoredComments.isEmpty
                ? []
                : DiffCommentAttachment.splitRowComments(oldLine: oldLine, newLine: newLine, in: anchoredComments)
            let showComposer: Bool = {
                guard activeComposerScopePath == scopePath, let anchor = activeComposerAnchor else { return false }
                let oldMatch = oldLine.map { DiffCommentAttachment.composerMatchesLine(anchor, line: $0, forcedSide: .old) } ?? false
                let newMatch = newLine.map { DiffCommentAttachment.composerMatchesLine(anchor, line: $0, forcedSide: .new) } ?? false
                return oldMatch || newMatch
            }()
            let oldSelectionSnapshot = resolvedSelectionSnapshot(for: scopePath, model: model, splitSide: .old)
            let newSelectionSnapshot = resolvedSelectionSnapshot(for: scopePath, model: model, splitSide: .new)
            let oldCharRange = oldLine.flatMap { oldSelectionSnapshot.charRange(for: $0) }
            let oldRowSelected = oldLine.map { oldSelectionSnapshot.isRowHighlighted(lineID: $0.id) } ?? false
            let newCharRange = newLine.flatMap { newSelectionSnapshot.charRange(for: $0) }
            let newRowSelected = newLine.map { newSelectionSnapshot.isRowHighlighted(lineID: $0.id) } ?? false
            let oldMatches = oldLine.flatMap { matchesByLine[$0.id] } ?? []
            let newMatches = newLine.flatMap { matchesByLine[$0.id] } ?? []
            let oldActive = (oldLine != nil && activeFileMatch?.lineID == oldLine?.id) ? activeFileMatch : nil
            let newActive = (newLine != nil && activeFileMatch?.lineID == newLine?.id) ? activeFileMatch : nil

            VStack(alignment: .leading, spacing: 0) {
                DiffSplitPairLayout {
                    splitCell(
                        line: oldLine,
                        entry: entry,
                        model: model,
                        searchMatches: oldMatches,
                        activeSearchMatch: oldActive,
                        selectionRange: oldCharRange,
                        isRowSelected: oldRowSelected,
                        forcedSide: .old
                    )
                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.55))
                        .frame(width: 1)
                    splitCell(
                        line: newLine,
                        entry: entry,
                        model: model,
                        searchMatches: newMatches,
                        activeSearchMatch: newActive,
                        selectionRange: newCharRange,
                        isRowSelected: newRowSelected,
                        forcedSide: .new
                    )
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                    let rect = proxy.frame(in: .named(DiffInteractiveCanvas.coordinateSpaceName))
                    return rect.minY...max(rect.minY, rect.maxY)
                } action: { yRange in
                    if let oldLine { rowFrameTracker.setSplitOld(lineID: oldLine.id, scopeID: scopePath, yRange: yRange) }
                    if let newLine { rowFrameTracker.setSplitNew(lineID: newLine.id, scopeID: scopePath, yRange: yRange) }
                }

                if !rowComments.isEmpty || showComposer {
                    commentThreadLane(
                        entry: entry,
                        comments: rowComments,
                        composerAnchor: showComposer ? activeComposerAnchor : nil,
                        constrainToViewport: false
                    )
                }
            }
        }
    }

    private func splitCell(
        line: GitDiffLine?,
        entry: FileDiffEntry,
        model: RenderedFileDiffModel,
        searchMatches: [DiffSearchMatch],
        activeSearchMatch: DiffSearchMatch?,
        selectionRange: DiffUTF16Range?,
        isRowSelected: Bool,
        forcedSide: DiffReviewComment.Side
    ) -> some View {
        let scopePath = entry.id
        let isNewSide = forcedSide == .new
        let hasAccent = isRowSelected || selectionRange != nil
        return InteractiveSplitDiffCellView(
            line: line,
            language: entry.language,
            wordRanges: line.flatMap { entry.wordHighlights[$0.id] } ?? [],
            searchMatches: searchMatches,
            activeSearchMatch: activeSearchMatch,
            selectionRange: selectionRange,
            isCommentable: isNewSide ? (line?.newLine != nil) : (line?.oldLine != nil),
            isRowSelected: isRowSelected,
            hasAccentSelection: hasAccent,
            isNewSide: isNewSide,
            wrapsText: wrapsText,
            appearanceRevision: state.preferences.appearanceRevision,
            onTextRectChanged: { rect in
                guard let line else { return }
                if isNewSide {
                    rowFrameTracker.setSplitNewTextRect(lineID: line.id, scopeID: scopePath, rect: rect)
                } else {
                    rowFrameTracker.setSplitOldTextRect(lineID: line.id, scopeID: scopePath, rect: rect)
                }
            },
            onGutterDragChanged: { locationY in
                if let line {
                    handleGutterDragChanged(scopePath: scopePath, startLineID: line.id, locationY: locationY, forcedSide: forcedSide)
                }
            },
            onGutterDragEnded: { locationY in
                if let line {
                    handleGutterDragEnded(scopePath: scopePath, model: model, startLineID: line.id, locationY: locationY, forcedSide: forcedSide)
                }
            },
            onCodeDragChanged: { startLocation, currentLocation in
                if let line {
                    handleCodeAreaDragChanged(
                        scopePath: scopePath,
                        model: model,
                        startLineID: line.id,
                        startLocation: startLocation,
                        currentLocation: currentLocation,
                        forcedSide: forcedSide
                    )
                }
            },
            onCodeDragEnded: { startLocation, endLocation in
                if let line {
                    handleCodeAreaDragEnded(
                        scopePath: scopePath,
                        model: model,
                        startLineID: line.id,
                        startLocation: startLocation,
                        endLocation: endLocation,
                        forcedSide: forcedSide
                    )
                }
            },
            onCodeDoubleTap: { tapLocation in
                if let line {
                    handleCodeDoubleTap(
                        scopePath: scopePath,
                        model: model,
                        line: line,
                        tapLocation: tapLocation,
                        forcedSide: forcedSide
                    )
                }
            },
            onCodeSingleTap: { dismissEmptyComposerIfActive() },
            onQuickComment: {
                if let line {
                    handleGutterDragEnded(scopePath: scopePath, model: model, startLineID: line.id, locationY: 0, forcedSide: forcedSide, forceSingleLine: true)
                }
            },
            onAskSidecar: {
                if let line { askSidecarForLine(line, entry: entry, forcedSide: forcedSide) }
            },
            onCopyLine: {
                if let line { copySelectionOrLine(line, isSelected: hasAccent) }
            }
        )
        .equatable()
    }

    // MARK: - Interactive Selection & Inline Review Comments

    private func normalizedPath(for entry: FileDiffEntry) -> String {
        if let repoRoot = entry.change.repositoryRoot,
           CanonicalPath.of(repoRoot) != CanonicalPath.of(controller.projectPath) {
            let abs = InspectorPathHelper.absolutePath(for: entry.path, projectPath: repoRoot)
            return InspectorPathHelper.normalizedDiffPath(for: abs, projectPath: controller.projectPath)
        }
        return InspectorPathHelper.normalizedDiffPath(for: entry.path, projectPath: controller.projectPath)
    }

    private func standaloneDiffPath(for change: GitFileChange) -> String {
        if let repoRoot = change.repositoryRoot,
           CanonicalPath.of(repoRoot) != CanonicalPath.of(controller.projectPath) {
            return InspectorPathHelper.absolutePath(for: change.path, projectPath: repoRoot)
        }
        return change.path
    }

    private func partitionAnchoredCommentsByPath() -> [String: [DiffReviewComment]] {
        let comments = controller.diffComments
        guard !comments.isEmpty else { return [:] }
        var map: [String: [DiffReviewComment]] = [:]
        for entry in entries where expandedPaths.contains(entry.id) {
            guard let model = renderedModelsByPath[entry.id], !model.visibleLines.isEmpty else { continue }
            let norm = normalizedPath(for: entry)
            let partition = DiffCommentFormatter.partition(
                comments: comments,
                diffLines: model.visibleLines,
                filePath: norm,
                source: entry.source
            )
            if !partition.anchored.isEmpty {
                map[entry.id] = partition.anchored
            }
        }
        return map
    }

    private func resolvedSelectionSnapshot(
        for scopePath: String,
        model: RenderedFileDiffModel,
        splitSide: DiffReviewComment.Side?
    ) -> DiffResolvedSelectionSnapshot {
        let hasActiveScope = dragSelection?.scopeID == scopePath
            || activeComposerScopePath == scopePath
            || hoveredCommentScopePath == scopePath
        guard hasActiveScope else { return .empty }
        let ordered = DiffSelectionController.orderedCodeLines(
            visibleLines: model.visibleLines,
            splitRows: model.splitRows,
            forcedSide: splitSide
        )
        return DiffSelectionController.resolvedSnapshot(
            scopeID: scopePath,
            splitSide: splitSide,
            dragSelection: dragSelection,
            activeComposerScopeID: activeComposerScopePath,
            activeComposerAnchor: activeComposerAnchor,
            hoveredCommentScopeID: hoveredCommentScopePath,
            hoveredComment: hoveredComment,
            orderedLines: ordered,
            visibleLines: model.visibleLines
        )
    }

    private func commentThreadLane(
        entry: FileDiffEntry,
        comments: [DiffReviewComment],
        composerAnchor: DiffCommentAnchor?,
        constrainToViewport: Bool
    ) -> some View {
        DiffCommentThreadLane(constrainToViewport: constrainToViewport) {
            ForEach(comments) { comment in
                commentCardOrEditor(comment, scopePath: entry.id)
            }
            if let composerAnchor {
                inlineAddComposer(for: composerAnchor, entry: entry)
            }
        }
    }

    @ViewBuilder
    private func commentCardOrEditor(_ comment: DiffReviewComment, scopePath: String) -> some View {
        if editingCommentID == comment.id {
            DiffCommentComposer(
                side: comment.side,
                lineNumber: comment.lineNumber,
                endLineNumber: comment.endLineNumber,
                codeSnippet: comment.codeSnippet,
                isEditing: true,
                text: $editingDraft,
                onCopySnippet: comment.codeSnippet.map { snippet in
                    { state.copyToPasteboard(snippet) }
                },
                onSubmit: {
                    let trimmed = editingDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !trimmed.isEmpty else { return }
                    controller.updateDiffComment(id: comment.id, body: trimmed)
                    editingCommentID = nil
                    editingDraft = ""
                },
                onCancel: {
                    editingCommentID = nil
                    editingDraft = ""
                }
            )
        } else {
            DiffCommentCard(
                comment: comment,
                isStale: false,
                onEdit: {
                    activeComposerScopePath = nil
                    activeComposerAnchor = nil
                    composerDraft = ""
                    editingCommentID = comment.id
                    editingDraft = comment.body
                },
                onDelete: {
                    if editingCommentID == comment.id {
                        editingCommentID = nil
                        editingDraft = ""
                    }
                    if hoveredComment?.id == comment.id {
                        hoveredComment = nil
                        hoveredCommentScopePath = nil
                    }
                    controller.deleteDiffComment(id: comment.id)
                },
                onHoverChange: { hovering in
                    if hovering {
                        hoveredComment = comment
                        hoveredCommentScopePath = scopePath
                    } else if hoveredComment?.id == comment.id {
                        hoveredComment = nil
                        hoveredCommentScopePath = nil
                    }
                }
            )
        }
    }

    private func inlineAddComposer(for anchor: DiffCommentAnchor, entry: FileDiffEntry) -> some View {
        let normPath = normalizedPath(for: entry)
        return DiffCommentComposer(
            side: anchor.side,
            lineNumber: anchor.lineNumber,
            endLineNumber: anchor.endLineNumber,
            codeSnippet: anchor.codeSnippet,
            isEditing: false,
            text: $composerDraft,
            onCopySnippet: {
                let text = anchor.codeSnippet ?? anchor.linePreview
                if !text.isEmpty {
                    state.copyToPasteboard(text)
                }
            },
            onAskSidecar: {
                let text = anchor.codeSnippet ?? anchor.linePreview
                let draftNote = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                let snap = TextSelectionSnapshot(
                    source: .diff(
                        filePath: normPath,
                        diffSource: entry.source,
                        side: anchor.side,
                        startLine: anchor.lineNumber,
                        endLine: anchor.endLineNumber
                    ),
                    selectedText: text,
                    screenRect: .zero,
                    windowNumber: NSApp.keyWindow?.windowNumber ?? 0
                )
                activeComposerScopePath = nil
                activeComposerAnchor = nil
                composerDraft = ""
                Task {
                    await state.sendSelection(
                        snap,
                        note: draftNote.isEmpty ? nil : draftNote,
                        to: .sidecar
                    )
                }
            },
            onSubmit: {
                let trimmed = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                controller.addDiffComment(
                    filePath: normPath,
                    source: entry.source,
                    side: anchor.side,
                    lineNumber: anchor.lineNumber,
                    endLineNumber: anchor.endLineNumber,
                    linePreview: anchor.linePreview,
                    codeSnippet: anchor.codeSnippet,
                    body: trimmed
                )
                activeComposerScopePath = nil
                activeComposerAnchor = nil
                composerDraft = ""
            },
            onCancel: {
                activeComposerScopePath = nil
                activeComposerAnchor = nil
                composerDraft = ""
            }
        )
    }

    private func openAddComposer(for anchor: DiffCommentAnchor, scopePath: String) {
        editingCommentID = nil
        editingDraft = ""
        if activeComposerScopePath != scopePath || activeComposerAnchor != anchor {
            composerDraft = ""
        }
        selectedPath = scopePath
        activeComposerScopePath = scopePath
        activeComposerAnchor = anchor
    }

    private func dismissEmptyComposerIfActive() {
        guard activeComposerAnchor != nil,
              composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        activeComposerScopePath = nil
        activeComposerAnchor = nil
        composerDraft = ""
    }

    private func dismissSelectionOrEmptyComposer() -> Bool {
        if activeComposerAnchor != nil,
           composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            activeComposerScopePath = nil
            activeComposerAnchor = nil
            composerDraft = ""
            return true
        }
        return false
    }

    private func copyActiveSelectionIfAvailable() -> Bool {
        guard let anchor = activeComposerAnchor else { return false }
        let text = anchor.codeSnippet ?? anchor.linePreview
        guard !text.isEmpty else { return false }
        state.copyToPasteboard(text)
        return true
    }

    private func copySelectionOrLine(_ line: GitDiffLine, isSelected: Bool) {
        if isSelected, copyActiveSelectionIfAvailable() {
            return
        }
        state.copyToPasteboard(line.text)
    }

    private func dismissInlineEditors(forScopePath scopePath: String? = nil) {
        if let scopePath {
            if activeComposerScopePath == scopePath {
                activeComposerScopePath = nil
                activeComposerAnchor = nil
                composerDraft = ""
            }
            if dragSelection?.scopeID == scopePath {
                dragSelection = nil
            }
            if lastAnchorScopePath == scopePath {
                lastAnchorScopePath = nil
                lastAnchorLineID = nil
                lastAnchorSide = nil
            }
            if hoveredCommentScopePath == scopePath {
                hoveredCommentScopePath = nil
                hoveredComment = nil
            }
            return
        }
        activeComposerScopePath = nil
        activeComposerAnchor = nil
        composerDraft = ""
        editingCommentID = nil
        editingDraft = ""
        dragSelection = nil
        lastAnchorScopePath = nil
        lastAnchorLineID = nil
        lastAnchorSide = nil
        hoveredCommentScopePath = nil
        hoveredComment = nil
    }

    private func handleGutterDragChanged(
        scopePath: String,
        startLineID: Int,
        locationY: CGFloat,
        forcedSide: DiffReviewComment.Side?
    ) {
        let hitID = rowFrameTracker.lineID(atY: locationY, scopeID: scopePath, forcedSide: forcedSide) ?? startLineID
        let next = DiffDragSelection(
            scopeID: scopePath,
            startLineID: startLineID,
            currentLineID: hitID,
            startUTF16Offset: nil,
            currentUTF16Offset: nil,
            forcedSide: forcedSide
        )
        if dragSelection != next {
            dragSelection = next
        }
    }

    private func handleGutterDragEnded(
        scopePath: String,
        model: RenderedFileDiffModel,
        startLineID: Int,
        locationY: CGFloat,
        forcedSide: DiffReviewComment.Side?,
        forceSingleLine: Bool = false
    ) {
        let resolvedEndID: Int
        if forceSingleLine {
            resolvedEndID = startLineID
        } else {
            let dragEnd = (dragSelection?.scopeID == scopePath) ? dragSelection?.currentLineID : nil
            resolvedEndID = dragEnd
                ?? rowFrameTracker.lineID(atY: locationY, scopeID: scopePath, forcedSide: forcedSide)
                ?? startLineID
        }
        dragSelection = nil

        let ordered = DiffSelectionController.orderedCodeLines(
            visibleLines: model.visibleLines,
            splitRows: model.splitRows,
            forcedSide: forcedSide
        )
        let isShiftHeld = !forceSingleLine && NSEvent.modifierFlags.contains(.shift)
        let matchingLastAnchorID = (lastAnchorScopePath == scopePath) ? lastAnchorLineID : nil
        guard let result = DiffSelectionController.resolveGutterDragEnd(
            ordered: ordered,
            startLineID: startLineID,
            resolvedEndID: resolvedEndID,
            lastAnchorLineID: matchingLastAnchorID,
            lastAnchorSide: lastAnchorSide,
            forcedSide: forcedSide,
            isShiftHeld: isShiftHeld,
            forceSingleLine: forceSingleLine
        ) else {
            return
        }
        lastAnchorScopePath = scopePath
        lastAnchorLineID = result.updatedLastAnchorLineID
        lastAnchorSide = forcedSide
        openAddComposer(for: result.anchor, scopePath: scopePath)
    }

    private func handleCodeAreaDragChanged(
        scopePath: String,
        model: RenderedFileDiffModel,
        startLineID: Int,
        startLocation: CGPoint,
        currentLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let ordered = DiffSelectionController.orderedCodeLines(
            visibleLines: model.visibleLines,
            splitRows: model.splitRows,
            forcedSide: forcedSide
        )
        let startOffset: Int
        if let existing = dragSelection,
           existing.scopeID == scopePath,
           existing.startLineID == startLineID,
           existing.forcedSide == forcedSide,
           let cachedStart = existing.startUTF16Offset {
            startOffset = cachedStart
        } else {
            startOffset = DiffSelectionController.utf16Offset(
                at: startLocation,
                lineID: startLineID,
                scopeID: scopePath,
                orderedLines: ordered,
                tracker: rowFrameTracker,
                forcedSide: forcedSide,
                wrapsText: wrapsText
            )
        }

        let hitID = rowFrameTracker.lineID(atY: currentLocation.y, scopeID: scopePath, forcedSide: forcedSide) ?? startLineID
        let currentOffset = DiffSelectionController.utf16Offset(
            at: currentLocation,
            lineID: hitID,
            scopeID: scopePath,
            orderedLines: ordered,
            tracker: rowFrameTracker,
            forcedSide: forcedSide,
            wrapsText: wrapsText
        )

        let next = DiffDragSelection(
            scopeID: scopePath,
            startLineID: startLineID,
            currentLineID: hitID,
            startUTF16Offset: startOffset,
            currentUTF16Offset: currentOffset,
            forcedSide: forcedSide
        )
        if dragSelection != next {
            dragSelection = next
        }
    }

    private func handleCodeAreaDragEnded(
        scopePath: String,
        model: RenderedFileDiffModel,
        startLineID: Int,
        startLocation: CGPoint,
        endLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let active = (dragSelection?.scopeID == scopePath) ? dragSelection : nil
        dragSelection = nil

        let ordered = DiffSelectionController.orderedCodeLines(
            visibleLines: model.visibleLines,
            splitRows: model.splitRows,
            forcedSide: forcedSide
        )
        let startOffset = active?.startUTF16Offset
            ?? DiffSelectionController.utf16Offset(
                at: startLocation,
                lineID: startLineID,
                scopeID: scopePath,
                orderedLines: ordered,
                tracker: rowFrameTracker,
                forcedSide: forcedSide,
                wrapsText: wrapsText
            )
        let endLineID = active?.currentLineID
            ?? rowFrameTracker.lineID(atY: endLocation.y, scopeID: scopePath, forcedSide: forcedSide)
            ?? startLineID
        let endOffset = active?.currentUTF16Offset
            ?? DiffSelectionController.utf16Offset(
                at: endLocation,
                lineID: endLineID,
                scopeID: scopePath,
                orderedLines: ordered,
                tracker: rowFrameTracker,
                forcedSide: forcedSide,
                wrapsText: wrapsText
            )

        guard let result = DiffSelectionController.resolveCodeDragEnd(
            ordered: ordered,
            startLineID: startLineID,
            endLineID: endLineID,
            startOffset: startOffset,
            endOffset: endOffset,
            forcedSide: forcedSide
        ) else {
            return
        }
        lastAnchorScopePath = scopePath
        lastAnchorLineID = result.firstLineID
        lastAnchorSide = forcedSide
        openAddComposer(for: result.anchor, scopePath: scopePath)
    }

    private func handleCodeDoubleTap(
        scopePath: String,
        model: RenderedFileDiffModel,
        line: GitDiffLine,
        tapLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let ordered = DiffSelectionController.orderedCodeLines(
            visibleLines: model.visibleLines,
            splitRows: model.splitRows,
            forcedSide: forcedSide
        )
        guard let anchor = DiffSelectionController.resolveDoubleTap(
            line: line,
            tapLocation: tapLocation,
            scopeID: scopePath,
            orderedLines: ordered,
            tracker: rowFrameTracker,
            forcedSide: forcedSide,
            wrapsText: wrapsText
        ) else {
            return
        }
        lastAnchorScopePath = scopePath
        lastAnchorLineID = line.id
        lastAnchorSide = forcedSide
        openAddComposer(for: anchor, scopePath: scopePath)
    }

    private func askSidecarForLine(_ line: GitDiffLine, entry: FileDiffEntry, forcedSide: DiffReviewComment.Side?) {
        guard let snap = DiffSelectionController.sidecarSnapshot(
            for: line,
            filePath: normalizedPath(for: entry),
            source: entry.source,
            forcedSide: forcedSide
        ) else { return }
        Task {
            await state.sendSelection(snap, note: nil, to: .sidecar)
        }
    }

    private func syncActiveDiffSelection() {
        guard let scopePath = activeComposerScopePath,
              let anchor = activeComposerAnchor,
              let entry = entries.first(where: { $0.id == scopePath }) else {
            state.annotationSurfaces.activeDiffSelection = nil
            return
        }
        state.annotationSurfaces.activeDiffSelection = DiffSelectionController.activeDiffSnapshot(
            for: anchor,
            filePath: normalizedPath(for: entry),
            source: entry.source
        )
    }

    private func commentPoolArea(effectiveLayout: DiffLayoutMode) -> some View {
        PendingAnnotationsTrayView(
            state: state,
            controller: controller,
            origin: .inspectorTab,
            usesFloatingGlassChrome: true,
            onSelectAnnotation: { annotation in
                jumpToAnnotation(annotation, effectiveLayout: effectiveLayout)
            },
            onDeleteAnnotation: { annotation in
                if editingCommentID == annotation.id {
                    editingCommentID = nil
                    editingDraft = ""
                }
                if hoveredComment?.id == annotation.id {
                    hoveredComment = nil
                    hoveredCommentScopePath = nil
                }
                controller.deleteAnnotation(id: annotation.id)
            },
            onBeforeRouteOrClear: {
                dismissInlineEditors()
            }
        )
    }

    private func jumpToAnnotation(_ annotation: ReviewAnnotation, effectiveLayout: DiffLayoutMode) {
        if let comment = annotation.asDiffComment,
           let entry = entries.first(where: {
               normalizedPath(for: $0) == comment.filePath && $0.source == comment.source
           }),
           let model = renderedModelsByPath[entry.id],
           let matchingLine = model.visibleLines.first(where: {
               DiffCommentAttachment.commentAttachesToLine(comment, line: $0, forcedSide: nil)
           }) {
            scrollToLine(path: entry.id, lineID: matchingLine.id, layout: effectiveLayout)
            return
        }
        state.jumpToAnnotation(annotation)
    }

    // MARK: - Compact Top Toolbar

    private var scopeSubtitle: String {
        if let prompt = turnPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            return prompt
        }
        return turnPaths.count == 1
            ? L10n.string("1 file")
            : L10n.string("\(turnPaths.count) files")
    }

    private var emptySourceMessage: LocalizedStringKey {
        switch selectedSource {
        case .staged:
            return "No staged text diff is available for this turn."
        case .sessionWrite:
            return "No patch output was recorded for this turn in the current session."
        case .workingTree:
            return "No working-tree changes remain for this turn. Try Session Write or Staged."
        case .branchDiff:
            return "No branch diff is available for this selection."
        case .commitDiff:
            return "No commit diff is available for this selection."
        }
    }

    private var workspaceTabBinding: Binding<WorkspaceTab> {
        Binding(
            get: { workspaceTab },
            set: { next in
                didResolveInitialWorkspaceTab = true
                workspaceTab = next
            }
        )
    }

    private func topToolbar(
        stats: (additions: Int?, deletions: Int?),
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        hunkTargets: [TurnHunkTarget],
        hasItems: Bool,
        treeVisible: Bool
    ) -> some View {
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                toolbarLeadingScope
                Spacer(minLength: 6)
                toolbarTrailingControls(
                    stats: stats,
                    isSplitFallback: isSplitFallback,
                    effectiveLayout: effectiveLayout,
                    hunkTargets: hunkTargets,
                    hasItems: hasItems,
                    treeVisible: treeVisible
                )
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    toolbarLeadingScope
                    Spacer(minLength: 4)
                    DiffStatView(additions: stats.additions, deletions: stats.deletions)
                }
                HStack(spacing: 4) {
                    toolbarTrailingControls(
                        stats: (nil, nil),
                        isSplitFallback: isSplitFallback,
                        effectiveLayout: effectiveLayout,
                        hunkTargets: hunkTargets,
                        hasItems: hasItems,
                        treeVisible: treeVisible
                    )
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(AppTheme.elevated)
    }

    private var workspaceTabOptions: [DiffSegmentedOption<WorkspaceTab>] {
        var options: [DiffSegmentedOption<WorkspaceTab>] = [
            DiffSegmentedOption(value: WorkspaceTab.session, title: "Session"),
            DiffSegmentedOption(value: WorkspaceTab.git, title: "Git")
        ]
        if hasAnyGitRepository {
            if controller.workspaceCapabilities.contains(.gitBranchReview) {
                options.append(DiffSegmentedOption(value: WorkspaceTab.branch, title: "Branch"))
            }
            if controller.workspaceCapabilities.contains(.gitBranchSwitchAndCommits) {
                options.append(DiffSegmentedOption(value: WorkspaceTab.commits, title: "Commits"))
            }
        }
        return options
    }

    @ViewBuilder
    private var toolbarLeadingScope: some View {
        if isWorkspaceScope {
            HStack(spacing: 7) {
                DiffSegmentedControl(
                    selection: workspaceTabBinding,
                    options: workspaceTabOptions,
                    expandsHorizontally: false,
                    style: .embedded
                )

                if controller.gitWorkspace.isMultiRepository {
                    repositoryPickerPill
                }

                if workspaceTab == .session,
                   controller.workspaceCapabilities.contains(.turnCheckpoints),
                   !controller.sessionTurnSnapshots.isEmpty {
                    sessionTurnPickerPill
                } else if workspaceTab == .branch {
                    branchBasePickerPill
                } else if workspaceTab == .commits && controller.workspaceCapabilities.contains(.gitBranchSwitchAndCommits) {
                    commitPickerPill
                } else if workspaceTab == .git {
                    if !isViewingAllRepositoriesInGit,
                       let branch = controller.git.branch, !branch.isEmpty {
                        HStack(spacing: 4) {
                            HugeIcon(name: "git-branch", size: 11.5)
                                .foregroundStyle(.tertiary)
                            Text(verbatim: branch)
                                .font(.system(size: 11.5, weight: .medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }

                    if hasStagedGitChanges {
                        Menu {
                            ForEach([GitFilter.all, .workingTree, .staged], id: \.self) { option in
                                Button {
                                    gitFilter = option
                                } label: {
                                    HStack {
                                        Text(option.title)
                                        if gitFilter == option {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        } label: {
                            HStack(spacing: 3) {
                                Text(gitFilter.title)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.secondary)
                                Image(systemName: "chevron.down")
                                    .font(.system(size: 8.5, weight: .semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2.5)
                            .background(Color.primary.opacity(0.05), in: Capsule())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                }
            }
        } else {
            HStack(spacing: 6) {
                HStack(spacing: 5) {
                    Text("For Turn")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(AppTheme.accent.opacity(0.12), in: Capsule())
                        .fixedSize()

                    Text(verbatim: scopeSubtitle)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 160, alignment: .leading)

                    Button {
                        state.openReviewTab()
                    } label: {
                        HugeIcon(name: "cancel-circle", size: 11.5)
                            .foregroundStyle(isHoveringScopeClear ? Color.primary : Color.secondary.opacity(0.8))
                            .frame(width: 17, height: 17)
                            .background(
                                Circle()
                                    .fill(isHoveringScopeClear ? Color.primary.opacity(0.10) : Color.clear)
                            )
                            .contentShape(Circle())
                    }
                    .buttonStyle(.plain)
                    .onHover { isHoveringScopeClear = $0 }
                    .help("Show all workspace changes")
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 2.5)
                .background(Capsule().fill(Color.primary.opacity(0.048)))
                .overlay(Capsule().strokeBorder(AppTheme.cardStroke.opacity(0.5), lineWidth: 0.5))

                DiffSourceSegmentedControl(selection: sourceBinding)
            }
        }
    }

    private func toolbarTrailingControls(
        stats: (additions: Int?, deletions: Int?),
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        hunkTargets: [TurnHunkTarget],
        hasItems: Bool,
        treeVisible: Bool
    ) -> some View {
        HStack(spacing: 5) {
            if isWorkspaceScope && hasAnyGitRepository {
                Button {
                    state.run(.gitCommitPush)
                } label: {
                    HStack(spacing: 4) {
                        HugeIcon(name: "git-branch", size: 11)
                        Text("Commit / PR")
                            .font(.system(size: 11, weight: .medium))
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(Color.primary.opacity(0.06), in: Capsule())
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("Commit, push, or create a Pull Request")
            }

            if stats.additions != nil || stats.deletions != nil {
                DiffStatView(additions: stats.additions, deletions: stats.deletions)
            }

            if hasItems && !hunkTargets.isEmpty {
                DiffHunkStepperControl(
                    currentIndex: currentHunkIndex,
                    totalCount: hunkTargets.count,
                    onPrevious: { stepHunk(by: -1, layout: effectiveLayout) },
                    onNext: { stepHunk(by: 1, layout: effectiveLayout) }
                )
            }

            if hasItems {
                DiffLayoutControlGroup(
                    selection: layoutModeBinding,
                    isSplitFallback: isSplitFallback
                )
            }

            HStack(spacing: 2) {
                DiffCircularIconButton(
                    iconName: "refresh",
                    iconSize: 12,
                    diameter: 22,
                    help: "Refresh diffs"
                ) {
                    refreshGeneration += 1
                    Task { await controller.refreshGit(immediately: true) }
                }

                if hasItems {
                    DiffCircularIconButton(
                        iconName: allExpanded ? "shrink" : "list-checks",
                        iconSize: 12,
                        diameter: 22,
                        help: allExpanded ? "Collapse all" : "Expand all"
                    ) {
                        toggleExpandAll()
                    }

                    DiffCircularIconButton(
                        iconName: "search-01",
                        iconSize: 12,
                        diameter: 22,
                        isActive: isFindVisible,
                        help: "Find in Diff (⌘F)"
                    ) {
                        toggleFind()
                    }
                }

                Menu {
                    Toggle(isOn: $wrapsText) {
                        Label("Text Wrap", huge: "text-align-left")
                    }

                    if !isWorkspaceScope || workspaceTab == .git {
                        Toggle(isOn: ignoreWhitespaceBinding) {
                            Label("Ignore Whitespace", huge: "shrink")
                        }
                    }

                    Divider()

                    Button {
                        state.openFilesTab()
                    } label: {
                        Label("Browse All Files", huge: "folder-02")
                    }

                    if !isWorkspaceScope {
                        Button {
                            state.openReviewTab()
                        } label: {
                            Label("All Changes", huge: "edit-02")
                        }
                    }
                } label: {
                    HugeIcon(name: "more-horizontal", size: 13)
                        .foregroundStyle(isHoveringMenu ? Color.primary : Color.secondary)
                        .frame(width: 22, height: 22)
                        .background(
                            Circle()
                                .fill(isHoveringMenu ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                        )
                        .contentShape(Circle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()
                .onHover { isHoveringMenu = $0 }
                .help("Review options")

                if hasItems {
                    DiffCircularIconButton(
                        iconName: "sidebar-right",
                        iconSize: 12,
                        diameter: 22,
                        isActive: treeVisible,
                        help: treeVisible ? "Hide file tree" : "Show file tree"
                    ) {
                        if treeVisible {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showsFileTree = false
                            }
                        } else {
                            withAnimation(.easeInOut(duration: 0.16)) {
                                showsFileTree = true
                            }
                            if totalWidthTracker.width < 460 {
                                state.requestReviewInspectorRoom()
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Incremental Updates, Search Index & Navigation

    private func openEntryFile(_ entry: FileDiffEntry) {
        let base = entry.change.repositoryRoot ?? controller.activeGitDirectory
        let abs = InspectorPathHelper.absolutePath(for: entry.path, projectPath: base)
        state.openInInspector(path: abs, line: nil)
    }

    private func toggleExpanded(path: String) {
        let willExpand = !expandedPaths.contains(path)
        withAnimation(.easeOut(duration: 0.14)) {
            if !willExpand {
                expandedPaths.remove(path)
                dismissInlineEditors(forScopePath: path)
                rowFrameTracker.reset(scopeID: path)
            } else {
                expandedPaths.insert(path)
            }
            rebuildFlattenedRows()
        }
        if willExpand {
            ensureFileLinesLoaded(for: path)
        }
    }

    /// Lazily loads source file lines for context-gap expansion when a collapsed file
    /// is expanded for the first time (avoids reading 40+ full files upfront on open).
    private func ensureFileLinesLoaded(for entryKey: String) {
        guard !loadedFileLinesPaths.contains(entryKey),
              let entryIdx = entries.firstIndex(where: { $0.id == entryKey }),
              entries[entryIdx].fileLines == nil,
              !entries[entryIdx].lines.isEmpty else {
            return
        }
        loadedFileLinesPaths.insert(entryKey)
        let entrySnapshot = entries[entryIdx]
        let activeController = self.controller
        let existingRange = expandedRangesByPath[entryKey]
        let activeCommitRef = selectedCommitSHA
        let activeCheckpointToRef = activeSessionCheckpointRange?.toRef
        let targetRepoRoot = entrySnapshot.change.repositoryRoot

        Task {
            var lines: [String]?
            switch entrySnapshot.source {
            case .branchDiff:
                lines = await activeController.diffFileLines(for: entrySnapshot.path, atRef: "HEAD", repositoryRoot: targetRepoRoot)
            case .commitDiff:
                if let activeCommitRef {
                    lines = await activeController.diffFileLines(for: entrySnapshot.path, atRef: activeCommitRef, repositoryRoot: targetRepoRoot)
                }
            case .sessionWrite:
                if let activeCheckpointToRef {
                    lines = await activeController.diffFileLines(for: entrySnapshot.path, atRef: activeCheckpointToRef, repositoryRoot: targetRepoRoot)
                }
                if lines == nil {
                    lines = await activeController.diffFileLines(for: entrySnapshot.path, source: .workingTree, repositoryRoot: targetRepoRoot)
                }
            default:
                lines = await activeController.diffFileLines(for: entrySnapshot.path, source: entrySnapshot.source, repositoryRoot: targetRepoRoot)
                if lines == nil && entrySnapshot.source != .workingTree {
                    lines = await activeController.diffFileLines(for: entrySnapshot.path, source: .workingTree, repositoryRoot: targetRepoRoot)
                }
            }
            guard !Task.isCancelled, let lines else { return }
            let rebuilt = await Task.detached(priority: .userInitiated) { () -> (FileDiffEntry, DiffExpandedRanges, RenderedFileDiffModel) in
                var updated = entrySnapshot
                updated.fileLines = lines
                let ranges = existingRange ?? FileDiffEntry.initialExpandedRanges(hunks: updated.hunks, fileLines: lines)
                let model = RenderedFileDiffModel.build(for: updated, expanded: ranges)
                return (updated, ranges, model)
            }.value
            guard !Task.isCancelled,
                  let currentIdx = entries.firstIndex(where: { $0.id == entryKey }),
                  entries[currentIdx].diffText == entrySnapshot.diffText else { return }
            entries[currentIdx] = rebuilt.0
            expandedRangesByPath[entryKey] = rebuilt.1
            renderedModelsByPath[entryKey] = rebuilt.2
            rowFrameTracker.reset(scopeID: entryKey)
            rebuildFlattenedRows()
            rebuildCachedHunkTargets()
            if isFindVisible && !trimmedFindQuery.isEmpty {
                scheduleSearchIndexRebuild(scrollToFirstInLayout: nil, immediate: true)
            }
        }
    }

    private func expandGap(_ gap: DiffContextGap, in entry: FileDiffEntry, direction: GapExpandDirection) {
        let targetKey = entry.id
        var ranges = expandedRangesByPath[targetKey] ?? DiffExpandedRanges()
        switch direction {
        case .down:
            ranges.expandDown(gapID: gap.id, by: 10)
        case .up:
            ranges.expandUp(gapID: gap.id, by: 10)
        case .all:
            ranges.expandDown(gapID: gap.id, by: gap.hiddenCount)
        }
        expandedRangesByPath[targetKey] = ranges
        let updatedRanges = ranges
        if entry.lines.count > 200 {
            Task {
                let model = await Task.detached(priority: .userInitiated) {
                    RenderedFileDiffModel.build(for: entry, expanded: updatedRanges)
                }.value
                guard !Task.isCancelled, expandedRangesByPath[targetKey] == updatedRanges else { return }
                renderedModelsByPath[targetKey] = model
                rowFrameTracker.reset(scopeID: targetKey)
                rebuildFlattenedRows()
                rebuildCachedHunkTargets()
                if isFindVisible && !trimmedFindQuery.isEmpty {
                    scheduleSearchIndexRebuild(scrollToFirstInLayout: nil, immediate: true)
                }
            }
        } else {
            renderedModelsByPath[targetKey] = RenderedFileDiffModel.build(for: entry, expanded: updatedRanges)
            rowFrameTracker.reset(scopeID: targetKey)
            rebuildFlattenedRows()
            rebuildCachedHunkTargets()
            if isFindVisible && !trimmedFindQuery.isEmpty {
                scheduleSearchIndexRebuild(scrollToFirstInLayout: nil, immediate: true)
            }
        }
    }

    private func rebuildFlattenedRows() {
        let built = Self.buildFlattenedRows(
            entries: entries,
            modelsByPath: renderedModelsByPath,
            expandedPaths: expandedPaths
        )
        flattenedUnifiedRows = built.unified
        flattenedSplitRows = built.split
    }

    private func rebuildCachedHunkTargets() {
        var targets: [TurnHunkTarget] = []
        for entry in entries {
            if let model = renderedModelsByPath[entry.id] {
                targets.append(contentsOf: model.hunkTargets)
            }
        }
        cachedHunkTargets = targets
    }

    private func scheduleSearchIndexRebuild(
        scrollToFirstInLayout layout: DiffLayoutMode?,
        immediate: Bool = false
    ) {
        searchTask?.cancel()
        guard isFindVisible, !trimmedFindQuery.isEmpty else {
            clearSearchIndex()
            return
        }
        let query = trimmedFindQuery
        let itemSlices: [(path: String, items: [DiffDisplayItem])] = entries.compactMap { entry in
            guard let items = renderedModelsByPath[entry.id]?.items, !items.isEmpty else { return nil }
            return (entry.id, items)
        }
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            let computed = await Task.detached(priority: .userInitiated) {
                () -> (
                    flat: [TurnSearchMatch],
                    countsByPath: [String: Int],
                    byPathAndLine: [String: [Int: [DiffSearchMatch]]]
                ) in
                var flat: [TurnSearchMatch] = []
                var countsByPath: [String: Int] = [:]
                var byPathAndLine: [String: [Int: [DiffSearchMatch]]] = [:]
                for slice in itemSlices {
                    if Task.isCancelled { return ([], [:], [:]) }
                    let fileMatches = DiffSearchMatcher.matches(query: query, in: slice.items)
                    guard !fileMatches.isEmpty else { continue }
                    countsByPath[slice.path] = fileMatches.count
                    byPathAndLine[slice.path] = Dictionary(grouping: fileMatches, by: \.lineID)
                    for match in fileMatches {
                        flat.append(TurnSearchMatch(path: slice.path, match: match))
                    }
                }
                return (flat, countsByPath, byPathAndLine)
            }.value
            guard !Task.isCancelled, isFindVisible, trimmedFindQuery == query else { return }
            cachedSearchMatches = computed.flat
            cachedMatchCountsByPath = computed.countsByPath
            cachedMatchesByPathAndLine = computed.byPathAndLine
            if let layout, let first = computed.flat.first {
                scrollToLine(path: first.path, lineID: first.match.lineID, layout: layout)
            }
        }
    }

    private func clearSearchIndex() {
        searchTask?.cancel()
        searchTask = nil
        if !cachedSearchMatches.isEmpty { cachedSearchMatches = [] }
        if !cachedMatchCountsByPath.isEmpty { cachedMatchCountsByPath = [:] }
        if !cachedMatchesByPathAndLine.isEmpty { cachedMatchesByPathAndLine = [:] }
    }

    private func toggleFind() {
        withAnimation(.easeOut(duration: 0.14)) {
            if isFindVisible {
                closeFind()
            } else {
                isFindVisible = true
            }
        }
    }

    private func closeFind() {
        isFindVisible = false
        findQuery = ""
        currentMatchIndex = 0
        clearSearchIndex()
    }

    private func stepHunk(by delta: Int, layout: DiffLayoutMode) {
        guard !cachedHunkTargets.isEmpty else { return }
        let next = (currentHunkIndex + delta + cachedHunkTargets.count) % cachedHunkTargets.count
        currentHunkIndex = next
        let target = cachedHunkTargets[next]
        scrollToLine(path: target.path, lineID: target.lineID, layout: layout)
    }

    private func stepSearchMatch(by delta: Int, layout: DiffLayoutMode) {
        guard !cachedSearchMatches.isEmpty else { return }
        let next = (currentMatchIndex + delta + cachedSearchMatches.count) % cachedSearchMatches.count
        currentMatchIndex = next
        let target = cachedSearchMatches[next]
        scrollToLine(path: target.path, lineID: target.match.lineID, layout: layout)
    }

    private func selectAndScrollToFile(_ path: String) {
        selectedPath = path
        let wasCollapsed = !expandedPaths.contains(path)
        if wasCollapsed {
            expandedPaths.insert(path)
            rebuildFlattenedRows()
            ensureFileLinesLoaded(for: path)
        }
        let targetID = Self.fileAnchorID(for: path)
        if wasCollapsed {
            Task { @MainActor in
                await Task.yield()
                triggerScroll(to: targetID, topAnchor: true)
            }
        } else {
            triggerScroll(to: targetID, topAnchor: true)
        }
    }

    private func scrollToLine(path: String, lineID: Int, layout: DiffLayoutMode) {
        selectedPath = path
        let wasCollapsed = !expandedPaths.contains(path)
        if wasCollapsed {
            expandedPaths.insert(path)
            rebuildFlattenedRows()
            ensureFileLinesLoaded(for: path)
        }

        let targetID: String
        switch layout {
        case .unified:
            targetID = Self.unifiedRowAnchorID(path: path, lineID: lineID)
        case .split:
            if let rowID = renderedModelsByPath[path]?.splitRowIDByLineID[lineID] {
                targetID = Self.splitRowAnchorID(path: path, rowID: rowID)
            } else {
                targetID = Self.fileAnchorID(for: path)
            }
        }

        if wasCollapsed {
            Task { @MainActor in
                await Task.yield()
                triggerScroll(to: targetID, topAnchor: false)
            }
        } else {
            triggerScroll(to: targetID, topAnchor: false)
        }
    }

    private func triggerScroll(to target: String, topAnchor: Bool = false) {
        scrollTargetUsesTopAnchor = topAnchor
        scrollTargetNonce &+= 1
        scrollTarget = DiffScrollTarget(id: target, token: scrollTargetNonce)
    }

    nonisolated static func fileAnchorID(for path: String) -> String {
        "turn-file-\(path)"
    }

    nonisolated static func unifiedRowAnchorID(path: String, lineID: Int) -> String {
        "turn-u-\(path)-\(lineID)"
    }

    nonisolated static func unifiedItemAnchorID(path: String, item: DiffDisplayItem) -> String {
        switch item {
        case .line(let line):
            return unifiedRowAnchorID(path: path, lineID: line.id)
        case .expandGap(let gap):
            return "turn-g-\(path)-\(gap.id)"
        }
    }

    nonisolated static func splitRowAnchorID(path: String, rowID: String) -> String {
        "turn-s-\(path)-\(rowID)"
    }

    private func toggleExpandAll() {
        withAnimation(.easeOut(duration: 0.15)) {
            if allExpanded {
                expandedPaths.removeAll()
                dismissInlineEditors()
                rowFrameTracker.reset()
            } else {
                expandedPaths = Set(entries.map(\.id))
            }
            rebuildFlattenedRows()
        }
    }

    // MARK: - Parallel Fetching + Off-Main-Thread Parsing

    private struct RawFetchedFile: Sendable {
        var index: Int
        var path: String
        var source: DiffSource
        var status: GitFileChange.Status
        var change: GitFileChange
        var diffText: String
        var fileLines: [String]?
        var fallbackAdditions: Int
        var fallbackDeletions: Int
    }

    private func fetchDiffsConcurrently(
        for items: [(index: Int, path: String, change: GitFileChange, source: DiffSource)],
        allowSessionWorkingTreeFallback: Bool = false,
        sessionCheckpointRange: ResolvedSessionTurnScope.RefRange? = nil,
        sessionTurnIDs: Set<String>? = nil
    ) async -> [Int: (text: String, source: DiffSource)] {
        let controller = self.controller
        let ignoreWS = ignoreWhitespace
        let activeBaseRef = branchBaseRef
        let activeCommitSHA = selectedCommitSHA
        let maxConcurrency = 6
        return await withTaskGroup(of: (Int, String, DiffSource).self) { group in
            var nextItemIndex = 0

            func enqueueNext() {
                guard nextItemIndex < items.count else { return }
                let item = items[nextItemIndex]
                nextItemIndex += 1
                let idx = item.index
                let change = item.change
                let source = item.source
                group.addTask {
                    func fetchNormalized(for src: DiffSource) async -> String {
                        let rawText: String
                        switch src {
                        case .branchDiff:
                            guard !activeBaseRef.isEmpty else { return "" }
                            rawText = await controller.branchDiff(
                                baseRef: activeBaseRef,
                                path: change.path,
                                repositoryRoot: change.repositoryRoot,
                                ignoreWhitespace: ignoreWS
                            )
                        case .commitDiff:
                            guard let activeCommitSHA, !activeCommitSHA.isEmpty else { return "" }
                            rawText = await controller.commitDiff(
                                sha: activeCommitSHA,
                                path: change.path,
                                repositoryRoot: change.repositoryRoot,
                                ignoreWhitespace: ignoreWS
                            )
                        case .sessionWrite:
                            if let range = sessionCheckpointRange {
                                rawText = await controller.refRangeDiff(
                                    fromRef: range.fromRef,
                                    toRef: range.toRef,
                                    path: change.path,
                                    repositoryRoot: change.repositoryRoot,
                                    ignoreWhitespace: ignoreWS
                                )
                            } else if let sessionTurnIDs {
                                rawText = await MainActor.run {
                                    controller.sessionTurnDiff(for: change.path, turnIDs: sessionTurnIDs)
                                }
                            } else {
                                rawText = await controller.diff(
                                    for: change,
                                    source: .sessionWrite,
                                    ignoreWhitespace: false
                                )
                            }
                        default:
                            rawText = await controller.diff(
                                for: change,
                                source: src,
                                ignoreWhitespace: ignoreWS
                            )
                        }
                        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                        let hasDiffHunk = trimmed.contains("@@") || trimmed.hasPrefix("diff ") || trimmed.hasPrefix("--- ")
                        if trimmed.isEmpty {
                            return ""
                        }
                        if src != .sessionWrite && !hasDiffHunk {
                            return ""
                        }
                        if src == .sessionWrite && sessionCheckpointRange != nil && !hasDiffHunk {
                            return ""
                        }
                        return rawText
                    }

                    let primary = await fetchNormalized(for: source)
                    if !primary.isEmpty {
                        return (idx, primary, source)
                    }
                    if allowSessionWorkingTreeFallback && source == .sessionWrite && sessionCheckpointRange == nil {
                        let fallback = await fetchNormalized(for: .workingTree)
                        if !fallback.isEmpty {
                            return (idx, fallback, .workingTree)
                        }
                    }
                    return (idx, "", source)
                }
            }

            for _ in 0..<min(maxConcurrency, items.count) {
                enqueueNext()
            }

            var result: [Int: (text: String, source: DiffSource)] = [:]
            result.reserveCapacity(items.count)
            for await (idx, text, resolvedSrc) in group {
                result[idx] = (text, resolvedSrc)
                enqueueNext()
            }
            return result
        }
    }

    private func loadAllDiffs() async {
        let items = activeReviewItems
        guard !items.isEmpty else {
            entries = []
            expandedPaths.removeAll()
            selectedPath = nil
            renderedModelsByPath.removeAll()
            flattenedUnifiedRows = []
            flattenedSplitRows = []
            cachedHunkTargets = []
            cachedTotalAdditions = 0
            cachedTotalDeletions = 0
            cachedHasAnyDiffContent = false
            headerHoverCoordinator.clear()
            clearSearchIndex()
            isLoading = false
            return
        }

        isLoading = true

        let diffsByIndex: [Int: (text: String, source: DiffSource)]
        let indexedItems: [(index: Int, path: String, change: GitFileChange, source: DiffSource)]

        let checkpointRangeSnapshot = activeSessionCheckpointRange
        let scopedSessionTurnIDs: Set<String>? = (isWorkspaceScope && workspaceTab == .session && sessionTurnSelection != .all)
            ? resolvedSessionTurnScope.selectedTurnIDs
            : nil

        if isWorkspaceScope {
            indexedItems = items.enumerated().map {
                ($0.offset, $0.element.path, $0.element.change, $0.element.source)
            }
            diffsByIndex = await fetchDiffsConcurrently(
                for: indexedItems,
                allowSessionWorkingTreeFallback: workspaceTab == .session && sessionTurnSelection == .all && checkpointRangeSnapshot == nil,
                sessionCheckpointRange: checkpointRangeSnapshot,
                sessionTurnIDs: scopedSessionTurnIDs
            )
        } else if didResolveInitialSource {
            indexedItems = items.enumerated().map {
                ($0.offset, $0.element.path, $0.element.change, selectedSource)
            }
            diffsByIndex = await fetchDiffsConcurrently(for: indexedItems)
        } else {
            var chosenSource: DiffSource = .workingTree
            var chosenDiffs: [Int: (text: String, source: DiffSource)] = [:]
            for candidate in [DiffSource.workingTree, .staged, .sessionWrite] {
                guard !Task.isCancelled else { return }
                let probeItems = items.enumerated().map {
                    ($0.offset, $0.element.path, $0.element.change, candidate)
                }
                let fetched = await fetchDiffsConcurrently(for: probeItems)
                if fetched.values.contains(where: { !$0.text.isEmpty }) {
                    chosenSource = candidate
                    chosenDiffs = fetched
                    break
                }
            }
            guard !Task.isCancelled else { return }
            selectedSource = chosenSource
            didResolveInitialSource = true
            indexedItems = items.enumerated().map {
                ($0.offset, $0.element.path, $0.element.change, chosenSource)
            }
            diffsByIndex = chosenDiffs
        }

        guard !Task.isCancelled else { return }

        // Determine which files should eagerly load source `fileLines` (expanded files only;
        // collapsed files fetch `fileLines` lazily when expanded to avoid reading 40+ files upfront).
        let eagerFileLineKeys: Set<String>
        if didInitializeExpansion {
            eagerFileLineKeys = expandedPaths
        } else {
            var initialSet: Set<String> = []
            for item in indexedItems {
                if let diffResult = diffsByIndex[item.index], !diffResult.text.isEmpty {
                    initialSet.insert(item.change.id)
                    if initialSet.count >= 3 { break }
                }
            }
            eagerFileLineKeys = initialSet
        }

        let activeController = self.controller
        let fileLinesByIndex: [Int: [String]] = await withTaskGroup(of: (Int, [String]?).self) { group in
            let targets = indexedItems.filter { item in
                eagerFileLineKeys.contains(item.change.id)
                    && !(diffsByIndex[item.index]?.text.isEmpty ?? true)
            }
            for item in targets {
                let idx = item.index
                let path = item.path
                let repoRoot = item.change.repositoryRoot
                let resolvedSrc = diffsByIndex[item.index]?.source ?? item.source
                let commitRef = selectedCommitSHA
                let checkpointToRef = checkpointRangeSnapshot?.toRef
                group.addTask {
                    var lines: [String]?
                    switch resolvedSrc {
                    case .branchDiff:
                        lines = await activeController.diffFileLines(for: path, atRef: "HEAD", repositoryRoot: repoRoot)
                    case .commitDiff:
                        if let commitRef {
                            lines = await activeController.diffFileLines(for: path, atRef: commitRef, repositoryRoot: repoRoot)
                        }
                    case .sessionWrite:
                        if let checkpointToRef {
                            lines = await activeController.diffFileLines(for: path, atRef: checkpointToRef, repositoryRoot: repoRoot)
                        }
                        if lines == nil {
                            lines = await activeController.diffFileLines(for: path, source: .workingTree, repositoryRoot: repoRoot)
                        }
                    default:
                        lines = await activeController.diffFileLines(for: path, source: resolvedSrc, repositoryRoot: repoRoot)
                        if lines == nil && resolvedSrc != .workingTree {
                            lines = await activeController.diffFileLines(for: path, source: .workingTree, repositoryRoot: repoRoot)
                        }
                    }
                    return (idx, lines)
                }
            }
            var map: [Int: [String]] = [:]
            for await (idx, lines) in group {
                if let lines { map[idx] = lines }
            }
            return map
        }

        guard !Task.isCancelled else { return }
        loadedFileLinesPaths = Set(indexedItems.compactMap { fileLinesByIndex[$0.index] != nil ? $0.change.id : nil })

        let rawPayloads: [RawFetchedFile] = indexedItems.map { item in
            let fetched = diffsByIndex[item.index]
            return RawFetchedFile(
                index: item.index,
                path: item.path,
                source: fetched?.source ?? item.source,
                status: item.change.status,
                change: item.change,
                diffText: fetched?.text ?? "",
                fileLines: fileLinesByIndex[item.index],
                fallbackAdditions: item.change.additions ?? 0,
                fallbackDeletions: item.change.deletions ?? 0
            )
        }
        let existingRanges = expandedRangesByPath
        let showRepoPrefix = controller.gitWorkspace.isMultiRepository
            && (isViewingAllRepositoriesInGit || workspaceTab == .session || !isWorkspaceScope)
        let repoNamesByRoot = Dictionary(
            controller.gitWorkspace.repositories.map { ($0.rootPath, $0.displayName) },
            uniquingKeysWith: { first, _ in first }
        )

        // Parse diffs, Myers word-diffs, display items, and split rows off the main thread.
        let built = await Task.detached(priority: .userInitiated) {
            () -> (
                entries: [FileDiffEntry],
                rangesByPath: [String: DiffExpandedRanges],
                modelsByPath: [String: RenderedFileDiffModel],
                hunkTargets: [TurnHunkTarget],
                totalAdditions: Int,
                totalDeletions: Int,
                hasAnyDiffContent: Bool
            ) in
            var loadedEntries: [FileDiffEntry] = []
            loadedEntries.reserveCapacity(rawPayloads.count)
            var nextRanges = existingRanges
            var nextModels: [String: RenderedFileDiffModel] = [:]
            nextModels.reserveCapacity(rawPayloads.count)
            var allTargets: [TurnHunkTarget] = []
            var totalAdditions = 0
            var totalDeletions = 0
            var hasAnyDiffContent = false

            for raw in rawPayloads {
                let parsed = raw.diffText.isEmpty ? [] : InspectorArtifactRendering.parseDiff(raw.diffText)
                let hunks = raw.diffText.isEmpty ? [] : DiffHunkExtractor.extractHunks(from: raw.diffText)
                let wordHighlights = parsed.isEmpty ? [:] : DiffWordHighlighter.highlights(for: parsed)
                let counts = raw.diffText.isEmpty ? nil : CodemodeNestedParser.diffLineCounts(raw.diffText)
                let additions = counts?.additions ?? raw.fallbackAdditions
                let deletions = counts?.deletions ?? raw.fallbackDeletions

                if !parsed.isEmpty {
                    hasAnyDiffContent = true
                }
                totalAdditions += additions
                totalDeletions += deletions

                let repoName = showRepoPrefix
                    ? raw.change.repositoryRoot.flatMap { repoNamesByRoot[$0] }
                    : nil
                let entry = FileDiffEntry(
                    path: raw.path,
                    source: raw.source,
                    status: raw.status,
                    diffText: raw.diffText,
                    lines: parsed,
                    hunks: hunks,
                    wordHighlights: wordHighlights,
                    fileLines: raw.fileLines,
                    additions: additions,
                    deletions: deletions,
                    change: raw.change,
                    repoDisplayName: repoName
                )
                loadedEntries.append(entry)

                let ranges = nextRanges[entry.id] ?? FileDiffEntry.initialExpandedRanges(
                    hunks: entry.hunks,
                    fileLines: entry.fileLines
                )
                nextRanges[entry.id] = ranges
                let model = RenderedFileDiffModel.build(for: entry, expanded: ranges)
                nextModels[entry.id] = model
                allTargets.append(contentsOf: model.hunkTargets)
            }
            return (
                loadedEntries,
                nextRanges,
                nextModels,
                allTargets,
                totalAdditions,
                totalDeletions,
                hasAnyDiffContent
            )
        }.value

        guard !Task.isCancelled else { return }

        rowFrameTracker.reset()
        expandedRangesByPath = built.rangesByPath
        renderedModelsByPath = built.modelsByPath
        cachedHunkTargets = built.hunkTargets
        cachedTotalAdditions = built.totalAdditions
        cachedTotalDeletions = built.totalDeletions
        cachedHasAnyDiffContent = built.hasAnyDiffContent
        entries = built.entries
        let validKeys = Set(built.entries.map(\.id))
        headerHoverCoordinator.prune(keeping: validKeys)

        if !didInitializeExpansion {
            didInitializeExpansion = true
            var initialExpanded: Set<String> = []
            var lineBudget = 220
            for entry in built.entries where !entry.lines.isEmpty {
                if initialExpanded.isEmpty || (initialExpanded.count < 3 && entry.lines.count <= lineBudget) {
                    initialExpanded.insert(entry.id)
                    lineBudget -= entry.lines.count
                }
                if initialExpanded.count >= 3 || lineBudget <= 0 { break }
            }
            if initialExpanded.isEmpty, let first = built.entries.first {
                initialExpanded.insert(first.id)
            }
            expandedPaths = initialExpanded
        } else {
            expandedPaths = expandedPaths.intersection(validKeys)
            let anyExpandedHasDiff = built.entries.contains { expandedPaths.contains($0.id) && !$0.lines.isEmpty }
            if !anyExpandedHasDiff, let firstWithDiff = built.entries.first(where: { !$0.lines.isEmpty }) {
                expandedPaths.insert(firstWithDiff.id)
            }
            if let activeScope = activeComposerScopePath, !expandedPaths.contains(activeScope) {
                dismissInlineEditors(forScopePath: activeScope)
            }
        }

        if selectedPath == nil || !built.entries.contains(where: { $0.id == selectedPath }) {
            selectedPath = built.entries.first(where: { expandedPaths.contains($0.id) })?.id ?? built.entries.first?.id
        }

        rebuildFlattenedRows()

        if isFindVisible && !trimmedFindQuery.isEmpty {
            scheduleSearchIndexRebuild(scrollToFirstInLayout: nil, immediate: true)
        } else {
            clearSearchIndex()
        }
        isLoading = false
    }

    // MARK: - Repository, Session Turn, Branch & Commit Scope Pickers

    private var repositoryPickerPill: some View {
        let repos = controller.gitWorkspace.repositories
        let allowsAll = workspaceTab == .git
        let isAllActive = allowsAll && showsAllRepositoriesInGit
        let activeRepo = controller.gitWorkspace.activeRepository
        let pillLabel: String = if isAllActive {
            L10n.string("All Repos (\(repos.count))")
        } else {
            activeRepo?.displayName ?? L10n.string("Repository")
        }

        return Button {
            showsRepoPicker.toggle()
        } label: {
            HStack(spacing: 4.5) {
                HugeIcon(name: isAllActive ? "package" : "folder-02", size: 11)
                    .foregroundStyle(showsRepoPicker ? AppTheme.accent : Color.secondary.opacity(0.8))
                Text(verbatim: pillLabel)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(showsRepoPicker || isHoveringRepoPill ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 150, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(
                        showsRepoPicker
                            ? AppTheme.accent.opacity(0.10)
                            : Color.primary.opacity(isHoveringRepoPill ? 0.085 : 0.05)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(
                        showsRepoPicker ? AppTheme.accent.opacity(0.32) : Color.clear,
                        lineWidth: 0.75
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHoveringRepoPill = $0 }
        .help("Select repository scope")
        .popover(isPresented: $showsRepoPicker, arrowEdge: .bottom) {
            ReviewRepositoryPickerPopover(
                repositories: repos,
                selectedRepositoryRoot: isAllActive ? nil : activeRepo?.rootPath,
                allowsAllRepositories: allowsAll,
                canPromoteToWorkspace: controller.gitWorkspace.isPureDiscoveredSubrepos,
                onSelectAll: {
                    showsAllRepositoriesInGit = true
                },
                onSelectRepository: { repo in
                    showsAllRepositoriesInGit = false
                    controller.selectGitRepository(repo.rootPath)
                },
                onPromoteToWorkspace: {
                    guard let first = repos.first else { return }
                    let additional = repos.dropFirst().map { WorkspacePresetRootEntry(path: $0.rootPath) }
                    let sourceProject = state.project(for: controller.groupingProjectID)
                    let defaultName = URL(fileURLWithPath: controller.projectPath).lastPathComponent
                    state.presentWorkspaceEditor(
                        PendingWorkspaceEditor(
                            promotingSourceProject: sourceProject,
                            initialName: defaultName,
                            initialPrimaryRoot: first.rootPath,
                            initialAdditionalRoots: additional,
                            openAfterSave: true
                        )
                    )
                },
                onDismiss: { showsRepoPicker = false }
            )
        }
    }

    private var sessionTurnPickerPill: some View {
        let turns = controller.sessionTurnSnapshots
        let resolved = resolvedSessionTurnScope
        let isFiltered = sessionTurnSelection != .all
        let isNetCheckpoint = activeSessionCheckpointRange != nil
        let label = SessionTurnDiffBuilder.selectionSummaryLabel(
            selection: sessionTurnSelection,
            resolved: resolved,
            allTurns: turns
        )

        return Button {
            showsSessionTurnPicker.toggle()
        } label: {
            HStack(spacing: 4.5) {
                HugeIcon(name: "list-checks", size: 11)
                    .foregroundStyle(
                        showsSessionTurnPicker || isFiltered ? AppTheme.accent : Color.secondary.opacity(0.75)
                    )
                Text(verbatim: label)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(
                        showsSessionTurnPicker || isHoveringSessionTurnPill || isFiltered
                            ? Color.primary
                            : Color.secondary
                    )
                    .lineLimit(1)
                if isNetCheckpoint {
                    Circle()
                        .fill(AppTheme.diffAddedAccent.opacity(0.85))
                        .frame(width: 5, height: 5)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(
                        showsSessionTurnPicker || isFiltered
                            ? AppTheme.accent.opacity(0.10)
                            : Color.primary.opacity(isHoveringSessionTurnPill ? 0.085 : 0.05)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(
                        showsSessionTurnPicker || isFiltered ? AppTheme.accent.opacity(0.32) : Color.clear,
                        lineWidth: 0.75
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHoveringSessionTurnPill = $0 }
        .help("Filter session diffs by turn or turn range")
        .popover(isPresented: $showsSessionTurnPicker, arrowEdge: .bottom) {
            ReviewSessionTurnPickerPopover(
                turns: turns,
                selection: $sessionTurnSelection,
                resolved: resolved,
                isNetCheckpointActive: isNetCheckpoint,
                onDismiss: { showsSessionTurnPicker = false }
            )
        }
    }

    private var branchBasePickerPill: some View {
        Button {
            showsBranchPicker.toggle()
        } label: {
            HStack(spacing: 4) {
                HugeIcon(name: "git-branch", size: 11)
                    .foregroundStyle(showsBranchPicker ? AppTheme.accent : Color.secondary.opacity(0.75))
                Text(verbatim: branchBaseRef.isEmpty ? L10n.string("Base") : "vs \(branchBaseRef)")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(showsBranchPicker || isHoveringBranchPill ? Color.primary : Color.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: 190, alignment: .leading)
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 7.5)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(
                        showsBranchPicker
                            ? AppTheme.accent.opacity(0.10)
                            : Color.primary.opacity(isHoveringBranchPill ? 0.085 : 0.05)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(
                        showsBranchPicker ? AppTheme.accent.opacity(0.32) : Color.clear,
                        lineWidth: 0.75
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHoveringBranchPill = $0 }
        .help("Compare current branch against base ref")
        .popover(isPresented: $showsBranchPicker, arrowEdge: .bottom) {
            ReviewBranchPickerPopover(
                availableRefs: availableBaseRefs,
                selectedRef: branchBaseRef,
                defaultBaseRef: defaultBaseRef,
                currentBranch: controller.git.branch,
                onSelect: { ref in
                    if !availableBaseRefs.contains(ref) {
                        availableBaseRefs.insert(ref, at: 0)
                    }
                    branchBaseRef = ref
                },
                onDismiss: { showsBranchPicker = false }
            )
        }
    }

    private var selectedCommitSummary: GitCommitSummary? {
        guard let selectedCommitSHA else { return recentCommits.first }
        return recentCommits.first { $0.sha == selectedCommitSHA } ?? recentCommits.first
    }

    private var commitPickerPill: some View {
        Button {
            showsCommitPicker.toggle()
        } label: {
            HStack(spacing: 5) {
                HugeIcon(name: "clock-01", size: 11)
                    .foregroundStyle(showsCommitPicker ? AppTheme.accent : Color.secondary.opacity(0.75))
                if let commit = selectedCommitSummary {
                    Text(verbatim: String(commit.shortSHA.prefix(8)))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(showsCommitPicker ? AppTheme.accent : Color.primary)
                        .fixedSize()
                    Text(verbatim: commit.subject)
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: 165, alignment: .leading)
                } else {
                    Text("Commits")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down")
                    .font(.system(size: 8.5, weight: .semibold))
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(
                        showsCommitPicker
                            ? AppTheme.accent.opacity(0.10)
                            : Color.primary.opacity(isHoveringCommitPill ? 0.085 : 0.05)
                    )
            )
            .overlay(
                Capsule()
                    .stroke(
                        showsCommitPicker ? AppTheme.accent.opacity(0.32) : Color.clear,
                        lineWidth: 0.75
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .onHover { isHoveringCommitPill = $0 }
        .help("Inspect a local commit")
        .popover(isPresented: $showsCommitPicker, arrowEdge: .bottom) {
            ReviewCommitPickerPopover(
                commits: recentCommits,
                selectedSHA: selectedCommitSummary?.sha,
                onSelect: { commit in
                    selectedCommitSHA = commit.sha
                },
                onDismiss: { showsCommitPicker = false }
            )
        }
    }

    private func loadWorkspaceScopeMetadataIfNeeded() async {
        guard hasAnyGitRepository else {
            branchFileChanges = []
            commitFileChanges = []
            return
        }
        let targetRepoRoot = controller.activeGitDirectory
        switch workspaceTab {
        case .git:
            return
        case .session:
            guard let range = resolvedSessionTurnScope.checkpointRefRange else {
                sessionCheckpointFileChanges = nil
                return
            }
            if sessionCheckpointFileChanges?.range == range {
                return
            }
            let changes = await controller.refRangeChanges(
                fromRef: range.fromRef,
                toRef: range.toRef,
                repositoryRoot: targetRepoRoot
            )
            guard !Task.isCancelled else { return }
            if let changes {
                sessionCheckpointFileChanges = (range: range, changes: changes)
            } else {
                sessionCheckpointFileChanges = nil
            }
        case .branch:
            isLoadingScopeMetadata = true
            defer { isLoadingScopeMetadata = false }
            let defaultBase = await controller.resolveDefaultBaseRef(in: targetRepoRoot)
            defaultBaseRef = defaultBase
            let localBranches = await controller.branches(in: targetRepoRoot)
            var candidates: [String] = []
            if !defaultBase.isEmpty { candidates.append(defaultBase) }
            for b in localBranches where !candidates.contains(b) {
                candidates.append(b)
            }
            if !branchBaseRef.isEmpty, !candidates.contains(branchBaseRef) {
                candidates.insert(branchBaseRef, at: 0)
            }
            availableBaseRefs = candidates
            let effectiveBase = branchBaseRef.isEmpty ? defaultBase : branchBaseRef
            if branchBaseRef != effectiveBase {
                branchBaseRef = effectiveBase
            }
            guard !effectiveBase.isEmpty else {
                branchFileChanges = []
                return
            }
            branchFileChanges = await controller.branchChanges(baseRef: effectiveBase, in: targetRepoRoot)
        case .commits:
            isLoadingScopeMetadata = true
            defer { isLoadingScopeMetadata = false }
            let commits = await controller.recentCommits(limit: 100, in: targetRepoRoot)
            recentCommits = commits
            let targetSHA: String?
            if let existing = selectedCommitSHA, commits.contains(where: { $0.sha == existing }) {
                targetSHA = existing
            } else {
                targetSHA = commits.first?.sha
                selectedCommitSHA = targetSHA
            }
            guard let targetSHA else {
                commitFileChanges = []
                return
            }
            commitFileChanges = await controller.commitChanges(sha: targetSHA, in: targetRepoRoot)
        }
    }

    private func resolvedGitChange(for path: String) -> GitFileChange {
        if controller.isExternalRemoteWorkspace {
            let trimmed = path.hasPrefix(controller.projectPath + "/")
                ? String(path.dropFirst(controller.projectPath.count + 1))
                : path
            if let existing = controller.git.changes.first(where: { $0.path == trimmed || $0.path == path }) {
                return existing
            }
            return GitFileChange(path: trimmed, repositoryRoot: controller.projectPath, status: .modified)
        }
        let canonical = CanonicalPath.of(
            path.isAbsolutePath ? path : (controller.projectPath as NSString).appendingPathComponent(path)
        )
        let workspaceCandidates = controller.gitWorkspace.allChanges + controller.git.changes
        if let match = workspaceCandidates.first(where: { candidate in
            let base = candidate.repositoryRoot ?? controller.projectPath
            let abs = candidate.path.isAbsolutePath
                ? candidate.path
                : (base as NSString).appendingPathComponent(candidate.path)
            return CanonicalPath.of(abs) == canonical
                || (candidate.repositoryRoot == nil && candidate.path == path)
        }) {
            return match
        }
        if let sessionMatch = controller.sessionChanges.first(where: { candidate in
            let base = candidate.repositoryRoot ?? controller.projectPath
            let abs = candidate.path.isAbsolutePath
                ? candidate.path
                : (base as NSString).appendingPathComponent(candidate.path)
            return candidate.path == path || CanonicalPath.of(abs) == canonical
        }) {
            return sessionMatch
        }
        let detectedRepo = controller.gitWorkspace.repository(
            containingPath: canonical,
            baseDirectory: controller.projectPath
        )?.rootPath
        let relative = detectedRepo.map { InspectorPathHelper.relativePath(of: canonical, from: $0) } ?? path
        return GitFileChange(path: relative, repositoryRoot: detectedRepo, status: .modified)
    }
}

// MARK: - O(1) Scroll-Aware Review Row Hover Coordinator

/// Per-row hover token box so moving the pointer across 300+ Review rows
/// invalidates ONLY the previously hovered row and the newly hovered row (O(1))
/// and suppresses all hover invalidations while actively scrolling.
@Observable
@MainActor
final class ReviewRowHoverBox {
    var isHovering = false
}

@MainActor
@Observable
final class ReviewRowHoverCoordinator {
    @ObservationIgnored private var isScrolling = false
    @ObservationIgnored private var activeID: String?
    @ObservationIgnored private var pendingID: String?
    @ObservationIgnored private var boxes: [String: ReviewRowHoverBox] = [:]

    func box(for id: String) -> ReviewRowHoverBox {
        if let existing = boxes[id] { return existing }
        let created = ReviewRowHoverBox()
        created.isHovering = (!isScrolling && activeID == id)
        boxes[id] = created
        return created
    }

    func setScrolling(_ scrolling: Bool) {
        guard isScrolling != scrolling else { return }
        isScrolling = scrolling
        if scrolling {
            if let old = activeID {
                boxes[old]?.isHovering = false
                activeID = nil
            }
        } else if let pending = pendingID {
            activeID = pending
            box(for: pending).isHovering = true
        }
    }

    func setHovering(_ id: String, hovering: Bool) {
        if hovering {
            pendingID = id
            guard !isScrolling else { return }
            guard activeID != id else { return }
            if let old = activeID {
                boxes[old]?.isHovering = false
            }
            activeID = id
            box(for: id).isHovering = true
        } else {
            if pendingID == id { pendingID = nil }
            if activeID == id {
                boxes[id]?.isHovering = false
                activeID = nil
            }
        }
    }

    func clear() {
        pendingID = nil
        if let old = activeID {
            boxes[old]?.isHovering = false
            activeID = nil
        }
    }

    func prune(keeping validIDs: Set<String>) {
        if let active = activeID, !validIDs.contains(active) {
            boxes[active]?.isHovering = false
            activeID = nil
        }
        if let pending = pendingID, !validIDs.contains(pending) {
            pendingID = nil
        }
        if boxes.count > validIDs.count {
            boxes = boxes.filter { validIDs.contains($0.key) }
        }
    }
}

// MARK: - Equatable File Accordion Header Row

private struct TurnAccordionFileHeaderRow: View, @MainActor Equatable {
    static let rowHeight: CGFloat = 32

    var path: String
    var fileName: String
    var directoryPrefix: String?
    var iconName: String
    var status: GitFileChange.Status
    var additions: Int
    var deletions: Int
    var isExpanded: Bool
    var isSelected: Bool
    var showsBottomDivider: Bool
    var matchCount: Int
    var showMatchBadge: Bool
    var hoverBox: ReviewRowHoverBox
    var onHoverChanged: (Bool) -> Void
    var onToggleExpand: () -> Void
    var onCopyPath: () -> Void
    var onOpenSingleDiff: () -> Void
    var onOpenFile: () -> Void

    static func == (lhs: TurnAccordionFileHeaderRow, rhs: TurnAccordionFileHeaderRow) -> Bool {
        lhs.path == rhs.path
            && lhs.fileName == rhs.fileName
            && lhs.directoryPrefix == rhs.directoryPrefix
            && lhs.iconName == rhs.iconName
            && lhs.status == rhs.status
            && lhs.additions == rhs.additions
            && lhs.deletions == rhs.deletions
            && lhs.isExpanded == rhs.isExpanded
            && lhs.isSelected == rhs.isSelected
            && lhs.showsBottomDivider == rhs.showsBottomDivider
            && lhs.matchCount == rhs.matchCount
            && lhs.showMatchBadge == rhs.showMatchBadge
            && lhs.hoverBox === rhs.hoverBox
    }

    var body: some View {
        let isHovering = hoverBox.isHovering

        HStack(spacing: 6) {
            Button(action: onToggleExpand) {
                HStack(spacing: 6) {
                    HugeIcon(name: "arrow-right-01", size: 10.5)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 13, height: 13)

                    FileTypeIcon(iconName: iconName, size: 15)
                        .frame(width: 16, alignment: .center)

                    HStack(spacing: 0) {
                        if let dirPrefix = directoryPrefix {
                            Text(verbatim: dirPrefix)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Text(verbatim: fileName)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }

                    if status == .added || status == .untracked {
                        Text("new")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppTheme.diffAddedAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(AppTheme.diffAddedAccent.opacity(0.12), in: Capsule())
                    } else if status == .deleted {
                        Text("deleted")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(AppTheme.diffRemovedAccent)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(AppTheme.diffRemovedAccent.opacity(0.12), in: Capsule())
                    }

                    if showMatchBadge && matchCount > 0 {
                        Text(verbatim: "\(matchCount)")
                            .font(.system(size: 10, weight: .semibold).monospacedDigit())
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1)
                            .background(Color.yellow.opacity(0.32), in: Capsule())
                    }

                    Spacer(minLength: 6)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            // Overlay hover actions so showing/hiding them never shrinks or re-truncates the path text.
            .overlay(alignment: .trailing) {
                if isHovering {
                    hoverActionButtons
                }
            }

            if additions > 0 || deletions > 0 {
                HStack(spacing: 5) {
                    Text(verbatim: "+\(additions)")
                        .foregroundStyle(AppTheme.diffAddedAccent)
                    Text(verbatim: "-\(deletions)")
                        .foregroundStyle(AppTheme.diffRemovedAccent)
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
            }
        }
        .padding(.horizontal, 11)
        .frame(
            maxWidth: .infinity,
            minHeight: Self.rowHeight,
            maxHeight: Self.rowHeight,
            alignment: .leading
        )
        .background(
            isHovering
                ? AppTheme.sidebarRowHighlight.opacity(0.6)
                : (isSelected ? AppTheme.sidebarRowHighlight.opacity(0.28) : AppTheme.background)
        )
        .overlay(alignment: .bottom) {
            if showsBottomDivider {
                AppTheme.cardStroke.opacity(0.65)
                    .frame(height: 0.5)
                    .allowsHitTesting(false)
            }
        }
        .onHover(perform: onHoverChanged)
        .help(path)
    }

    private var hoverActionButtons: some View {
        HStack(spacing: 2) {
            Button(action: onCopyPath) {
                HugeIcon(name: "copy-01", size: 12)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.light)
            .help("Copy relative path")

            if status != .deleted {
                Button(action: onOpenFile) {
                    HugeIcon(name: "note-01", size: 12)
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.light)
                .help("Open file in editor")
            }

            Button(action: onOpenSingleDiff) {
                HugeIcon(name: "arrow-up-right-01", size: 12)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.light)
            .help("Open full interactive diff tab")
        }
        .padding(.leading, 18)
        .padding(.vertical, 4)
        .background {
            ZStack {
                AppTheme.background
                AppTheme.sidebarRowHighlight.opacity(0.6)
            }
            .mask(
                LinearGradient(
                    stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.24),
                        .init(color: .black, location: 1)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
            .allowsHitTesting(false)
        }
    }
}

// MARK: - Standalone Inline Unified Diff Rows (Used by previews and tests)

struct InlineUnifiedDiffRows: View {
    private static let initialRowCap = 400
    private static let syncWordHighlightThreshold = 200

    var displayItems: [DiffDisplayItem]
    var language: SyntaxLanguage = .plain
    var wordHighlights: [Int: [DiffUTF16Range]] = [:]
    var searchQuery: String = ""
    var wrapsText: Bool
    var onExpandDown: ((DiffContextGap) -> Void)? = nil
    var onExpandUp: ((DiffContextGap) -> Void)? = nil
    var onExpandAll: ((DiffContextGap) -> Void)? = nil

    private var needsAsyncWordHighlights = false
    @State private var computedWordHighlights: [Int: [DiffUTF16Range]]?
    @State private var showsAllRows = false
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    init(
        lines: [GitDiffLine],
        wrapsText: Bool,
        language: SyntaxLanguage = .plain
    ) {
        self.displayItems = lines.map(DiffDisplayItem.line)
        self.language = language
        if lines.count <= Self.syncWordHighlightThreshold {
            self.wordHighlights = DiffWordHighlighter.highlights(for: lines)
            self.needsAsyncWordHighlights = false
        } else {
            self.wordHighlights = [:]
            self.needsAsyncWordHighlights = true
        }
        self.wrapsText = wrapsText
    }

    init(
        displayItems: [DiffDisplayItem],
        language: SyntaxLanguage = .plain,
        wordHighlights: [Int: [DiffUTF16Range]] = [:],
        searchQuery: String = "",
        wrapsText: Bool,
        onExpandDown: ((DiffContextGap) -> Void)? = nil,
        onExpandUp: ((DiffContextGap) -> Void)? = nil,
        onExpandAll: ((DiffContextGap) -> Void)? = nil
    ) {
        self.displayItems = displayItems
        self.language = language
        self.wordHighlights = wordHighlights
        self.searchQuery = searchQuery
        self.wrapsText = wrapsText
        self.onExpandDown = onExpandDown
        self.onExpandUp = onExpandUp
        self.onExpandAll = onExpandAll
        self.needsAsyncWordHighlights = false
    }

    private var effectiveWordHighlights: [Int: [DiffUTF16Range]] {
        computedWordHighlights ?? wordHighlights
    }

    private var searchMatchesByLine: [Int: [DiffSearchMatch]] {
        guard !searchQuery.isEmpty else { return [:] }
        let matches = DiffSearchMatcher.matches(query: searchQuery, in: displayItems)
        return Dictionary(grouping: matches, by: \.lineID)
    }

    private var visibleItems: ArraySlice<DiffDisplayItem> {
        if showsAllRows || displayItems.count <= Self.initialRowCap {
            return displayItems[...]
        }
        return displayItems.prefix(Self.initialRowCap)
    }

    var body: some View {
        let matchesByLine = searchMatchesByLine
        Group {
            if wrapsText {
                rowsStack(matchesByLine: matchesByLine)
                    .background(AppTheme.background)
            } else {
                ScrollView(.horizontal, showsIndicators: true) {
                    rowsStack(matchesByLine: matchesByLine)
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(AppTheme.background)
            }
        }
        .task(id: needsAsyncWordHighlights ? displayItems.count : -1) {
            guard needsAsyncWordHighlights else { return }
            let lines: [GitDiffLine] = displayItems.compactMap { item in
                guard case .line(let line) = item else { return nil }
                return line
            }
            let highlights = await Task.detached(priority: .userInitiated) {
                DiffWordHighlighter.highlights(for: lines)
            }.value
            guard !Task.isCancelled else { return }
            computedWordHighlights = highlights
        }
    }

    private func rowsStack(matchesByLine: [Int: [DiffSearchMatch]]) -> some View {
        let highlights = effectiveWordHighlights
        let slice = visibleItems
        let hiddenCount = displayItems.count - slice.count
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(slice) { item in
                switch item {
                case .line(let line):
                    if line.kind == .metadata {
                        DiffMetadataRowView(line: line, gutterWidth: DiffVisualMetrics.unifiedGutterWidth)
                    } else if line.kind == .hunk {
                        DiffHunkHeaderRowView(
                            rawLine: line,
                            hunk: nil,
                            source: .workingTree,
                            ignoreWhitespace: false,
                            isApplying: false,
                            gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                            contentWidth: nil,
                            onStageHunk: nil,
                            onUnstageHunk: nil,
                            onRevertHunk: nil
                        )
                    } else {
                        FlatUnifiedDiffLineRow(
                            line: line,
                            language: language,
                            wordRanges: highlights[line.id] ?? [],
                            searchMatches: matchesByLine[line.id] ?? [],
                            activeSearchMatch: nil,
                            wrapsText: wrapsText,
                            minWidth: 0,
                            appearanceRevision: appearanceRevision
                        )
                        .equatable()
                    }
                case .expandGap(let gap):
                    DiffExpandGapRowView(
                        gap: gap,
                        gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                        centerInRow: wrapsText,
                        step: 10,
                        onExpandDown: { onExpandDown?(gap) },
                        onExpandUp: { onExpandUp?(gap) },
                        onExpandAll: { onExpandAll?(gap) }
                    )
                }
            }

            if hiddenCount > 0 {
                Button {
                    showsAllRows = true
                } label: {
                    Text("Show all (\(displayItems.count) lines)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.plain)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}
