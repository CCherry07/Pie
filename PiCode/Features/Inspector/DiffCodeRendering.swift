//
//  DiffCodeRendering.swift
//  PiCode
//
//  Presentation helpers and subviews for the upgraded native DiffReviewView:
//  - Syntax-highlighted code lines layered with Myers intra-line word-diff
//    fills and in-diff search highlights
//  - Elevated Hunk header bars with function context, hunk stats, and
//    single-hunk Stage / Unstage / Revert actions
//  - Expandable unchanged context separator bars
//  - Compact inline Find bar
//

import SwiftUI

// MARK: - Syntax + Word Diff + Search AttributedString Builder

enum DiffCodeLineRenderer {
    private static let syntaxHighlightLimit = 4_000

    static func attributedText(
        line: GitDiffLine,
        language: SyntaxLanguage,
        wordRanges: [DiffUTF16Range],
        searchMatches: [DiffSearchMatch],
        activeSearchMatch: DiffSearchMatch?
    ) -> AttributedString {
        let text = line.text
        var attributed: AttributedString

        if (line.kind == .context || line.kind == .addition || line.kind == .deletion),
           language.family != .plain,
           text.count <= syntaxHighlightLimit {
            attributed = SyntaxHighlighter.highlight(text, language: language)
        } else {
            attributed = AttributedString(text)
        }

        attributed.font = Typography.codeBlockCompact

        if !wordRanges.isEmpty {
            let wordFill: Color? = switch line.kind {
            case .addition: AppTheme.diffAddedWordFill
            case .deletion: AppTheme.diffRemovedWordFill
            default: nil
            }
            if let wordFill {
                for range in wordRanges {
                    applyBackground(wordFill, utf16Range: range, in: text, to: &attributed)
                }
            }
        }

        if !searchMatches.isEmpty {
            for match in searchMatches where match.lineID == line.id {
                let isCurrent = match == activeSearchMatch
                let fill = isCurrent ? Color.orange.opacity(0.55) : Color.yellow.opacity(0.30)
                applyBackground(fill, utf16Range: match.range, in: text, to: &attributed)
            }
        }

        return attributed
    }

    private static func applyBackground(
        _ color: Color,
        utf16Range: DiffUTF16Range,
        in source: String,
        to attributed: inout AttributedString
    ) {
        guard utf16Range.length > 0,
              let stringRange = Range(utf16Range.nsRange, in: source),
              let lower = AttributedString.Index(stringRange.lowerBound, within: attributed),
              let upper = AttributedString.Index(stringRange.upperBound, within: attributed),
              lower < upper else {
            return
        }
        attributed[lower..<upper].backgroundColor = color
    }
}

// MARK: - Elevated Hunk Header Bar

struct DiffHunkHeaderRowView: View {
    var rawLine: GitDiffLine
    var hunk: DiffHunk?
    var source: DiffSource
    var ignoreWhitespace: Bool
    var isApplying: Bool
    var contentWidth: CGFloat?
    var onStageHunk: ((DiffHunk) -> Void)?
    var onUnstageHunk: ((DiffHunk) -> Void)?
    var onRevertHunk: ((DiffHunk) -> Void)?

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            if let hunk {
                Text(verbatim: lineRangeLabel(for: hunk.header))
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.sidebarRowHighlight, in: RoundedRectangle(cornerRadius: 4, style: .continuous))
                    .fixedSize()

                if let heading = hunk.header.sectionHeading {
                    Text(verbatim: heading)
                        .font(Typography.codeBlockCompact)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }

                if hunk.additions > 0 || hunk.deletions > 0 {
                    HStack(spacing: 4) {
                        if hunk.additions > 0 {
                            Text(verbatim: "+\(hunk.additions)")
                                .foregroundStyle(AppTheme.diffAddedAccent)
                        }
                        if hunk.deletions > 0 {
                            Text(verbatim: "-\(hunk.deletions)")
                                .foregroundStyle(AppTheme.diffRemovedAccent)
                        }
                    }
                    .font(.system(size: 10.5, weight: .medium, design: .monospaced))
                    .fixedSize()
                }
            } else {
                Text(verbatim: rawLine.text)
                    .font(Typography.codeBlockCompact)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if let hunk, hunk.canApply, (source == .workingTree || source == .staged) {
                hunkActionButtons(for: hunk)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .frame(width: contentWidth, alignment: .leading)
        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
        .background(AppTheme.elevated)
        .overlay(alignment: .top) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.6)).frame(height: 1)
        }
        .overlay(alignment: .bottom) {
            Rectangle().fill(AppTheme.cardStroke.opacity(0.6)).frame(height: 1)
        }
        .onHover { isHovering = $0 }
    }

    @ViewBuilder
    private func hunkActionButtons(for hunk: DiffHunk) -> some View {
        if isApplying {
            ProgressView()
                .controlSize(.mini)
                .frame(width: 14, height: 14)
        } else if ignoreWhitespace {
            Text("Whitespace ignored")
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)
                .help("Turn off Ignore Whitespace to stage or revert individual hunks.")
        } else {
            HStack(spacing: 5) {
                if source == .workingTree {
                    if let onStageHunk {
                        hunkButton(
                            title: "Stage",
                            tint: AppTheme.diffAddedAccent,
                            help: "Stage this hunk",
                            action: { onStageHunk(hunk) }
                        )
                    }
                    if let onRevertHunk {
                        hunkButton(
                            title: "Revert",
                            tint: AppTheme.diffRemovedAccent,
                            help: "Discard changes in this hunk",
                            action: { onRevertHunk(hunk) }
                        )
                    }
                } else if source == .staged, let onUnstageHunk {
                    hunkButton(
                        title: "Unstage",
                        tint: .secondary,
                        help: "Unstage this hunk",
                        action: { onUnstageHunk(hunk) }
                    )
                }
            }
            .opacity(isHovering ? 1 : 0.78)
        }
    }

    private func hunkButton(
        title: LocalizedStringKey,
        tint: Color,
        help: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 10.5, weight: .medium))
                .foregroundStyle(tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .background(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(tint.opacity(0.11))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(tint.opacity(0.22), lineWidth: 1)
                )
        }
        .buttonStyle(.plain)
        .help(help)
    }

    private func lineRangeLabel(for header: DiffHunkHeader) -> String {
        if header.newCount > 0 {
            if header.newStart == header.newEnd {
                return "L\(header.newStart)"
            }
            return "L\(header.newStart)–\(header.newEnd)"
        }
        if header.oldStart == header.oldEnd {
            return "−L\(header.oldStart)"
        }
        return "−L\(header.oldStart)–\(header.oldEnd)"
    }
}

// MARK: - Expandable Context Separator Row

struct DiffExpandGapRowView: View {
    var gap: DiffContextGap
    var onExpandDown: () -> Void
    var onExpandUp: () -> Void
    var onExpandAll: () -> Void

    private static let step = 20

    var body: some View {
        HStack(spacing: 8) {
            if gap.hiddenCount <= 25 {
                expandChip(
                    icon: "arrow-down-01",
                    label: L10n.string("Show \(gap.hiddenCount) unchanged lines"),
                    action: onExpandAll
                )
            } else {
                switch gap.position {
                case .leading:
                    expandChip(
                        icon: "arrow-up-01",
                        label: L10n.string("Expand ↑ \(Self.step)"),
                        action: onExpandUp
                    )
                    expandAllChip
                case .trailing:
                    expandChip(
                        icon: "arrow-down-01",
                        label: L10n.string("Expand ↓ \(Self.step)"),
                        action: onExpandDown
                    )
                    expandAllChip
                case .between:
                    expandChip(
                        icon: "arrow-down-01",
                        label: L10n.string("Expand ↓ \(Self.step)"),
                        action: onExpandDown
                    )
                    expandAllChip
                    expandChip(
                        icon: "arrow-up-01",
                        label: L10n.string("Expand ↑ \(Self.step)"),
                        action: onExpandUp
                    )
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 3)
        .frame(maxWidth: .infinity, minHeight: 24, alignment: .leading)
        .background(Color.primary.opacity(0.025))
    }

    private var expandAllChip: some View {
        Button(action: onExpandAll) {
            Text(L10n.string("\(gap.hiddenCount) hidden lines"))
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Expand all hidden lines")
    }

    private func expandChip(icon: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                HugeIcon(name: icon, size: 10)
                Text(verbatim: label)
                    .font(.system(size: 10.5, weight: .medium))
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(AppTheme.sidebarRowHighlight.opacity(0.7))
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Inline Find Bar

struct DiffFindBarView: View {
    @Binding var query: String
    var matchCount: Int
    var currentMatchIndex: Int
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onClose: () -> Void

    @FocusState private var isFieldFocused: Bool

    var body: some View {
        HStack(spacing: 6) {
            HugeIcon(name: "search-01", size: 12)
                .foregroundStyle(.secondary)

            TextField("Find in diff…", text: $query)
                .textFieldStyle(.plain)
                .font(.caption)
                .focused($isFieldFocused)
                .onSubmit { onNext() }
                .onExitCommand { onClose() }

            if !query.isEmpty {
                Text(verbatim: matchCount > 0 ? "\(currentMatchIndex + 1)/\(matchCount)" : L10n.string("No matches"))
                    .font(.system(size: 10.5).monospacedDigit())
                    .foregroundStyle(matchCount > 0 ? .secondary : .tertiary)
                    .fixedSize()
            }

            Button(action: onPrevious) {
                HugeIcon(name: "arrow-up-01", size: 11)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(matchCount == 0)
            .help("Previous match")
            .accessibilityLabel("Previous match")

            Button(action: onNext) {
                HugeIcon(name: "arrow-down-01", size: 11)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(matchCount == 0)
            .help("Next match")
            .accessibilityLabel("Next match")

            Button(action: onClose) {
                HugeIcon(name: "cancel-circle", size: 12)
                    .foregroundStyle(.secondary)
                    .frame(width: 20, height: 20)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("Close search")
            .accessibilityLabel("Close search")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(AppTheme.elevated)
        .onAppear { isFieldFocused = true }
    }
}
