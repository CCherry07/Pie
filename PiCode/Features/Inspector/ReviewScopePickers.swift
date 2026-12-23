//
//  ReviewScopePickers.swift
//  PiCode
//
//  Searchable, keyboard-navigable popovers for Review's Branch (`vs <base>`)
//  and Commits scope pickers. Replaces long unstyled `NSMenu` lists with
//  compact, multi-token searchable macOS popovers featuring clear typography,
//  commit metadata (SHA pill, author, relative time), and a one-click merge filter.
//

import SwiftUI

// MARK: - Filtering & Ranking Helpers

nonisolated enum ReviewScopePickerFilter {
    /// Multi-token case-insensitive branch filtering ranked by exact > prefix > substring,
    /// preserving original recency ordering within each tier.
    static func filterBranches(_ refs: [String], query: String) -> [String] {
        let tokens = tokenize(query)
        guard !tokens.isEmpty else { return refs }
        let joinedLower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()

        var exact: [String] = []
        var prefix: [String] = []
        var contains: [String] = []

        for ref in refs {
            let lower = ref.lowercased()
            guard tokens.allSatisfy({ lower.contains($0) }) else { continue }
            if lower == joinedLower {
                exact.append(ref)
            } else if lower.hasPrefix(joinedLower) || lower.hasSuffix("/\(joinedLower)") {
                prefix.append(ref)
            } else {
                contains.append(ref)
            }
        }
        return exact + prefix + contains
    }

    /// Identifies standard Git merge commits so users can toggle them out of noisy histories.
    static func isMergeCommit(_ commit: GitCommitSummary) -> Bool {
        let s = commit.subject
        return s.hasPrefix("Merge branch ")
            || s.hasPrefix("Merge pull request ")
            || s.hasPrefix("Merge remote-tracking branch ")
            || s.hasPrefix("Merge '")
            || s.hasPrefix("Merge tag ")
    }

    /// Multi-token case-insensitive commit search across subject, SHA/shortSHA, and author.
    /// Exact SHA prefix hits are boosted to the top while preserving git-log recency order.
    static func filterCommits(
        _ commits: [GitCommitSummary],
        query: String,
        hideMerges: Bool
    ) -> [GitCommitSummary] {
        let base = hideMerges ? commits.filter { !isMergeCommit($0) } : commits
        let tokens = tokenize(query)
        guard !tokens.isEmpty else { return base }

        let trimmedLower = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var shaPrefixMatches: [GitCommitSummary] = []
        var otherMatches: [GitCommitSummary] = []

        for commit in base {
            let shaLower = commit.sha.lowercased()
            let shortLower = commit.shortSHA.lowercased()
            let subjectLower = commit.subject.lowercased()
            let authorLower = commit.authorName.lowercased()

            let matchesAll = tokens.allSatisfy { token in
                subjectLower.contains(token)
                    || shaLower.contains(token)
                    || shortLower.contains(token)
                    || authorLower.contains(token)
            }
            guard matchesAll else { continue }

            if tokens.count == 1 && (shaLower.hasPrefix(trimmedLower) || shortLower.hasPrefix(trimmedLower)) {
                shaPrefixMatches.append(commit)
            } else {
                otherMatches.append(commit)
            }
        }
        return shaPrefixMatches + otherMatches
    }

    static func canUseCustomBranchRef(_ rawQuery: String) -> Bool {
        let trimmed = rawQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.count <= 200 else { return false }
        return !trimmed.contains(where: \.isWhitespace)
    }

    private static func tokenize(_ query: String) -> [String] {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: \.isWhitespace)
            .map(String.init)
    }
}

// MARK: - Searchable Branch Base Picker Popover

struct ReviewBranchPickerPopover: View {
    var availableRefs: [String]
    var selectedRef: String
    var defaultBaseRef: String
    var currentBranch: String?
    var onSelect: (String) -> Void
    var onDismiss: () -> Void

    @State private var query = ""
    @State private var highlightedID: String?
    @State private var keyboardScrollToken = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.locale) private var locale

    private var filteredRefs: [String] {
        ReviewScopePickerFilter.filterBranches(availableRefs, query: query)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var showsCustomRefFallback: Bool {
        filteredRefs.isEmpty && ReviewScopePickerFilter.canUseCustomBranchRef(trimmedQuery)
    }

    var body: some View {
        let _ = locale
        let refs = filteredRefs
        let isFiltering = !trimmedQuery.isEmpty

        VStack(alignment: .leading, spacing: 0) {
            searchBar(refs: refs)

            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)
                .padding(.horizontal, 8)

            HStack(spacing: 6) {
                Text("Compare against")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 4)
                Text(
                    verbatim: isFiltering
                        ? "\(refs.count) / \(availableRefs.count)"
                        : "\(availableRefs.count)"
                )
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 4)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 1) {
                        if !refs.isEmpty {
                            ForEach(refs, id: \.self) { ref in
                                ReviewBranchPickerRow(
                                    ref: ref,
                                    isSelected: ref == selectedRef,
                                    isDefault: !defaultBaseRef.isEmpty && ref == defaultBaseRef,
                                    isCurrentHead: currentBranch == ref,
                                    isHighlighted: highlightedID == ref,
                                    onHoverChanged: { hovering in
                                        if hovering {
                                            highlightedID = ref
                                        } else if highlightedID == ref {
                                            highlightedID = nil
                                        }
                                    },
                                    onSelect: { choose(ref) }
                                )
                                .equatable()
                                .id(ref)
                            }
                        } else if showsCustomRefFallback {
                            Button {
                                choose(trimmedQuery)
                            } label: {
                                HStack(spacing: 8) {
                                    HugeIcon(name: "git-branch", size: 12)
                                        .foregroundStyle(AppTheme.accent)
                                        .frame(width: 15)
                                    Text(verbatim: L10n.string("Compare against “\(trimmedQuery)”"))
                                        .font(.system(size: 12.5, weight: .medium))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                    Spacer(minLength: 0)
                                }
                                .padding(.horizontal, 9)
                                .frame(height: 30)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(AppTheme.accent.opacity(0.10))
                                )
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        } else {
                            emptyState(title: L10n.string("No matching branches"))
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .frame(maxHeight: 320)
                .onChange(of: keyboardScrollToken) { _, _ in
                    if let target = highlightedID {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onAppear {
                    if !selectedRef.isEmpty {
                        proxy.scrollTo(selectedRef, anchor: .center)
                    }
                }
            }
        }
        .frame(width: 330)
        .onAppear {
            highlightedID = selectedRef.isEmpty ? filteredRefs.first : selectedRef
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            highlightedID = filteredRefs.first
        }
        .onKeyPress(.downArrow) {
            moveHighlight(in: refs, delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(in: refs, delta: -1)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func searchBar(refs: [String]) -> some View {
        HStack(spacing: 8) {
            HugeIcon(name: "search-01", size: 13)
                .foregroundStyle(.secondary)
            TextField(L10n.string("Search branches…"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .onSubmit {
                    if let current = highlightedID, refs.contains(current) {
                        choose(current)
                    } else if let first = refs.first {
                        choose(first)
                    } else if showsCustomRefFallback {
                        choose(trimmedQuery)
                    }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    HugeIcon(name: "cancel-circle", size: 12.5)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func moveHighlight(in refs: [String], delta: Int) {
        guard !refs.isEmpty else { return }
        if let current = highlightedID, let index = refs.firstIndex(of: current) {
            let next = (index + delta + refs.count) % refs.count
            highlightedID = refs[next]
        } else {
            highlightedID = delta > 0 ? refs.first : refs.last
        }
        keyboardScrollToken &+= 1
    }

    private func choose(_ ref: String) {
        onDismiss()
        onSelect(ref)
    }

    private func emptyState(title: String) -> some View {
        HStack {
            Spacer(minLength: 0)
            Text(verbatim: title)
                .font(.system(size: 12.5))
                .foregroundStyle(.secondary)
                .padding(.vertical, 24)
            Spacer(minLength: 0)
        }
    }
}

private struct ReviewBranchPickerRow: View, @MainActor Equatable {
    var ref: String
    var isSelected: Bool
    var isDefault: Bool
    var isCurrentHead: Bool
    var isHighlighted: Bool
    var onHoverChanged: (Bool) -> Void
    var onSelect: () -> Void

    static func == (lhs: ReviewBranchPickerRow, rhs: ReviewBranchPickerRow) -> Bool {
        lhs.ref == rhs.ref
            && lhs.isSelected == rhs.isSelected
            && lhs.isDefault == rhs.isDefault
            && lhs.isCurrentHead == rhs.isCurrentHead
            && lhs.isHighlighted == rhs.isHighlighted
    }

    var body: some View {
        Button(action: onSelect) {
            HStack(spacing: 8) {
                HugeIcon(name: "git-branch", size: 12)
                    .foregroundStyle(isSelected ? AppTheme.accent : Color.secondary)
                    .frame(width: 15)

                Text(verbatim: ref)
                    .font(.system(size: 12.5, weight: isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)

                if isDefault {
                    Text("Default")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppTheme.accent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.accent.opacity(0.11), in: Capsule())
                        .fixedSize()
                } else if isCurrentHead {
                    Text("HEAD")
                        .font(.system(size: 9.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(Color.primary.opacity(0.06), in: Capsule())
                        .fixedSize()
                }

                Spacer(minLength: 6)

                if isSelected {
                    HugeIcon(name: "checkmark-circle-01", size: 13)
                        .foregroundStyle(AppTheme.accent)
                }
            }
            .padding(.horizontal, 9)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(rowFill)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHoverChanged)
        .help(ref)
    }

    private var rowFill: Color {
        if isSelected && isHighlighted {
            return AppTheme.accent.opacity(0.15)
        }
        if isHighlighted {
            return AppTheme.sidebarRowHighlight.opacity(0.75)
        }
        if isSelected {
            return AppTheme.accent.opacity(0.09)
        }
        return .clear
    }
}

// MARK: - Searchable Commit History Picker Popover

struct ReviewCommitPickerPopover: View {
    var commits: [GitCommitSummary]
    var selectedSHA: String?
    var onSelect: (GitCommitSummary) -> Void
    var onDismiss: () -> Void

    @AppStorage("inspectorReviewHideMergeCommits") private var hideMerges = false
    @State private var query = ""
    @State private var highlightedSHA: String?
    @State private var keyboardScrollToken = 0
    @FocusState private var searchFocused: Bool
    @Environment(\.locale) private var locale

    private var hasMergeCommits: Bool {
        commits.contains(where: ReviewScopePickerFilter.isMergeCommit)
    }

    private var filteredCommits: [GitCommitSummary] {
        ReviewScopePickerFilter.filterCommits(commits, query: query, hideMerges: hideMerges)
    }

    private var trimmedQuery: String {
        query.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var body: some View {
        let _ = locale
        let items = filteredCommits
        let isFiltered = !trimmedQuery.isEmpty || hideMerges

        VStack(alignment: .leading, spacing: 0) {
            searchBar(items: items)

            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)
                .padding(.horizontal, 8)

            HStack(spacing: 6) {
                Text(
                    verbatim: isFiltered
                        ? L10n.string("\(items.count) / \(commits.count) commits")
                        : L10n.string("\(commits.count) commits")
                )
                .font(.system(size: 11, weight: .medium).monospacedDigit())
                .foregroundStyle(.tertiary)

                Spacer(minLength: 6)

                if hasMergeCommits {
                    Button {
                        hideMerges.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            if hideMerges {
                                HugeIcon(name: "checkmark-circle-01", size: 10.5)
                            }
                            Text("Hide merges")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(hideMerges ? AppTheme.accent : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(hideMerges ? AppTheme.accent.opacity(0.12) : Color.primary.opacity(0.05))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Hide merge commits from the list")
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 5)

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        if !items.isEmpty {
                            ForEach(items) { commit in
                                let isMerge = ReviewScopePickerFilter.isMergeCommit(commit)
                                ReviewCommitPickerRow(
                                    commit: commit,
                                    isMerge: isMerge,
                                    isSelected: commit.sha == selectedSHA,
                                    isHighlighted: highlightedSHA == commit.sha,
                                    onHoverChanged: { hovering in
                                        if hovering {
                                            highlightedSHA = commit.sha
                                        } else if highlightedSHA == commit.sha {
                                            highlightedSHA = nil
                                        }
                                    },
                                    onSelect: { choose(commit) }
                                )
                                .equatable()
                                .id(commit.sha)
                            }
                        } else {
                            HStack {
                                Spacer(minLength: 0)
                                Text(L10n.string("No matching commits"))
                                    .font(.system(size: 12.5))
                                    .foregroundStyle(.secondary)
                                    .padding(.vertical, 28)
                                Spacer(minLength: 0)
                            }
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .frame(maxHeight: 380)
                .onChange(of: keyboardScrollToken) { _, _ in
                    if let target = highlightedSHA {
                        proxy.scrollTo(target, anchor: .center)
                    }
                }
                .onAppear {
                    if let selectedSHA {
                        proxy.scrollTo(selectedSHA, anchor: .center)
                    }
                }
            }
        }
        .frame(width: 420)
        .onAppear {
            highlightedSHA = selectedSHA ?? filteredCommits.first?.sha
            searchFocused = true
        }
        .onChange(of: query) { _, _ in
            highlightedSHA = filteredCommits.first?.sha
        }
        .onChange(of: hideMerges) { _, _ in
            if let current = highlightedSHA, filteredCommits.contains(where: { $0.sha == current }) {
                return
            }
            highlightedSHA = filteredCommits.first?.sha
        }
        .onKeyPress(.downArrow) {
            moveHighlight(in: items, delta: 1)
            return .handled
        }
        .onKeyPress(.upArrow) {
            moveHighlight(in: items, delta: -1)
            return .handled
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func searchBar(items: [GitCommitSummary]) -> some View {
        HStack(spacing: 8) {
            HugeIcon(name: "search-01", size: 13)
                .foregroundStyle(.secondary)
            TextField(L10n.string("Search commits, SHA, or author…"), text: $query)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($searchFocused)
                .onSubmit {
                    if let targetSHA = highlightedSHA,
                       let match = items.first(where: { $0.sha == targetSHA }) {
                        choose(match)
                    } else if let first = items.first {
                        choose(first)
                    }
                }
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    HugeIcon(name: "cancel-circle", size: 12.5)
                        .foregroundStyle(.tertiary)
                }
                .buttonStyle(.plain)
                .help("Clear search")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
    }

    private func moveHighlight(in items: [GitCommitSummary], delta: Int) {
        guard !items.isEmpty else { return }
        if let current = highlightedSHA, let index = items.firstIndex(where: { $0.sha == current }) {
            let next = (index + delta + items.count) % items.count
            highlightedSHA = items[next].sha
        } else {
            highlightedSHA = delta > 0 ? items.first?.sha : items.last?.sha
        }
        keyboardScrollToken &+= 1
    }

    private func choose(_ commit: GitCommitSummary) {
        onDismiss()
        onSelect(commit)
    }
}

private struct ReviewCommitPickerRow: View, @MainActor Equatable {
    var commit: GitCommitSummary
    var isMerge: Bool
    var isSelected: Bool
    var isHighlighted: Bool
    var onHoverChanged: (Bool) -> Void
    var onSelect: () -> Void

    static func == (lhs: ReviewCommitPickerRow, rhs: ReviewCommitPickerRow) -> Bool {
        lhs.commit == rhs.commit
            && lhs.isMerge == rhs.isMerge
            && lhs.isSelected == rhs.isSelected
            && lhs.isHighlighted == rhs.isHighlighted
    }

    private var displaySHA: String {
        String(commit.shortSHA.prefix(8))
    }

    var body: some View {
        Button(action: onSelect) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if isMerge {
                        Text("Merge")
                            .font(.system(size: 9.5, weight: .semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                            .fixedSize()
                    }

                    Text(verbatim: commit.subject)
                        .font(.system(size: 12.5, weight: isMerge ? .regular : .medium))
                        .foregroundStyle(isMerge ? .secondary : .primary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 6)

                    if isSelected {
                        HugeIcon(name: "checkmark-circle-01", size: 13)
                            .foregroundStyle(AppTheme.accent)
                    }
                }

                HStack(spacing: 6) {
                    Text(verbatim: displaySHA)
                        .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                        .foregroundStyle(isSelected ? AppTheme.accent : Color.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isSelected ? AppTheme.accent.opacity(0.12) : Color.primary.opacity(0.06))
                        )
                        .fixedSize()

                    if !commit.authorName.isEmpty {
                        Text(verbatim: commit.authorName)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    Spacer(minLength: 8)

                    if !commit.relativeDate.isEmpty {
                        Text(verbatim: commit.relativeDate)
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(rowFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? AppTheme.accent.opacity(0.28) : .clear, lineWidth: 0.75)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover(perform: onHoverChanged)
        .help("\(commit.shortSHA) · \(commit.subject)\n\(commit.authorName) · \(commit.relativeDate)")
    }

    private var rowFill: Color {
        if isSelected && isHighlighted {
            return AppTheme.accent.opacity(0.14)
        }
        if isHighlighted {
            return AppTheme.sidebarRowHighlight.opacity(0.75)
        }
        if isSelected {
            return AppTheme.accent.opacity(0.08)
        }
        return .clear
    }
}

// MARK: - Searchable Session Turn Diff Picker Popover

struct ReviewSessionTurnPickerPopover: View {
    var turns: [SessionTurnDiffSnapshot]
    @Binding var selection: SessionTurnSelection
    var resolved: ResolvedSessionTurnScope
    var isNetCheckpointActive: Bool
    var onDismiss: () -> Void

    @State private var query = ""
    @State private var showUnchangedTurns = false
    @State private var hoveredTurnID: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.locale) private var locale

    private var changedTurns: [SessionTurnDiffSnapshot] {
        turns.filter(\.hasWorkspaceChanges)
    }

    private var hasUnchangedTurns: Bool {
        changedTurns.count < turns.count
    }

    private var filteredTurns: [SessionTurnDiffSnapshot] {
        let includeUnchanged = showUnchangedTurns || changedTurns.isEmpty
        return SessionTurnDiffBuilder.filterTurns(
            turns,
            query: query,
            includeUnchanged: includeUnchanged
        ).reversed()
    }

    private var selectedVisibleCount: Int {
        let pool = changedTurns.isEmpty ? turns : changedTurns
        return pool.filter { resolved.selectedTurnIDs.contains($0.id) }.count
    }

    var body: some View {
        let _ = locale
        let items = filteredTurns
        let changedCount = changedTurns.count

        VStack(alignment: .leading, spacing: 0) {
            // Search bar
            HStack(spacing: 8) {
                HugeIcon(name: "search-01", size: 13)
                    .foregroundStyle(.secondary)
                TextField(L10n.string("Search turns or changed files…"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button {
                        query = ""
                    } label: {
                        HugeIcon(name: "cancel-circle", size: 12.5)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Clear search")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)
                .padding(.horizontal, 8)

            // Quick presets strip
            HStack(spacing: 5) {
                presetPill(title: L10n.string("All"), target: .all)
                presetPill(title: L10n.string("Last 1"), target: .last(1))
                if changedCount >= 2 {
                    presetPill(title: L10n.string("Last 3"), target: .last(3))
                }
                if changedCount >= 4 {
                    presetPill(title: L10n.string("Last 5"), target: .last(5))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.top, 8)
            .padding(.bottom, 6)

            // Selection summary & mode indicator
            HStack(spacing: 6) {
                let totalPool = changedCount > 0 ? changedCount : turns.count
                Text(verbatim: L10n.string("\(selectedVisibleCount) / \(totalPool) turns selected"))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)

                if isNetCheckpointActive {
                    Text("Net diff")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(AppTheme.diffAddedAccent)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(AppTheme.diffAddedAccent.opacity(0.12), in: Capsule())
                        .help("Computed directly between hidden Git turn checkpoints, collapsing intermediate edits.")
                }

                Spacer(minLength: 6)

                if hasUnchangedTurns && !changedTurns.isEmpty {
                    Button {
                        showUnchangedTurns.toggle()
                    } label: {
                        HStack(spacing: 4) {
                            if showUnchangedTurns {
                                HugeIcon(name: "checkmark-circle-01", size: 10.5)
                            }
                            Text("Show unchanged")
                                .font(.system(size: 11, weight: .medium))
                        }
                        .foregroundStyle(showUnchangedTurns ? AppTheme.accent : Color.secondary)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2.5)
                        .background(
                            Capsule()
                                .fill(showUnchangedTurns ? AppTheme.accent.opacity(0.12) : Color.primary.opacity(0.05))
                        )
                    }
                    .buttonStyle(.plain)
                    .help("Show turns that did not modify workspace files")
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 5)

            // Turn checkbox list (newest first)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if !items.isEmpty {
                        ForEach(items) { turn in
                            let isChecked = resolved.selectedTurnIDs.contains(turn.id)
                            ReviewSessionTurnRow(
                                turn: turn,
                                isChecked: isChecked,
                                isHovered: hoveredTurnID == turn.id,
                                onHoverChanged: { hovering in
                                    if hovering {
                                        hoveredTurnID = turn.id
                                    } else if hoveredTurnID == turn.id {
                                        hoveredTurnID = nil
                                    }
                                },
                                onToggle: { toggleTurn(turn) },
                                onIsolate: {
                                    selection = .custom([turn.id])
                                    onDismiss()
                                }
                            )
                            .equatable()
                        }
                    } else {
                        HStack {
                            Spacer(minLength: 0)
                            Text(L10n.string("No matching turns"))
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 28)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 8)
            }
            .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
            .frame(maxHeight: 340)
        }
        .frame(width: 410)
        .onAppear {
            searchFocused = true
        }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func presetPill(title: String, target: SessionTurnSelection) -> some View {
        let isActive = selection == target
        return Button {
            selection = target
            onDismiss()
        } label: {
            Text(verbatim: title)
                .font(.system(size: 11, weight: isActive ? .semibold : .medium))
                .foregroundStyle(isActive ? AppTheme.accent : Color.secondary)
                .padding(.horizontal, 8.5)
                .padding(.vertical, 3.5)
                .background(
                    Capsule()
                        .fill(isActive ? AppTheme.accent.opacity(0.13) : Color.primary.opacity(0.055))
                )
                .overlay(
                    Capsule()
                        .stroke(isActive ? AppTheme.accent.opacity(0.32) : Color.clear, lineWidth: 0.75)
                )
        }
        .buttonStyle(.plain)
    }

    private func toggleTurn(_ turn: SessionTurnDiffSnapshot) {
        let poolIDs = Set((changedTurns.isEmpty ? turns : changedTurns).map(\.id))
        var next = resolved.selectedTurnIDs.intersection(poolIDs)
        if !poolIDs.contains(turn.id) {
            next = resolved.selectedTurnIDs
        }
        if next.contains(turn.id) {
            next.remove(turn.id)
        } else {
            next.insert(turn.id)
        }

        if next.isEmpty || (next == poolIDs && !poolIDs.isEmpty) {
            selection = .all
        } else {
            selection = .custom(next)
        }
    }
}

private struct ReviewSessionTurnRow: View, @MainActor Equatable {
    var turn: SessionTurnDiffSnapshot
    var isChecked: Bool
    var isHovered: Bool
    var onHoverChanged: (Bool) -> Void
    var onToggle: () -> Void
    var onIsolate: () -> Void

    static func == (lhs: ReviewSessionTurnRow, rhs: ReviewSessionTurnRow) -> Bool {
        lhs.turn == rhs.turn
            && lhs.isChecked == rhs.isChecked
            && lhs.isHovered == rhs.isHovered
    }

    private var promptTitle: String {
        turn.promptPreview.isEmpty
            ? L10n.string("Turn #\(turn.turnNumber)")
            : turn.promptPreview
    }

    private var formattedTime: String? {
        guard let date = turn.timestamp else { return nil }
        return Self.timeFormatter.string(from: date)
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return formatter
    }()

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            // Checkbox indicator
            Group {
                if isChecked {
                    HugeIcon(name: "checkmark-square-01", size: 14.5)
                        .foregroundStyle(AppTheme.accent)
                } else {
                    RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                        .stroke(Color.secondary.opacity(0.42), lineWidth: 1.25)
                        .frame(width: 13.5, height: 13.5)
                        .padding(0.5)
                }
            }
            .padding(.top, 1.5)

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(verbatim: "#\(turn.turnNumber)")
                        .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                        .foregroundStyle(isChecked ? AppTheme.accent : Color.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(isChecked ? AppTheme.accent.opacity(0.12) : Color.primary.opacity(0.06))
                        )
                        .fixedSize()

                    Text(verbatim: promptTitle)
                        .font(.system(size: 12.5, weight: turn.hasWorkspaceChanges ? .medium : .regular))
                        .foregroundStyle(turn.hasWorkspaceChanges ? .primary : .secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)

                    Spacer(minLength: 4)

                    if isHovered {
                        Button(action: onIsolate) {
                            Text("Only")
                                .font(.system(size: 10.5, weight: .medium))
                                .foregroundStyle(AppTheme.accent)
                                .padding(.horizontal, 6.5)
                                .padding(.vertical, 1.5)
                                .background(AppTheme.accent.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .help("Show only this turn's changes")
                    }
                }

                HStack(spacing: 7) {
                    let count = turn.fileChanges.count
                    if count > 0 {
                        Text(
                            verbatim: count == 1
                                ? L10n.string("1 file")
                                : L10n.string("\(count) files")
                        )
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    } else if turn.hasCheckpointDiff {
                        Text("Workspace changed")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    } else {
                        Text("No file edits")
                            .font(.system(size: 11))
                            .foregroundStyle(.tertiary)
                    }

                    if turn.additions > 0 || turn.deletions > 0 {
                        HStack(spacing: 4) {
                            Text(verbatim: "+\(turn.additions)")
                                .foregroundStyle(AppTheme.diffAddedAccent)
                            Text(verbatim: "-\(turn.deletions)")
                                .foregroundStyle(AppTheme.diffRemovedAccent)
                        }
                        .font(.system(size: 10.5, weight: .medium).monospacedDigit())
                    }

                    if turn.hasCheckpointDiff {
                        HStack(spacing: 3) {
                            Circle()
                                .fill(AppTheme.diffAddedAccent.opacity(0.7))
                                .frame(width: 5, height: 5)
                            Text("Checkpoint")
                                .font(.system(size: 10.5))
                                .foregroundStyle(.tertiary)
                        }
                    }

                    Spacer(minLength: 6)

                    if let formattedTime {
                        Text(verbatim: formattedTime)
                            .font(.system(size: 10.5).monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
            }
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 7)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(rowFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(isChecked ? AppTheme.accent.opacity(0.24) : .clear, lineWidth: 0.75)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onToggle()
        }
        .onHover(perform: onHoverChanged)
        .help(promptTitle)
    }

    private var rowFill: Color {
        if isChecked && isHovered {
            return AppTheme.accent.opacity(0.13)
        }
        if isHovered {
            return AppTheme.sidebarRowHighlight.opacity(0.75)
        }
        if isChecked {
            return AppTheme.accent.opacity(0.07)
        }
        return .clear
    }
}

// MARK: - Searchable Multi-Repository Picker Popover

struct ReviewRepositoryPickerPopover: View {
    var repositories: [GitRepositoryEntry]
    /// `nil` represents the aggregated "All Repositories" view (when `allowsAllRepositories == true`).
    var selectedRepositoryRoot: String?
    var allowsAllRepositories: Bool
    var canPromoteToWorkspace: Bool
    var onSelectAll: () -> Void
    var onSelectRepository: (GitRepositoryEntry) -> Void
    var onPromoteToWorkspace: (() -> Void)?
    var onDismiss: () -> Void

    @State private var query = ""
    @State private var hoveredID: String?
    @FocusState private var searchFocused: Bool
    @Environment(\.locale) private var locale

    private var filteredRepositories: [GitRepositoryEntry] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return repositories }
        return repositories.filter { repo in
            repo.displayName.lowercased().contains(needle)
                || (repo.branch?.lowercased().contains(needle) ?? false)
                || repo.rootPath.lowercased().contains(needle)
        }
    }

    var body: some View {
        let _ = locale
        let items = filteredRepositories
        let totalChanged = repositories.reduce(0) { $0 + $1.changedFileCount }

        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HugeIcon(name: "search-01", size: 13)
                    .foregroundStyle(.secondary)
                TextField(L10n.string("Search repositories or branches…"), text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($searchFocused)
                if !query.isEmpty {
                    Button { query = "" } label: {
                        HugeIcon(name: "cancel-circle", size: 12.5)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)

            Rectangle()
                .fill(AppTheme.popoverDivider)
                .frame(height: 0.5)
                .padding(.horizontal, 8)

            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if allowsAllRepositories && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        let isAllSelected = selectedRepositoryRoot == nil
                        Button {
                            onDismiss()
                            onSelectAll()
                        } label: {
                            HStack(spacing: 8) {
                                HugeIcon(name: "package", size: 12.5)
                                    .foregroundStyle(isAllSelected ? AppTheme.accent : Color.secondary)
                                    .frame(width: 15)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text("All Repositories")
                                        .font(.system(size: 12.5, weight: isAllSelected ? .semibold : .medium))
                                        .foregroundStyle(.primary)
                                    Text(verbatim: L10n.string("\(repositories.count) repos · \(totalChanged) changed"))
                                        .font(.system(size: 10.5))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 6)
                                if isAllSelected {
                                    HugeIcon(name: "checkmark-circle-01", size: 13)
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(rowFill(id: "__all__", selected: isAllSelected))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in hoveredID = hovering ? "__all__" : (hoveredID == "__all__" ? nil : hoveredID) }

                        Divider().padding(.vertical, 3)
                    }

                    ForEach(items) { repo in
                        let isSelected = selectedRepositoryRoot == repo.rootPath
                        Button {
                            onDismiss()
                            onSelectRepository(repo)
                        } label: {
                            HStack(spacing: 8) {
                                HugeIcon(name: repo.isWorktree ? "git-branch" : "folder-02", size: 12.5)
                                    .foregroundStyle(isSelected ? AppTheme.accent : Color.secondary)
                                    .frame(width: 15)

                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 5) {
                                        Text(verbatim: repo.displayName)
                                            .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                        if let branch = repo.branch, !branch.isEmpty {
                                            Text(verbatim: branch)
                                                .font(.system(size: 10, design: .monospaced))
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .padding(.horizontal, 5)
                                                .padding(.vertical, 1)
                                                .background(Color.primary.opacity(0.06), in: Capsule())
                                        }
                                    }
                                    Text(verbatim: repo.displayPath)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.tertiary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }

                                Spacer(minLength: 6)

                                if repo.changedFileCount > 0 {
                                    Text(verbatim: "\(repo.changedFileCount)")
                                        .font(.system(size: 10.5, weight: .semibold).monospacedDigit())
                                        .foregroundStyle(AppTheme.accent)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 1.5)
                                        .background(AppTheme.accent.opacity(0.12), in: Capsule())
                                        .fixedSize()
                                }

                                if isSelected {
                                    HugeIcon(name: "checkmark-circle-01", size: 13)
                                        .foregroundStyle(AppTheme.accent)
                                }
                            }
                            .padding(.horizontal, 9)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 7, style: .continuous)
                                    .fill(rowFill(id: repo.rootPath, selected: isSelected))
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .onHover { hovering in
                            hoveredID = hovering ? repo.rootPath : (hoveredID == repo.rootPath ? nil : hoveredID)
                        }
                    }

                    if items.isEmpty {
                        HStack {
                            Spacer(minLength: 0)
                            Text("No matching repositories")
                                .font(.system(size: 12.5))
                                .foregroundStyle(.secondary)
                                .padding(.vertical, 20)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .padding(.horizontal, 6)
                .padding(.vertical, 6)
            }
            .frame(maxHeight: 300)

            if canPromoteToWorkspace, let onPromoteToWorkspace {
                Rectangle()
                    .fill(AppTheme.popoverDivider)
                    .frame(height: 0.5)
                    .padding(.horizontal, 8)

                Button {
                    onDismiss()
                    onPromoteToWorkspace()
                } label: {
                    HStack(spacing: 7) {
                        HugeIcon(name: "package", size: 12)
                            .foregroundStyle(AppTheme.accent)
                        Text("Save as Multi-Repo Workspace (workspaces.json)…")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .frame(width: 360)
        .onAppear { searchFocused = true }
        .onKeyPress(.escape) {
            onDismiss()
            return .handled
        }
    }

    private func rowFill(id: String, selected: Bool) -> Color {
        if selected && hoveredID == id { return AppTheme.accent.opacity(0.15) }
        if hoveredID == id { return AppTheme.sidebarRowHighlight.opacity(0.75) }
        if selected { return AppTheme.accent.opacity(0.09) }
        return .clear
    }
}
