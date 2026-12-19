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

    @AppStorage("inspectorDiffLayoutMode") private var layoutModeRaw = DiffLayoutMode.unified.rawValue
    @AppStorage("inspectorDiffIgnoreWhitespace") private var ignoreWhitespace = false
    @AppStorage("inspectorDiffShowRawHeaders") private var showRawHeaders = false

    @State private var diffText: String?
    @State private var parsedLines: [GitDiffLine] = []
    @State private var hunks: [DiffHunk] = []
    @State private var hunksByID: [Int: DiffHunk] = [:]
    @State private var wordHighlights: [Int: [DiffUTF16Range]] = [:]
    @State private var sourceFileLines: [String]?
    @State private var expandedRanges = DiffExpandedRanges()
    @State private var displayItems: [DiffDisplayItem] = []
    @State private var splitRows: [EnhancedSplitDiffRow] = []

    @State private var loadedSourcePathKey: String?
    @State private var isLoading = true
    @State private var showsStaleComments = false
    @State private var isCommentQueueExpanded = false

    @State private var isFindVisible = false
    @State private var findQuery = ""
    @State private var currentMatchIndex = 0
    @State private var currentHunkIndex = 0
    @State private var scrollTargetID: String?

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
        DiffLayoutMode(rawValue: layoutModeRaw) ?? .unified
    }

    private var layoutModeBinding: Binding<DiffLayoutMode> {
        Binding(
            get: { layoutMode },
            set: { newMode in
                layoutModeRaw = newMode.rawValue
                if newMode == .split {
                    state.requestSplitDiffRoom()
                }
            }
        )
    }

    private var absolutePath: String {
        InspectorPathHelper.absolutePath(for: path, projectPath: controller.projectPath)
    }

    private var normalizedPath: String {
        if path.isAbsolutePath {
            let relative = InspectorPathHelper.relativePath(of: path, from: controller.projectPath)
            return relative.hasPrefix("~") ? path : relative
        }
        return path
    }

    private var syntaxLanguage: SyntaxLanguage {
        SyntaxLanguage(path: normalizedPath)
    }

    private var totalAdditions: Int {
        parsedLines.reduce(0) { $0 + ($1.kind == .addition ? 1 : 0) }
    }

    private var totalDeletions: Int {
        parsedLines.reduce(0) { $0 + ($1.kind == .deletion ? 1 : 0) }
    }

    private var visibleLines: [GitDiffLine] {
        displayItems.compactMap { item in
            guard case .line(let line) = item else { return nil }
            return line
        }
    }

    private var searchMatches: [DiffSearchMatch] {
        guard isFindVisible, !findQuery.isEmpty else { return [] }
        return DiffSearchMatcher.matches(query: findQuery, in: displayItems)
    }

    private var activeSearchMatch: DiffSearchMatch? {
        let matches = searchMatches
        guard !matches.isEmpty else { return nil }
        let safeIndex = min(max(currentMatchIndex, 0), matches.count - 1)
        return matches[safeIndex]
    }

    private var commentPartition: (anchored: [DiffReviewComment], stale: [DiffReviewComment]) {
        DiffCommentFormatter.partition(
            comments: controller.diffComments,
            diffLines: visibleLines,
            filePath: normalizedPath,
            source: source
        )
    }

    private var sourcePathKey: String {
        "\(ObjectIdentifier(controller))::\(source.rawValue)::\(normalizedPath)::\(ignoreWhitespace)"
    }

    private var reloadToken: String {
        let change = resolvedChange()
        let gitStamp = controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0
        return "\(sourcePathKey)::\(change.status.rawValue)::\(change.additions ?? -1)::\(change.deletions ?? -1)::\(gitStamp)::\(controller.recentFileChanges.count)"
    }

    var body: some View {
        let _ = state.preferences.appearanceRevision
        GeometryReader { geometry in
            let availableWidth = geometry.size.width
            let effectiveLayout = effectiveLayoutMode(for: availableWidth)
            let isSplitFallback = layoutMode == .split && availableWidth < AppState.minSplitDiffInspectorWidth
            let partition = commentPartition
            let matches = searchMatches
            let activeMatch = activeSearchMatch

            contentArea(
                availableWidth: availableWidth,
                effectiveLayout: effectiveLayout,
                anchoredComments: partition.anchored,
                matches: matches,
                activeMatch: activeMatch
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                topFloatingChrome(
                    availableWidth: availableWidth,
                    isSplitFallback: isSplitFallback,
                    effectiveLayout: effectiveLayout,
                    staleComments: partition.stale,
                    matches: matches
                )
            }
            .safeAreaBar(edge: .bottom, spacing: 0) {
                if !controller.reviewAnnotations.isEmpty {
                    commentPoolArea(effectiveLayout: effectiveLayout)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isFindVisible)
            .animation(.spring(response: 0.26, dampingFraction: 0.88), value: isCommentQueueExpanded)
            .animation(.easeInOut(duration: 0.16), value: controller.reviewAnnotations.count)
            .animation(.easeInOut(duration: 0.16), value: showsStaleComments)
            .onChange(of: controller.reviewAnnotations.count) { _, newCount in
                if newCount == 0 {
                    isCommentQueueExpanded = false
                }
            }
            .onChange(of: activeComposerAnchor) { _, anchor in
                syncActiveDiffSelection(anchor: anchor)
            }
            .onDisappear {
                state.annotationSurfaces.activeDiffSelection = nil
            }
            .onChange(of: findQuery) { _, _ in
                currentMatchIndex = 0
                let updatedMatches = searchMatches
                if let first = updatedMatches.first {
                    scrollToLine(first.lineID, layout: effectiveLayout)
                }
            }
            .background(
                DiffFindShortcutMonitor(onTriggerFind: { toggleFind() })
            )
        }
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

    // MARK: - Top floating macOS 27 Liquid Glass chrome

    private func topFloatingChrome(
        availableWidth: CGFloat,
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode,
        staleComments: [DiffReviewComment],
        matches: [DiffSearchMatch]
    ) -> some View {
        GlassEffectContainer(spacing: 6) {
            VStack(alignment: .leading, spacing: 6) {
                VStack(spacing: 0) {
                    headerRow

                    Rectangle()
                        .fill(Color.primary.opacity(0.065))
                        .frame(height: 0.5)
                        .padding(.horizontal, 10)

                    controlsBar(
                        isSplitFallback: isSplitFallback,
                        effectiveLayout: effectiveLayout
                    )
                }
                .piGlassSurface(
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous),
                    interactive: false,
                    fallbackFill: AppTheme.elevated,
                    fallbackStroke: AppTheme.cardStroke,
                    fallbackShadow: AppTheme.composerShadow
                )

                if isFindVisible {
                    HStack(spacing: 0) {
                        if availableWidth >= 380 {
                            Spacer(minLength: 0)
                        }
                        DiffFindBarView(
                            query: $findQuery,
                            matchCount: matches.count,
                            currentMatchIndex: min(currentMatchIndex, max(0, matches.count - 1)),
                            onPrevious: { stepSearchMatch(by: -1, matches: matches, layout: effectiveLayout) },
                            onNext: { stepSearchMatch(by: 1, matches: matches, layout: effectiveLayout) },
                            onClose: closeFind
                        )
                        .frame(maxWidth: availableWidth < 380 ? .infinity : 340)
                    }
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if let hunkError {
                    BannerView(
                        level: .warning,
                        title: "Hunk operation failed",
                        verbatimMessage: hunkError,
                        onDismiss: { self.hunkError = nil }
                    )
                    .transition(.move(edge: .top).combined(with: .opacity))
                }

                if !staleComments.isEmpty {
                    staleCommentsBanner(staleComments)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 6)
    }

    private var headerRow: some View {
        HStack(spacing: 8) {
            FileTypeIcon(path: absolutePath, size: 14)

            Text(verbatim: normalizedPath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(normalizedPath)

            if totalAdditions > 0 || totalDeletions > 0 {
                DiffStatView(additions: totalAdditions, deletions: totalDeletions)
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
                    help: "Edit file",
                    action: { state.openInspectorTab(.file(path: absolutePath), line: nil) }
                )

                DiffHeaderCopyButton(
                    text: normalizedPath,
                    help: "Copy Relative Path"
                )

                DiffCircularIconButton(
                    iconName: "folder-02",
                    help: "Reveal in Finder",
                    action: { WorkspaceLauncher.reveal(absolutePath) }
                )

                DiffHeaderSettingsMenu(
                    wrapsText: $wrapsText,
                    ignoreWhitespace: $ignoreWhitespace,
                    showRawHeaders: $showRawHeaders,
                    allowsIgnoreWhitespace: source != .sessionWrite
                )
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .padding(.vertical, 5)
    }

    private func controlsBar(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                sourcePicker
                Spacer(minLength: 8)
                rightControlsGroup(isSplitFallback: isSplitFallback, effectiveLayout: effectiveLayout)
            }
            VStack(alignment: .leading, spacing: 6) {
                sourcePicker
                HStack(spacing: 8) {
                    rightControlsGroup(isSplitFallback: isSplitFallback, effectiveLayout: effectiveLayout)
                    Spacer(minLength: 0)
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }

    private var sourcePicker: some View {
        DiffSegmentedControl(
            selection: sourceBinding,
            options: [
                DiffSegmentedOption(value: DiffSource.workingTree, title: "Working Tree"),
                DiffSegmentedOption(value: DiffSource.staged, title: "Staged"),
                DiffSegmentedOption(value: DiffSource.sessionWrite, title: "Session Write")
            ]
        )
    }

    private func rightControlsGroup(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        HStack(spacing: 6) {
            if let selectionCount = activeSelectionLineCount, selectionCount > 1 {
                Text(L10n.string("Selected \(selectionCount) lines"))
                    .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(AppTheme.diffSelectionAccent)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.diffSelectionFill, in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.diffSelectionAccent.opacity(0.28), lineWidth: 0.5)
                    )
                    .fixedSize()
            }

            if source != .sessionWrite, ignoreWhitespace {
                Button {
                    ignoreWhitespace = false
                } label: {
                    HStack(spacing: 4) {
                        Text("Ignore Whitespace")
                            .font(.system(size: 10.5, weight: .medium))
                        HugeIcon(name: "cancel-circle", size: 10)
                    }
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(AppTheme.sidebarRowHighlight.opacity(0.75), in: Capsule())
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.cardStroke.opacity(0.55), lineWidth: 0.5)
                    )
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            if hunks.count > 1 {
                HStack(spacing: 1) {
                    DiffCircularIconButton(
                        iconName: "arrow-up-01",
                        iconSize: 11,
                        diameter: 20,
                        help: "Previous hunk",
                        action: { stepHunk(by: -1, layout: effectiveLayout) }
                    )

                    Text(verbatim: "\(min(currentHunkIndex + 1, hunks.count))/\(hunks.count)")
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 3)
                        .fixedSize()

                    DiffCircularIconButton(
                        iconName: "arrow-down-01",
                        iconSize: 11,
                        diameter: 20,
                        help: "Next hunk",
                        action: { stepHunk(by: 1, layout: effectiveLayout) }
                    )
                }
                .padding(.horizontal, 3)
                .padding(.vertical, 2)
                .background(Color.primary.opacity(0.065), in: Capsule())
                .overlay(
                    Capsule()
                        .stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
                )
            }

            layoutPickerGroup(isSplitFallback: isSplitFallback)
        }
    }

    private func layoutPickerGroup(isSplitFallback: Bool) -> some View {
        HStack(spacing: 5) {
            DiffSegmentedControl(
                selection: layoutModeBinding,
                options: [
                    DiffSegmentedOption(value: DiffLayoutMode.unified, title: "Unified"),
                    DiffSegmentedOption(value: DiffLayoutMode.split, title: "Split")
                ]
            )
            .help(
                isSplitFallback
                    ? L10n.string("Split view requires at least 560 pt of width; showing Unified instead.")
                    : L10n.string("Switch between Unified and Split diff layouts.")
            )

            if isSplitFallback {
                HugeIcon(name: "information-circle", size: 13)
                    .foregroundStyle(.secondary)
                    .help("Split view requires at least 560 pt of width; showing Unified instead.")
                    .accessibilityLabel("Split view requires at least 560 pt of width; showing Unified instead.")
            }
        }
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
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .piGlassSurface(
                in: RoundedRectangle(cornerRadius: 12, style: .continuous),
                interactive: true,
                tint: Color.orange.opacity(0.10),
                fallbackFill: AppTheme.elevated,
                fallbackStroke: Color.orange.opacity(0.35),
                fallbackShadow: nil
            )

            if showsStaleComments {
                ScrollView(.vertical) {
                    GlassEffectContainer(spacing: 6) {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(staleComments) { comment in
                                commentCardOrEditor(comment, isStale: true)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                }
                .frame(maxHeight: 220)
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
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
        availableWidth: CGFloat,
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
                            availableWidth: availableWidth,
                            anchoredComments: anchoredComments,
                            matches: matches,
                            activeMatch: activeMatch
                        )
                    case .split:
                        splitDiffView(
                            availableWidth: availableWidth,
                            anchoredComments: anchoredComments,
                            matches: matches,
                            activeMatch: activeMatch
                        )
                    }
                }
                .onChange(of: scrollTargetID) { _, target in
                    guard let target else { return }
                    withAnimation(.easeInOut(duration: 0.16)) {
                        proxy.scrollTo(target, anchor: .center)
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
        }
    }

    private var contentBottomPadding: CGFloat { 12 }

    // MARK: - Unified layout

    private func unifiedDiffView(
        availableWidth: CGFloat,
        anchoredComments: [DiffReviewComment],
        matches: [DiffSearchMatch],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let language = syntaxLanguage
        let selectionSnapshot = resolvedSelectionSnapshot(for: nil)

        return ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(displayItems) { item in
                    switch item {
                    case .expandGap(let gap):
                        expandGapRow(gap)
                            .frame(minWidth: viewportWidth, alignment: .leading)
                            .id(item.id)

                    case .line(let line) where line.kind == .hunk:
                        hunkHeaderRow(for: line, contentWidth: viewportWidth)
                            .frame(minWidth: viewportWidth, alignment: .leading)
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

                        UnifiedDiffRowView(
                            line: line,
                            language: language,
                            wordRanges: wordHighlights[line.id] ?? [],
                            searchMatches: matches,
                            activeSearchMatch: activeMatch,
                            selectionRange: lineSelectionRange,
                            isCommentable: isCommentable,
                            isRowSelected: isRowSelected,
                            hasAccentSelection: hasAccentSelection,
                            wrapsText: wrapsText,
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
                                state.copyToPasteboard(line.text)
                            }
                        )
                        .frame(minWidth: viewportWidth, alignment: .leading)
                        .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                            let rect = proxy.frame(in: .named("diffCanvas"))
                            return rect.minY...max(rect.minY, rect.maxY)
                        } action: { yRange in
                            rowFrameTracker.setUnified(lineID: line.id, yRange: yRange)
                        }
                        .id(item.id)

                        if !lineComments.isEmpty || showComposer {
                            commentThreadLane(
                                comments: lineComments,
                                composerAnchor: showComposer ? activeComposerAnchor : nil,
                                width: viewportWidth
                            )
                        }
                    }
                }
            }
            .coordinateSpace(name: "diffCanvas")
            .padding(.top, 4)
            .padding(.bottom, contentBottomPadding)
            .frame(minWidth: viewportWidth, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    // MARK: - Split layout

    private func splitDiffView(
        availableWidth: CGFloat,
        anchoredComments: [DiffReviewComment],
        matches: [DiffSearchMatch],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let columnWidth = max(0, (viewportWidth - 1) / 2)
        let language = syntaxLanguage
        let oldSelectionSnapshot = resolvedSelectionSnapshot(for: .old)
        let newSelectionSnapshot = resolvedSelectionSnapshot(for: .new)

        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(splitRows) { row in
                    switch row.kind {
                    case .expandGap(let gap):
                        expandGapRow(gap)
                            .frame(width: viewportWidth, alignment: .leading)
                            .id(row.id)

                    case .metadata(let line):
                        splitMetadataRow(line: line, width: viewportWidth)
                            .id(row.id)

                    case .hunk(let line):
                        hunkHeaderRow(for: line, contentWidth: viewportWidth)
                            .frame(width: viewportWidth, alignment: .leading)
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

                        HStack(alignment: .top, spacing: 0) {
                            SplitDiffCellView(
                                line: oldLine,
                                language: language,
                                wordRanges: oldLine.flatMap { wordHighlights[$0.id] } ?? [],
                                searchMatches: matches,
                                activeSearchMatch: activeMatch,
                                selectionRange: oldCharRange,
                                isCommentable: oldLine?.oldLine != nil,
                                isRowSelected: oldRowSelected,
                                hasAccentSelection: oldRowSelected || oldCharRange != nil,
                                isNewSide: false,
                                wrapsText: wrapsText,
                                width: columnWidth,
                                onTextRectChanged: { rect in
                                    if let oldLine { rowFrameTracker.setSplitOldTextRect(lineID: oldLine.id, rect: rect) }
                                },
                                onGutterDragChanged: { locationY in
                                    if let oldLine {
                                        handleGutterDragChanged(startLineID: oldLine.id, locationY: locationY, forcedSide: .old)
                                    }
                                },
                                onGutterDragEnded: { locationY in
                                    if let oldLine {
                                        handleGutterDragEnded(startLineID: oldLine.id, locationY: locationY, forcedSide: .old)
                                    }
                                },
                                onCodeDragChanged: { startLocation, currentLocation in
                                    if let oldLine {
                                        handleCodeAreaDragChanged(
                                            startLineID: oldLine.id,
                                            startLocation: startLocation,
                                            currentLocation: currentLocation,
                                            forcedSide: .old
                                        )
                                    }
                                },
                                onCodeDragEnded: { startLocation, endLocation in
                                    if let oldLine {
                                        handleCodeAreaDragEnded(
                                            startLineID: oldLine.id,
                                            startLocation: startLocation,
                                            endLocation: endLocation,
                                            forcedSide: .old
                                        )
                                    }
                                },
                                onCodeDoubleTap: { tapLocation in
                                    if let oldLine {
                                        handleCodeDoubleTap(line: oldLine, tapLocation: tapLocation, forcedSide: .old)
                                    }
                                },
                                onCodeSingleTap: {
                                    dismissEmptyComposerIfActive()
                                },
                                onQuickComment: {
                                    if let oldLine {
                                        handleGutterDragEnded(startLineID: oldLine.id, locationY: 0, forcedSide: .old, forceSingleLine: true)
                                    }
                                },
                                onAskSidecar: {
                                    if let oldLine {
                                        askSidecarForLine(oldLine, forcedSide: .old)
                                    }
                                },
                                onCopyLine: {
                                    if let oldLine {
                                        state.copyToPasteboard(oldLine.text)
                                    }
                                }
                            )
                            Rectangle()
                                .fill(AppTheme.cardStroke)
                                .frame(width: 1)
                            SplitDiffCellView(
                                line: newLine,
                                language: language,
                                wordRanges: newLine.flatMap { wordHighlights[$0.id] } ?? [],
                                searchMatches: matches,
                                activeSearchMatch: activeMatch,
                                selectionRange: newCharRange,
                                isCommentable: newLine?.newLine != nil,
                                isRowSelected: newRowSelected,
                                hasAccentSelection: newRowSelected || newCharRange != nil,
                                isNewSide: true,
                                wrapsText: wrapsText,
                                width: columnWidth,
                                onTextRectChanged: { rect in
                                    if let newLine { rowFrameTracker.setSplitNewTextRect(lineID: newLine.id, rect: rect) }
                                },
                                onGutterDragChanged: { locationY in
                                    if let newLine {
                                        handleGutterDragChanged(startLineID: newLine.id, locationY: locationY, forcedSide: .new)
                                    }
                                },
                                onGutterDragEnded: { locationY in
                                    if let newLine {
                                        handleGutterDragEnded(startLineID: newLine.id, locationY: locationY, forcedSide: .new)
                                    }
                                },
                                onCodeDragChanged: { startLocation, currentLocation in
                                    if let newLine {
                                        handleCodeAreaDragChanged(
                                            startLineID: newLine.id,
                                            startLocation: startLocation,
                                            currentLocation: currentLocation,
                                            forcedSide: .new
                                        )
                                    }
                                },
                                onCodeDragEnded: { startLocation, endLocation in
                                    if let newLine {
                                        handleCodeAreaDragEnded(
                                            startLineID: newLine.id,
                                            startLocation: startLocation,
                                            endLocation: endLocation,
                                            forcedSide: .new
                                        )
                                    }
                                },
                                onCodeDoubleTap: { tapLocation in
                                    if let newLine {
                                        handleCodeDoubleTap(line: newLine, tapLocation: tapLocation, forcedSide: .new)
                                    }
                                },
                                onCodeSingleTap: {
                                    dismissEmptyComposerIfActive()
                                },
                                onQuickComment: {
                                    if let newLine {
                                        handleGutterDragEnded(startLineID: newLine.id, locationY: 0, forcedSide: .new, forceSingleLine: true)
                                    }
                                },
                                onAskSidecar: {
                                    if let newLine {
                                        askSidecarForLine(newLine, forcedSide: .new)
                                    }
                                },
                                onCopyLine: {
                                    if let newLine {
                                        state.copyToPasteboard(newLine.text)
                                    }
                                }
                            )
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: viewportWidth, alignment: .leading)
                        .onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                            let rect = proxy.frame(in: .named("diffCanvas"))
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
                                width: viewportWidth
                            )
                        }
                    }
                }
            }
            .coordinateSpace(name: "diffCanvas")
            .padding(.top, 4)
            .padding(.bottom, contentBottomPadding)
            .frame(width: viewportWidth, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
    }

    private func hunkHeaderRow(for line: GitDiffLine, contentWidth: CGFloat? = nil) -> some View {
        let hunk = hunksByID[line.id]
        return DiffHunkHeaderRowView(
            rawLine: line,
            hunk: hunk,
            source: source,
            ignoreWhitespace: ignoreWhitespace,
            isApplying: hunk != nil && applyingHunkID == hunk?.id,
            contentWidth: contentWidth,
            onStageHunk: source == .workingTree ? { target in
                Task { await applyHunk(target, cached: true, reverse: false) }
            } : nil,
            onUnstageHunk: source == .staged ? { target in
                Task { await applyHunk(target, cached: true, reverse: true) }
            } : nil,
            onRevertHunk: source == .workingTree ? { target in
                if state.preferences.confirmBeforeRevertHunk {
                    pendingRevertHunk = target
                } else {
                    Task { await applyHunk(target, cached: false, reverse: true) }
                }
            } : nil
        )
    }

    private func expandGapRow(_ gap: DiffContextGap) -> some View {
        DiffExpandGapRowView(
            gap: gap,
            onExpandDown: {
                expandedRanges.expandDown(gapID: gap.id, by: 20)
                rebuildDisplayModel()
            },
            onExpandUp: {
                expandedRanges.expandUp(gapID: gap.id, by: 20)
                rebuildDisplayModel()
            },
            onExpandAll: {
                expandedRanges.expandAll(gap: gap)
                rebuildDisplayModel()
            }
        )
    }

    private func splitMetadataRow(line: GitDiffLine, width: CGFloat) -> some View {
        Text(verbatim: line.text)
            .font(Typography.codeBlockCompact)
            .foregroundStyle(DiffLineStyle.foreground(for: line.kind))
            .lineLimit(1)
            .truncationMode(.tail)
            .textSelection(.enabled)
            .padding(.horizontal, 10)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 20, alignment: .leading)
            .background(DiffLineStyle.rowBackground(for: line.kind))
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
    }

    private func stepSearchMatch(
        by delta: Int,
        matches: [DiffSearchMatch],
        layout: DiffLayoutMode
    ) {
        guard !matches.isEmpty else { return }
        let next = (currentMatchIndex + delta + matches.count) % matches.count
        currentMatchIndex = next
        scrollToLine(matches[next].lineID, layout: layout)
    }

    private func stepHunk(by delta: Int, layout: DiffLayoutMode) {
        guard !hunks.isEmpty else { return }
        let next = (currentHunkIndex + delta + hunks.count) % hunks.count
        currentHunkIndex = next
        scrollToLine(hunks[next].id, layout: layout)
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
        // Reset first when re-targeting the same row so onChange always fires.
        if scrollTargetID == target {
            scrollTargetID = nil
            DispatchQueue.main.async { scrollTargetID = target }
        } else {
            scrollTargetID = target
        }
    }

    // MARK: - Single-hunk git apply

    private func applyHunk(_ hunk: DiffHunk, cached: Bool, reverse: Bool) async {
        guard applyingHunkID == nil, let patch = hunk.patchText else { return }
        applyingHunkID = hunk.id
        hunkError = nil
        let error = await controller.applyDiffHunkPatch(patch, cached: cached, reverse: reverse)
        applyingHunkID = nil

        if let error {
            hunkError = error
            return
        }

        if !cached && reverse {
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
        width: CGFloat
    ) -> some View {
        GlassEffectContainer(spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(comments) { comment in
                    commentCardOrEditor(comment, isStale: false)
                }
                if let composerAnchor {
                    inlineAddComposer(for: composerAnchor)
                }
            }
        }
        .padding(.vertical, 6)
        .frame(width: width, alignment: .leading)
        .background(Color.primary.opacity(0.018))
        .overlay(alignment: .top) {
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.5))
                .frame(height: 0.5)
        }
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.5))
                .frame(height: 0.5)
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
            let lines = selectedCodeLines(
                between: dragSelection.startLineID,
                and: dragSelection.currentLineID,
                forcedSide: dragSelection.forcedSide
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

        let isShiftHeld = !forceSingleLine && NSEvent.modifierFlags.contains(.shift)
        let effectiveStartID: Int
        let effectiveEndID: Int

        if startLineID == resolvedEndID,
           isShiftHeld,
           let anchorID = lastAnchorLineID,
           lastAnchorSide == forcedSide {
            effectiveStartID = anchorID
            effectiveEndID = startLineID
        } else {
            effectiveStartID = startLineID
            effectiveEndID = resolvedEndID
            lastAnchorLineID = startLineID
            lastAnchorSide = forcedSide
        }

        let lines = selectedCodeLines(
            between: effectiveStartID,
            and: effectiveEndID,
            forcedSide: forcedSide
        )
        guard let selection = DiffCommentRangeBuilder.build(from: lines, forcedSide: forcedSide) else {
            return
        }
        openAddComposer(for: DiffCommentAnchor(
            selection: selection,
            firstLineID: lines.first?.id,
            lastLineID: lines.last?.id
        ))
    }

    private func handleCodeAreaDragChanged(
        startLineID: Int,
        startLocation: CGPoint,
        currentLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let startOffset: Int
        if let existing = dragSelection,
           existing.startLineID == startLineID,
           existing.forcedSide == forcedSide,
           let cachedStart = existing.startUTF16Offset {
            startOffset = cachedStart
        } else {
            startOffset = utf16Offset(at: startLocation, lineID: startLineID, forcedSide: forcedSide)
        }

        let hitID = rowFrameTracker.lineID(atY: currentLocation.y, forcedSide: forcedSide) ?? startLineID
        let currentOffset = utf16Offset(at: currentLocation, lineID: hitID, forcedSide: forcedSide)

        let next = DiffDragSelection(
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

        let startOffset = active?.startUTF16Offset
            ?? utf16Offset(at: startLocation, lineID: startLineID, forcedSide: forcedSide)
        let endLineID = active?.currentLineID
            ?? rowFrameTracker.lineID(atY: endLocation.y, forcedSide: forcedSide)
            ?? startLineID
        let endOffset = active?.currentUTF16Offset
            ?? utf16Offset(at: endLocation, lineID: endLineID, forcedSide: forcedSide)

        let ordered = orderedCodeLines(forcedSide: forcedSide)
        guard let firstIdx = ordered.firstIndex(where: { $0.id == startLineID }) else { return }
        let secondIdx = ordered.firstIndex(where: { $0.id == endLineID }) ?? firstIdx

        let slice: [GitDiffLine]
        let normalizedStart: Int
        let normalizedEnd: Int
        if firstIdx < secondIdx {
            slice = Array(ordered[firstIdx...secondIdx])
            normalizedStart = startOffset
            normalizedEnd = endOffset
        } else if firstIdx > secondIdx {
            slice = Array(ordered[secondIdx...firstIdx])
            normalizedStart = endOffset
            normalizedEnd = startOffset
        } else {
            let line = ordered[firstIdx]
            slice = [line]
            normalizedStart = min(startOffset, endOffset)
            normalizedEnd = max(startOffset, endOffset)
            // Ignore empty zero-width drags on non-empty single lines.
            if normalizedStart == normalizedEnd && !line.text.isEmpty {
                return
            }
        }

        lastAnchorLineID = slice.first?.id
        lastAnchorSide = forcedSide

        guard let selection = DiffCommentRangeBuilder.build(
            from: slice,
            forcedSide: forcedSide,
            startUTF16Offset: normalizedStart,
            endUTF16Offset: normalizedEnd
        ) else {
            return
        }
        openAddComposer(for: DiffCommentAnchor(
            selection: selection,
            firstLineID: slice.first?.id,
            lastLineID: slice.last?.id
        ))
    }

    private func handleCodeDoubleTap(
        line: GitDiffLine,
        tapLocation: CGPoint,
        forcedSide: DiffReviewComment.Side?
    ) {
        let offset = utf16Offset(at: tapLocation, lineID: line.id, forcedSide: forcedSide)
        let word = DiffTextHitTester.wordRange(around: offset, in: line.text)
        lastAnchorLineID = line.id
        lastAnchorSide = forcedSide

        guard let selection = DiffCommentRangeBuilder.build(
            from: [line],
            forcedSide: forcedSide,
            startUTF16Offset: word?.location,
            endUTF16Offset: word.map { $0.location + $0.length }
        ) else {
            return
        }
        openAddComposer(for: DiffCommentAnchor(
            selection: selection,
            firstLineID: line.id,
            lastLineID: line.id
        ))
    }

    private func utf16Offset(
        at canvasPoint: CGPoint,
        lineID: Int,
        forcedSide: DiffReviewComment.Side?
    ) -> Int {
        guard let line = codeLine(id: lineID, forcedSide: forcedSide), !line.text.isEmpty else {
            return 0
        }
        guard let textRect = rowFrameTracker.textRect(for: lineID, forcedSide: forcedSide) else {
            return 0
        }
        let localPoint = CGPoint(
            x: canvasPoint.x - textRect.minX,
            y: canvasPoint.y - textRect.minY
        )
        return DiffTextHitTester.utf16Offset(
            at: localPoint,
            in: line.text,
            maxWidth: textRect.width,
            wrapsText: wrapsText
        )
    }

    private func orderedCodeLines(forcedSide: DiffReviewComment.Side?) -> [GitDiffLine] {
        if let forcedSide {
            return splitRows.compactMap { row in
                guard case .pair(let oldLine, let newLine) = row.kind else { return nil }
                return forcedSide == .old ? oldLine : newLine
            }
        }
        return visibleLines.filter { $0.kind != .metadata && $0.kind != .hunk }
    }

    private func codeLine(id: Int, forcedSide: DiffReviewComment.Side?) -> GitDiffLine? {
        orderedCodeLines(forcedSide: forcedSide).first { $0.id == id }
    }

    private func selectedCodeLines(
        between startID: Int,
        and endID: Int,
        forcedSide: DiffReviewComment.Side?
    ) -> [GitDiffLine] {
        let ordered = orderedCodeLines(forcedSide: forcedSide)
        guard let firstIdx = ordered.firstIndex(where: { $0.id == startID }) else { return [] }
        let secondIdx = ordered.firstIndex(where: { $0.id == endID }) ?? firstIdx
        let lower = min(firstIdx, secondIdx)
        let upper = max(firstIdx, secondIdx)
        return Array(ordered[lower...upper])
    }

    private func resolvedSelectionSnapshot(for splitSide: DiffReviewComment.Side?) -> DiffResolvedSelectionSnapshot {
        // 1. Live drag takes top priority
        if let drag = dragSelection, drag.forcedSide == splitSide {
            let ordered = orderedCodeLines(forcedSide: splitSide)
            guard let firstIdx = ordered.firstIndex(where: { $0.id == drag.startLineID }) else {
                return .empty
            }
            let secondIdx = ordered.firstIndex(where: { $0.id == drag.currentLineID }) ?? firstIdx
            let isForward = firstIdx <= secondIdx
            let lower = min(firstIdx, secondIdx)
            let upper = max(firstIdx, secondIdx)
            let slice = Array(ordered[lower...upper])
            let ids = Set(slice.map(\.id))

            guard let startOff = drag.startUTF16Offset, let endOff = drag.currentUTF16Offset else {
                return DiffResolvedSelectionSnapshot(highlightedRowIDs: ids)
            }
            let effStart = isForward ? startOff : endOff
            let effEnd = isForward ? endOff : startOff
            return DiffResolvedSelectionSnapshot.characterSelection(
                slice: slice,
                startOffset: effStart,
                endOffset: effEnd
            )
        }

        // 2. Open inline composer selection
        if let anchor = activeComposerAnchor {
            let matchesSide: Bool
            if let splitSide {
                matchesSide = (anchor.side == splitSide || anchor.side == .context)
            } else {
                matchesSide = true
            }
            guard matchesSide else { return .empty }

            if let startOff = anchor.startUTF16Offset,
               let endOff = anchor.endUTF16Offset,
               let firstID = anchor.firstLineID,
               let lastID = anchor.lastLineID {
                let slice = selectedCodeLines(between: firstID, and: lastID, forcedSide: splitSide)
                if !slice.isEmpty {
                    return DiffResolvedSelectionSnapshot.characterSelection(
                        slice: slice,
                        startOffset: startOff,
                        endOffset: endOff
                    )
                }
            }
            let ids = !anchor.selectedLineIDs.isEmpty
                ? anchor.selectedLineIDs
                : lineIDs(matching: splitSide ?? anchor.side, range: anchor.lineNumber...anchor.endLineNumber)
            return DiffResolvedSelectionSnapshot(highlightedRowIDs: ids)
        }

        // 3. Hovered existing comment card
        if let hovered = hoveredComment {
            if let splitSide, hovered.side != splitSide && hovered.side != .context {
                return .empty
            }
            return DiffResolvedSelectionSnapshot(
                highlightedRowIDs: lineIDs(matching: splitSide ?? hovered.side, range: hovered.lineRange)
            )
        }

        return .empty
    }

    private func lineIDs(matching side: DiffReviewComment.Side, range: ClosedRange<Int>) -> Set<Int> {
        var ids: Set<Int> = []
        for line in visibleLines where line.kind != .metadata && line.kind != .hunk {
            let lineNum: Int? = switch side {
            case .old: line.oldLine
            case .new: line.newLine
            case .context: line.kind == .context ? (line.newLine ?? line.oldLine) : nil
            }
            if let lineNum, range.contains(lineNum) {
                ids.insert(line.id)
            }
        }
        return ids
    }

    // MARK: - Bottom comment pool bar & expandable Liquid Glass review queue

    private func commentPoolArea(effectiveLayout: DiffLayoutMode) -> some View {
        GlassEffectContainer(spacing: 6) {
            VStack(spacing: 6) {
                if isCommentQueueExpanded {
                    commentQueueTray(effectiveLayout: effectiveLayout)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                commentPoolBar
            }
        }
    }

    private func askSidecarForLine(_ line: GitDiffLine, forcedSide: DiffReviewComment.Side?) {
        let side: DiffReviewComment.Side
        let lineNumber: Int?
        switch forcedSide {
        case .old:
            side = .old
            lineNumber = line.oldLine
        case .new:
            side = .new
            lineNumber = line.newLine
        case .context:
            side = .context
            lineNumber = line.newLine ?? line.oldLine
        case nil:
            if line.kind == .context, let num = line.newLine ?? line.oldLine {
                side = .context
                lineNumber = num
            } else if let newLine = line.newLine {
                side = .new
                lineNumber = newLine
            } else {
                side = .old
                lineNumber = line.oldLine
            }
        }
        guard let lineNumber else { return }
        let snap = TextSelectionSnapshot(
            source: .diff(
                filePath: normalizedPath,
                diffSource: source,
                side: side,
                startLine: lineNumber,
                endLine: lineNumber
            ),
            selectedText: line.text,
            screenRect: .zero,
            windowNumber: NSApp.keyWindow?.windowNumber ?? 0
        )
        Task {
            await state.sendSelection(snap, note: nil, to: .sidecar)
        }
    }

    private func syncActiveDiffSelection(anchor: DiffCommentAnchor?) {
        guard let anchor else {
            state.annotationSurfaces.activeDiffSelection = nil
            return
        }
        let text = anchor.codeSnippet ?? anchor.linePreview
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            state.annotationSurfaces.activeDiffSelection = nil
            return
        }
        state.annotationSurfaces.activeDiffSelection = TextSelectionSnapshot(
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
    }

    private func commentQueueTray(effectiveLayout: DiffLayoutMode) -> some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(controller.reviewAnnotations) { annotation in
                    PendingAnnotationQueueRow(
                        annotation: annotation,
                        projectPath: controller.projectPath,
                        onSelect: {
                            jumpToAnnotation(annotation, effectiveLayout: effectiveLayout)
                        },
                        onDelete: {
                            if editingCommentID == annotation.id {
                                editingCommentID = nil
                                editingDraft = ""
                            }
                            if hoveredComment?.id == annotation.id {
                                hoveredComment = nil
                            }
                            controller.deleteAnnotation(id: annotation.id)
                        }
                    )
                }
            }
            .padding(6)
        }
        .frame(maxHeight: 210)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 16, style: .continuous),
            interactive: false,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }

    private func jumpToAnnotation(_ annotation: ReviewAnnotation, effectiveLayout: DiffLayoutMode) {
        isCommentQueueExpanded = false
        if let comment = annotation.asDiffComment,
           comment.filePath == normalizedPath && comment.source == source {
            if let matchingLine = visibleLines.first(where: { Self.commentAttachesToLine(comment, line: $0, forcedSide: nil) }) {
                scrollToLine(matchingLine.id, layout: effectiveLayout)
                return
            }
        }
        state.jumpToAnnotation(annotation)
    }

    private var commentPoolBar: some View {
        let count = controller.reviewAnnotations.count
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                commentPoolTogglePill(count)
                Spacer(minLength: 6)
                commentPoolClearButton
                commentPoolSidecarButton
                commentPoolInsertButton
            }
            .padding(.leading, 8)
            .padding(.trailing, 7)
            .padding(.vertical, 6)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: AppTheme.cardStroke,
                fallbackShadow: AppTheme.composerShadow
            )

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    commentPoolTogglePill(count)
                    Spacer(minLength: 4)
                    commentPoolClearButton
                }
                HStack(spacing: 6) {
                    Spacer(minLength: 0)
                    commentPoolSidecarButton
                    commentPoolInsertButton
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .piGlassSurface(
                in: RoundedRectangle(cornerRadius: 18, style: .continuous),
                interactive: true,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: AppTheme.cardStroke,
                fallbackShadow: AppTheme.composerShadow
            )
        }
    }

    private func commentPoolTogglePill(_ count: Int) -> some View {
        Button {
            isCommentQueueExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Text(verbatim: "\(count)")
                    .font(.system(size: 11, weight: .semibold).monospacedDigit())
                    .foregroundStyle(AppTheme.prominentPillText)
                    .padding(.horizontal, 6.5)
                    .padding(.vertical, 2)
                    .background(AppTheme.prominentPillFill, in: Capsule())

                Text(pendingCountLabel(count))
                    .font(.callout.weight(.medium).monospacedDigit())
                    .foregroundStyle(.primary)
                    .lineLimit(1)

                HugeIcon(
                    name: isCommentQueueExpanded ? "arrow-down-01" : "arrow-up-01",
                    size: 11
                )
                .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isCommentQueueExpanded ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help(isCommentQueueExpanded ? "Hide pending comments" : "Show pending comments")
        .accessibilityLabel(isCommentQueueExpanded ? "Hide pending comments" : "Show pending comments")
    }

    private var commentPoolClearButton: some View {
        DiffPoolClearPill {
            controller.clearAnnotations()
            isCommentQueueExpanded = false
            dismissInlineEditors()
        }
    }

    private var commentPoolSidecarButton: some View {
        Button {
            isCommentQueueExpanded = false
            dismissInlineEditors()
            Task {
                _ = await state.routePendingAnnotations(to: .sidecar, from: controller)
            }
        } label: {
            HStack(spacing: 4) {
                HugeIcon(name: "message-multiple-01", size: 12)
                Text("Sidecar")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 10)
            .padding(.vertical, 4.5)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .overlay(
                Capsule()
                    .stroke(Color.accentColor.opacity(0.28), lineWidth: 0.5)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .help("Send all pending annotations to Sidecar Chat")
    }

    private var commentPoolInsertButton: some View {
        DiffPoolInsertPill {
            isCommentQueueExpanded = false
            insertCommentsIntoComposer()
        }
    }

    private func pendingCountLabel(_ count: Int) -> String {
        count == 1
            ? L10n.string("1 comment ready")
            : L10n.string("\(count) comments ready")
    }

    private func insertCommentsIntoComposer() {
        dismissInlineEditors()
        Task {
            _ = await state.routePendingAnnotations(to: .main, from: controller)
        }
    }

    // MARK: - Loading & model sync

    private func effectiveLayoutMode(for width: CGFloat) -> DiffLayoutMode {
        guard layoutMode == .split, width >= AppState.minSplitDiffInspectorWidth else {
            return .unified
        }
        return .split
    }

    private func loadDiff() async {
        let currentKey = sourcePathKey
        if loadedSourcePathKey != currentKey {
            isLoading = true
        }
        let change = resolvedChange()
        async let diffFetch = controller.diff(
            for: change,
            source: source,
            ignoreWhitespace: ignoreWhitespace
        )
        async let linesFetch = controller.diffFileLines(for: normalizedPath, source: source)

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
                hunks = []
                hunksByID = [:]
                wordHighlights = [:]
                displayItems = []
                splitRows = []
            } else {
                let parsed = InspectorArtifactRendering.parseDiff(result)
                let extractedHunks = DiffHunkExtractor.extractHunks(from: result)
                parsedLines = parsed
                hunks = extractedHunks
                hunksByID = Dictionary(uniqueKeysWithValues: extractedHunks.map { ($0.id, $0) })
                wordHighlights = DiffWordHighlighter.highlights(for: parsed)
                rebuildDisplayModel()
            }
        }
        loadedSourcePathKey = currentKey
        isLoading = false
    }

    private func rebuildDisplayModel() {
        rowFrameTracker.reset()
        let items = DiffContextExpander.buildDisplayItems(
            lines: parsedLines,
            hunks: hunks,
            fileLines: sourceFileLines,
            expanded: expandedRanges,
            showRawHeaders: showRawHeaders
        )
        displayItems = items
        splitRows = EnhancedSplitDiffRow.build(from: items)
    }

    private func resolvedChange() -> GitFileChange {
        let candidates = controller.git.changes + controller.sessionChanges
        if let match = candidates.first(where: { candidate in
            let candidateAbs = InspectorPathHelper.absolutePath(for: candidate.path, projectPath: controller.projectPath)
            return candidate.path == path || candidate.path == normalizedPath || candidateAbs == absolutePath
        }) {
            return match
        }
        return GitFileChange(
            path: normalizedPath,
            oldPath: nil,
            status: .modified,
            isStaged: source == .staged,
            hasStagedChanges: source == .staged,
            hasUnstagedChanges: source == .workingTree,
            additions: nil,
            deletions: nil
        )
    }

    static func commentAnchor(for line: GitDiffLine) -> DiffCommentAnchor? {
        switch line.kind {
        case .addition:
            guard let newLine = line.newLine else { return nil }
            return DiffCommentAnchor(side: .new, lineNumber: newLine, linePreview: line.text, selectedLineIDs: [line.id])
        case .deletion:
            guard let oldLine = line.oldLine else { return nil }
            return DiffCommentAnchor(side: .old, lineNumber: oldLine, linePreview: line.text, selectedLineIDs: [line.id])
        case .context:
            guard let lineNumber = line.newLine ?? line.oldLine else { return nil }
            return DiffCommentAnchor(side: .context, lineNumber: lineNumber, linePreview: line.text, selectedLineIDs: [line.id])
        case .metadata, .hunk:
            return nil
        }
    }

    private static func commentAttachesToLine(
        _ comment: DiffReviewComment,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        guard line.kind != .metadata && line.kind != .hunk else { return false }
        let targetLine = comment.endLineNumber
        if let forcedSide {
            switch forcedSide {
            case .old:
                return comment.side == .old && line.oldLine == targetLine
            case .new:
                if comment.side == .new { return line.newLine == targetLine }
                if comment.side == .context { return line.kind == .context && (line.newLine ?? line.oldLine) == targetLine }
                return false
            case .context:
                return comment.side == .context && line.kind == .context && (line.newLine ?? line.oldLine) == targetLine
            }
        }
        switch comment.side {
        case .old:
            return line.oldLine == targetLine
        case .new:
            return line.newLine == targetLine
        case .context:
            return line.kind == .context && (line.newLine ?? line.oldLine) == targetLine
        }
    }

    private static func composerMatchesLine(
        _ anchor: DiffCommentAnchor,
        line: GitDiffLine,
        forcedSide: DiffReviewComment.Side?
    ) -> Bool {
        guard line.kind != .metadata && line.kind != .hunk else { return false }
        let targetLine = anchor.endLineNumber
        if let forcedSide {
            switch forcedSide {
            case .old:
                return anchor.side == .old && line.oldLine == targetLine
            case .new:
                if anchor.side == .new { return line.newLine == targetLine }
                if anchor.side == .context { return line.kind == .context && (line.newLine ?? line.oldLine) == targetLine }
                return false
            case .context:
                return anchor.side == .context && line.kind == .context && (line.newLine ?? line.oldLine) == targetLine
            }
        }
        switch anchor.side {
        case .old:
            return line.oldLine == targetLine
        case .new:
            return line.newLine == targetLine
        case .context:
            return line.kind == .context && (line.newLine ?? line.oldLine) == targetLine
        }
    }

    private func commentsAttachedTo(line: GitDiffLine, in anchored: [DiffReviewComment]) -> [DiffReviewComment] {
        anchored.filter { Self.commentAttachesToLine($0, line: line, forcedSide: nil) }
    }

    private func splitRowComments(
        oldLine: GitDiffLine?,
        newLine: GitDiffLine?,
        in anchored: [DiffReviewComment]
    ) -> [DiffReviewComment] {
        var result: [DiffReviewComment] = []
        var seen: Set<UUID> = []
        if let oldLine {
            for comment in anchored where Self.commentAttachesToLine(comment, line: oldLine, forcedSide: .old) {
                if seen.insert(comment.id).inserted { result.append(comment) }
            }
        }
        if let newLine {
            for comment in anchored where Self.commentAttachesToLine(comment, line: newLine, forcedSide: .new) {
                if seen.insert(comment.id).inserted { result.append(comment) }
            }
        }
        return result
    }
}

// MARK: - Selection state, snapshot & frame tracker

private struct DiffDragSelection: Equatable {
    let startLineID: Int
    let currentLineID: Int
    let startUTF16Offset: Int?
    let currentUTF16Offset: Int?
    let forcedSide: DiffReviewComment.Side?
}

private struct DiffResolvedSelectionSnapshot {
    static let empty = DiffResolvedSelectionSnapshot()

    var highlightedRowIDs: Set<Int> = []
    var charRangesByLineID: [Int: DiffUTF16Range] = [:]

    func isRowHighlighted(lineID: Int) -> Bool {
        highlightedRowIDs.contains(lineID)
    }

    func charRange(for line: GitDiffLine) -> DiffUTF16Range? {
        charRangesByLineID[line.id]
    }

    static func characterSelection(
        slice: [GitDiffLine],
        startOffset: Int,
        endOffset: Int
    ) -> DiffResolvedSelectionSnapshot {
        guard !slice.isEmpty else { return .empty }
        var ranges: [Int: DiffUTF16Range] = [:]
        var rowHighlights: Set<Int> = []

        if slice.count == 1, let single = slice.first {
            let len = (single.text as NSString).length
            let lo = min(max(0, min(startOffset, endOffset)), len)
            let hi = min(max(0, max(startOffset, endOffset)), len)
            if hi > lo {
                ranges[single.id] = DiffUTF16Range(location: lo, length: hi - lo)
            } else {
                rowHighlights.insert(single.id)
            }
            return DiffResolvedSelectionSnapshot(
                highlightedRowIDs: rowHighlights,
                charRangesByLineID: ranges
            )
        }

        for (index, line) in slice.enumerated() {
            let len = (line.text as NSString).length
            if index == 0 {
                let lo = min(max(0, startOffset), len)
                if len > lo {
                    ranges[line.id] = DiffUTF16Range(location: lo, length: len - lo)
                } else {
                    rowHighlights.insert(line.id)
                }
            } else if index == slice.count - 1 {
                let hi = min(max(0, endOffset), len)
                if hi > 0 {
                    ranges[line.id] = DiffUTF16Range(location: 0, length: hi)
                } else {
                    rowHighlights.insert(line.id)
                }
            } else {
                if len > 0 {
                    ranges[line.id] = DiffUTF16Range(location: 0, length: len)
                } else {
                    rowHighlights.insert(line.id)
                }
            }
        }
        return DiffResolvedSelectionSnapshot(
            highlightedRowIDs: rowHighlights,
            charRangesByLineID: ranges
        )
    }
}

@MainActor
private final class DiffRowFrameTracker {
    private var unifiedFrames: [Int: ClosedRange<CGFloat>] = [:]
    private var splitOldFrames: [Int: ClosedRange<CGFloat>] = [:]
    private var splitNewFrames: [Int: ClosedRange<CGFloat>] = [:]
    private var unifiedTextRects: [Int: CGRect] = [:]
    private var splitOldTextRects: [Int: CGRect] = [:]
    private var splitNewTextRects: [Int: CGRect] = [:]

    func reset() {
        unifiedFrames.removeAll(keepingCapacity: true)
        splitOldFrames.removeAll(keepingCapacity: true)
        splitNewFrames.removeAll(keepingCapacity: true)
        unifiedTextRects.removeAll(keepingCapacity: true)
        splitOldTextRects.removeAll(keepingCapacity: true)
        splitNewTextRects.removeAll(keepingCapacity: true)
    }

    func setUnified(lineID: Int, yRange: ClosedRange<CGFloat>) {
        unifiedFrames[lineID] = yRange
    }

    func setSplitOld(lineID: Int, yRange: ClosedRange<CGFloat>) {
        splitOldFrames[lineID] = yRange
    }

    func setSplitNew(lineID: Int, yRange: ClosedRange<CGFloat>) {
        splitNewFrames[lineID] = yRange
    }

    func setUnifiedTextRect(lineID: Int, rect: CGRect) {
        unifiedTextRects[lineID] = rect
    }

    func setSplitOldTextRect(lineID: Int, rect: CGRect) {
        splitOldTextRects[lineID] = rect
    }

    func setSplitNewTextRect(lineID: Int, rect: CGRect) {
        splitNewTextRects[lineID] = rect
    }

    func textRect(for lineID: Int, forcedSide: DiffReviewComment.Side?) -> CGRect? {
        switch forcedSide {
        case .none: return unifiedTextRects[lineID]
        case .old: return splitOldTextRects[lineID]
        case .new, .context: return splitNewTextRects[lineID]
        }
    }

    func lineID(atY y: CGFloat, forcedSide: DiffReviewComment.Side?) -> Int? {
        let map: [Int: ClosedRange<CGFloat>] = switch forcedSide {
        case .none: unifiedFrames
        case .old: splitOldFrames
        case .new, .context: splitNewFrames
        }
        guard !map.isEmpty else { return nil }

        if let exact = map.first(where: { $0.value.contains(y) }) {
            return exact.key
        }
        return map.min { lhs, rhs in
            let lhsMid = (lhs.value.lowerBound + lhs.value.upperBound) / 2
            let rhsMid = (rhs.value.lowerBound + rhs.value.upperBound) / 2
            return abs(lhsMid - y) < abs(rhsMid - y)
        }?.key
    }
}

// MARK: - Row subviews with clean T3-style gutter & direct text-selection commenting

private struct UnifiedDiffRowView: View {
    private static let gutterWidth: CGFloat = 76

    var line: GitDiffLine
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var selectionRange: DiffUTF16Range?
    var isCommentable: Bool
    var isRowSelected: Bool
    var hasAccentSelection: Bool
    var wrapsText: Bool
    var onTextRectChanged: (CGRect) -> Void
    var onGutterDragChanged: (CGFloat) -> Void
    var onGutterDragEnded: (CGFloat) -> Void
    var onCodeDragChanged: (CGPoint, CGPoint) -> Void
    var onCodeDragEnded: (CGPoint, CGPoint) -> Void
    var onCodeDoubleTap: (CGPoint) -> Void
    var onCodeSingleTap: () -> Void
    var onQuickComment: () -> Void
    var onAskSidecar: () -> Void
    var onCopyLine: () -> Void

    @State private var isGutterHovered = false
    @State private var isCodeHovered = false

    var body: some View {
        let attributed = DiffCodeLineRenderer.attributedText(
            line: line,
            language: language,
            wordRanges: wordRanges,
            searchMatches: searchMatches,
            activeSearchMatch: activeSearchMatch,
            selectionRange: selectionRange
        )

        HStack(alignment: .top, spacing: 0) {
            // Continuous full-height line-number gutter + diff sign (click/drag whole lines)
            HStack(alignment: .top, spacing: 0) {
                HStack(alignment: .center, spacing: 0) {
                    Text(verbatim: line.oldLine.map(String.init) ?? "")
                        .frame(width: 34, alignment: .trailing)
                        .padding(.trailing, 4)
                        .foregroundStyle(lineNumberColor)

                    Text(verbatim: line.newLine.map(String.init) ?? "")
                        .frame(width: 34, alignment: .trailing)
                        .padding(.trailing, 2)
                        .foregroundStyle(lineNumberColor)
                }
                .padding(.leading, 2)
                .padding(.vertical, 3)
                .frame(width: Self.gutterWidth, alignment: .leading)

                Text(verbatim: line.marker)
                    .frame(width: 18, alignment: .center)
                    .padding(.leading, 1)
                    .padding(.vertical, 3)
                    .foregroundStyle(DiffLineStyle.markerColor(for: line.kind))
            }
            .frame(maxHeight: .infinity, alignment: .topLeading)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0, coordinateSpace: .named("diffCanvas"))
                    .onChanged { value in
                        guard isCommentable else { return }
                        onGutterDragChanged(value.location.y)
                    }
                    .onEnded { value in
                        guard isCommentable else { return }
                        onGutterDragEnded(value.location.y)
                    }
            )
            .onHover { hovering in
                isGutterHovered = hovering
                if isCommentable {
                    if hovering {
                        NSCursor.pointingHand.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            }
            .onDisappear {
                if isGutterHovered && isCommentable {
                    isGutterHovered = false
                    NSCursor.pop()
                }
            }
            .help(isCommentable ? LocalizedStringKey("Drag text or click line numbers to comment") : "")

            Text(attributed)
                .fixedSize(horizontal: !wrapsText, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("diffCanvas"))
                } action: { rect in
                    onTextRectChanged(rect)
                }
                .padding(.vertical, 3)
                .padding(.trailing, 12)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 3, coordinateSpace: .named("diffCanvas"))
                        .onChanged { value in
                            guard isCommentable else { return }
                            onCodeDragChanged(value.startLocation, value.location)
                        }
                        .onEnded { value in
                            guard isCommentable else { return }
                            onCodeDragEnded(value.startLocation, value.location)
                        }
                )
                .highPriorityGesture(
                    SpatialTapGesture(count: 2, coordinateSpace: .named("diffCanvas"))
                        .onEnded { value in
                            guard isCommentable else { return }
                            onCodeDoubleTap(value.location)
                        }
                )
                .simultaneousGesture(
                    TapGesture(count: 1)
                        .onEnded { onCodeSingleTap() }
                )
                .onHover { hovering in
                    isCodeHovered = hovering
                    if isCommentable {
                        if hovering {
                            NSCursor.iBeam.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                }
                .onDisappear {
                    if isCodeHovered && isCommentable {
                        isCodeHovered = false
                        NSCursor.pop()
                    }
                }
        }
        .fixedSize(horizontal: false, vertical: true)
        .font(Typography.codeBlockCompact)
        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
        .background {
            HStack(spacing: 0) {
                DiffLineStyle.gutterBackground(for: line.kind, isSelected: isRowSelected)
                    .frame(width: Self.gutterWidth)
                Rectangle()
                    .fill(AppTheme.cardStroke.opacity(0.55))
                    .frame(width: 1)
                DiffLineStyle.codeBackground(for: line.kind, isSelected: isRowSelected)
            }
        }
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(DiffLineStyle.accentBarColor(for: line.kind, isSelected: hasAccentSelection))
                .frame(width: 2)
        }
        .contextMenu {
            if isCommentable {
                Button("Add comment", action: onQuickComment)
                Button("Ask Sidecar", action: onAskSidecar)
            }
            Button("Copy", action: onCopyLine)
        }
    }

    private var lineNumberColor: Color {
        if hasAccentSelection { return AppTheme.diffSelectionAccent }
        if isGutterHovered && isCommentable { return .primary.opacity(0.8) }
        return .secondary.opacity(0.58)
    }
}

private struct SplitDiffCellView: View {
    private static let gutterWidth: CGFloat = 42

    var line: GitDiffLine?
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var selectionRange: DiffUTF16Range?
    var isCommentable: Bool
    var isRowSelected: Bool
    var hasAccentSelection: Bool
    var isNewSide: Bool
    var wrapsText: Bool
    var width: CGFloat
    var onTextRectChanged: (CGRect) -> Void
    var onGutterDragChanged: (CGFloat) -> Void
    var onGutterDragEnded: (CGFloat) -> Void
    var onCodeDragChanged: (CGPoint, CGPoint) -> Void
    var onCodeDragEnded: (CGPoint, CGPoint) -> Void
    var onCodeDoubleTap: (CGPoint) -> Void
    var onCodeSingleTap: () -> Void
    var onQuickComment: () -> Void
    var onAskSidecar: () -> Void
    var onCopyLine: () -> Void

    @State private var isGutterHovered = false
    @State private var isCodeHovered = false

    var body: some View {
        if let line {
            let lineNumber = isNewSide ? line.newLine : line.oldLine
            let marker = (line.kind == .context) ? "" : line.marker
            let attributed = DiffCodeLineRenderer.attributedText(
                line: line,
                language: language,
                wordRanges: wordRanges,
                searchMatches: searchMatches,
                activeSearchMatch: activeSearchMatch,
                selectionRange: selectionRange
            )

            HStack(alignment: .top, spacing: 0) {
                HStack(alignment: .top, spacing: 0) {
                    Text(verbatim: lineNumber.map(String.init) ?? "")
                        .frame(width: 34, alignment: .trailing)
                        .padding(.leading, 2)
                        .padding(.trailing, 6)
                        .padding(.vertical, 3)
                        .frame(width: Self.gutterWidth, alignment: .trailing)
                        .foregroundStyle(lineNumberColor)

                    Text(verbatim: marker)
                        .frame(width: 16, alignment: .center)
                        .padding(.leading, 1)
                        .padding(.vertical, 3)
                        .foregroundStyle(DiffLineStyle.markerColor(for: line.kind))
                }
                .frame(maxHeight: .infinity, alignment: .topLeading)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .named("diffCanvas"))
                        .onChanged { value in
                            guard isCommentable else { return }
                            onGutterDragChanged(value.location.y)
                        }
                        .onEnded { value in
                            guard isCommentable else { return }
                            onGutterDragEnded(value.location.y)
                        }
                )
                .onHover { hovering in
                    isGutterHovered = hovering
                    if isCommentable {
                        if hovering {
                            NSCursor.pointingHand.push()
                        } else {
                            NSCursor.pop()
                        }
                    }
                }
                .onDisappear {
                    if isGutterHovered && isCommentable {
                        isGutterHovered = false
                        NSCursor.pop()
                    }
                }
                .help(isCommentable ? LocalizedStringKey("Drag text or click line numbers to comment") : "")

                Group {
                    if wrapsText {
                        codeText(attributed: attributed, fixedHorizontal: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        ScrollView(.horizontal, showsIndicators: false) {
                            codeText(attributed: attributed, fixedHorizontal: true)
                        }
                        .frame(maxWidth: .infinity, minHeight: 22, alignment: .leading)
                    }
                }
            }
            .font(Typography.codeBlockCompact)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 22, maxHeight: .infinity, alignment: .topLeading)
            .background {
                HStack(spacing: 0) {
                    DiffLineStyle.gutterBackground(for: line.kind, isSelected: isRowSelected)
                        .frame(width: Self.gutterWidth)
                    Rectangle()
                        .fill(AppTheme.cardStroke.opacity(0.55))
                        .frame(width: 1)
                    DiffLineStyle.codeBackground(for: line.kind, isSelected: isRowSelected)
                }
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(DiffLineStyle.accentBarColor(for: line.kind, isSelected: hasAccentSelection))
                    .frame(width: 2)
            }
            .contextMenu {
                if isCommentable {
                    Button("Add comment", action: onQuickComment)
                    Button("Ask Sidecar", action: onAskSidecar)
                }
                Button("Copy", action: onCopyLine)
            }
        } else {
            HStack(spacing: 0) {
                AppTheme.diffContextGutterFill
                    .frame(width: Self.gutterWidth)
                Rectangle()
                    .fill(AppTheme.cardStroke.opacity(0.55))
                    .frame(width: 1)
                Color.primary.opacity(0.018)
            }
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 22, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private func codeText(attributed: AttributedString, fixedHorizontal: Bool) -> some View {
        Text(attributed)
            .fixedSize(horizontal: fixedHorizontal, vertical: false)
            .frame(maxWidth: fixedHorizontal ? nil : .infinity, alignment: .leading)
            .onGeometryChange(for: CGRect.self) { proxy in
                proxy.frame(in: .named("diffCanvas"))
            } action: { rect in
                onTextRectChanged(rect)
            }
            .padding(.vertical, 3)
            .padding(.trailing, 8)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .named("diffCanvas"))
                    .onChanged { value in
                        guard isCommentable else { return }
                        onCodeDragChanged(value.startLocation, value.location)
                    }
                    .onEnded { value in
                        guard isCommentable else { return }
                        onCodeDragEnded(value.startLocation, value.location)
                    }
            )
            .highPriorityGesture(
                SpatialTapGesture(count: 2, coordinateSpace: .named("diffCanvas"))
                    .onEnded { value in
                        guard isCommentable else { return }
                        onCodeDoubleTap(value.location)
                    }
            )
            .simultaneousGesture(
                TapGesture(count: 1)
                    .onEnded { onCodeSingleTap() }
            )
            .onHover { hovering in
                isCodeHovered = hovering
                if isCommentable {
                    if hovering {
                        NSCursor.iBeam.push()
                    } else {
                        NSCursor.pop()
                    }
                }
            }
            .onDisappear {
                if isCodeHovered && isCommentable {
                    isCodeHovered = false
                    NSCursor.pop()
                }
            }
    }

    private var lineNumberColor: Color {
        if hasAccentSelection { return AppTheme.diffSelectionAccent }
        if isGutterHovered && isCommentable { return .primary.opacity(0.8) }
        return .secondary.opacity(0.58)
    }
}

private struct DiffPoolClearPill: View {
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            Text("Clear")
                .font(.callout)
                .foregroundStyle(isHovered ? Color.primary : Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 4.5)
                .background(
                    Capsule()
                        .fill(AppTheme.sidebarRowHighlight.opacity(isHovered ? 0.9 : 0.55))
                )
                .overlay(
                    Capsule()
                        .stroke(AppTheme.cardStroke.opacity(isHovered ? 0.7 : 0.45), lineWidth: 0.5)
                )
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct DiffPoolInsertPill: View {
    var action: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Text("Insert into Composer")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                HugeIcon(name: "arrow-up-right-01", size: 12)
            }
            .foregroundStyle(AppTheme.prominentPillText)
            .padding(.leading, 12)
            .padding(.trailing, 10)
            .padding(.vertical, 5)
            .background(
                Capsule()
                    .fill(AppTheme.prominentPillFill)
                    .opacity(isHovered ? 0.9 : 1)
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
        .onHover { isHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovered)
    }
}

private struct DiffHeaderCopyButton: View {
    var text: String
    var help: LocalizedStringKey

    @State private var didCopy = false

    var body: some View {
        DiffCircularIconButton(
            iconName: didCopy ? "checkmark-circle-01" : "copy-01",
            isActive: didCopy,
            help: help
        ) {
            WorkspaceLauncher.copyToPasteboard(text)
            didCopy = true
            Task {
                try? await Task.sleep(nanoseconds: 1_400_000_000)
                didCopy = false
            }
        }
    }
}

private struct DiffHeaderSettingsMenu: View {
    @Binding var wrapsText: Bool
    @Binding var ignoreWhitespace: Bool
    @Binding var showRawHeaders: Bool
    var allowsIgnoreWhitespace: Bool

    @State private var isHovering = false

    var body: some View {
        Menu {
            Toggle(isOn: $wrapsText) {
                Label("Text Wrap", huge: "text-align-left")
            }
            if allowsIgnoreWhitespace {
                Toggle(isOn: $ignoreWhitespace) {
                    Label("Ignore Whitespace", huge: "shrink")
                }
            }
            Divider()
            Toggle(isOn: $showRawHeaders) {
                Text("Show Raw Git Headers")
            }
        } label: {
            HugeIcon(name: "settings-02", size: 13)
                .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isHovering ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .help("Viewer settings")
        .accessibilityLabel("Viewer settings")
    }
}

private enum DiffLineStyle {
    static func foreground(for kind: GitDiffLine.Kind) -> Color {
        switch kind {
        case .metadata: return .secondary
        case .hunk: return .accentColor
        default: return .primary
        }
    }

    static func accentBarColor(for kind: GitDiffLine.Kind, isSelected: Bool = false) -> Color {
        if isSelected { return AppTheme.diffSelectionAccent }
        switch kind {
        case .addition: return AppTheme.diffAddedAccent.opacity(0.85)
        case .deletion: return AppTheme.diffRemovedAccent.opacity(0.85)
        default: return .clear
        }
    }

    static func markerColor(for kind: GitDiffLine.Kind) -> Color {
        switch kind {
        case .addition: return AppTheme.diffAddedAccent
        case .deletion: return AppTheme.diffRemovedAccent
        default: return .clear
        }
    }

    static func rowBackground(for kind: GitDiffLine.Kind) -> Color {
        codeBackground(for: kind, isSelected: false)
    }

    static func codeBackground(for kind: GitDiffLine.Kind, isSelected: Bool = false) -> Color {
        if isSelected { return AppTheme.diffSelectionFill }
        switch kind {
        case .addition: return AppTheme.diffAddedFill
        case .deletion: return AppTheme.diffRemovedFill
        case .hunk: return AppTheme.elevated
        case .metadata: return Color.primary.opacity(0.025)
        case .context: return .clear
        }
    }

    static func gutterBackground(for kind: GitDiffLine.Kind, isSelected: Bool = false) -> Color {
        if isSelected { return AppTheme.diffSelectionGutterFill }
        switch kind {
        case .addition: return AppTheme.diffAddedGutterFill
        case .deletion: return AppTheme.diffRemovedGutterFill
        case .hunk: return AppTheme.elevated
        default: return AppTheme.diffContextGutterFill
        }
    }
}

// MARK: - Scoped ⌘F handler

enum DiffFindShortcutMatcher {
    static func shouldHandle(
        charactersIgnoringModifiers: String?,
        modifierFlags: NSEvent.ModifierFlags,
        isInsideDiffView: Bool
    ) -> Bool {
        guard isInsideDiffView else { return false }
        let normalized = modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        return normalized == .command
            && charactersIgnoringModifiers?.lowercased() == "f"
    }
}

/// Intercepts `⌘F` only when keyboard focus or the last pointer interaction is
/// inside `DiffReviewView` so pressing `⌘F` elsewhere (composer, transcript,
/// or `CodeEditorTabView`) is never hijacked by the diff panel.
private struct DiffFindShortcutMonitor: NSViewRepresentable {
    var onTriggerFind: () -> Void

    func makeNSView(context: Context) -> DiffFindMonitorNSView {
        let view = DiffFindMonitorNSView()
        view.onTriggerFind = onTriggerFind
        return view
    }

    func updateNSView(_ nsView: DiffFindMonitorNSView, context: Context) {
        nsView.onTriggerFind = onTriggerFind
    }
}

private final class DiffFindMonitorNSView: NSView {
    var onTriggerFind: (() -> Void)?

    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var lastClickInside = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorsIfNeeded()
        } else {
            removeMonitors()
            lastClickInside = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeMonitors()
            lastClickInside = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installMonitorsIfNeeded() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let rectInWindow = self.convert(self.bounds, to: nil)
                self.lastClickInside = rectInWindow.contains(event.locationInWindow)
                return event
            }
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, let window = self.window, event.window === window else {
                    return event
                }
                let inside = self.isFocusInsideDiffView(in: window)
                guard DiffFindShortcutMatcher.shouldHandle(
                    charactersIgnoringModifiers: event.charactersIgnoringModifiers,
                    modifierFlags: event.modifierFlags,
                    isInsideDiffView: inside
                ) else {
                    return event
                }
                self.onTriggerFind?()
                return nil
            }
        }
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    private func isFocusInsideDiffView(in window: NSWindow) -> Bool {
        let diffRect = convert(bounds, to: nil)
        guard !diffRect.isEmpty else { return false }

        if let responderView = window.firstResponder as? NSView {
            let responderRect = responderView.convert(responderView.bounds, to: nil)
            let spansWholeWindow = responderRect.width >= window.frame.width * 0.9
            if !spansWholeWindow && !responderRect.isEmpty {
                return diffRect.intersects(responderRect)
            }
        }
        return lastClickInside
    }
}
