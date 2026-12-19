//
//  ToolGroupView.swift
//  PiCode
//
//  The dimmed, folded line that a turn's process gets instead of a card per step.
//
//  One line, closed by default. A finished turn's line is “Worked for 1m 12s”; a
//  run that is still arriving keeps the family list — "Run command", "Edited
//  file", "Read file" — with the call's own summary beside it. A run of several
//  steps opens onto its list, and clicking a step opens that step's terminal block,
//  file or diff in the right panel. Two levels, because a turn that ran six
//  commands has six outputs and showing all of them at once is the noise this
//  exists to remove; the panel is where a step is read, so opening it never
//  reshapes the conversation around it. A run of *one* step skips the list: there
//  is nothing to disclose, so the line is the step and clicking it opens the panel
//  directly.
//
//  Reasoning is not a step. It belongs to the run — it is why the run took the
//  time it did, and it keeps the line live while it streams — but it is not drawn:
//  `TranscriptRow.visibleSteps` leaves it out, and a run that is only reasoning is
//  dropped by `ConversationView`. A note Pi wrote between two calls is prose, not
//  process, so `TranscriptRows.isProcess` leaves it out of the fold and it stays an
//  ordinary message rather than a step in the run.
//
//  A command that is still running is not folded away either: the line keeps a
//  spinner, so "Pi is doing something" stays visible without being expanded. A
//  failure, by contrast, belongs to its task: while the turn is live the line
//  still carries the red pill, but a finished “Worked for …” line does not repeat
//  it — the step inside the run is where it is read.
//
//  A chevron says one thing: this line opens a list. It appears only on a run of
//  several steps, because that is the only run with a list under it, and sits
//  immediately beside the headline label rather than pushed to the far trailing edge.
//  The whole line is still the control — clicking anywhere along it opens the list
//  or the step, the pointer lifts the dimming, and the tooltip names what will happen.
//  `TranscriptRowView` hands every quiet step here rather than drawing a line of
//  its own.
//

import SwiftUI

struct ToolGroupView: View {
    var row: TranscriptRow
    var controller: PiSessionController

    @Environment(\.piCodeOpenTool) private var openTool
    @Environment(\.piCodeOpenSubagent) private var openSubagent
    @Environment(\.locale) private var locale
    @State private var isExpanded = false
    @State private var isHovering = false

    /// The steps the run draws. Reasoning is part of `items` — the run keeps its
    /// duration and its live state from it — but it is not one of them.
    private let steps: [TranscriptItem]

    init(row: TranscriptRow, controller: PiSessionController) {
        self.row = row
        self.controller = controller
        self.steps = row.visibleSteps
    }

    private var headline: String {
        _ = locale
        return row.headline
    }

    private var items: [TranscriptItem] { row.items }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header

            if isExpanded {
                // The list a run of several steps opens. Every row's 16pt icon sits on
                // the same leading rail as the group header icon. A run of one step
                // never gets here: it opens its content directly.
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(steps) { item in
                        ToolActionRow(item: item, controller: controller)
                    }
                }
                .padding(.top, 2)
                .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: - The folded line

    private var header: some View {
        Button {
            if let single = singleStep {
                openStep(single)
            } else {
                withAnimation(.easeOut(duration: 0.15)) { isExpanded.toggle() }
            }
        } label: {
            HStack(spacing: 6) {
                HugeIcon(name: row.groupSystemImage)
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                    .frame(width: 16, alignment: .center)

                Text(headline)
                    // Dimmed, and *not* a heading: this line is a footnote to the
                    // conversation, which is the whole reason it is one line. Hovering
                    // lifts the dimming alongside the disclosure chevron beside it.
                    .font(Typography.body)
                    .foregroundStyle(isHovering ? Color.primary : Color.secondary)

                summary

                // A run of one task has no list to disclose: the line *is* the
                // step, and clicking it opens the task's content in the right
                // panel. Only a run of several keeps the disclosure chevron,
                // placed right next to the headline rather than at the far right.
                if singleStep == nil {
                    HugeIcon(name: "arrow-right-01")
                        .imageScale(.small)
                        .foregroundStyle(isHovering ? .secondary : .tertiary)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }

                status
                    .fixedSize()

                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .subagentStepContextMenu(
            item: singleStep,
            openSubagent: openSubagent
        )
        .help(headerHelpText)
        .accessibilityLabel(steps.count == 1
            ? LocalizedStringKey("\(headline), 1 step")
            : LocalizedStringKey("\(headline), \(steps.count) steps"))
    }

    private func openStep(_ item: TranscriptItem) {
        if let agentID = SubagentSessionParser.agentID(forToolItem: item) {
            openSubagent(agentID)
        } else {
            openTool(item.id)
        }
    }

    private var headerHelpText: LocalizedStringKey {
        guard let single = singleStep else {
            return isExpanded
                ? LocalizedStringKey("Hide the details of these steps")
                : LocalizedStringKey("Show the details of these steps")
        }
        if SubagentSessionParser.agentID(forToolItem: single) != nil {
            return LocalizedStringKey("Open read-only subagent session in right tab")
        }
        return LocalizedStringKey("Show this in the inspector")
    }

    /// The step that opens directly when the run is a single task. A lone call has
    /// no list to lay out, so the folded line *is* the step and its content belongs
    /// in the right panel; `nil` for a run of several, where the chevron still opens
    /// the list.
    private var singleStep: TranscriptItem? {
        steps.count == 1 ? steps.first : nil
    }

    // What the line says (`headline`) is `TranscriptRow`'s decision, not this
    // view's, so the smoke test can print the same words the transcript draws.

    /// The one thing worth naming on a folded line: the command, the file, or the
    /// subagent step. Only when there is one call to name — a run of six has six
    /// answers, and the run's own line already names the families. The step count is
    /// deliberately not drawn, so the line stays a label rather than an inventory.
    @ViewBuilder
    private var summary: some View {
        if steps.count == 1, let item = steps.first {
            let text = singleStepSummary(for: item)
            if !text.isEmpty {
                Text(text)
                    .font(Typography.codeBlockCompact)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .truncationMode(QuietFamily.of(item) == .subagent ? .tail : .middle)
            }
        }
    }

    private func singleStepSummary(for item: TranscriptItem) -> String {
        if QuietFamily.of(item) == .subagent {
            return SubagentSessionParser.foldedStepSummary(
                for: item,
                subagentsByID: controller.subagentsByID
            )
        }
        return item.foldedSummary
    }

    private func isFailedStep(_ item: TranscriptItem) -> Bool {
        if item.toolStatus == .failure { return true }
        if let lifecycle = SubagentSessionParser.settledLifecycle(for: item, subagentsByID: controller.subagentsByID) {
            return lifecycle == .failed || lifecycle == .timedOut
        }
        return false
    }

    private func isCancelledStep(_ item: TranscriptItem) -> Bool {
        if item.toolStatus == .cancelled { return true }
        if let lifecycle = SubagentSessionParser.settledLifecycle(for: item, subagentsByID: controller.subagentsByID) {
            return lifecycle == .interrupted
        }
        return false
    }

    /// Running or done — the folded line carries the state the user cannot see
    /// until they open the run. A failure is the task's own and is not repeated
    /// here once the turn is over; while the turn is live it is, because this line
    /// is all there is to watch. No duration is drawn on this line: the elapsed
    /// clock beside a running spinner is gone, and the step rows do not time
    /// themselves either.
    @ViewBuilder
    private var status: some View {
        if row.streamingThinkingItem != nil {
            // Reasoning still arriving. The reasoning itself is not drawn, but the
            // line must not look finished while Pi is still working.
            ProgressView().controlSize(.small)
        } else if items.last(where: { $0.toolStatus == .running }) != nil {
            // A step is still running. The line carries the spinner alone — the
            // elapsed clock is not drawn here, so the line is the action and not a
            // timer.
            ProgressView().controlSize(.small)
        } else if row.isLiveTurn, items.contains(where: { isFailedStep($0) }) {
            StatusPill(text: "Failed", systemImage: "cancel-circle", tint: .red, isProminent: true)
        } else if items.contains(where: { isCancelledStep($0) }) {
            StatusPill(text: "Cancelled", systemImage: "slash", tint: .orange)
        } else if row.isLiveTurn {
            // Between two steps: Pi is thinking or about to write. The separate
            // “Pi is working” row is gone, so the live line carries the spinner.
            ProgressView().controlSize(.small)
        }
    }
}

/// One step inside an opened run: its own dimmed line. Selecting it opens that
/// call's content — the terminal block a command ran, the file a read returned,
/// the diff an edit made, a subagent's read-only session tab, or a generic
/// tool's output — in the right panel, where there is room to read it without
/// pushing the conversation around.
struct ToolActionRow: View {
    var item: TranscriptItem
    var controller: PiSessionController

    @Environment(\.piCodeOpenTool) private var openTool
    @Environment(\.piCodeOpenSubagent) private var openSubagent
    @State private var isHovering = false

    var body: some View {
        Button {
            if let agentID = subagentID {
                openSubagent(agentID)
            } else {
                openTool(item.id)
            }
        } label: {
            HStack(spacing: 7) {
                HugeIcon(name: familyIcon)
                    .imageScale(.small)
                    .foregroundStyle(statusTint)
                    // Every row's glyph is given the same column, so the labels line
                    // up down the page whatever the symbol's natural width.
                    .frame(width: 16, alignment: .center)

                Text(stepLabel)
                    .font(Typography.body)
                    .foregroundStyle(isHovering ? Color.primary : Color.secondary)
                    .lineLimit(1)

                if let summary = stepSummary {
                    Text(summary)
                        .font(Typography.codeBlockCompact)
                        .foregroundStyle(.tertiary)
                        .lineLimit(1)
                        .truncationMode(family == .subagent ? .tail : .middle)
                }

                Spacer(minLength: 0)

                diffStats

                if isFailure {
                    HugeIcon(name: "cancel-circle")
                        .imageScale(.small)
                        .foregroundStyle(.red)
                } else if isCancelled {
                    HugeIcon(name: "slash")
                        .imageScale(.small)
                        .foregroundStyle(.orange)
                } else if item.toolStatus == .running || item.isStreaming {
                    ProgressView().controlSize(.small)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .subagentStepContextMenu(item: item, openSubagent: openSubagent)
        .help(subagentID != nil
            ? LocalizedStringKey("Open read-only subagent session in right tab")
            : LocalizedStringKey("Show this in the inspector"))
    }

    private var family: QuietFamily? { QuietFamily.of(item) }

    private var subagentID: String? {
        SubagentSessionParser.agentID(forToolItem: item)
    }

    private var settledLifecycle: SubagentLifecycleState? {
        SubagentSessionParser.settledLifecycle(for: item, subagentsByID: controller.subagentsByID)
    }

    private var isFailure: Bool {
        item.toolStatus == .failure
            || settledLifecycle == .failed
            || settledLifecycle == .timedOut
    }

    private var isCancelled: Bool {
        item.toolStatus == .cancelled || settledLifecycle == .interrupted
    }

    /// The step's family name: "Run command", "Edited file", "Read file",
    /// "Subagent", or "Action". Every action row carries a label, so an opened
    /// run reads as a list of actions rather than a list of bare file names.
    private var stepLabel: String {
        family?.stepLabel ?? L10n.string("Action")
    }

    /// What the step names, beside its label. A command names itself; a read or an
    /// edit names its file by the last path component, because the row is a line
    /// and the path is not — the full path opens in the inspector's header.
    private var stepSummary: String? {
        switch family {
        case .read, .edit:
            return item.toolFileDisplayName
        case .subagent:
            let text = SubagentSessionParser.foldedStepSummary(
                for: item,
                subagentsByID: controller.subagentsByID
            )
            return text.isEmpty ? nil : text
        default:
            let text = item.foldedSummary
            return text.isEmpty ? nil : text
        }
    }

    private var familyIcon: String {
        family?.systemImage ?? "wrench-01"
    }

    /// Only the calls that changed something have numbers to show; a read's chip
    /// would be an empty view with a gap in front of it.
    @ViewBuilder
    private var diffStats: some View {
        let counted = item.fileChanges.filter { ($0.additions ?? 0) > 0 || ($0.deletions ?? 0) > 0 }
        ForEach(counted) { change in
            DiffStatView(additions: change.additions, deletions: change.deletions)
        }
    }

    private var statusTint: Color {
        if isFailure { return .red }
        if isCancelled { return .orange }
        if item.toolStatus == .running || item.isStreaming { return .accentColor }
        return .secondary
    }
}

private extension View {
    @ViewBuilder
    func subagentStepContextMenu(
        item: TranscriptItem?,
        openSubagent: PiCodeOpenSubagentAction
    ) -> some View {
        if let item, QuietFamily.of(item) == .subagent {
            let agentID = SubagentSessionParser.agentID(forToolItem: item)
            let copyableText = item.kind == .subagentEvent ? item.text : (item.toolOutput ?? "")
            if agentID != nil || !copyableText.isEmpty {
                self.contextMenu {
                    if let agentID {
                        Button("View Subagent Session") {
                            openSubagent(agentID)
                        }
                    }
                    if !copyableText.isEmpty {
                        Button("Copy Content") {
                            WorkspaceLauncher.copyToPasteboard(copyableText)
                        }
                    }
                }
            } else {
                self
            }
        } else {
            self
        }
    }
}

/// What one quiet step has under its line: the terminal block a command ran, the
/// file a read returned, the diff an edit made, or the prose of a note Pi wrote
/// between calls.
///
/// `ToolActionRow` no longer draws it inline; selecting a step opens this in the
/// right panel instead, and the panel and the transcript's own cards draw the same
/// view so the two cannot describe one call differently.
struct QuietStepContent: View {
    var item: TranscriptItem
    var controller: PiSessionController

    var body: some View {
        switch QuietFamily.of(item) {
        case .command:
            CommandStepContent(item: item)
        case .read:
            ReadStepContent(item: item)
        case .edit:
            EditStepContent(item: item)
        default:
            if item.kind == .assistant || item.kind == .subagentEvent {
                // A note Pi wrote between two calls or an unlinked subagent
                // message. It is prose, so it renders as prose.
                MarkdownView(text: item.text, isStreaming: item.isStreaming)
            } else {
                ToolCallContent(item: item, controller: controller)
            }
        }
    }
}
