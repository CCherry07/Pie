//
//  DiffReviewView.swift
//  PiCode
//
//  Native Unified / Split diff viewer with:
//  - Syntax highlighting + Myers intra-line word diff fills
//  - Source switching (Working Tree / Staged / Session Write) & Ignore Whitespace
//  - Elevated Hunk headers with function context and single-hunk Stage / Unstage / Revert
//  - Expandable unchanged context lines between and around hunks
//  - Inline Find (⌘F) & Prev/Next hunk navigation
//  - Inline line-level review comments, stale-comment notice, and composer pool bar
//

import AppKit
import SwiftUI

struct DiffReviewView: View {
    var path: String
    var source: DiffSource
    var controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    @State private var diffText: String?
    @State private var parsedLines: [GitDiffLine] = []
    @State private var hunks: [DiffHunk] = []
    @State private var hunksByID: [Int: DiffHunk] = [:]
    @State private var wordHighlights: [Int: [DiffUTF16Range]] = [:]
    @State private var sourceFileLines: [String]?
    @State private var expandedRanges = DiffExpandedRanges()
    @State private var displayItems: [DiffDisplayItem] = []
    @State private var cachedVisibleLines: [GitDiffLine] = []
    @State private var totalAdditions = 0
    @State private var totalDeletions = 0
    @State private var attachedSessionHunks: [Int: DiffHunk] = [:]
    @State private var splitRows: [EnhancedSplitDiffRow] = []

    @State private var loadedSourcePathKey: String?
    @State private var isLoading = true
    @State private var showsStaleComments = false
    @State private var isTooNarrowForSplit = false

    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var currentMatchIndex = 0
    @State private var cachedSearchMatches: [DiffSearchMatch] = []
    @State private var cachedSearchMatchesByLine: [Int: [DiffSearchMatch]] = [:]
    @State private var searchTask: Task<Void, Never>?
    @State private var cachedUnifiedCodeLines: [GitDiffLine] = []
    @State private var cachedOldCodeLines: [GitDiffLine] = []
    @State private var cachedNewCodeLines: [GitDiffLine] = []
    @State private var currentHunkIndex = 0
    @State private var scrollTarget: DiffScrollTarget?
    @State private var scrollTargetNonce = 0

    @State private var applyingHunkID: Int?
    @State private var pendingRevertHunk: DiffHunk?
    @State private var hunkError: String?

    @State private var activeComposerAnchor: DiffCommentAnchor?
    @State private var composerDraft = ""
    @State private var editingCommentID: UUID?
    @State private var editingDraft = ""

    @State private var dragSelection: DiffDragSelection?
    @State private var lastAnchorLineID: Int?
    @State private var lastAnchorSide: DiffReviewComment.Side?
    @State private var hoveredComment: DiffReviewComment?
    @State private var rowFrameTracker = DiffRowFrameTracker()

    private var sourceBinding: Binding<DiffSource> {
        Binding(
            get: { source },
            set: { newSource in
                guard newSource != source else { return }
                state.switchDiffTabSource(path: path, from: source, to: newSource)
            }
        )
    }

    private var layoutMode: DiffLayoutMode {
        DiffLayoutMode(rawValue: state.preferences.diffLayoutMode) ?? .unified
    }

    private var ignoreWhitespace: Bool {
        state.preferences.diffIgnoreWhitespace
    }

    private var showRawHeaders: Bool {
        state.preferences.diffShowRawHeaders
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

    private var showRawHeadersBinding: Binding<Bool> {
        Binding(
            get: { state.preferences.diffShowRawHeaders },
            set: { newValue in
                guard state.preferences.diffShowRawHeaders != newValue else { return }
                state.preferences.diffShowRawHeaders = newValue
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

    private var absolutePath: String {
        if path.isAbsolutePath { return path }
        if controller.isExternalRemoteWorkspace {
            return path
        }
        let activeCandidate = (controller.activeGitDirectory as NSString).appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: activeCandidate) {
            return activeCandidate
        }
        return InspectorPathHelper.absolutePath(for: path, projectPath: controller.projectPath)
    }

    private var normalizedPath: String {
        InspectorPathHelper.normalizedDiffPath(for: path, projectPath: controller.projectPath)
    }

    private var resolvedRepositoryRoot: String {
        controller.repositoryRoot(forFilePath: absolutePath)
    }

    private var fileName: String {
        (normalizedPath as NSString).lastPathComponent
    }

    private var directoryPath: String? {
        let dir = (normalizedPath as NSString).deletingLastPathComponent
        return (dir.isEmpty || dir == ".") ? nil : dir
    }

    private var syntaxLanguage: SyntaxLanguage {
        SyntaxLanguage(path: normalizedPath)
    }

    private var visibleLines: [GitDiffLine] {
        cachedVisibleLines
    }

    private var activeSearchMatch: DiffSearchMatch? {
        guard !cachedSearchMatches.isEmpty else { return nil }
        let safeIndex = min(max(currentMatchIndex, 0), cachedSearchMatches.count - 1)
        return cachedSearchMatches[safeIndex]
    }

    private var commentPartition: (anchored: [DiffReviewComment], stale: [DiffReviewComment]) {
        guard !controller.diffComments.isEmpty else { return ([], []) }
        return DiffCommentFormatter.partition(
            comments: controller.diffComments,
            diffLines: cachedVisibleLines,
            filePath: normalizedPath,
            source: source
        )
    }

    private var sourcePathKey: String {
        "\(ObjectIdentifier(controller))::\(source.rawValue)::\(normalizedPath)::\(ignoreWhitespace)"
    }

    private var reloadToken: String {
        let change = resolvedChange()
        let fileScopeToken: String
        switch source {
        case .workingTree:
            if controller.isExternalRemoteWorkspace {
                let gitStamp = controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0
                fileScopeToken = "wt:remote:\(gitStamp)"
            } else if let stat = SharedDocumentStore.statInfo(atPath: absolutePath) {
                fileScopeToken = "wt:\(stat.signature.mtimeSec).\(stat.signature.mtimeNsec):\(stat.signature.size):\(stat.signature.inode)"
            } else {
                fileScopeToken = "wt:missing"
            }
        case .staged:
            let gitRoot = resolvedRepositoryRoot
            let indexPath = (gitRoot as NSString).appendingPathComponent(".git/index")
            if !controller.isExternalRemoteWorkspace,
               let stat = SharedDocumentStore.statInfo(atPath: indexPath) {
                fileScopeToken = "st:\(stat.signature.mtimeSec).\(stat.signature.mtimeNsec):\(stat.signature.size)"
            } else {
                let gitStamp = controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0
                fileScopeToken = "st:\(gitStamp)"
            }
        case .sessionWrite:
            let matchingSessionCount = controller.recentFileChanges.reduce(0) { partial, entry in
                let abs = InspectorPathHelper.absolutePath(for: entry.path, projectPath: controller.projectPath)
                return partial + ((entry.path == path || entry.path == normalizedPath || abs == absolutePath) ? 1 : 0)
            }
            fileScopeToken = "sw:\(matchingSessionCount)"
        case .branchDiff:
            fileScopeToken = "branch:\(controller.git.branch ?? ""):\(controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0)"
        case .commitDiff:
            fileScopeToken = "commit:\(controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0)"
        }
        return "\(sourcePathKey)::\(change.status.rawValue)::\(change.hasStagedChanges)::\(change.hasUnstagedChanges)::\(change.additions ?? -1)::\(change.deletions ?? -1)::\(fileScopeToken)"
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        let minSplitWidth = AppState.minSplitDiffRenderWidth
        let effectiveLayout: DiffLayoutMode = (layoutMode == .split && !isTooNarrowForSplit) ? .split : .unified
        let isSplitFallback = layoutMode == .split && isTooNarrowForSplit
        let partition = commentPartition
        let matches = cachedSearchMatches
        let activeMatch = activeSearchMatch

        VStack(spacing: 0) {
            topFlatChrome(
                isSplitFallback: isSplitFallback,
                effectiveLayout: effectiveLayout,
                staleComments: partition.stale,
                matches: matches
            )

            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.65))
                .frame(height: 1)

            contentArea(
                effectiveLayout: effectiveLayout,
                anchoredComments: partition.anchored,
                matches: matches,
                activeMatch: activeMatch
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width < minSplitWidth
        } action: { narrow in
            if isTooNarrowForSplit != narrow {
                isTooNarrowForSplit = narrow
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
        .animation(.easeInOut(duration: 0.16), value: showsStaleComments)
        .onChange(of: activeComposerAnchor) { _, anchor in
            syncActiveDiffSelection(anchor: anchor)
        }
        .onDisappear {
            state.annotationSurfaces.activeDiffSelection = nil
        }
        .onChange(of: findQuery) { _, _ in
            currentMatchIndex = 0
            scheduleSearchIndexRebuild(scrollToFirstInLayout: effectiveLayout)
        }
        .onChange(of: isFindVisible) { _, _ in
            scheduleSearchIndexRebuild(scrollToFirstInLayout: nil)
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
        .background(AppTheme.background)
        .task(id: reloadToken) {
            await loadDiff()
        }
        .onChange(of: source) { _, _ in
            dismissInlineEditors()
            hunkError = nil
        }
        .onChange(of: path) { _, _ in
            dismissInlineEditors()
            hunkError = nil
        }
        .onChange(of: showRawHeaders) { _, _ in
            rebuildDisplayModel()
        }
        .onChange(of: wrapsText) { _, _ in
            rowFrameTracker.reset()
        }
        .alert(
            "Revert this hunk?",
            isPresented: Binding(
                get: { pendingRevertHunk != nil },
                set: { presented in if !presented { pendingRevertHunk = nil } }
            ),
            presenting: pendingRevertHunk
        ) { hunk in
            Button("Revert Hunk", role: .destructive) {
                pendingRevertHunk = nil
                Task { await applyHunk(hunk, cached: false, reverse: true) }
            }
            Button("Cancel", role: .cancel) {
                pendingRevertHunk = nil
            }
        } message: { _ in
            Text("This discards the unstaged changes in this hunk on disk and cannot be undone.")
        }
    }

    // MARK: - Unified Flat Top Chrome (Matches TurnDiffReviewView)

    private func topFlatChrome(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        staleComments: [DiffReviewComment],
        matches: [DiffSearchMatch]
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 7) {
                headerRow

                controlsBar(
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

            if let hunkError {
                BannerView(
                    level: .warning,
                    title: "Hunk operation failed",
                    verbatimMessage: hunkError,
                    onDismiss: { self.hunkError = nil }
                )
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            if !staleComments.isEmpty {
                staleCommentsBanner(staleComments)
                    .padding(.horizontal, 12)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .background(AppTheme.background)
    }

    private var headerRow: some View {
        HStack(spacing: 7) {
            FileTypeIcon(path: absolutePath, size: 15)
                .frame(width: 16, alignment: .center)

            Text(verbatim: fileName)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .help(normalizedPath)

            if let dir = directoryPath {
                Text(verbatim: dir)
                    .font(.system(size: 11.5))
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(.head)
                    .help(normalizedPath)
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

                DiffCircularIconButton(
                    iconName: "note-01",
                    help: controller.isExternalRemoteWorkspace ? "Preview file" : "Edit file",
                    action: { state.openInspectorTab(.file(path: absolutePath), line: nil) }
                )

                DiffHeaderCopyButton(
                    text: normalizedPath,
                    help: "Copy Relative Path"
                )

                if controller.workspaceCapabilities.contains(.localFilesystem) {
                    DiffCircularIconButton(
                        iconName: "folder-02",
                        help: "Reveal in Finder",
                        action: { WorkspaceLauncher.reveal(absolutePath) }
                    )
                }

                DiffHeaderSettingsMenu(
                    wrapsText: $wrapsText,
                    ignoreWhitespace: ignoreWhitespaceBinding,
                    showRawHeaders: showRawHeadersBinding,
                    allowsIgnoreWhitespace: source != .sessionWrite
                )
            }
        }
    }

    private func controlsBar(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                DiffSourceSegmentedControl(selection: sourceBinding)
                Spacer(minLength: 6)
                rightControlsGroup(isSplitFallback: isSplitFallback, effectiveLayout: effectiveLayout)
            }
            VStack(alignment: .leading, spacing: 6) {
                DiffSourceSegmentedControl(selection: sourceBinding)
                HStack(spacing: 6) {
                    rightControlsGroup(isSplitFallback: isSplitFallback, effectiveLayout: effectiveLayout)
                    Spacer(minLength: 0)
                }
            }
        }
    }

    private func rightControlsGroup(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        DiffRightControlsCluster(
            selectionLineCount: activeSelectionLineCount,
            showsIgnoreWhitespaceChip: source != .sessionWrite && ignoreWhitespace,
            onClearIgnoreWhitespace: {
                state.preferences.diffIgnoreWhitespace = false
                state.preferences.persist()
            },
            hunkCount: hunks.count,
            currentHunkIndex: currentHunkIndex,
            onPreviousHunk: { stepHunk(by: -1, layout: effectiveLayout) },
            onNextHunk: { stepHunk(by: 1, layout: effectiveLayout) },
            layoutMode: layoutModeBinding,
            isSplitFallback: isSplitFallback
        )
    }

    // MARK: - Stale comments banner

    private func staleCommentsBanner(_ staleComments: [DiffReviewComment]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Button {
                showsStaleComments.toggle()
            } label: {
                HStack(spacing: 6) {
                    HugeIcon(name: showsStaleComments ? "arrow-down-01" : "arrow-right-01", size: 12)
                        .foregroundStyle(.orange)
                    Text(staleSummaryText(count: staleComments.count))
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                    Spacer(minLength: 4)
                    Text(showsStaleComments ? "Hide" : "Show")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(
                    Color.orange.opacity(0.08),
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.orange.opacity(0.28), lineWidth: 0.75)
                )
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            .buttonStyle(.plain)

            if showsStaleComments {
                ScrollView(.vertical) {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(staleComments) { comment in
                            commentCardOrEditor(comment, isStale: true)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 220)
            }
        }
    }

    private func staleSummaryText(count: Int) -> String {
        count == 1
            ? L10n.string("1 comment no longer matches the current diff")
            : L10n.string("\(count) comments no longer match the current diff")
    }

    // MARK: - Main content

    @ViewBuilder
    private func contentArea(
        effectiveLayout: DiffLayoutMode,
        anchoredComments: [DiffReviewComment],
        matches: [DiffSearchMatch],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if displayItems.isEmpty {
            EmptyStateView(
                systemImage: "note-01",
                title: "No text diff",
                message: emptyMessage
            )
        } else {
            ScrollViewReader { proxy in
                Group {
                    switch effectiveLayout {
                    case .unified:
                        unifiedDiffView(
                            anchoredComments: anchoredComments,
                            matches: matches,
                            activeMatch: activeMatch
                        )
                    case .split:
                        splitDiffView(
                            anchoredComments: anchoredComments,
                            matches: matches,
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

    private var emptyMessage: LocalizedStringKey {
        switch source {
        case .staged:
            return "No staged text diff is available for this file."
        case .sessionWrite:
            return "No patch output was recorded for this file in the current session."
        case .workingTree:
            return "This file is binary or unchanged in the working tree. Open the edit call itself to see the change Pi made."
        case .branchDiff:
            return "No branch diff is available for this file."
        case .commitDiff:
            return "No commit diff is available for this file."
        }
    }

    private var contentBottomPadding: CGFloat { 12 }

    // MARK: - Unified layout

    private func unifiedDiffView(
        anchoredComments: [DiffReviewComment],
        matches: [DiffSearchMatch],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let language = syntaxLanguage
        let selectionSnapshot = resolvedSelectionSnapshot(for: nil)

        return DiffViewportScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(displayItems) { item in
                    switch item {
                    case .expandGap(let gap):
                        expandGapRow(gap, gutterWidth: DiffVisualMetrics.unifiedGutterWidth, centerInRow: wrapsText)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(item.id)

                    case .line(let line) where line.kind == .metadata:
                        DiffMetadataRowView(
                            line: line,
                            attachedHunk: attachedSessionHunks[line.id],
                            gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                            contentWidth: nil
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .id(item.id)

                    case .line(let line) where line.kind == .hunk:
                        hunkHeaderRow(
                            for: line,
                            gutterWidth: DiffVisualMetrics.unifiedGutterWidth,
                            contentWidth: nil
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .containerRelativeFrame(.horizontal, alignment: .leading)
                        .id(item.id)

                    case .line(let line):
                        let isCommentable = Self.commentAnchor(for: line) != nil
                        let lineComments = commentsAttachedTo(line: line, in: anchoredComments)
                        let showComposer = activeComposerAnchor.map {
                            Self.composerMatchesLine($0, line: line, forcedSide: nil)
                        } ?? false
                        let lineSelectionRange = selectionSnapshot.charRange(for: line)
                        let isRowSelected = selectionSnapshot.isRowHighlighted(lineID: line.id)
                        let hasAccentSelection = isRowSelected || lineSelectionRange != nil
                        let lineMatches = cachedSearchMatchesByLine[line.id] ?? []
                        let lineActiveMatch = (activeMatch?.lineID == line.id) ? activeMatch : nil

                        InteractiveUnifiedDiffRowView(
                            line: line,
                            language: language,
                            wordRanges: wordHighlights[line.id] ?? [],
                            searchMatches: lineMatches,
                            activeSearchMatch: lineActiveMatch,
                            selectionRange: lineSelectionRange,
                            isCommentable: isCommentable,
                            isRowSelected: isRowSelected,
                            hasAccentSelection: hasAccentSelection,
                            wrapsText: wrapsText,
                            appearanceRevision: state.preferences.appearanceRevision,
                            onTextRectChanged: { rect in
                                rowFrameTracker.setUnifiedTextRect(lineID: line.id, rect: rect)
                            },
                            onGutterDragChanged: { locationY in
                                handleGutterDragChanged(startLineID: line.id, locationY: locationY, forcedSide: nil)
                            },
                            onGutterDragEnded: { locationY in
                                handleGutterDragEnded(startLineID: line.id, locationY: locationY, forcedSide: nil)
                            },
                            onCodeDragChanged: { startLocation, currentLocation in
                                handleCodeAreaDragChanged(
                                    startLineID: line.id,
                                    startLocation: startLocation,
                                    currentLocation: currentLocation,
                                    forcedSide: nil
                                )
                            },
                            onCodeDragEnded: { startLocation, endLocation in
                                handleCodeAreaDragEnded(
                                    startLineID: line.id,
                                    startLocation: startLocation,
                                    endLocation: endLocation,
                                    forcedSide: nil
                                )
                            },
                            onCodeDoubleTap: { tapLocation in
                                handleCodeDoubleTap(line: line, tapLocation: tapLocation, forcedSide: nil)
                            },
                            onCodeSingleTap: {
                                dismissEmptyComposerIfActive()
                            },
                            onQuickComment: {
                                handleGutterDragEnded(startLineID: line.id, locationY: 0, forcedSide: nil, forceSingleLine: true)
                            },
                            onAskSidecar: {
                                askSidecarForLine(line, forcedSide: nil)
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
                            rowFrameTracker.setUnified(lineID: line.id, yRange: yRange)
                        }
                        .id(item.id)

                        if !lineComments.isEmpty || showComposer {
                            commentThreadLane(
                                comments: lineComments,
                                composerAnchor: showComposer ? activeComposerAnchor : nil,
                                constrainToViewport: !wrapsText
                            )
                        }
                    }
                }
            }
            .coordinateSpace(name: DiffInteractiveCanvas.coordinateSpaceName)
            .padding(.bottom, contentBottomPadding)
        }
        .scrollEdgeEffectStyle(.soft, for: [.bottom])
    }

    // MARK: - Split layout

    private func splitDiffView(
        anchoredComments: [DiffReviewComment],
        matches: [DiffSearchMatch],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let language = syntaxLanguage
        let oldSelectionSnapshot = resolvedSelectionSnapshot(for: .old)
        let newSelectionSnapshot = resolvedSelectionSnapshot(for: .new)

        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(splitRows) { row in
                    switch row.kind {
                    case .expandGap(let gap):
                        expandGapRow(gap, gutterWidth: 0, centerInRow: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(row.id)

                    case .metadata(let line):
                        DiffMetadataRowView(
                            line: line,
                            attachedHunk: attachedSessionHunks[line.id],
                            gutterWidth: 0,
                            contentWidth: nil
                        )
                        .id(row.id)

                    case .hunk(let line):
                        hunkHeaderRow(for: line, gutterWidth: 0, contentWidth: nil)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .id(row.id)

                    case .pair(let oldLine, let newLine):
                        let rowComments = splitRowComments(
                            oldLine: oldLine,
                            newLine: newLine,
                            in: anchoredComments
                        )
                        let showComposer = activeComposerAnchor.map { anchor in
                            let oldMatch = oldLine.map { Self.composerMatchesLine(anchor, line: $0, forcedSide: .old) } ?? false
                            let newMatch = newLine.map { Self.composerMatchesLine(anchor, line: $0, forcedSide: .new) } ?? false
                            return oldMatch || newMatch
                        } ?? false
                        let oldCharRange = oldLine.flatMap { oldSelectionSnapshot.charRange(for: $0) }
                        let oldRowSelected = oldLine.map { oldSelectionSnapshot.isRowHighlighted(lineID: $0.id) } ?? false
                        let newCharRange = newLine.flatMap { newSelectionSnapshot.charRange(for: $0) }
                        let newRowSelected = newLine.map { newSelectionSnapshot.isRowHighlighted(lineID: $0.id) } ?? false

                        let oldMatches = oldLine.flatMap { cachedSearchMatchesByLine[$0.id] } ?? []
                        let newMatches = newLine.flatMap { cachedSearchMatchesByLine[$0.id] } ?? []
                        let oldActiveMatch = (oldLine != nil && activeMatch?.lineID == oldLine?.id) ? activeMatch : nil
                        let newActiveMatch = (newLine != nil && activeMatch?.lineID == newLine?.id) ? activeMatch : nil

                        DiffSplitPairLayout {
                            splitCell(
                                line: oldLine,
                                language: language,
                                searchMatches: oldMatches,
                                activeSearchMatch: oldActiveMatch,
                                selectionRange: oldCharRange,
                                isRowSelected: oldRowSelected,
                                forcedSide: .old
                            )
                            Rectangle()
                                .fill(AppTheme.cardStroke)
                                .frame(width: 1)
                            splitCell(
                                line: newLine,
                                language: language,
                                searchMatches: newMatches,
                                activeSearchMatch: newActiveMatch,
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
                            if let oldLine { rowFrameTracker.setSplitOld(lineID: oldLine.id, yRange: yRange) }
                            if let newLine { rowFrameTracker.setSplitNew(lineID: newLine.id, yRange: yRange) }
                        }
                        .id(row.id)

                        if !rowComments.isEmpty || showComposer {
                            commentThreadLane(
                                comments: rowComments,
                                composerAnchor: showComposer ? activeComposerAnchor : nil,
                                constrainToViewport: false
                            )
                        }
                    }
                }
            }
            .coordinateSpace(name: DiffInteractiveCanvas.coordinateSpaceName)
            .padding(.bottom, contentBottomPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: [.bottom])
    }

    private func hunkHeaderRow(
        for line: GitDiffLine,
        gutterWidth: CGFloat = DiffVisualMetrics.unifiedGutterWidth,
        contentWidth: CGFloat? = nil
    ) -> some View {
        let hunk = hunksByID[line.id]
        let canWriteHunks = controller.canWriteGit && controller.workspaceCapabilities.contains(.gitHunkWrite)
        return DiffHunkHeaderRowView(
            rawLine: line,
            hunk: hunk,
            source: source,
            ignoreWhitespace: ignoreWhitespace,
            isApplying: hunk != nil && applyingHunkID == hunk?.id,
            gutterWidth: gutterWidth,
            contentWidth: contentWidth,
            onStageHunk: (canWriteHunks && source == .workingTree) ? { target in
                Task { await applyHunk(target, cached: true, reverse: false) }
            } : nil,
            onUnstageHunk: (canWriteHunks && source == .staged) ? { target in
                Task { await applyHunk(target, cached: true, reverse: true) }
            } : nil,
            onRevertHunk: (canWriteHunks && source == .workingTree) ? { target in
                if state.preferences.confirmBeforeRevertHunk {
                    pendingRevertHunk = target
                } else {
                    Task { await applyHunk(target, cached: false, reverse: true) }
                }
            } : nil
        )
    }

    private func expandGapRow(
        _ gap: DiffContextGap,
        gutterWidth: CGFloat = DiffVisualMetrics.unifiedGutterWidth,
        centerInRow: Bool = true
    ) -> some View {
        DiffExpandGapRowView(
            gap: gap,
            gutterWidth: gutterWidth,
            centerInRow: centerInRow,
            step: 10,
            onExpandDown: {
                expandedRanges.expandDown(gapID: gap.id, by: 10)
                rebuildDisplayModel()
            },
            onExpandUp: {
                expandedRanges.expandUp(gapID: gap.id, by: 10)
                rebuildDisplayModel()
            },
            onExpandAll: {
                expandedRanges.expandAll(gap: gap)
                rebuildDisplayModel()
            }
        )
    }

    // MARK: - Find & Hunk navigation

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

    private func scheduleSearchIndexRebuild(
        scrollToFirstInLayout layout: DiffLayoutMode?,
        immediate: Bool = false
    ) {
        searchTask?.cancel()
        guard isFindVisible, !findQuery.isEmpty else {
            if !cachedSearchMatches.isEmpty { cachedSearchMatches = [] }
            if !cachedSearchMatchesByLine.isEmpty { cachedSearchMatchesByLine = [:] }
            return
        }
        let query = findQuery
        let itemsSnapshot = displayItems
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled else { return }
            }
            let computed = await Task.detached(priority: .userInitiated) { () -> ([DiffSearchMatch], [Int: [DiffSearchMatch]]) in
                let matches = DiffSearchMatcher.matches(query: query, in: itemsSnapshot)
                let grouped = Dictionary(grouping: matches, by: \.lineID)
                return (matches, grouped)
            }.value
            guard !Task.isCancelled, isFindVisible, findQuery == query else { return }
            cachedSearchMatches = computed.0
            cachedSearchMatchesByLine = computed.1
            if let layout, let first = computed.0.first {
                scrollToLine(first.lineID, layout: layout)
            }
        }
    }

    private func rebuildSearchIndex() {
        scheduleSearchIndexRebuild(scrollToFirstInLayout: nil, immediate: true)
    }

    private func stepSearchMatch(
        by delta: Int,
        layout: DiffLayoutMode
    ) {
        let matches = cachedSearchMatches
        guard !matches.isEmpty else { return }
        let next = (currentMatchIndex + delta + matches.count) % matches.count
        currentMatchIndex = next
        scrollToLine(matches[next].lineID, layout: layout)
    }

    private func stepHunk(by delta: Int, layout: DiffLayoutMode) {
        guard !hunks.isEmpty else { return }
        let next = (currentHunkIndex + delta + hunks.count) % hunks.count
        currentHunkIndex = next
        let hunk = hunks[next]
        if let metaLineID = attachedSessionHunks.first(where: { $0.value.id == hunk.id })?.key {
            scrollToLine(metaLineID, layout: layout)
        } else {
            scrollToLine(hunk.id, layout: layout)
        }
    }

    private func scrollToLine(_ lineID: Int, layout: DiffLayoutMode) {
        let target: String?
        switch layout {
        case .unified:
            target = "line-\(lineID)"
        case .split:
            target = splitRows.first { row in
                switch row.kind {
                case .hunk(let line):
                    return line.id == lineID
                case .metadata(let line):
                    return line.id == lineID
                case .pair(let old, let new):
                    return old?.id == lineID || new?.id == lineID
                case .expandGap:
                    return false
                }
            }?.id
        }
        guard let target else { return }
        scrollTargetNonce &+= 1
        scrollTarget = DiffScrollTarget(id: target, token: scrollTargetNonce)
    }

    // MARK: - Single-hunk git apply

    private func applyHunk(_ hunk: DiffHunk, cached: Bool, reverse: Bool) async {
        guard applyingHunkID == nil, let patch = hunk.patchText else { return }
        applyingHunkID = hunk.id
        hunkError = nil
        let error = await controller.applyDiffHunkPatch(
            patch,
            cached: cached,
            reverse: reverse,
            repositoryRoot: resolvedRepositoryRoot
        )
        applyingHunkID = nil

        if let error {
            hunkError = error
            return
        }

        if !cached && reverse && controller.workspaceCapabilities.contains(.localFilesystem) {
            if let openBuffer = state.sharedDocuments.buffer(for: absolutePath), !openBuffer.isDirty {
                try? state.sharedDocuments.reloadFromDisk(path: absolutePath)
            }
        }

        let toastMessage: String = if cached && !reverse {
            L10n.string("Staged hunk")
        } else if cached && reverse {
            L10n.string("Unstaged hunk")
        } else {
            L10n.string("Reverted hunk")
        }
        state.showToast(toastMessage, duration: 2.5)
        await loadDiff()
    }

    // MARK: - Inline comment helpers

    private func commentThreadLane(
        comments: [DiffReviewComment],
        composerAnchor: DiffCommentAnchor?,
        constrainToViewport: Bool
    ) -> some View {
        DiffCommentThreadLane(constrainToViewport: constrainToViewport) {
            ForEach(comments) { comment in
                commentCardOrEditor(comment, isStale: false)
            }
            if let composerAnchor {
                inlineAddComposer(for: composerAnchor)
            }
        }
    }

    @ViewBuilder
    private func commentCardOrEditor(_ comment: DiffReviewComment, isStale: Bool) -> some View {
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
                isStale: isStale,
                onEdit: {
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
                    }
                    controller.deleteDiffComment(id: comment.id)
                },
                onHoverChange: { hovering in
                    if hovering {
                        hoveredComment = comment
                    } else if hoveredComment?.id == comment.id {
                        hoveredComment = nil
                    }
                }
            )
        }
    }

    private func inlineAddComposer(for anchor: DiffCommentAnchor) -> some View {
        DiffCommentComposer(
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
                        filePath: normalizedPath,
                        diffSource: source,
                        side: anchor.side,
                        startLine: anchor.lineNumber,
                        endLine: anchor.endLineNumber
                    ),
                    selectedText: text,
                    screenRect: .zero,
                    windowNumber: NSApp.keyWindow?.windowNumber ?? 0
                )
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
                    filePath: normalizedPath,
                    source: source,
                    side: anchor.side,
                    lineNumber: anchor.lineNumber,
                    endLineNumber: anchor.endLineNumber,
                    linePreview: anchor.linePreview,
                    codeSnippet: anchor.codeSnippet,
                    body: trimmed
                )
                activeComposerAnchor = nil
                composerDraft = ""
            },
            onCancel: {
                activeComposerAnchor = nil
                composerDraft = ""
            }
        )
    }

    private func openAddComposer(for anchor: DiffCommentAnchor) {
        editingCommentID = nil
        editingDraft = ""
        if activeComposerAnchor != anchor {
            composerDraft = ""
        }
        activeComposerAnchor = anchor
    }

    private func dismissEmptyComposerIfActive() {
        guard activeComposerAnchor != nil,
              composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        activeComposerAnchor = nil
        composerDraft = ""
    }

    private func dismissSelectionOrEmptyComposer() -> Bool {
        if activeComposerAnchor != nil,
           composerDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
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

    private func dismissInlineEditors() {
        activeComposerAnchor = nil
        composerDraft = ""
        editingCommentID = nil
        editingDraft = ""
        dragSelection = nil
        lastAnchorLineID = nil
        lastAnchorSide = nil
        hoveredComment = nil
    }

    // MARK: - Direct text & gutter selection

    private var activeSelectionLineCount: Int? {
        if let dragSelection {
            let ordered = orderedCodeLines(forcedSide: dragSelection.forcedSide)
            let lines = DiffSelectionController.selectedCodeLines(
                between: dragSelection.startLineID,
                and: dragSelection.currentLineID,
                in: ordered
            )
            return lines.isEmpty ? nil : lines.count
        }
        if let activeComposerAnchor, activeComposerAnchor.isMultiLine {
            return activeComposerAnchor.lineCount
        }
        return nil
    }

    private func handleGutterDragChanged(
        startLineID: Int,
        locationY: CGFloat,
        forcedSide: DiffReviewComment.Side?
    ) {
        let hitID = rowFrameTracker.lineID(atY: locationY, forcedSide: forcedSide) ?? startLineID
        let next = DiffDragSelection(
            scopeID: "",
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
        startLineID: Int,
        locationY: CGFloat,
        forcedSide: DiffReviewComment.Side?,
        forceSingleLine: Bool = false
    ) {
        let resolvedEndID: Int
        if forceSingleLine {
            resolvedEndID = startLineID
        } else {
            resolvedEndID = dragSelection?.currentLineID
                ?? rowFrameTracker.lineID(atY: locationY, forcedSide: forcedSide)
                ?? startLineID
        }
        dragSelection = nil

        let ordered = orderedCodeLines(forcedSide: forcedSide)
        let isShiftHeld = !forceSingleLine && NSEvent.modifierFlags.contains(.shift)
        guard let result = DiffSelectionController.resolveGutterDragEnd(
            ordered: ordered,
            startLineID: startLineID,
            resolvedEndID: resolvedEndID,
            lastAnchorLineID: lastAnchorLineID,
            lastAnchorSide: lastAnchorSide,
            forcedSide: forcedSide,
            isShiftHeld: isShiftHeld,
            forceSingleLine: forceSingleLine
        ) else {
            return
        }
        lastAnchorLineID = result.updatedLastAnchorLineID
        lastAnchorSide = forcedSide
        openAddComposer(for: result.anchor)
    }

    private func handleCodeAreaDragChanged(
        startLineID: Int,
        startLocation: CGPoint,
        currentLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let ordered = orderedCodeLines(forcedSide: forcedSide)
        let startOffset: Int
        if let existing = dragSelection,
           existing.startLineID == startLineID,
           existing.forcedSide == forcedSide,
           let cachedStart = existing.startUTF16Offset {
            startOffset = cachedStart
        } else {
            startOffset = DiffSelectionController.utf16Offset(
                at: startLocation,
                lineID: startLineID,
                orderedLines: ordered,
                tracker: rowFrameTracker,
                forcedSide: forcedSide,
                wrapsText: wrapsText
            )
        }

        let hitID = rowFrameTracker.lineID(atY: currentLocation.y, forcedSide: forcedSide) ?? startLineID
        let currentOffset = DiffSelectionController.utf16Offset(
            at: currentLocation,
            lineID: hitID,
            orderedLines: ordered,
            tracker: rowFrameTracker,
            forcedSide: forcedSide,
            wrapsText: wrapsText
        )

        let next = DiffDragSelection(
            scopeID: "",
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
        startLineID: Int,
        startLocation: CGPoint,
        endLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let active = dragSelection
        dragSelection = nil

        let ordered = orderedCodeLines(forcedSide: forcedSide)
        let startOffset = active?.startUTF16Offset
            ?? DiffSelectionController.utf16Offset(
                at: startLocation,
                lineID: startLineID,
                orderedLines: ordered,
                tracker: rowFrameTracker,
                forcedSide: forcedSide,
                wrapsText: wrapsText
            )
        let endLineID = active?.currentLineID
            ?? rowFrameTracker.lineID(atY: endLocation.y, forcedSide: forcedSide)
            ?? startLineID
        let endOffset = active?.currentUTF16Offset
            ?? DiffSelectionController.utf16Offset(
                at: endLocation,
                lineID: endLineID,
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
        lastAnchorLineID = result.firstLineID
        lastAnchorSide = forcedSide
        openAddComposer(for: result.anchor)
    }

    private func handleCodeDoubleTap(
        line: GitDiffLine,
        tapLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let ordered = orderedCodeLines(forcedSide: forcedSide)
        guard let anchor = DiffSelectionController.resolveDoubleTap(
            line: line,
            tapLocation: tapLocation,
            orderedLines: ordered,
            tracker: rowFrameTracker,
            forcedSide: forcedSide,
            wrapsText: wrapsText
        ) else {
            return
        }
        lastAnchorLineID = line.id
        lastAnchorSide = forcedSide
        openAddComposer(for: anchor)
    }

    private func orderedCodeLines(forcedSide: DiffReviewComment.Side?) -> [GitDiffLine] {
        switch forcedSide {
        case .none:
            return cachedUnifiedCodeLines
        case .old:
            return cachedOldCodeLines
        case .new, .context:
            return cachedNewCodeLines
        }
    }

    private func refreshOrderedCodeLinesCache() {
        cachedUnifiedCodeLines = DiffSelectionController.orderedCodeLines(
            visibleLines: cachedVisibleLines,
            splitRows: splitRows,
            forcedSide: nil
        )
        cachedOldCodeLines = DiffSelectionController.orderedCodeLines(
            visibleLines: cachedVisibleLines,
            splitRows: splitRows,
            forcedSide: .old
        )
        cachedNewCodeLines = DiffSelectionController.orderedCodeLines(
            visibleLines: cachedVisibleLines,
            splitRows: splitRows,
            forcedSide: .new
        )
    }

    private func resolvedSelectionSnapshot(for splitSide: DiffReviewComment.Side?) -> DiffResolvedSelectionSnapshot {
        DiffSelectionController.resolvedSnapshot(
            scopeID: "",
            splitSide: splitSide,
            dragSelection: dragSelection,
            activeComposerScopeID: activeComposerAnchor != nil ? "" : nil,
            activeComposerAnchor: activeComposerAnchor,
            hoveredCommentScopeID: hoveredComment != nil ? "" : nil,
            hoveredComment: hoveredComment,
            orderedLines: orderedCodeLines(forcedSide: splitSide),
            visibleLines: visibleLines
        )
    }

    // MARK: - Bottom comment pool bar & expandable Liquid Glass review queue

    private func splitCell(
        line: GitDiffLine?,
        language: SyntaxLanguage,
        searchMatches: [DiffSearchMatch],
        activeSearchMatch: DiffSearchMatch?,
        selectionRange: DiffUTF16Range?,
        isRowSelected: Bool,
        forcedSide: DiffReviewComment.Side
    ) -> some View {
        let isNewSide = forcedSide == .new
        let hasAccent = isRowSelected || selectionRange != nil
        return InteractiveSplitDiffCellView(
            line: line,
            language: language,
            wordRanges: line.flatMap { wordHighlights[$0.id] } ?? [],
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
                    rowFrameTracker.setSplitNewTextRect(lineID: line.id, rect: rect)
                } else {
                    rowFrameTracker.setSplitOldTextRect(lineID: line.id, rect: rect)
                }
            },
            onGutterDragChanged: { locationY in
                if let line { handleGutterDragChanged(startLineID: line.id, locationY: locationY, forcedSide: forcedSide) }
            },
            onGutterDragEnded: { locationY in
                if let line { handleGutterDragEnded(startLineID: line.id, locationY: locationY, forcedSide: forcedSide) }
            },
            onCodeDragChanged: { startLocation, currentLocation in
                if let line {
                    handleCodeAreaDragChanged(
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
                        startLineID: line.id,
                        startLocation: startLocation,
                        endLocation: endLocation,
                        forcedSide: forcedSide
                    )
                }
            },
            onCodeDoubleTap: { tapLocation in
                if let line { handleCodeDoubleTap(line: line, tapLocation: tapLocation, forcedSide: forcedSide) }
            },
            onCodeSingleTap: { dismissEmptyComposerIfActive() },
            onQuickComment: {
                if let line { handleGutterDragEnded(startLineID: line.id, locationY: 0, forcedSide: forcedSide, forceSingleLine: true) }
            },
            onAskSidecar: {
                if let line { askSidecarForLine(line, forcedSide: forcedSide) }
            },
            onCopyLine: {
                if let line { copySelectionOrLine(line, isSelected: hasAccent) }
            }
        )
        .equatable()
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
                }
                controller.deleteAnnotation(id: annotation.id)
            },
            onBeforeRouteOrClear: {
                dismissInlineEditors()
            }
        )
    }

    private func askSidecarForLine(_ line: GitDiffLine, forcedSide: DiffReviewComment.Side?) {
        guard let snap = DiffSelectionController.sidecarSnapshot(
            for: line,
            filePath: normalizedPath,
            source: source,
            forcedSide: forcedSide
        ) else { return }
        Task {
            await state.sendSelection(snap, note: nil, to: .sidecar)
        }
    }

    private func syncActiveDiffSelection(anchor: DiffCommentAnchor?) {
        state.annotationSurfaces.activeDiffSelection = DiffSelectionController.activeDiffSnapshot(
            for: anchor,
            filePath: normalizedPath,
            source: source
        )
    }

    private func jumpToAnnotation(_ annotation: ReviewAnnotation, effectiveLayout: DiffLayoutMode) {
        if let comment = annotation.asDiffComment,
           comment.filePath == normalizedPath && comment.source == source {
            if let matchingLine = visibleLines.first(where: { Self.commentAttachesToLine(comment, line: $0, forcedSide: nil) }) {
                scrollToLine(matchingLine.id, layout: effectiveLayout)
                return
            }
        }
        state.jumpToAnnotation(annotation)
    }

    // MARK: - Loading & model sync

    private func loadDiff() async {
        let currentKey = sourcePathKey
        if loadedSourcePathKey != currentKey {
            isLoading = true
        }
        let change = resolvedChange()
        let targetRepoRoot = change.repositoryRoot ?? resolvedRepositoryRoot
        async let diffFetch = controller.diff(
            for: change,
            source: source,
            ignoreWhitespace: ignoreWhitespace
        )
        async let linesFetch = controller.diffFileLines(
            for: change.path,
            source: source,
            repositoryRoot: targetRepoRoot
        )

        let result = await diffFetch
        let fileLines = await linesFetch
        guard !Task.isCancelled, sourcePathKey == currentKey else { return }

        let diffChanged = diffText != result || loadedSourcePathKey != currentKey
        if diffChanged || sourceFileLines != fileLines {
            diffText = result
            sourceFileLines = fileLines
            if diffChanged {
                expandedRanges = DiffExpandedRanges()
                currentHunkIndex = 0
                currentMatchIndex = 0
            }
            if result.isEmpty {
                parsedLines = []
                totalAdditions = 0
                totalDeletions = 0
                hunks = []
                hunksByID = [:]
                wordHighlights = [:]
                displayItems = []
                cachedVisibleLines = []
                attachedSessionHunks = [:]
                splitRows = []
                cachedUnifiedCodeLines = []
                cachedOldCodeLines = []
                cachedNewCodeLines = []
                cachedSearchMatches = []
                cachedSearchMatchesByLine = [:]
            } else {
                let currentSource = source
                let currentExpanded = expandedRanges
                let currentShowRawHeaders = showRawHeaders
                let computed = await Task.detached(priority: .userInitiated) {
                    Self.computeDiffPayload(
                        rawDiff: result,
                        fileLines: fileLines,
                        source: currentSource,
                        expanded: currentExpanded,
                        showRawHeaders: currentShowRawHeaders
                    )
                }.value
                guard !Task.isCancelled, sourcePathKey == currentKey else { return }
                rowFrameTracker.reset()
                parsedLines = computed.parsedLines
                totalAdditions = computed.additions
                totalDeletions = computed.deletions
                hunks = computed.hunks
                hunksByID = computed.hunksByID
                wordHighlights = computed.wordHighlights
                attachedSessionHunks = computed.attachedSessionHunks
                displayItems = computed.displayItems
                cachedVisibleLines = computed.visibleLines
                splitRows = computed.splitRows
                refreshOrderedCodeLinesCache()
                rebuildSearchIndex()
            }
        }
        loadedSourcePathKey = currentKey
        isLoading = false
    }

    private nonisolated struct ComputedDiffPayload: Sendable {
        var parsedLines: [GitDiffLine]
        var additions: Int
        var deletions: Int
        var hunks: [DiffHunk]
        var hunksByID: [Int: DiffHunk]
        var wordHighlights: [Int: [DiffUTF16Range]]
        var attachedSessionHunks: [Int: DiffHunk]
        var displayItems: [DiffDisplayItem]
        var visibleLines: [GitDiffLine]
        var splitRows: [EnhancedSplitDiffRow]
    }

    private nonisolated static func buildDisplayItemsAndSplit(
        parsedLines: [GitDiffLine],
        hunks: [DiffHunk],
        hunksByID: [Int: DiffHunk],
        fileLines: [String]?,
        source: DiffSource,
        expanded: DiffExpandedRanges,
        showRawHeaders: Bool
    ) -> (
        attachedSessionHunks: [Int: DiffHunk],
        displayItems: [DiffDisplayItem],
        visibleLines: [GitDiffLine],
        splitRows: [EnhancedSplitDiffRow]
    ) {
        let rawItems = DiffContextExpander.buildDisplayItems(
            lines: parsedLines,
            hunks: hunks,
            fileLines: fileLines,
            expanded: expanded,
            showRawHeaders: showRawHeaders
        )

        let merged = DiffSessionStepMerger.merge(
            rawItems: rawItems,
            hunksByID: hunksByID,
            source: source,
            showRawHeaders: showRawHeaders
        )
        let attached = merged.attachedByMetadataID
        let items = merged.items

        let visible: [GitDiffLine] = items.compactMap { item in
            guard case .line(let line) = item else { return nil }
            return line
        }
        let split = EnhancedSplitDiffRow.build(from: items)
        return (attached, items, visible, split)
    }

    private nonisolated static func computeDiffPayload(
        rawDiff: String,
        fileLines: [String]?,
        source: DiffSource,
        expanded: DiffExpandedRanges,
        showRawHeaders: Bool
    ) -> ComputedDiffPayload {
        let parsed = InspectorArtifactRendering.parseDiff(rawDiff)
        var additions = 0
        var deletions = 0
        for line in parsed {
            if line.kind == .addition { additions += 1 }
            else if line.kind == .deletion { deletions += 1 }
        }
        let extractedHunks = DiffHunkExtractor.extractHunks(from: rawDiff)
        let byID = Dictionary(uniqueKeysWithValues: extractedHunks.map { ($0.id, $0) })
        let highlights = DiffWordHighlighter.highlights(for: parsed)
        let display = buildDisplayItemsAndSplit(
            parsedLines: parsed,
            hunks: extractedHunks,
            hunksByID: byID,
            fileLines: fileLines,
            source: source,
            expanded: expanded,
            showRawHeaders: showRawHeaders
        )
        return ComputedDiffPayload(
            parsedLines: parsed,
            additions: additions,
            deletions: deletions,
            hunks: extractedHunks,
            hunksByID: byID,
            wordHighlights: highlights,
            attachedSessionHunks: display.attachedSessionHunks,
            displayItems: display.displayItems,
            visibleLines: display.visibleLines,
            splitRows: display.splitRows
        )
    }

    private func rebuildDisplayModel() {
        rowFrameTracker.reset()
        let display = Self.buildDisplayItemsAndSplit(
            parsedLines: parsedLines,
            hunks: hunks,
            hunksByID: hunksByID,
            fileLines: sourceFileLines,
            source: source,
            expanded: expandedRanges,
            showRawHeaders: showRawHeaders
        )
        attachedSessionHunks = display.attachedSessionHunks
        displayItems = display.displayItems
        cachedVisibleLines = display.visibleLines
        splitRows = display.splitRows
        refreshOrderedCodeLinesCache()
        rebuildSearchIndex()
    }

    private func resolvedChange() -> GitFileChange {
        let targetCanonical = CanonicalPath.of(absolutePath)
        let candidates = controller.gitWorkspace.allChanges + controller.git.changes + controller.sessionChanges
        if let match = candidates.first(where: { candidate in
            let base = candidate.repositoryRoot ?? controller.projectPath
            let candidateAbs = InspectorPathHelper.absolutePath(for: candidate.path, projectPath: base)
            if CanonicalPath.of(candidateAbs) == targetCanonical {
                return true
            }
            return candidate.repositoryRoot == nil
                && (candidate.path == path || candidate.path == normalizedPath)
        }) {
            return match
        }
        let repoRoot = resolvedRepositoryRoot
        let repoRelativePath = path.isAbsolutePath
            ? InspectorPathHelper.relativePath(of: absolutePath, from: repoRoot)
            : normalizedPath
        let effectivePath = repoRelativePath.hasPrefix("~") ? normalizedPath : repoRelativePath
        return GitFileChange(
            path: effectivePath,
            oldPath: nil,
            repositoryRoot: repoRoot,
            status: .modified,
            isStaged: source == .staged,
            hasStagedChanges: source == .staged,
            hasUnstagedChanges: source == .workingTree,
            additions: nil,
            deletions: nil
        )
    }

    static func commentAnchor(for line: GitDiffLine) -> DiffCommentAnchor? {
        DiffCommentAttachment.commentAnchor(for: line)
    }

    private static func commentAttachesToLine(
        _ comment: DiffReviewComment,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        DiffCommentAttachment.commentAttachesToLine(comment, line: line, forcedSide: forcedSide)
    }

    private static func composerMatchesLine(
        _ anchor: DiffCommentAnchor,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        DiffCommentAttachment.composerMatchesLine(anchor, line: line, forcedSide: forcedSide)
    }

    private func commentsAttachedTo(line: GitDiffLine, in anchored: [DiffReviewComment]) -> [DiffReviewComment] {
        DiffCommentAttachment.commentsAttachedTo(line: line, in: anchored)
    }

    private func splitRowComments(
        oldLine: GitDiffLine?,
        newLine: GitDiffLine?,
        in anchored: [DiffReviewComment]
    ) -> [DiffReviewComment] {
        DiffCommentAttachment.splitRowComments(oldLine: oldLine, newLine: newLine, in: anchored)
    }
}
