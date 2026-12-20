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
    @State private var visibleLines: [GitDiffLine] = []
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

    @State private var activeComposerAnchor: DiffCommentAnchor?
    @State private var composerDraft = ""
    @State private var editingCommentID: UUID?
    @State private var editingDraft = ""
    @State private var dragSelection: DiffDragSelection?
    @State private var lastAnchorLineID: Int?
    @State private var lastAnchorSide: DiffReviewComment.Side?
    @State private var hoveredComment: DiffReviewComment?
    @State private var rowFrameTracker = DiffRowFrameTracker()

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
        return InspectorPathHelper.normalizedDiffPath(for: rawFilePath, projectPath: controller.projectPath)
    }

    private var anchoredComments: [DiffReviewComment] {
        guard let normalizedPath, !controller.diffComments.isEmpty else { return [] }
        return DiffCommentFormatter.partition(
            comments: controller.diffComments,
            diffLines: visibleLines,
            filePath: normalizedPath,
            source: .sessionWrite
        ).anchored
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

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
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
                        anchoredComments: anchoredComments,
                        activeMatch: activeMatch
                    )
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .onChange(of: activeComposerAnchor) { _, anchor in
                    syncActiveDiffSelection(anchor: anchor)
                }
                .onDisappear {
                    state.annotationSurfaces.activeDiffSelection = nil
                }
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
                .onChange(of: effectiveLayout) { _, _ in
                    rowFrameTracker.reset()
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
            }
            .background(AppTheme.background)
            .onChange(of: wrapsText) { _, _ in
                rowFrameTracker.reset()
            }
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
        anchoredComments: [DiffReviewComment],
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
                            anchoredComments: anchoredComments,
                            activeMatch: activeMatch
                        )
                    case .split:
                        splitDiffView(
                            availableWidth: availableWidth,
                            anchoredComments: anchoredComments,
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
        anchoredComments: [DiffReviewComment],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let language = syntaxLanguage
        let selectionSnapshot = resolvedSelectionSnapshot(for: nil)
        let canComment = normalizedPath != nil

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
                        let isCommentable = DiffCommentAttachment.commentAnchor(for: line) != nil
                        let lineComments = anchoredComments.isEmpty
                            ? []
                            : DiffCommentAttachment.commentsAttachedTo(line: line, in: anchoredComments)
                        let showComposer = canComment && (activeComposerAnchor.map {
                            DiffCommentAttachment.composerMatchesLine($0, line: line, forcedSide: nil)
                        } ?? false)
                        let lineSelectionRange = selectionSnapshot.charRange(for: line)
                        let isRowSelected = selectionSnapshot.isRowHighlighted(lineID: line.id)
                        let hasAccentSelection = isRowSelected || lineSelectionRange != nil
                        let lineMatches = cachedSearchMatchesByLine[line.id] ?? []
                        let lineActive = (activeMatch?.lineID == line.id) ? activeMatch : nil

                        InteractiveUnifiedDiffRowView(
                            line: line,
                            language: language,
                            wordRanges: wordHighlights[line.id] ?? [],
                            searchMatches: lineMatches,
                            activeSearchMatch: lineActive,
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
                            onQuickComment: canComment ? {
                                handleGutterDragEnded(startLineID: line.id, locationY: 0, forcedSide: nil, forceSingleLine: true)
                            } : nil,
                            onAskSidecar: canComment ? {
                                askSidecarForLine(line, forcedSide: nil)
                            } : nil,
                            onCopyLine: {
                                copySelectionOrLine(line, isSelected: hasAccentSelection)
                            }
                        )
                        .equatable()
                        .frame(minWidth: viewportWidth, alignment: .leading)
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
                                width: viewportWidth
                            )
                        }
                    }
                }
            }
            .coordinateSpace(name: DiffInteractiveCanvas.coordinateSpaceName)
            .padding(.bottom, 16)
            .frame(minWidth: viewportWidth, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: [.bottom])
        .background(AppTheme.background)
    }

    private func splitDiffView(
        availableWidth: CGFloat,
        anchoredComments: [DiffReviewComment],
        activeMatch: DiffSearchMatch?
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let columnWidth = max(0, (viewportWidth - 1) / 2)
        let language = syntaxLanguage
        let oldSelectionSnapshot = resolvedSelectionSnapshot(for: .old)
        let newSelectionSnapshot = resolvedSelectionSnapshot(for: .new)
        let canComment = normalizedPath != nil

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
                        let rowComments = anchoredComments.isEmpty
                            ? []
                            : DiffCommentAttachment.splitRowComments(oldLine: oldLine, newLine: newLine, in: anchoredComments)
                        let showComposer = canComment && (activeComposerAnchor.map { anchor in
                            let oldMatch = oldLine.map { DiffCommentAttachment.composerMatchesLine(anchor, line: $0, forcedSide: .old) } ?? false
                            let newMatch = newLine.map { DiffCommentAttachment.composerMatchesLine(anchor, line: $0, forcedSide: .new) } ?? false
                            return oldMatch || newMatch
                        } ?? false)
                        let oldCharRange = oldLine.flatMap { oldSelectionSnapshot.charRange(for: $0) }
                        let oldRowSelected = oldLine.map { oldSelectionSnapshot.isRowHighlighted(lineID: $0.id) } ?? false
                        let newCharRange = newLine.flatMap { newSelectionSnapshot.charRange(for: $0) }
                        let newRowSelected = newLine.map { newSelectionSnapshot.isRowHighlighted(lineID: $0.id) } ?? false
                        let oldMatches = oldLine.flatMap { cachedSearchMatchesByLine[$0.id] } ?? []
                        let newMatches = newLine.flatMap { cachedSearchMatchesByLine[$0.id] } ?? []
                        let oldActive = (oldLine != nil && activeMatch?.lineID == oldLine?.id) ? activeMatch : nil
                        let newActive = (newLine != nil && activeMatch?.lineID == newLine?.id) ? activeMatch : nil

                        HStack(alignment: .top, spacing: 0) {
                            splitCell(
                                line: oldLine,
                                language: language,
                                searchMatches: oldMatches,
                                activeSearchMatch: oldActive,
                                selectionRange: oldCharRange,
                                isRowSelected: oldRowSelected,
                                forcedSide: .old,
                                columnWidth: columnWidth,
                                canComment: canComment
                            )
                            Rectangle()
                                .fill(AppTheme.cardStroke.opacity(0.55))
                                .frame(width: 1)
                            splitCell(
                                line: newLine,
                                language: language,
                                searchMatches: newMatches,
                                activeSearchMatch: newActive,
                                selectionRange: newCharRange,
                                isRowSelected: newRowSelected,
                                forcedSide: .new,
                                columnWidth: columnWidth,
                                canComment: canComment
                            )
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: viewportWidth, alignment: .leading)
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
                                width: viewportWidth
                            )
                        }
                    }
                }
            }
            .coordinateSpace(name: DiffInteractiveCanvas.coordinateSpaceName)
            .padding(.bottom, 16)
            .frame(width: viewportWidth, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: [.bottom])
        .background(AppTheme.background)
    }

    private func splitCell(
        line: GitDiffLine?,
        language: SyntaxLanguage,
        searchMatches: [DiffSearchMatch],
        activeSearchMatch: DiffSearchMatch?,
        selectionRange: DiffUTF16Range?,
        isRowSelected: Bool,
        forcedSide: DiffReviewComment.Side,
        columnWidth: CGFloat,
        canComment: Bool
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
            width: columnWidth,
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
            onQuickComment: canComment ? {
                if let line { handleGutterDragEnded(startLineID: line.id, locationY: 0, forcedSide: forcedSide, forceSingleLine: true) }
            } : nil,
            onAskSidecar: canComment ? {
                if let line { askSidecarForLine(line, forcedSide: forcedSide) }
            } : nil,
            onCopyLine: {
                if let line { copySelectionOrLine(line, isSelected: hasAccent) }
            }
        )
        .equatable()
    }

    // MARK: - Selection & Inline Review Comments

    private func commentThreadLane(
        comments: [DiffReviewComment],
        composerAnchor: DiffCommentAnchor?,
        width: CGFloat
    ) -> some View {
        DiffCommentThreadLane(width: width) {
            ForEach(comments) { comment in
                commentCardOrEditor(comment)
            }
            if let composerAnchor, let normalizedPath {
                inlineAddComposer(for: composerAnchor, filePath: normalizedPath)
            }
        }
    }

    @ViewBuilder
    private func commentCardOrEditor(_ comment: DiffReviewComment) -> some View {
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

    private func inlineAddComposer(for anchor: DiffCommentAnchor, filePath: String) -> some View {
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
                        filePath: filePath,
                        diffSource: .sessionWrite,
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
                    filePath: filePath,
                    source: .sessionWrite,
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

    private func orderedCodeLines(forcedSide: DiffReviewComment.Side?) -> [GitDiffLine] {
        DiffSelectionController.orderedCodeLines(
            visibleLines: visibleLines,
            splitRows: splitRows,
            forcedSide: forcedSide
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

    private func askSidecarForLine(_ line: GitDiffLine, forcedSide: DiffReviewComment.Side?) {
        guard let normalizedPath,
              let snap = DiffSelectionController.sidecarSnapshot(
                for: line,
                filePath: normalizedPath,
                source: .sessionWrite,
                forcedSide: forcedSide
              ) else { return }
        Task {
            await state.sendSelection(snap, note: nil, to: .sidecar)
        }
    }

    private func syncActiveDiffSelection(anchor: DiffCommentAnchor?) {
        guard let normalizedPath else {
            state.annotationSurfaces.activeDiffSelection = nil
            return
        }
        state.annotationSurfaces.activeDiffSelection = DiffSelectionController.activeDiffSnapshot(
            for: anchor,
            filePath: normalizedPath,
            source: .sessionWrite
        )
    }

    private func commentPoolArea(effectiveLayout: DiffLayoutMode) -> some View {
        PendingAnnotationsTrayView(
            state: state,
            controller: controller,
            origin: .inspectorTab,
            usesFloatingGlassChrome: true,
            onSelectAnnotation: { annotation in
                if let comment = annotation.asDiffComment,
                   let normalizedPath,
                   comment.filePath == normalizedPath && comment.source == .sessionWrite,
                   let matchingLine = visibleLines.first(where: {
                       DiffCommentAttachment.commentAttachesToLine(comment, line: $0, forcedSide: nil)
                   }) {
                    scrollToLine(matchingLine.id, layout: effectiveLayout)
                    return
                }
                state.jumpToAnnotation(annotation)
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

    // MARK: - Background Parsing & Search

    private struct ParsedToolDiffPayload: Sendable {
        let displayItems: [DiffDisplayItem]
        let visibleLines: [GitDiffLine]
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
            rowFrameTracker.reset()
            dismissInlineEditors()
            displayItems = []
            visibleLines = []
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
            let visibleLines: [GitDiffLine] = displayItems.compactMap { item in
                guard case .line(let line) = item else { return nil }
                return line
            }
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
                visibleLines: visibleLines,
                splitRows: splitRows,
                hunks: hunks,
                hunksByID: hunksByID,
                wordHighlights: wordHighlights,
                totalAdditions: additions,
                totalDeletions: deletions
            )
        }.value

        guard !Task.isCancelled else { return }
        rowFrameTracker.reset()
        parsedTaskKey = key
        displayItems = payload.displayItems
        visibleLines = payload.visibleLines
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
