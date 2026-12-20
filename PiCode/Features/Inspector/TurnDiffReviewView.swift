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

import SwiftUI

struct TurnDiffReviewView: View {
    var paths: [String]
    var turnPrompt: String? = nil
    var controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    @State private var selectedSource: DiffSource = .workingTree
    @State private var didResolveInitialSource = false
    @State private var entries: [FileDiffEntry] = []
    @State private var expandedPaths: Set<String> = []
    @State private var didInitializeExpansion = false
    @State private var expandedRangesByPath: [String: DiffExpandedRanges] = [:]
    @State private var renderedModelsByPath: [String: RenderedFileDiffModel] = [:]
    @State private var flattenedUnifiedRows: [FlattenedRow] = []
    @State private var flattenedSplitRows: [FlattenedRow] = []
    @State private var cachedHunkTargets: [TurnHunkTarget] = []
    @State private var isLoading = true
    @State private var refreshGeneration = 0

    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var currentMatchIndex = 0
    @State private var cachedSearchMatches: [TurnSearchMatch] = []
    @State private var cachedMatchCountsByPath: [String: Int] = [:]
    @State private var cachedMatchesByPathAndLine: [String: [Int: [DiffSearchMatch]]] = [:]
    @State private var currentHunkIndex = 0
    @State private var scrollTarget: DiffScrollTarget?
    @State private var scrollTargetNonce = 0
    @State private var isHoveringMenu = false
    @State private var isHoveringScopeClear = false

    nonisolated struct FileDiffEntry: Identifiable, Equatable, Sendable {
        var id: String { path }
        var path: String
        var source: DiffSource
        var status: GitFileChange.Status
        var diffText: String
        var lines: [GitDiffLine]
        var hunks: [DiffHunk]
        var wordHighlights: [Int: [DiffUTF16Range]]
        var fileLines: [String]?
        var additions: Int
        var deletions: Int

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
                    splitRows: [],
                    hunksByID: [:],
                    attachedSessionHunks: [:],
                    hunkTargets: [],
                    splitRowIDByLineID: [:]
                )
            }
            let model = entry.displayModel(expanded: expanded)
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
                if let firstLine = model.items.compactMap({ item -> GitDiffLine? in
                    if case .line(let line) = item { return line }
                    return nil
                }).first {
                    targets.append(TurnHunkTarget(path: entry.path, lineID: firstLine.id))
                }
            } else {
                let sessionMetaLineByHunkID = Dictionary(
                    uniqueKeysWithValues: model.attachedSessionHunks.map { ($1.id, $0) }
                )
                let visibleNonMetadataLines = model.items.compactMap { item -> GitDiffLine? in
                    guard case .line(let line) = item, line.kind != .metadata else { return nil }
                    return line
                }
                for hunk in entry.hunks {
                    if let metaID = sessionMetaLineByHunkID[hunk.id] {
                        targets.append(TurnHunkTarget(path: entry.path, lineID: metaID))
                    } else if let line = visibleNonMetadataLines.first(where: { $0.id >= hunk.id }) {
                        targets.append(TurnHunkTarget(path: entry.path, lineID: line.id))
                    }
                }
            }

            return RenderedFileDiffModel(
                items: model.items,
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
        unified.reserveCapacity(entries.count * 8)
        split.reserveCapacity(entries.count * 8)

        for (index, entry) in entries.enumerated() {
            let path = entry.path
            unified.append(.fileHeader(entryIndex: index, path: path))
            split.append(.fileHeader(entryIndex: index, path: path))

            if expandedPaths.contains(path) {
                unified.append(.fileTopDivider(path: path))
                split.append(.fileTopDivider(path: path))

                if let model = modelsByPath[path], !model.items.isEmpty {
                    for item in model.items {
                        unified.append(.unifiedItem(entryIndex: index, path: path, item: item))
                    }
                    for row in model.splitRows {
                        split.append(.splitRow(entryIndex: index, path: path, row: row))
                    }
                } else {
                    unified.append(.emptyPlaceholder(entryIndex: index, path: path))
                    split.append(.emptyPlaceholder(entryIndex: index, path: path))
                }
            }

            unified.append(.fileBottomDivider(path: path))
            split.append(.fileBottomDivider(path: path))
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

    private func effectiveLayoutMode(for width: CGFloat) -> DiffLayoutMode {
        guard layoutMode == .split, width >= AppState.minSplitDiffRenderWidth else {
            return .unified
        }
        return .split
    }

    private var trimmedFindQuery: String {
        findQuery.trimmingCharacters(in: .newlines)
    }

    private var allExpanded: Bool {
        !entries.isEmpty && entries.allSatisfy { expandedPaths.contains($0.path) }
    }

    private var hasAnyDiffContent: Bool {
        entries.contains { !$0.lines.isEmpty }
    }

    private var loadKey: String {
        let sourcePart = didResolveInitialSource ? selectedSource.rawValue : "auto"
        return "\(ObjectIdentifier(controller))::\(paths.joined(separator: "|"))::\(sourcePart)::\(ignoreWhitespace)::\(refreshGeneration)"
    }

    private var pathsKey: String {
        "\(ObjectIdentifier(controller))::\(paths.joined(separator: "|"))"
    }

    private var activeGlobalMatch: TurnSearchMatch? {
        guard !cachedSearchMatches.isEmpty else { return nil }
        let safeIndex = min(max(currentMatchIndex, 0), cachedSearchMatches.count - 1)
        return cachedSearchMatches[safeIndex]
    }

    var body: some View {
        let _ = state.preferences.appearanceRevision
        GeometryReader { geometry in
            let availableWidth = max(0, geometry.size.width)
            let effectiveLayout = effectiveLayoutMode(for: availableWidth)
            let isSplitFallback = layoutMode == .split && availableWidth < AppState.minSplitDiffRenderWidth
            let currentActiveMatch = activeGlobalMatch
            let showFindBadge = isFindVisible && !trimmedFindQuery.isEmpty
            let scrollAxes: Axis.Set = (effectiveLayout == .split || wrapsText) ? .vertical : [.vertical, .horizontal]

            VStack(spacing: 0) {
                VStack(spacing: 7) {
                    reviewToolbar

                    controlsBar(
                        isSplitFallback: isSplitFallback,
                        effectiveLayout: effectiveLayout,
                        hunkTargets: cachedHunkTargets
                    )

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
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .piGlassSurface(
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    interactive: false,
                    fallbackFill: AppTheme.elevated,
                    fallbackStroke: AppTheme.cardStroke,
                    fallbackShadow: AppTheme.composerShadow
                )
                .padding(.horizontal, 10)
                .padding(.top, 8)
                .padding(.bottom, 6)
                .background(AppTheme.background)

                Rectangle()
                    .fill(AppTheme.cardStroke.opacity(0.45))
                    .frame(height: 0.5)

                if isLoading && entries.isEmpty {
                    ProgressView("Loading diffs…")
                        .controlSize(.small)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AppTheme.background)
                } else if entries.isEmpty || !hasAnyDiffContent {
                    EmptyStateView(
                        systemImage: "note-01",
                        title: "No text diff",
                        message: emptySourceMessage
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(AppTheme.background)
                } else {
                    let activeRows = effectiveLayout == .split ? flattenedSplitRows : flattenedUnifiedRows
                    ScrollViewReader { proxy in
                        ScrollView(scrollAxes) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(activeRows) { row in
                                    flattenedRowView(
                                        row: row,
                                        currentActiveMatch: currentActiveMatch,
                                        showFindBadge: showFindBadge,
                                        availableWidth: availableWidth
                                    )
                                }
                            }
                            .frame(minWidth: availableWidth, alignment: .leading)
                            .padding(.bottom, 24)
                            .textSelection(.enabled)
                        }
                        .background(AppTheme.background)
                        .onChange(of: scrollTarget) { _, target in
                            guard let target else { return }
                            withAnimation(.easeInOut(duration: 0.16)) {
                                proxy.scrollTo(target.id, anchor: DiffVisualMetrics.scrollAnchor)
                            }
                        }
                    }
                }
            }
            .animation(.easeOut(duration: 0.14), value: isFindVisible)
            .background(
                DiffFindShortcutMonitor(
                    isFindVisible: isFindVisible,
                    onTriggerFind: { toggleFind() },
                    onNextMatch: { stepSearchMatch(by: 1, layout: effectiveLayout) },
                    onPreviousMatch: { stepSearchMatch(by: -1, layout: effectiveLayout) }
                )
            )
            .onChange(of: findQuery) { _, _ in
                currentMatchIndex = 0
                rebuildSearchIndex()
                if let first = cachedSearchMatches.first {
                    scrollToLine(path: first.path, lineID: first.match.lineID, layout: effectiveLayout)
                }
            }
            .onChange(of: isFindVisible) { _, _ in
                rebuildSearchIndex()
            }
        }
        .onChange(of: pathsKey) { _, _ in
            didResolveInitialSource = false
            didInitializeExpansion = false
            expandedPaths.removeAll()
            expandedRangesByPath.removeAll()
            renderedModelsByPath.removeAll()
            flattenedUnifiedRows = []
            flattenedSplitRows = []
            cachedHunkTargets = []
            clearSearchIndex()
            currentHunkIndex = 0
            currentMatchIndex = 0
        }
        .task(id: loadKey) {
            await loadAllDiffs()
        }
    }

    // MARK: - Per-Row Lazy Builders (O(1) Lookup + Equatable Rows)

    @ViewBuilder
    private func flattenedRowView(
        row: FlattenedRow,
        currentActiveMatch: TurnSearchMatch?,
        showFindBadge: Bool,
        availableWidth: CGFloat
    ) -> some View {
        switch row {
        case .fileHeader(let entryIndex, let path):
            if entryIndex < entries.count {
                let entry = entries[entryIndex]
                TurnAccordionFileHeaderRow(
                    path: entry.path,
                    status: entry.status,
                    additions: entry.additions,
                    deletions: entry.deletions,
                    isExpanded: expandedPaths.contains(path),
                    matchCount: cachedMatchCountsByPath[path] ?? 0,
                    showMatchBadge: showFindBadge,
                    minWidth: availableWidth,
                    onToggleExpand: { toggleExpanded(path: path) },
                    onOpenSingleDiff: {
                        state.openInspectorTab(.diff(path: entry.path, source: entry.source), line: nil)
                    },
                    onOpenFile: { openEntryFile(path) }
                )
                .equatable()
            }

        case .fileTopDivider:
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.45))
                .frame(minWidth: availableWidth, maxWidth: .infinity, minHeight: 0.5, maxHeight: 0.5)

        case .unifiedItem(let entryIndex, let path, let item):
            if entryIndex < entries.count, let model = renderedModelsByPath[path] {
                let entry = entries[entryIndex]
                let fileMatchesByLine = cachedMatchesByPathAndLine[path] ?? [:]
                let activeFileMatch = (currentActiveMatch?.path == path) ? currentActiveMatch?.match : nil
                unifiedItemView(
                    item: item,
                    entry: entry,
                    model: model,
                    matchesByLine: fileMatchesByLine,
                    activeFileMatch: activeFileMatch,
                    availableWidth: availableWidth
                )
            }

        case .splitRow(let entryIndex, let path, let splitRow):
            if entryIndex < entries.count, let model = renderedModelsByPath[path] {
                let entry = entries[entryIndex]
                let fileMatchesByLine = cachedMatchesByPathAndLine[path] ?? [:]
                let activeFileMatch = (currentActiveMatch?.path == path) ? currentActiveMatch?.match : nil
                let columnWidth = max(0, (availableWidth - 1) / 2)
                splitRowView(
                    row: splitRow,
                    entry: entry,
                    model: model,
                    matchesByLine: fileMatchesByLine,
                    activeFileMatch: activeFileMatch,
                    availableWidth: availableWidth,
                    columnWidth: columnWidth
                )
            }

        case .emptyPlaceholder(_, let path):
            HStack(spacing: 8) {
                Text("No diff available for this file.")
                    .font(Typography.notice)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button("Open File") { openEntryFile(path) }
                    .buttonStyle(.light)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(Color.accentColor)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minWidth: availableWidth, alignment: .leading)
            .background(AppTheme.background)

        case .fileBottomDivider:
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.65))
                .frame(minWidth: availableWidth, maxWidth: .infinity, minHeight: 0.5, maxHeight: 0.5)
        }
    }

    @ViewBuilder
    private func unifiedItemView(
        item: DiffDisplayItem,
        entry: FileDiffEntry,
        model: RenderedFileDiffModel,
        matchesByLine: [Int: [DiffSearchMatch]],
        activeFileMatch: DiffSearchMatch?,
        availableWidth: CGFloat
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
            .frame(minWidth: availableWidth, alignment: .leading)

        case .line(let line) where line.kind == .metadata:
            DiffMetadataRowView(
                line: line,
                attachedHunk: model.attachedSessionHunks[line.id],
                gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                contentWidth: wrapsText ? availableWidth : nil
            )
            .frame(minWidth: availableWidth, alignment: .leading)

        case .line(let line) where line.kind == .hunk:
            DiffHunkHeaderRowView(
                rawLine: line,
                hunk: model.hunksByID[line.id],
                source: entry.source,
                ignoreWhitespace: false,
                isApplying: false,
                gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                contentWidth: wrapsText ? availableWidth : nil,
                onStageHunk: nil,
                onUnstageHunk: nil,
                onRevertHunk: nil
            )
            .frame(minWidth: availableWidth, alignment: .leading)

        case .line(let line):
            let lineMatches = matchesByLine[line.id] ?? []
            let lineActive = (activeFileMatch?.lineID == line.id) ? activeFileMatch : nil
            FlatUnifiedDiffLineRow(
                line: line,
                language: entry.language,
                wordRanges: entry.wordHighlights[line.id] ?? [],
                searchMatches: lineMatches,
                activeSearchMatch: lineActive,
                wrapsText: wrapsText,
                minWidth: availableWidth,
                appearanceRevision: state.preferences.appearanceRevision
            )
            .equatable()
        }
    }

    @ViewBuilder
    private func splitRowView(
        row: EnhancedSplitDiffRow,
        entry: FileDiffEntry,
        model: RenderedFileDiffModel,
        matchesByLine: [Int: [DiffSearchMatch]],
        activeFileMatch: DiffSearchMatch?,
        availableWidth: CGFloat,
        columnWidth: CGFloat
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
            .frame(width: availableWidth, alignment: .leading)

        case .metadata(let line):
            DiffMetadataRowView(
                line: line,
                attachedHunk: model.attachedSessionHunks[line.id],
                gutterWidth: 0,
                contentWidth: availableWidth
            )

        case .hunk(let line):
            DiffHunkHeaderRowView(
                rawLine: line,
                hunk: model.hunksByID[line.id],
                source: entry.source,
                ignoreWhitespace: false,
                isApplying: false,
                gutterWidth: 0,
                contentWidth: availableWidth,
                onStageHunk: nil,
                onUnstageHunk: nil,
                onRevertHunk: nil
            )

        case .pair(let oldLine, let newLine):
            let oldMatches = oldLine.flatMap { matchesByLine[$0.id] } ?? []
            let newMatches = newLine.flatMap { matchesByLine[$0.id] } ?? []
            let oldActive = (oldLine != nil && activeFileMatch?.lineID == oldLine?.id) ? activeFileMatch : nil
            let newActive = (newLine != nil && activeFileMatch?.lineID == newLine?.id) ? activeFileMatch : nil

            FlatSplitDiffPairRow(
                oldLine: oldLine,
                newLine: newLine,
                language: entry.language,
                oldWordRanges: oldLine.flatMap { entry.wordHighlights[$0.id] } ?? [],
                newWordRanges: newLine.flatMap { entry.wordHighlights[$0.id] } ?? [],
                oldMatches: oldMatches,
                newMatches: newMatches,
                oldActiveMatch: oldActive,
                newActiveMatch: newActive,
                availableWidth: availableWidth,
                columnWidth: columnWidth,
                wrapsText: wrapsText,
                appearanceRevision: state.preferences.appearanceRevision
            )
            .equatable()
        }
    }

    // MARK: - Header & Shared Controls Strip

    private var scopeSubtitle: String {
        if let prompt = turnPrompt?.trimmingCharacters(in: .whitespacesAndNewlines), !prompt.isEmpty {
            return prompt
        }
        return paths.count == 1
            ? L10n.string("1 file")
            : L10n.string("\(paths.count) files")
    }

    private var emptySourceMessage: LocalizedStringKey {
        switch selectedSource {
        case .staged:
            return "No staged text diff is available for this turn."
        case .sessionWrite:
            return "No patch output was recorded for this turn in the current session."
        case .workingTree:
            return "No working-tree changes remain for this turn. Try Session Write or Staged."
        }
    }

    private var reviewToolbar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 6) {
                Text("For Turn")
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
                    .fixedSize()

                Text(verbatim: scopeSubtitle)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)

                Button {
                    state.openReviewTab()
                } label: {
                    HugeIcon(name: "cancel-circle", size: 12)
                        .foregroundStyle(isHoveringScopeClear ? Color.primary : Color.secondary.opacity(0.8))
                        .frame(width: 18, height: 18)
                        .background(
                            Circle()
                                .fill(isHoveringScopeClear ? Color.primary.opacity(0.10) : Color.clear)
                        )
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .onHover { isHoveringScopeClear = $0 }
                .animation(.easeOut(duration: 0.12), value: isHoveringScopeClear)
                .help("Show all workspace changes")
                .accessibilityLabel("Show all workspace changes")
            }
            .padding(.leading, 3)
            .padding(.trailing, 3)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.048))
            )
            .overlay(
                Capsule()
                    .strokeBorder(AppTheme.cardStroke.opacity(0.5), lineWidth: 0.5)
            )

            Spacer(minLength: 4)

            HStack(spacing: 3) {
                Menu {
                    Button {
                        refreshGeneration += 1
                        Task { await controller.refreshGit(immediately: true) }
                    } label: {
                        Label("Refresh Diffs", huge: "refresh")
                    }

                    Toggle(isOn: $wrapsText) {
                        Label("Text Wrap", huge: "text-align-left")
                    }

                    if selectedSource != .sessionWrite {
                        Toggle(isOn: ignoreWhitespaceBinding) {
                            Label("Ignore Whitespace", huge: "shrink")
                        }
                    }

                    Divider()

                    Button {
                        toggleExpandAll()
                    } label: {
                        Label(
                            allExpanded ? LocalizedStringKey("Collapse all") : LocalizedStringKey("Expand all"),
                            huge: allExpanded ? "shrink" : "list-checks"
                        )
                    }

                    Button {
                        state.openReviewTab()
                    } label: {
                        Label("All Changes", huge: "edit-02")
                    }
                } label: {
                    HugeIcon(name: "more-horizontal", size: 14)
                        .foregroundStyle(isHoveringMenu ? Color.primary : Color.secondary)
                        .frame(width: 24, height: 24)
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
                .animation(.easeOut(duration: 0.12), value: isHoveringMenu)
                .help("Review options")

                DiffCircularIconButton(
                    iconName: "search-01",
                    iconSize: 13,
                    diameter: 24,
                    isActive: isFindVisible,
                    help: "Find in Diff (⌘F)"
                ) {
                    toggleFind()
                }

                DiffCircularIconButton(
                    iconName: allExpanded ? "shrink" : "list-checks",
                    iconSize: 13,
                    diameter: 24,
                    help: allExpanded ? "Collapse all" : "Expand all"
                ) {
                    toggleExpandAll()
                }
            }
        }
    }

    private func controlsBar(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        hunkTargets: [TurnHunkTarget]
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                DiffSourceSegmentedControl(selection: sourceBinding)
                Spacer(minLength: 6)
                rightControlsGroup(
                    isSplitFallback: isSplitFallback,
                    effectiveLayout: effectiveLayout,
                    hunkTargets: hunkTargets
                )
            }
            VStack(alignment: .leading, spacing: 6) {
                DiffSourceSegmentedControl(selection: sourceBinding)
                HStack(spacing: 6) {
                    rightControlsGroup(
                        isSplitFallback: isSplitFallback,
                        effectiveLayout: effectiveLayout,
                        hunkTargets: hunkTargets
                    )
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func rightControlsGroup(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        hunkTargets: [TurnHunkTarget]
    ) -> some View {
        DiffRightControlsCluster(
            showsIgnoreWhitespaceChip: selectedSource != .sessionWrite && ignoreWhitespace,
            onClearIgnoreWhitespace: {
                state.preferences.diffIgnoreWhitespace = false
                state.preferences.persist()
            },
            hunkCount: hunkTargets.count,
            currentHunkIndex: currentHunkIndex,
            onPreviousHunk: { stepHunk(by: -1, layout: effectiveLayout) },
            onNextHunk: { stepHunk(by: 1, layout: effectiveLayout) },
            layoutMode: layoutModeBinding,
            isSplitFallback: isSplitFallback
        )
    }

    // MARK: - Incremental Updates, Search Index & Navigation

    private func openEntryFile(_ path: String) {
        let abs = InspectorPathHelper.absolutePath(for: path, projectPath: controller.projectPath)
        state.openInInspector(path: abs, line: nil)
    }

    private func toggleExpanded(path: String) {
        withAnimation(.easeOut(duration: 0.14)) {
            if expandedPaths.contains(path) {
                expandedPaths.remove(path)
            } else {
                expandedPaths.insert(path)
            }
            rebuildFlattenedRows()
        }
    }

    private func expandGap(_ gap: DiffContextGap, in entry: FileDiffEntry, direction: GapExpandDirection) {
        var ranges = expandedRangesByPath[entry.path] ?? DiffExpandedRanges()
        switch direction {
        case .down:
            ranges.expandDown(gapID: gap.id, by: 10)
        case .up:
            ranges.expandUp(gapID: gap.id, by: 10)
        case .all:
            ranges.expandDown(gapID: gap.id, by: gap.hiddenCount)
        }
        expandedRangesByPath[entry.path] = ranges
        renderedModelsByPath[entry.path] = RenderedFileDiffModel.build(for: entry, expanded: ranges)
        rebuildFlattenedRows()
        rebuildCachedHunkTargets()
        if isFindVisible && !trimmedFindQuery.isEmpty {
            rebuildSearchIndex()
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
            if let model = renderedModelsByPath[entry.path] {
                targets.append(contentsOf: model.hunkTargets)
            }
        }
        cachedHunkTargets = targets
    }

    private func rebuildSearchIndex() {
        guard isFindVisible, !trimmedFindQuery.isEmpty else {
            clearSearchIndex()
            return
        }
        let query = trimmedFindQuery
        var flat: [TurnSearchMatch] = []
        var countsByPath: [String: Int] = [:]
        var byPathAndLine: [String: [Int: [DiffSearchMatch]]] = [:]

        for entry in entries {
            guard let items = renderedModelsByPath[entry.path]?.items, !items.isEmpty else { continue }
            let fileMatches = DiffSearchMatcher.matches(query: query, in: items)
            guard !fileMatches.isEmpty else { continue }
            countsByPath[entry.path] = fileMatches.count
            byPathAndLine[entry.path] = Dictionary(grouping: fileMatches, by: \.lineID)
            for match in fileMatches {
                flat.append(TurnSearchMatch(path: entry.path, match: match))
            }
        }

        cachedSearchMatches = flat
        cachedMatchCountsByPath = countsByPath
        cachedMatchesByPathAndLine = byPathAndLine
    }

    private func clearSearchIndex() {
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

    private func scrollToLine(path: String, lineID: Int, layout: DiffLayoutMode) {
        let wasCollapsed = !expandedPaths.contains(path)
        if wasCollapsed {
            expandedPaths.insert(path)
            rebuildFlattenedRows()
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
                triggerScroll(to: targetID)
            }
        } else {
            triggerScroll(to: targetID)
        }
    }

    private func triggerScroll(to target: String) {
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
            } else {
                expandedPaths = Set(entries.map(\.path))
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
        var diffText: String
        var fileLines: [String]?
    }

    private func fetchDiffsConcurrently(
        for source: DiffSource,
        changes: [(index: Int, path: String, change: GitFileChange)]
    ) async -> [Int: String] {
        let controller = self.controller
        let ignoreWS = source == .sessionWrite ? false : ignoreWhitespace
        return await withTaskGroup(of: (Int, String).self) { group in
            for item in changes {
                let idx = item.index
                let change = item.change
                group.addTask {
                    let rawText = await controller.diff(
                        for: change,
                        source: source,
                        ignoreWhitespace: ignoreWS
                    )
                    let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
                    let hasDiffHunk = trimmed.contains("@@") || trimmed.hasPrefix("diff ") || trimmed.hasPrefix("--- ")
                    let normalized: String = if trimmed.isEmpty {
                        ""
                    } else if source != .sessionWrite && !hasDiffHunk {
                        ""
                    } else {
                        rawText
                    }
                    return (idx, normalized)
                }
            }
            var result: [Int: String] = [:]
            result.reserveCapacity(changes.count)
            for await (idx, text) in group {
                result[idx] = text
            }
            return result
        }
    }

    private func loadAllDiffs() async {
        isLoading = true

        let indexedChanges: [(index: Int, path: String, change: GitFileChange)] = paths.enumerated().map {
            ($0.offset, $0.element, resolvedGitChange(for: $0.element))
        }

        let activeSource: DiffSource
        let diffsByIndex: [Int: String]

        if didResolveInitialSource {
            activeSource = selectedSource
            diffsByIndex = await fetchDiffsConcurrently(for: activeSource, changes: indexedChanges)
        } else {
            var chosenSource: DiffSource = .workingTree
            var chosenDiffs: [Int: String] = [:]
            for candidate in [DiffSource.workingTree, .staged, .sessionWrite] {
                guard !Task.isCancelled else { return }
                let fetched = await fetchDiffsConcurrently(for: candidate, changes: indexedChanges)
                if fetched.values.contains(where: { !$0.isEmpty }) {
                    chosenSource = candidate
                    chosenDiffs = fetched
                    break
                }
            }
            guard !Task.isCancelled else { return }
            activeSource = chosenSource
            diffsByIndex = chosenDiffs
            selectedSource = activeSource
            didResolveInitialSource = true
        }

        guard !Task.isCancelled else { return }

        // Fetch source file lines concurrently only for files that actually have diffs.
        let activeController = self.controller
        let fileLinesByIndex: [Int: [String]] = await withTaskGroup(of: (Int, [String]?).self) { group in
            for item in indexedChanges {
                guard let diff = diffsByIndex[item.index], !diff.isEmpty else { continue }
                let idx = item.index
                let path = item.path
                group.addTask {
                    var lines = await activeController.diffFileLines(for: path, source: activeSource)
                    if lines == nil && activeSource != .workingTree {
                        lines = await activeController.diffFileLines(for: path, source: .workingTree)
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

        let rawPayloads: [RawFetchedFile] = indexedChanges.map { item in
            RawFetchedFile(
                index: item.index,
                path: item.path,
                source: activeSource,
                status: item.change.status,
                diffText: diffsByIndex[item.index] ?? "",
                fileLines: fileLinesByIndex[item.index]
            )
        }
        let existingRanges = expandedRangesByPath

        // Parse diffs, Myers word-diffs, display items, and split rows off the main thread.
        let built = await Task.detached(priority: .userInitiated) {
            () -> (
                entries: [FileDiffEntry],
                rangesByPath: [String: DiffExpandedRanges],
                modelsByPath: [String: RenderedFileDiffModel],
                hunkTargets: [TurnHunkTarget]
            ) in
            var loadedEntries: [FileDiffEntry] = []
            loadedEntries.reserveCapacity(rawPayloads.count)
            var nextRanges = existingRanges
            var nextModels: [String: RenderedFileDiffModel] = [:]
            nextModels.reserveCapacity(rawPayloads.count)
            var allTargets: [TurnHunkTarget] = []

            for raw in rawPayloads {
                let parsed = raw.diffText.isEmpty ? [] : InspectorArtifactRendering.parseDiff(raw.diffText)
                let hunks = raw.diffText.isEmpty ? [] : DiffHunkExtractor.extractHunks(from: raw.diffText)
                let wordHighlights = parsed.isEmpty ? [:] : DiffWordHighlighter.highlights(for: parsed)
                let counts = raw.diffText.isEmpty ? nil : CodemodeNestedParser.diffLineCounts(raw.diffText)

                let entry = FileDiffEntry(
                    path: raw.path,
                    source: raw.source,
                    status: raw.status,
                    diffText: raw.diffText,
                    lines: parsed,
                    hunks: hunks,
                    wordHighlights: wordHighlights,
                    fileLines: raw.fileLines,
                    additions: counts?.additions ?? 0,
                    deletions: counts?.deletions ?? 0
                )
                loadedEntries.append(entry)

                let ranges = nextRanges[entry.path] ?? FileDiffEntry.initialExpandedRanges(
                    hunks: entry.hunks,
                    fileLines: entry.fileLines
                )
                nextRanges[entry.path] = ranges
                let model = RenderedFileDiffModel.build(for: entry, expanded: ranges)
                nextModels[entry.path] = model
                allTargets.append(contentsOf: model.hunkTargets)
            }
            return (loadedEntries, nextRanges, nextModels, allTargets)
        }.value

        guard !Task.isCancelled else { return }

        expandedRangesByPath = built.rangesByPath
        renderedModelsByPath = built.modelsByPath
        cachedHunkTargets = built.hunkTargets
        entries = built.entries

        if !didInitializeExpansion {
            didInitializeExpansion = true
            if built.entries.count == 1, let only = built.entries.first {
                expandedPaths = [only.path]
            } else if let firstWithDiff = built.entries.first(where: { !$0.lines.isEmpty }) ?? built.entries.first {
                expandedPaths = [firstWithDiff.path]
            }
        } else {
            let anyExpandedHasDiff = built.entries.contains { expandedPaths.contains($0.path) && !$0.lines.isEmpty }
            if !anyExpandedHasDiff, let firstWithDiff = built.entries.first(where: { !$0.lines.isEmpty }) {
                expandedPaths.insert(firstWithDiff.path)
            }
        }

        rebuildFlattenedRows()

        if isFindVisible && !trimmedFindQuery.isEmpty {
            rebuildSearchIndex()
        } else {
            clearSearchIndex()
        }
        isLoading = false
    }

    private func resolvedGitChange(for path: String) -> GitFileChange {
        let canonical = CanonicalPath.of(
            path.isAbsolutePath ? path : (controller.projectPath as NSString).appendingPathComponent(path)
        )
        if let match = controller.git.changes.first(where: { candidate in
            let abs = candidate.path.isAbsolutePath
                ? candidate.path
                : (controller.projectPath as NSString).appendingPathComponent(candidate.path)
            return candidate.path == path || CanonicalPath.of(abs) == canonical
        }) {
            return match
        }
        if let sessionMatch = controller.sessionChanges.first(where: { candidate in
            let abs = candidate.path.isAbsolutePath
                ? candidate.path
                : (controller.projectPath as NSString).appendingPathComponent(candidate.path)
            return candidate.path == path || CanonicalPath.of(abs) == canonical
        }) {
            return sessionMatch
        }
        return GitFileChange(path: path, status: .modified)
    }
}

// MARK: - Equatable File Accordion Header Row

private struct TurnAccordionFileHeaderRow: View, @MainActor Equatable {
    var path: String
    var status: GitFileChange.Status
    var additions: Int
    var deletions: Int
    var isExpanded: Bool
    var matchCount: Int
    var showMatchBadge: Bool
    var minWidth: CGFloat
    var onToggleExpand: () -> Void
    var onOpenSingleDiff: () -> Void
    var onOpenFile: () -> Void

    @State private var isHoveringHeader = false

    static func == (lhs: TurnAccordionFileHeaderRow, rhs: TurnAccordionFileHeaderRow) -> Bool {
        lhs.path == rhs.path
            && lhs.status == rhs.status
            && lhs.additions == rhs.additions
            && lhs.deletions == rhs.deletions
            && lhs.isExpanded == rhs.isExpanded
            && lhs.matchCount == rhs.matchCount
            && lhs.showMatchBadge == rhs.showMatchBadge
            && abs(lhs.minWidth - rhs.minWidth) < 0.5
    }

    private var fileName: String {
        (path as NSString).lastPathComponent
    }

    private var directoryPath: String? {
        let dir = (path as NSString).deletingLastPathComponent
        return (dir.isEmpty || dir == ".") ? nil : dir
    }

    var body: some View {
        HStack(spacing: 7) {
            Button(action: onToggleExpand) {
                HStack(spacing: 7) {
                    FileTypeIcon(path: path, size: 15)
                        .frame(width: 16, alignment: .center)

                    Text(verbatim: fileName)
                        .font(.system(size: 12.5, weight: .medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if let dir = directoryPath {
                        Text(verbatim: dir)
                            .font(.system(size: 11.5))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.head)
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
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isHoveringHeader {
                HStack(spacing: 2) {
                    Button(action: onOpenFile) {
                        HugeIcon(name: "note-01", size: 12)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.light)
                    .help("Open file in editor")

                    Button(action: onOpenSingleDiff) {
                        HugeIcon(name: "arrow-up-right-01", size: 12)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.light)
                    .help("Open full interactive diff tab")
                }
                .transition(.opacity)
            }

            Button(action: onToggleExpand) {
                HStack(spacing: 8) {
                    if additions > 0 || deletions > 0 {
                        HStack(spacing: 5) {
                            Text(verbatim: "+\(additions)")
                                .foregroundStyle(AppTheme.diffAddedAccent)
                            Text(verbatim: "-\(deletions)")
                                .foregroundStyle(AppTheme.diffRemovedAccent)
                        }
                        .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    }

                    HugeIcon(name: "arrow-right-01", size: 11)
                        .foregroundStyle(.secondary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .frame(width: 14, height: 14)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(minWidth: minWidth, alignment: .leading)
        .background(isHoveringHeader ? AppTheme.sidebarRowHighlight.opacity(0.6) : AppTheme.background)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.1)) {
                isHoveringHeader = hovering
            }
        }
        .help(path)
    }
}

// MARK: - Standalone Inline Unified Diff Rows (Used by previews and tests)

struct InlineUnifiedDiffRows: View {
    var displayItems: [DiffDisplayItem]
    var language: SyntaxLanguage = .plain
    var wordHighlights: [Int: [DiffUTF16Range]] = [:]
    var searchQuery: String = ""
    var wrapsText: Bool
    var onExpandDown: ((DiffContextGap) -> Void)? = nil
    var onExpandUp: ((DiffContextGap) -> Void)? = nil
    var onExpandAll: ((DiffContextGap) -> Void)? = nil

    init(
        lines: [GitDiffLine],
        wrapsText: Bool,
        language: SyntaxLanguage = .plain
    ) {
        self.displayItems = lines.map(DiffDisplayItem.line)
        self.language = language
        self.wordHighlights = DiffWordHighlighter.highlights(for: lines)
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
    }

    private var searchMatchesByLine: [Int: [DiffSearchMatch]] {
        guard !searchQuery.isEmpty else { return [:] }
        let matches = DiffSearchMatcher.matches(query: searchQuery, in: displayItems)
        return Dictionary(grouping: matches, by: \.lineID)
    }

    var body: some View {
        let matchesByLine = searchMatchesByLine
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

    private func rowsStack(matchesByLine: [Int: [DiffSearchMatch]]) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(displayItems) { item in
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
                            wordRanges: wordHighlights[line.id] ?? [],
                            searchMatches: matchesByLine[line.id] ?? [],
                            activeSearchMatch: nil,
                            wrapsText: wrapsText,
                            minWidth: 0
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
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .textSelection(.enabled)
    }
}
