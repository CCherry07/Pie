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
        GeometryReader { geometry in
            let availableWidth = geometry.size.width
            let effectiveLayout = effectiveLayoutMode(for: availableWidth)
            let isSplitFallback = layoutMode == .split && availableWidth < AppState.minSplitDiffInspectorWidth
            let partition = commentPartition
            let matches = searchMatches
            let activeMatch = activeSearchMatch

            VStack(spacing: 0) {
                headerRow
                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                controlsBar(
                    isSplitFallback: isSplitFallback,
                    effectiveLayout: effectiveLayout
                )
                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                if isFindVisible {
                    DiffFindBarView(
                        query: $findQuery,
                        matchCount: matches.count,
                        currentMatchIndex: min(currentMatchIndex, max(0, matches.count - 1)),
                        onPrevious: { stepSearchMatch(by: -1, matches: matches, layout: effectiveLayout) },
                        onNext: { stepSearchMatch(by: 1, matches: matches, layout: effectiveLayout) },
                        onClose: closeFind
                    )
                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)
                }

                if let hunkError {
                    BannerView(
                        level: .warning,
                        title: "Hunk operation failed",
                        verbatimMessage: hunkError,
                        onDismiss: { self.hunkError = nil }
                    )
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)
                }

                if !partition.stale.isEmpty {
                    staleCommentsBanner(partition.stale)
                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)
                }

                contentArea(
                    availableWidth: availableWidth,
                    effectiveLayout: effectiveLayout,
                    anchoredComments: partition.anchored,
                    matches: matches,
                    activeMatch: activeMatch
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaBar(edge: .bottom, spacing: 0) {
                    if !controller.diffComments.isEmpty {
                        commentPoolBar
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            }
            .animation(.easeInOut(duration: 0.16), value: controller.diffComments.count)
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

    // MARK: - Top bars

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

            Button {
                toggleFind()
            } label: {
                HugeIcon(name: "search-01", size: 13)
                    .foregroundStyle(isFindVisible ? Color.accentColor : Color.secondary)
            }
            .buttonStyle(.borderless)
            .help("Find in Diff (⌘F)")
            .accessibilityLabel("Find in Diff (⌘F)")

            Button {
                state.openInspectorTab(.file(path: absolutePath), line: nil)
            } label: {
                HugeIcon(name: "note-01", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Edit file")
            .accessibilityLabel("Edit file")

            CopyButton(
                text: normalizedPath,
                help: "Copy Relative Path"
            )

            Button {
                WorkspaceLauncher.reveal(absolutePath)
            } label: {
                HugeIcon(name: "folder-02", size: 13)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.secondary)
            .help("Reveal in Finder")
            .accessibilityLabel("Reveal in Finder")

            Menu {
                Toggle(isOn: $wrapsText) {
                    Label("Text Wrap", huge: "text-align-left")
                }
                if source != .sessionWrite {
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
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Viewer settings")
            .accessibilityLabel("Viewer settings")
        }
        .padding(.horizontal, 12)
        .frame(height: 30)
        .background(AppTheme.background)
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
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(AppTheme.elevated)
    }

    private var sourcePicker: some View {
        Picker("Diff source", selection: sourceBinding) {
            Text("Working Tree").tag(DiffSource.workingTree)
            Text("Staged").tag(DiffSource.staged)
            Text("Session Write").tag(DiffSource.sessionWrite)
        }
        .pickerStyle(.segmented)
        .controlSize(.small)
        .labelsHidden()
        .fixedSize(horizontal: true, vertical: false)
    }

    private func rightControlsGroup(
        isSplitFallback: Bool,
        effectiveLayout: DiffLayoutMode
    ) -> some View {
        HStack(spacing: 8) {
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
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(AppTheme.sidebarRowHighlight, in: Capsule())
                }
                .buttonStyle(.plain)
                .fixedSize()
            }

            if hunks.count > 1 {
                HStack(spacing: 2) {
                    Button {
                        stepHunk(by: -1, layout: effectiveLayout)
                    } label: {
                        HugeIcon(name: "arrow-up-01", size: 11)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Previous hunk")
                    .accessibilityLabel("Previous hunk")

                    Text(verbatim: "\(min(currentHunkIndex + 1, hunks.count))/\(hunks.count)")
                        .font(.system(size: 10.5).monospacedDigit())
                        .foregroundStyle(.tertiary)
                        .fixedSize()

                    Button {
                        stepHunk(by: 1, layout: effectiveLayout)
                    } label: {
                        HugeIcon(name: "arrow-down-01", size: 11)
                            .foregroundStyle(.secondary)
                            .frame(width: 20, height: 20)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Next hunk")
                    .accessibilityLabel("Next hunk")
                }
                .padding(.horizontal, 3)
                .background(AppTheme.sidebarRowHighlight.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            layoutPickerGroup(isSplitFallback: isSplitFallback)
        }
    }

    private func layoutPickerGroup(isSplitFallback: Bool) -> some View {
        HStack(spacing: 5) {
            Picker("Diff layout", selection: layoutModeBinding) {
                Text("Unified").tag(DiffLayoutMode.unified)
                Text("Split").tag(DiffLayoutMode.split)
            }
            .pickerStyle(.segmented)
            .controlSize(.small)
            .labelsHidden()
            .fixedSize(horizontal: true, vertical: false)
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
        VStack(alignment: .leading, spacing: 0) {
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
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background(Color.orange.opacity(0.08))

            if showsStaleComments {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(staleComments) { comment in
                        commentCardOrEditor(comment, isStale: true)
                    }
                }
                .padding(.vertical, 4)
                .background(AppTheme.background)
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
                        let anchor = Self.commentAnchor(for: line)
                        let lineComments = comments(for: anchor, in: anchoredComments)

                        UnifiedDiffRowView(
                            line: line,
                            language: language,
                            wordRanges: wordHighlights[line.id] ?? [],
                            searchMatches: matches,
                            activeSearchMatch: activeMatch,
                            anchor: anchor,
                            wrapsText: wrapsText,
                            onAddComment: { openAddComposer(for: $0) }
                        )
                        .frame(minWidth: viewportWidth, alignment: .leading)
                        .id(item.id)

                        if !lineComments.isEmpty || (anchor != nil && activeComposerAnchor == anchor) {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(lineComments) { comment in
                                    commentCardOrEditor(comment, isStale: false)
                                }
                                if let anchor, activeComposerAnchor == anchor {
                                    inlineAddComposer(for: anchor)
                                }
                            }
                            .frame(width: viewportWidth, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.bottom, contentBottomPadding)
            .frame(minWidth: viewportWidth, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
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
                        let oldAnchor = oldLine.flatMap(Self.commentAnchor(for:))
                        let newAnchor = newLine.flatMap(Self.commentAnchor(for:))
                        let rowComments = splitRowComments(
                            oldAnchor: oldAnchor,
                            newAnchor: newAnchor,
                            in: anchoredComments
                        )
                        let showComposer = activeComposerAnchor != nil
                            && (oldAnchor == activeComposerAnchor || newAnchor == activeComposerAnchor)

                        HStack(alignment: .top, spacing: 0) {
                            SplitDiffCellView(
                                line: oldLine,
                                language: language,
                                wordRanges: oldLine.flatMap { wordHighlights[$0.id] } ?? [],
                                searchMatches: matches,
                                activeSearchMatch: activeMatch,
                                anchor: oldAnchor,
                                isNewSide: false,
                                wrapsText: wrapsText,
                                width: columnWidth,
                                onAddComment: { openAddComposer(for: $0) }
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
                                anchor: newAnchor,
                                isNewSide: true,
                                wrapsText: wrapsText,
                                width: columnWidth,
                                onAddComment: { openAddComposer(for: $0) }
                            )
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: viewportWidth, alignment: .leading)
                        .id(row.id)

                        if !rowComments.isEmpty || showComposer {
                            VStack(alignment: .leading, spacing: 0) {
                                ForEach(rowComments) { comment in
                                    commentCardOrEditor(comment, isStale: false)
                                }
                                if let composerAnchor = activeComposerAnchor, showComposer {
                                    inlineAddComposer(for: composerAnchor)
                                }
                            }
                            .frame(width: viewportWidth, alignment: .leading)
                        }
                    }
                }
            }
            .padding(.bottom, contentBottomPadding)
            .frame(width: viewportWidth, alignment: .leading)
        }
        .scrollEdgeEffectStyle(.soft, for: .bottom)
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
                pendingRevertHunk = target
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

    @ViewBuilder
    private func commentCardOrEditor(_ comment: DiffReviewComment, isStale: Bool) -> some View {
        if editingCommentID == comment.id {
            DiffCommentComposer(
                side: comment.side,
                lineNumber: comment.lineNumber,
                isEditing: true,
                text: $editingDraft,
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
                    controller.deleteDiffComment(id: comment.id)
                }
            )
        }
    }

    private func inlineAddComposer(for anchor: DiffCommentAnchor) -> some View {
        DiffCommentComposer(
            side: anchor.side,
            lineNumber: anchor.lineNumber,
            isEditing: false,
            text: $composerDraft,
            onSubmit: {
                let trimmed = composerDraft.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !trimmed.isEmpty else { return }
                controller.addDiffComment(
                    filePath: normalizedPath,
                    source: source,
                    side: anchor.side,
                    lineNumber: anchor.lineNumber,
                    linePreview: anchor.linePreview,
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

    private func dismissInlineEditors() {
        activeComposerAnchor = nil
        composerDraft = ""
        editingCommentID = nil
        editingDraft = ""
    }

    // MARK: - Bottom comment pool bar

    private var commentPoolBar: some View {
        let count = controller.diffComments.count
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) {
                commentPoolCountLabel(count)
                Spacer(minLength: 8)
                commentPoolClearButton
                commentPoolInsertButton
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    commentPoolCountLabel(count)
                    Spacer(minLength: 4)
                    commentPoolClearButton
                }
                HStack(spacing: 0) {
                    Spacer(minLength: 0)
                    commentPoolInsertButton
                }
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 8)
        .padding(.vertical, 7)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            interactive: true,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }

    private func commentPoolCountLabel(_ count: Int) -> some View {
        Text(pendingCountLabel(count))
            .font(.callout.weight(.medium).monospacedDigit())
            .foregroundStyle(.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
    }

    private var commentPoolClearButton: some View {
        Button("Clear") {
            for id in controller.diffComments.map(\.id) {
                controller.deleteDiffComment(id: id)
            }
            dismissInlineEditors()
        }
        .buttonStyle(.borderless)
        .font(.callout)
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var commentPoolInsertButton: some View {
        Button {
            insertCommentsIntoComposer()
        } label: {
            Text("Insert into Composer")
                .font(.callout.weight(.medium))
                .foregroundStyle(AppTheme.prominentPillText)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .padding(.vertical, 5)
                .background(AppTheme.prominentPillFill, in: Capsule())
        }
        .buttonStyle(.plain)
        .fixedSize(horizontal: true, vertical: false)
    }

    private func pendingCountLabel(_ count: Int) -> String {
        count == 1
            ? L10n.string("1 comment ready")
            : L10n.string("\(count) comments ready")
    }

    private func insertCommentsIntoComposer() {
        let count = controller.consumeDiffCommentsToComposer()
        guard count > 0 else { return }
        dismissInlineEditors()
        // Focus composer without ever auto-sending the inserted review comments.
        state.run(.focusComposer)
        let message = count == 1
            ? L10n.string("Inserted 1 comment into composer")
            : L10n.string("Inserted \(count) comments into composer")
        state.showToast(
            message,
            actionTitle: L10n.string("Undo"),
            duration: 5.0
        ) { [weak controller] in
            controller?.undoLastConsumedDiffComments()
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
            return DiffCommentAnchor(side: .new, lineNumber: newLine, linePreview: line.text)
        case .deletion:
            guard let oldLine = line.oldLine else { return nil }
            return DiffCommentAnchor(side: .old, lineNumber: oldLine, linePreview: line.text)
        case .context:
            guard let lineNumber = line.newLine ?? line.oldLine else { return nil }
            return DiffCommentAnchor(side: .context, lineNumber: lineNumber, linePreview: line.text)
        case .metadata, .hunk:
            return nil
        }
    }

    private func comments(for anchor: DiffCommentAnchor?, in anchored: [DiffReviewComment]) -> [DiffReviewComment] {
        guard let anchor else { return [] }
        return anchored.filter { $0.side == anchor.side && $0.lineNumber == anchor.lineNumber }
    }

    private func splitRowComments(
        oldAnchor: DiffCommentAnchor?,
        newAnchor: DiffCommentAnchor?,
        in anchored: [DiffReviewComment]
    ) -> [DiffReviewComment] {
        if let oldAnchor, oldAnchor == newAnchor {
            return comments(for: oldAnchor, in: anchored)
        }
        return comments(for: oldAnchor, in: anchored) + comments(for: newAnchor, in: anchored)
    }
}

// MARK: - Row subviews with localized hover state

private struct UnifiedDiffRowView: View {
    var line: GitDiffLine
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var anchor: DiffCommentAnchor?
    var wrapsText: Bool
    var onAddComment: (DiffCommentAnchor) -> Void

    @State private var isHovered = false

    var body: some View {
        let attributed = DiffCodeLineRenderer.attributedText(
            line: line,
            language: language,
            wordRanges: wordRanges,
            searchMatches: searchMatches,
            activeSearchMatch: activeSearchMatch
        )

        HStack(alignment: .firstTextBaseline, spacing: 0) {
            DiffCommentActionGutter(anchor: anchor, isVisible: isHovered, onAddComment: onAddComment)
                .background(DiffLineStyle.gutterBackground(for: line.kind))

            Text(verbatim: line.oldLine.map(String.init) ?? "")
                .frame(width: 38, alignment: .trailing)
                .padding(.trailing, 6)
                .foregroundStyle(.tertiary)
                .background(DiffLineStyle.gutterBackground(for: line.kind))

            Text(verbatim: line.newLine.map(String.init) ?? "")
                .frame(width: 38, alignment: .trailing)
                .padding(.trailing, 6)
                .foregroundStyle(.tertiary)
                .background(DiffLineStyle.gutterBackground(for: line.kind))

            Text(verbatim: line.marker)
                .frame(width: 16, alignment: .center)
                .foregroundStyle(DiffLineStyle.markerColor(for: line.kind))

            Text(attributed)
                .fixedSize(horizontal: !wrapsText, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
                .textSelection(.enabled)
        }
        .padding(.leading, 2)
        .font(Typography.codeBlockCompact)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .background(DiffLineStyle.rowBackground(for: line.kind))
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(DiffLineStyle.accentBarColor(for: line.kind))
                .frame(width: 2)
        }
        .onHover { isHovered = $0 }
    }
}

private struct SplitDiffCellView: View {
    var line: GitDiffLine?
    var language: SyntaxLanguage
    var wordRanges: [DiffUTF16Range]
    var searchMatches: [DiffSearchMatch]
    var activeSearchMatch: DiffSearchMatch?
    var anchor: DiffCommentAnchor?
    var isNewSide: Bool
    var wrapsText: Bool
    var width: CGFloat
    var onAddComment: (DiffCommentAnchor) -> Void

    @State private var isHovered = false

    var body: some View {
        if let line {
            let lineNumber = isNewSide ? line.newLine : line.oldLine
            let marker = (line.kind == .context) ? "" : line.marker
            let attributed = DiffCodeLineRenderer.attributedText(
                line: line,
                language: language,
                wordRanges: wordRanges,
                searchMatches: searchMatches,
                activeSearchMatch: activeSearchMatch
            )

            HStack(alignment: wrapsText ? .firstTextBaseline : .top, spacing: 0) {
                DiffCommentActionGutter(anchor: anchor, isVisible: isHovered, onAddComment: onAddComment)
                    .background(DiffLineStyle.gutterBackground(for: line.kind))

                Text(verbatim: lineNumber.map(String.init) ?? "")
                    .frame(width: 36, alignment: .trailing)
                    .padding(.trailing, 5)
                    .foregroundStyle(.tertiary)
                    .background(DiffLineStyle.gutterBackground(for: line.kind))

                Text(verbatim: marker)
                    .frame(width: 14, alignment: .center)
                    .foregroundStyle(DiffLineStyle.markerColor(for: line.kind))

                if wrapsText {
                    Text(attributed)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                        .textSelection(.enabled)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(attributed)
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.trailing, 8)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                }
            }
            .padding(.leading, 2)
            .font(Typography.codeBlockCompact)
            .padding(.vertical, 1)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 20, maxHeight: .infinity, alignment: .topLeading)
            .background(DiffLineStyle.rowBackground(for: line.kind))
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(DiffLineStyle.accentBarColor(for: line.kind))
                    .frame(width: 2)
            }
            .onHover { isHovered = $0 }
        } else {
            Color.primary.opacity(0.025)
                .frame(width: width, alignment: .leading)
                .frame(minHeight: 20, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

private struct DiffCommentActionGutter: View {
    var anchor: DiffCommentAnchor?
    var isVisible: Bool
    var onAddComment: (DiffCommentAnchor) -> Void

    var body: some View {
        Group {
            if let anchor {
                Button {
                    onAddComment(anchor)
                } label: {
                    HugeIcon(name: "add-01", size: 11)
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(AppTheme.sidebarRowHighlight.opacity(isVisible ? 1 : 0))
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .opacity(isVisible ? 1 : 0)
                .help("Add comment")
                .accessibilityLabel("Add comment")
            } else {
                Color.clear.frame(width: 18, height: 18)
            }
        }
        .frame(width: 22, alignment: .center)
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

    static func accentBarColor(for kind: GitDiffLine.Kind) -> Color {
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
        switch kind {
        case .addition: return AppTheme.diffAddedFill
        case .deletion: return AppTheme.diffRemovedFill
        case .hunk: return AppTheme.elevated
        case .metadata: return Color.primary.opacity(0.025)
        case .context: return .clear
        }
    }

    static func gutterBackground(for kind: GitDiffLine.Kind) -> Color {
        switch kind {
        case .addition: return AppTheme.diffAddedFill
        case .deletion: return AppTheme.diffRemovedFill
        case .hunk: return AppTheme.elevated
        default: return Color.primary.opacity(0.02)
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
