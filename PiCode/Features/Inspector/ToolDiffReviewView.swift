//
//  ToolDiffReviewView.swift
//  PiCode
//
//  Independent, single-tool diff review panel opened when clicking a file edit
//  or file creation step inside the reasoning/tool chain (either a standalone
//  `edit`/`write` call or a nested `codemode` edit/write call).
//
//  Strictly displays ONLY the diff produced by that specific tool invocation,
//  rendered with the same unified flat visual language, syntax highlighting,
//  Myers word-diff fills, Unified/Split icon toggle, hunk navigation, inline
//  ⌘F search, and lazy/off-main-thread performance as `DiffReviewView` and
//  `TurnDiffReviewView`.
//

import AppKit
import SwiftUI

struct ToolDiffReviewView: View {
    var itemId: String
    var nestedCallId: String?
    var controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    private struct ParseTaskKey: Equatable {
        var itemId: String
        var nestedCallId: String?
        var diffText: String?
    }

    @State private var parsedTaskKey: ParseTaskKey?
    @State private var isParsing = false
    @State private var displayItems: [DiffDisplayItem] = []
    @State private var splitRows: [EnhancedSplitDiffRow] = []
    @State private var hunks: [DiffHunk] = []
    @State private var hunksByID: [Int: DiffHunk] = [:]
    @State private var wordHighlights: [Int: [DiffUTF16Range]] = [:]
    @State private var totalAdditions = 0
    @State private var totalDeletions = 0

    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var currentMatchIndex = 0
    @State private var cachedSearchMatches: [DiffSearchMatch] = []
    @State private var cachedSearchMatchesByLine: [Int: [DiffSearchMatch]] = [:]
    @State private var currentHunkIndex = 0
    @State private var scrollTarget: DiffScrollTarget?
    @State private var scrollTargetNonce = 0

    // MARK: - Derived Data

    private var scopedDiff: ToolScopedDiff? {
        state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)
    }

    private var rawFilePath: String? {
        scopedDiff?.filePath
    }

    private var absolutePath: String? {
        guard let rawFilePath else { return nil }
        return InspectorPathHelper.absolutePath(for: rawFilePath, projectPath: controller.projectPath)
    }

    private var normalizedPath: String? {
        guard let rawFilePath else { return nil }
        if rawFilePath.isAbsolutePath {
            let relative = InspectorPathHelper.relativePath(of: rawFilePath, from: controller.projectPath)
            return relative.hasPrefix("~") ? rawFilePath : relative
        }
        return rawFilePath
    }

    private var fileName: String {
        if let normalizedPath {
            return (normalizedPath as NSString).lastPathComponent
        }
        if let scopedDiff {
            return scopedDiff.actionKind.badgeLabel
        }
        return L10n.string("Tool Diff")
    }

    private var directoryPath: String? {
        guard let normalizedPath else { return nil }
        let dir = (normalizedPath as NSString).deletingLastPathComponent
        return (dir.isEmpty || dir == ".") ? nil : dir
    }

    private var syntaxLanguage: SyntaxLanguage {
        guard let normalizedPath else { return .plain }
        return SyntaxLanguage(path: normalizedPath)
    }

    private var layoutMode: DiffLayoutMode {
        DiffLayoutMode(rawValue: state.preferences.diffLayoutMode) ?? .unified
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

    private var activeSearchMatch: DiffSearchMatch? {
        guard !cachedSearchMatches.isEmpty else { return nil }
        let safeIndex = min(max(currentMatchIndex, 0), cachedSearchMatches.count - 1)
        return cachedSearchMatches[safeIndex]
    }

    private var parseTaskKey: ParseTaskKey {
        ParseTaskKey(itemId: itemId, nestedCallId: nestedCallId, diffText: scopedDiff?.diffText)
    }

    // MARK: - Body

    var body: some View {
        let _ = state.preferences.appearanceRevision
        if let scoped = scopedDiff {
            GeometryReader { geometry in
                let availableWidth = geometry.size.width
                let effectiveLayout = effectiveLayoutMode(for: availableWidth)
                let isSplitFallback = layoutMode == .split && availableWidth < AppState.minSplitDiffRenderWidth
                let matches = cachedSearchMatches
                let activeMatch = activeSearchMatch

                VStack(spacing: 0) {
                    topFlatChrome(
                        scoped: scoped,
                        isSplitFallback: isSplitFallback,
                        effectiveLayout: effectiveLayout,
                        matches: matches
                    )

                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.65))
                        .frame(height: 1)

                    contentArea(
                        scoped: scoped,
                        availableWidth: availableWidth,
                        effectiveLayout: effectiveLayout,
                        activeMatch: activeMatch
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .animation(.easeOut(duration: 0.14), value: isFindVisible)
                .onChange(of: findQuery) { _, _ in
                    currentMatchIndex = 0
                    rebuildSearchIndex()
                    if let first = cachedSearchMatches.first {
                        scrollToLine(first.lineID, layout: effectiveLayout)
                    }
                }
                .onChange(of: isFindVisible) { _, _ in
                    rebuildSearchIndex()
                }
                .background(
                    DiffFindShortcutMonitor(
                        isFindVisible: isFindVisible,
                        onTriggerFind: { toggleFind() },
                        onNextMatch: { stepSearchMatch(by: 1, layout: effectiveLayout) },
                        onPreviousMatch: { stepSearchMatch(by: -1, layout: effectiveLayout) }
                    )
                )
            }
            .background(AppTheme.background)
            .task(id: parseTaskKey) {
                await parseDiffIfNeeded(for: parseTaskKey)
            }
        } else {
            EmptyStateView(
                systemImage: "folder-open",
                title: "Not available",
                message: "This call is no longer part of the conversation."
            )
            .background(AppTheme.background)
        }
    }

    // MARK: - Unified Flat Top Chrome

    private func topFlatChrome(
        scoped: ToolScopedDiff,
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        matches: [DiffSearchMatch]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            headerRow(scoped: scoped)

            controlsBar(
                scoped: scoped,
                isSplitFallback: isSplitFallback,
                effectiveLayout: effectiveLayout
            )

            if isFindVisible {
                DiffFindBarView(
                    query: $findQuery,
                    matchCount: matches.count,
                    currentMatchIndex: min(currentMatchIndex, max(0, matches.count - 1)),
                    onPrevious: { stepSearchMatch(by: -1, layout: effectiveLayout) },
                    onNext: { stepSearchMatch(by: 1, layout: effectiveLayout) },
                    onClose: closeFind
                )
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if scoped.isFailure, let error = scoped.errorMessage, !error.isEmpty {
                BannerView(
                    level: .warning,
                    title: "Tool failed",
                    verbatimMessage: error
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
        }
        .background(AppTheme.background)
    }

    private func headerRow(scoped: ToolScopedDiff) -> some View {
        HStack(spacing: 7) {
            if let absolutePath {
                FileTypeIcon(path: absolutePath, size: 15)
                    .frame(width: 16, alignment: .center)
            } else {
                HugeIcon(name: scoped.actionKind.systemImage, size: 14)
                    .foregroundStyle(.secondary)
                    .frame(width: 16, alignment: .center)
            }

            Text(verbatim: fileName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .help(normalizedPath ?? fileName)

            if let dir = directoryPath {
                Text(verbatim: dir)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(normalizedPath ?? dir)
            }

            if totalAdditions > 0 || totalDeletions > 0 {
                HStack(spacing: 5) {
                    if totalAdditions > 0 {
                        Text(verbatim: "+\(totalAdditions)")
                            .foregroundStyle(AppTheme.diffAddedAccent)
                    }
                    if totalDeletions > 0 {
                        Text(verbatim: "-\(totalDeletions)")
                            .foregroundStyle(AppTheme.diffRemovedAccent)
                    }
                }
                .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                .fixedSize()
            }

            Spacer(minLength: 4)

            HStack(spacing: 2) {
                DiffCircularIconButton(
                    iconName: "search-01",
                    isActive: isFindVisible,
                    help: "Find in Diff (⌘F)",
                    action: { toggleFind() }
                )

                if let normalizedPath {
                    DiffCircularIconButton(
                        iconName: "arrow-up-right-01",
                        help: "Open full file diff",
                        action: {
                            state.openInChanges(path: normalizedPath)
                        }
                    )
                }

                if let absolutePath {
                    DiffCircularIconButton(
                        iconName: "note-01",
                        help: "Edit file",
                        action: { state.openInspectorTab(.file(path: absolutePath), line: nil) }
                    )
                }

                if let normalizedPath {
                    DiffHeaderCopyButton(
                        text: normalizedPath,
                        help: "Copy Relative Path"
                    )
                }

                if let absolutePath {
                    DiffCircularIconButton(
                        iconName: "folder-02",
                        help: "Reveal in Finder",
                        action: { WorkspaceLauncher.reveal(absolutePath) }
                    )
                }

                DiffHeaderSettingsMenu(wrapsText: $wrapsText)
            }
        }
        .padding(.horizontal, 12)
        .padding(.top, 7)
        .padding(.bottom, 5)
    }

    private func controlsBar(
        scoped: ToolScopedDiff,
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                toolScopeSummary(scoped)
                Spacer(minLength: 6)
                rightControlsGroup(isSplitFallback: isSplitFallback, effectiveLayout: effectiveLayout)
            }
            VStack(alignment: .leading, spacing: 6) {
                toolScopeSummary(scoped)
                HStack(spacing: 6) {
                    rightControlsGroup(isSplitFallback: isSplitFallback, effectiveLayout: effectiveLayout)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.bottom, 7)
    }

    private func toolScopeSummary(_ scoped: ToolScopedDiff) -> some View {
        let accent: Color = scoped.actionKind == .created ? AppTheme.diffAddedAccent : Color.accentColor
        return HStack(spacing: 6) {
            HStack(spacing: 4) {
                Circle()
                    .fill(accent)
                    .frame(width: 6, height: 6)
                Text(verbatim: scoped.actionKind.badgeLabel)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.primary)
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(accent.opacity(0.11), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(accent.opacity(0.22), lineWidth: 0.5)
            )
            .fixedSize()

            Text(verbatim: scoped.toolOriginLabel)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize()

            if let ms = scoped.durationMs, ms >= 10 {
                Text(verbatim: "· \(Format.duration(ms / 1000.0))")
                    .font(.system(size: 11).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            if scoped.isRunning {
                ProgressView()
                    .controlSize(.mini)
            } else if scoped.isFailure {
                StatusPill(text: "Failed", systemImage: "cancel-circle", tint: .red)
            } else if scoped.isCancelled {
                StatusPill(text: "Cancelled", systemImage: "slash", tint: .orange)
            }
        }
        .help("Showing only the diff from this tool call")
    }

    private func rightControlsGroup(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        DiffRightControlsCluster(
            hunkCount: hunks.count,
            currentHunkIndex: currentHunkIndex,
            onPreviousHunk: { stepHunk(by: -1, layout: effectiveLayout) },
            onNextHunk: { stepHunk(by: 1, layout: effectiveLayout) },
            layoutMode: layoutModeBinding,
            isSplitFallback: isSplitFallback
        )
    }

    // MARK: - Content

    @ViewBuilder
    private func contentArea(
        scoped: ToolScopedDiff,
        availableWidth: CGFloat,
        effectiveLayout: DiffLayoutMode,
        activeMatch: DiffSearchMatch?
    ) -> some View {
        if isParsing && displayItems.isEmpty {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if displayItems.isEmpty {
            if scoped.isRunning {
                HStack(spacing: 7) {
                    ProgressView().controlSize(.small)
                    Text("Running…")
                        .font(Typography.notice)
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(
                    systemImage: scoped.actionKind.systemImage,
                    title: "No text diff",
                    message: "This tool call did not produce a text diff."
                )
            }
        } else {
            ScrollViewReader { proxy in
                Group {
                    switch effectiveLayout {
                    case .unified:
                        unifiedDiffView(
                            availableWidth: availableWidth,
                            activeMatch: activeMatch
                        )
                    case .split:
                        splitDiffView(
                            availableWidth: availableWidth,
                            activeMatch: activeMatch
                        )
                    }
                }
                .onChange(of: scrollTarget) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.16)) {
                        proxy.scrollTo(target.id, anchor: DiffVisualMetrics.scrollAnchor)
                    }
                }
            }
        }
    }

    private func unifiedDiffView(
        availableWidth: CGFloat,
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let language = syntaxLanguage

        return ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(displayItems) { item in
                    switch item {
                    case .expandGap:
                        EmptyView()

                    case .line(let line) where line.kind == .metadata:
                        DiffMetadataRowView(
                            line: line,
                            attachedHunk: nil,
                            gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                            contentWidth: wrapsText ? viewportWidth : nil
                        )
                        .frame(minWidth: viewportWidth, alignment: .leading)
                        .id(item.id)

                    case .line(let line) where line.kind == .hunk:
                        DiffHunkHeaderRowView(
                            rawLine: line,
                            hunk: hunksByID[line.id],
                            source: .sessionWrite,
                            ignoreWhitespace: false,
                            isApplying: false,
                            gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                            contentWidth: wrapsText ? viewportWidth : nil,
                            onStageHunk: nil,
                            onUnstageHunk: nil,
                            onRevertHunk: nil
                        )
                        .frame(minWidth: viewportWidth, alignment: .leading)
                        .id(item.id)

                    case .line(let line):
                        let lineMatches = cachedSearchMatchesByLine[line.id] ?? []
                        let lineActive = (activeMatch?.lineID == line.id) ? activeMatch : nil
                        FlatUnifiedDiffLineRow(
                            line: line,
                            language: language,
                            wordRanges: wordHighlights[line.id] ?? [],
                            searchMatches: lineMatches,
                            activeSearchMatch: lineActive,
                            wrapsText: wrapsText,
                            minWidth: viewportWidth,
                            appearanceRevision: state.preferences.appearanceRevision
                        )
                        .equatable()
                        .id(item.id)
                    }
                }
            }
            .padding(.bottom, 16)
            .frame(minWidth: viewportWidth, alignment: .leading)
            .textSelection(.enabled)
        }
        .background(AppTheme.background)
    }

    private func splitDiffView(
        availableWidth: CGFloat,
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let columnWidth = max(0, (viewportWidth - 1) / 2)
        let language = syntaxLanguage

        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(splitRows) { row in
                    switch row.kind {
                    case .expandGap:
                        EmptyView()

                    case .metadata(let line):
                        DiffMetadataRowView(
                            line: line,
                            attachedHunk: nil,
                            gutterWidth: 0,
                            contentWidth: viewportWidth
                        )
                        .id(row.id)

                    case .hunk(let line):
                        DiffHunkHeaderRowView(
                            rawLine: line,
                            hunk: hunksByID[line.id],
                            source: .sessionWrite,
                            ignoreWhitespace: false,
                            isApplying: false,
                            gutterWidth: 0,
                            contentWidth: viewportWidth,
                            onStageHunk: nil,
                            onUnstageHunk: nil,
                            onRevertHunk: nil
                        )
                        .frame(width: viewportWidth, alignment: .leading)
                        .id(row.id)

                    case .pair(let oldLine, let newLine):
                        let oldMatches = oldLine.flatMap { cachedSearchMatchesByLine[$0.id] } ?? []
                        let newMatches = newLine.flatMap { cachedSearchMatchesByLine[$0.id] } ?? []
                        let oldActive = (oldLine != nil && activeMatch?.lineID == oldLine?.id) ? activeMatch : nil
                        let newActive = (newLine != nil && activeMatch?.lineID == newLine?.id) ? activeMatch : nil
                        FlatSplitDiffPairRow(
                            oldLine: oldLine,
                            newLine: newLine,
                            language: language,
                            oldWordRanges: oldLine.flatMap { wordHighlights[$0.id] } ?? [],
                            newWordRanges: newLine.flatMap { wordHighlights[$0.id] } ?? [],
                            oldMatches: oldMatches,
                            newMatches: newMatches,
                            oldActiveMatch: oldActive,
                            newActiveMatch: newActive,
                            availableWidth: viewportWidth,
                            columnWidth: columnWidth,
                            wrapsText: wrapsText,
                            appearanceRevision: state.preferences.appearanceRevision
                        )
                        .equatable()
                        .id(row.id)
                    }
                }
            }
            .padding(.bottom, 16)
            .frame(width: viewportWidth, alignment: .leading)
            .textSelection(.enabled)
        }
        .background(AppTheme.background)
    }

    // MARK: - Background Parsing & Search

    private struct ParsedToolDiffPayload: Sendable {
        let displayItems: [DiffDisplayItem]
        let splitRows: [EnhancedSplitDiffRow]
        let hunks: [DiffHunk]
        let hunksByID: [Int: DiffHunk]
        let wordHighlights: [Int: [DiffUTF16Range]]
        let totalAdditions: Int
        let totalDeletions: Int
    }

    private func parseDiffIfNeeded(for key: ParseTaskKey) async {
        guard parsedTaskKey != key else { return }

        guard let rawDiff = key.diffText, !rawDiff.isEmpty else {
            parsedTaskKey = key
            isParsing = false
            displayItems = []
            splitRows = []
            hunks = []
            hunksByID = [:]
            wordHighlights = [:]
            totalAdditions = 0
            totalDeletions = 0
            cachedSearchMatches = []
            cachedSearchMatchesByLine = [:]
            currentHunkIndex = 0
            return
        }

        isParsing = true
        let payload = await Task.detached(priority: .userInitiated) { () -> ParsedToolDiffPayload in
            let parsedLines = InspectorArtifactRendering.parseDiff(rawDiff)
            let hunks = DiffHunkExtractor.extractHunks(from: rawDiff)
            let hunksByID = Dictionary(uniqueKeysWithValues: hunks.map { ($0.id, $0) })
            let wordHighlights = DiffWordHighlighter.highlights(for: parsedLines)
            let displayItems = DiffContextExpander.buildDisplayItems(
                lines: parsedLines,
                hunks: hunks,
                fileLines: nil,
                expanded: DiffExpandedRanges(),
                showRawHeaders: false
            )
            let splitRows = EnhancedSplitDiffRow.build(from: displayItems)

            var additions = 0
            var deletions = 0
            for line in parsedLines {
                switch line.kind {
                case .addition: additions += 1
                case .deletion: deletions += 1
                default: break
                }
            }

            return ParsedToolDiffPayload(
                displayItems: displayItems,
                splitRows: splitRows,
                hunks: hunks,
                hunksByID: hunksByID,
                wordHighlights: wordHighlights,
                totalAdditions: additions,
                totalDeletions: deletions
            )
        }.value

        guard !Task.isCancelled else { return }
        parsedTaskKey = key
        displayItems = payload.displayItems
        splitRows = payload.splitRows
        hunks = payload.hunks
        hunksByID = payload.hunksByID
        wordHighlights = payload.wordHighlights
        totalAdditions = payload.totalAdditions
        totalDeletions = payload.totalDeletions
        currentHunkIndex = min(currentHunkIndex, max(0, payload.hunks.count - 1))
        rebuildSearchIndex()
        isParsing = false
    }

    private func rebuildSearchIndex() {
        guard isFindVisible, !findQuery.isEmpty else {
            cachedSearchMatches = []
            cachedSearchMatchesByLine = [:]
            return
        }
        let matches = DiffSearchMatcher.matches(query: findQuery, in: displayItems)
        cachedSearchMatches = matches
        cachedSearchMatchesByLine = Dictionary(grouping: matches, by: \.lineID)
        if currentMatchIndex >= matches.count {
            currentMatchIndex = 0
        }
    }

    private func effectiveLayoutMode(for width: CGFloat) -> DiffLayoutMode {
        if layoutMode == .split && width < AppState.minSplitDiffRenderWidth {
            return .unified
        }
        return layoutMode
    }

    private func toggleFind() {
        if isFindVisible {
            closeFind()
        } else {
            isFindVisible = true
        }
    }

    private func closeFind() {
        isFindVisible = false
        findQuery = ""
        currentMatchIndex = 0
        cachedSearchMatches = []
        cachedSearchMatchesByLine = [:]
    }

    private func stepSearchMatch(by delta: Int, layout: DiffLayoutMode) {
        let matches = cachedSearchMatches
        guard !matches.isEmpty else { return }
        let count = matches.count
        currentMatchIndex = ((currentMatchIndex + delta) % count + count) % count
        scrollToLine(matches[currentMatchIndex].lineID, layout: layout)
    }

    private func stepHunk(by delta: Int, layout: DiffLayoutMode) {
        guard !hunks.isEmpty else { return }
        let count = hunks.count
        currentHunkIndex = ((currentHunkIndex + delta) % count + count) % count
        let hunk = hunks[currentHunkIndex]
        switch layout {
        case .unified:
            triggerScroll(to: "line-\(hunk.id)")
        case .split:
            triggerScroll(to: "hunk-\(hunk.id)")
        }
    }

    private func scrollToLine(_ lineID: Int, layout: DiffLayoutMode) {
        switch layout {
        case .unified:
            triggerScroll(to: "line-\(lineID)")
        case .split:
            if let row = splitRows.first(where: { row in
                switch row.kind {
                case .pair(let old, let new):
                    return old?.id == lineID || new?.id == lineID
                case .hunk(let line), .metadata(let line):
                    return line.id == lineID
                case .expandGap:
                    return false
                }
            }) {
                triggerScroll(to: row.id)
            }
        }
    }

    private func triggerScroll(to id: String) {
        scrollTargetNonce &+= 1
        scrollTarget = DiffScrollTarget(id: id, token: scrollTargetNonce)
    }
}
