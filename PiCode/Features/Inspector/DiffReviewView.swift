//
//  DiffReviewView.swift
//  PiCode
//
//  Self-owned Unified / Split diff viewer with source switching, low-saturation
//  diff highlighting, inline line-level review comments, stale-comment notice,
//  and a bottom pool bar that inserts formatted comments into the composer
//  (never auto-sends) with an undoable toast.
//

import SwiftUI

struct DiffReviewView: View {
    var path: String
    var source: DiffSource
    var controller: PiSessionController
    @Bindable var state: AppState
    @Binding var wrapsText: Bool

    @AppStorage("inspectorDiffLayoutMode") private var layoutModeRaw = DiffLayoutMode.unified.rawValue

    @State private var diffText: String?
    @State private var parsedLines: [GitDiffLine] = []
    @State private var splitRows: [SplitDiffRow] = []
    @State private var loadedSourcePathKey: String?
    @State private var isLoading = true
    @State private var showsStaleComments = false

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

    private var commentPartition: (anchored: [DiffReviewComment], stale: [DiffReviewComment]) {
        DiffCommentFormatter.partition(
            comments: controller.diffComments,
            diffLines: parsedLines,
            filePath: normalizedPath,
            source: source
        )
    }

    private var sourcePathKey: String {
        "\(ObjectIdentifier(controller))::\(source.rawValue)::\(normalizedPath)"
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

            VStack(spacing: 0) {
                headerRow
                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)
                controlsBar(isSplitFallback: isSplitFallback)
                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                if !partition.stale.isEmpty {
                    staleCommentsBanner(partition.stale)
                    Rectangle()
                        .fill(AppTheme.cardStroke)
                        .frame(height: 1)
                }

                contentArea(
                    availableWidth: availableWidth,
                    effectiveLayout: effectiveLayout,
                    anchoredComments: partition.anchored
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .background(AppTheme.background)
            .overlay(alignment: .bottom) {
                if !controller.diffComments.isEmpty {
                    commentPoolBar
                        .padding(.horizontal, 12)
                        .padding(.bottom, 12)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.16), value: controller.diffComments.count)
        }
        .task(id: reloadToken) {
            await loadDiff()
        }
        .onChange(of: source) { _, _ in
            dismissInlineEditors()
            showsStaleComments = false
        }
        .onChange(of: path) { _, _ in
            dismissInlineEditors()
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

            Spacer(minLength: 4)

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
        .frame(height: 28)
        .background(AppTheme.background)
    }

    private func controlsBar(isSplitFallback: Bool) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                sourcePicker
                Spacer(minLength: 8)
                layoutPickerGroup(isSplitFallback: isSplitFallback)
            }
            VStack(alignment: .leading, spacing: 6) {
                sourcePicker
                HStack(spacing: 8) {
                    layoutPickerGroup(isSplitFallback: isSplitFallback)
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
        anchoredComments: [DiffReviewComment]
    ) -> some View {
        if isLoading {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if parsedLines.isEmpty {
            EmptyStateView(
                systemImage: "note-01",
                title: "No text diff",
                message: emptyMessage
            )
        } else {
            switch effectiveLayout {
            case .unified:
                unifiedDiffView(availableWidth: availableWidth, anchoredComments: anchoredComments)
            case .split:
                splitDiffView(availableWidth: availableWidth, anchoredComments: anchoredComments)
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

    // MARK: - Unified layout

    private func unifiedDiffView(
        availableWidth: CGFloat,
        anchoredComments: [DiffReviewComment]
    ) -> some View {
        let contentBottomPadding: CGFloat = controller.diffComments.isEmpty ? 12 : 68
        let viewportWidth = max(0, availableWidth)

        return ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(parsedLines) { line in
                    let anchor = Self.commentAnchor(for: line)
                    let lineComments = comments(for: anchor, in: anchoredComments)

                    UnifiedDiffRowView(
                        line: line,
                        anchor: anchor,
                        wrapsText: wrapsText,
                        onAddComment: { openAddComposer(for: $0) }
                    )
                    .frame(minWidth: viewportWidth, alignment: .leading)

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
            .padding(.bottom, contentBottomPadding)
            .frame(minWidth: viewportWidth, alignment: .leading)
        }
    }

    // MARK: - Split layout

    private func splitDiffView(
        availableWidth: CGFloat,
        anchoredComments: [DiffReviewComment]
    ) -> some View {
        let viewportWidth = max(0, availableWidth)
        let columnWidth = max(0, (viewportWidth - 1) / 2)
        let contentBottomPadding: CGFloat = controller.diffComments.isEmpty ? 12 : 68

        return ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(splitRows) { row in
                    switch row.kind {
                    case .metadata(let line), .hunk(let line):
                        splitBannerRow(line: line, width: viewportWidth)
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
                                anchor: newAnchor,
                                isNewSide: true,
                                wrapsText: wrapsText,
                                width: columnWidth,
                                onAddComment: { openAddComposer(for: $0) }
                            )
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(width: viewportWidth, alignment: .leading)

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
    }

    private func splitBannerRow(line: GitDiffLine, width: CGFloat) -> some View {
        Text(line.text)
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
        .background(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(AppTheme.elevated)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(AppTheme.cardStroke, lineWidth: 1)
        )
        .shadow(color: AppTheme.composerShadow, radius: 10, y: 4)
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

    // MARK: - Loading & styling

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
        let result = await controller.diff(for: resolvedChange(), source: source)
        guard !Task.isCancelled, sourcePathKey == currentKey else { return }
        if diffText != result || loadedSourcePathKey != currentKey {
            diffText = result
            if result.isEmpty {
                parsedLines = []
                splitRows = []
            } else {
                let parsed = InspectorArtifactRendering.parseDiff(result)
                parsedLines = parsed
                splitRows = DiffCommentFormatter.pairSplitRows(parsed)
            }
        }
        loadedSourcePathKey = currentKey
        isLoading = false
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
    var anchor: DiffCommentAnchor?
    var wrapsText: Bool
    var onAddComment: (DiffCommentAnchor) -> Void

    @State private var isHovered = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            DiffCommentActionGutter(anchor: anchor, isVisible: isHovered, onAddComment: onAddComment)
                .background(DiffLineStyle.gutterBackground(for: line.kind))

            Text(line.oldLine.map(String.init) ?? "")
                .frame(width: 40, alignment: .trailing)
                .padding(.trailing, 6)
                .foregroundStyle(.tertiary)
                .background(DiffLineStyle.gutterBackground(for: line.kind))

            Text(line.newLine.map(String.init) ?? "")
                .frame(width: 40, alignment: .trailing)
                .padding(.trailing, 6)
                .foregroundStyle(.tertiary)
                .background(DiffLineStyle.gutterBackground(for: line.kind))

            Text(line.marker)
                .frame(width: 16, alignment: .center)
                .foregroundStyle(DiffLineStyle.markerColor(for: line.kind))

            Text(line.text)
                .foregroundStyle(DiffLineStyle.foreground(for: line.kind))
                .fixedSize(horizontal: !wrapsText, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 12)
                .textSelection(.enabled)
        }
        .font(Typography.codeBlockCompact)
        .frame(maxWidth: .infinity, minHeight: 20, alignment: .leading)
        .background(DiffLineStyle.rowBackground(for: line.kind))
        .onHover { isHovered = $0 }
    }
}

private struct SplitDiffCellView: View {
    var line: GitDiffLine?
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
            HStack(alignment: wrapsText ? .firstTextBaseline : .top, spacing: 0) {
                DiffCommentActionGutter(anchor: anchor, isVisible: isHovered, onAddComment: onAddComment)
                    .background(DiffLineStyle.gutterBackground(for: line.kind))

                Text(lineNumber.map(String.init) ?? "")
                    .frame(width: 38, alignment: .trailing)
                    .padding(.trailing, 5)
                    .foregroundStyle(.tertiary)
                    .background(DiffLineStyle.gutterBackground(for: line.kind))

                Text(marker)
                    .frame(width: 14, alignment: .center)
                    .foregroundStyle(DiffLineStyle.markerColor(for: line.kind))

                if wrapsText {
                    Text(line.text)
                        .foregroundStyle(DiffLineStyle.foreground(for: line.kind))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.trailing, 8)
                        .textSelection(.enabled)
                } else {
                    ScrollView(.horizontal, showsIndicators: false) {
                        Text(line.text)
                            .foregroundStyle(DiffLineStyle.foreground(for: line.kind))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.trailing, 8)
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
                }
            }
            .font(Typography.codeBlockCompact)
            .padding(.vertical, 1)
            .frame(width: width, alignment: .leading)
            .frame(minHeight: 20, maxHeight: .infinity, alignment: .topLeading)
            .background(DiffLineStyle.rowBackground(for: line.kind))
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
        case .hunk: return Color.accentColor.opacity(0.08)
        case .metadata: return Color.primary.opacity(0.025)
        case .context: return .clear
        }
    }

    static func gutterBackground(for kind: GitDiffLine.Kind) -> Color {
        switch kind {
        case .addition: return AppTheme.diffAddedFill
        case .deletion: return AppTheme.diffRemovedFill
        case .hunk: return Color.accentColor.opacity(0.05)
        default: return Color.primary.opacity(0.02)
        }
    }
}
