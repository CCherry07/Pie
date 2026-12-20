//
//  InspectorArtifactRendering.swift
//  PiCode
//
//  Full-bleed renderers for selected tool artifacts. The panel itself is the
//  surface: these views deliberately do not add cards, wells, or outer margins.
//

import SwiftUI

struct InspectorToolArtifactView: View {
    var item: TranscriptItem
    var wrapsText: Bool
    var onOpenNestedDiff: ((String) -> Void)? = nil

    var body: some View {
        switch InspectorArtifactRendering.content(for: item) {
        case .terminal(let command, let output):
            InspectorTerminalView(
                command: command,
                output: output,
                isRunning: item.isStreaming,
                wrapsText: wrapsText
            )
        case .code(let text, let language):
            CodeViewer(text: text, language: language, highlightLine: nil, wrapsText: wrapsText)
        case .diff(let diff):
            AsyncInlineDiffArtifactView(
                diff: diff,
                wrapsText: wrapsText,
                language: item.toolFilePath.map(SyntaxLanguage.init(path:)) ?? .plain
            )
        case .codemode(let code, let run, let output):
            InspectorCodemodeView(
                code: code,
                run: run,
                output: output,
                isRunning: item.isStreaming,
                wrapsText: wrapsText,
                onOpenNestedDiff: onOpenNestedDiff
            )
        case .generic(let arguments, let output, let details):
            InspectorGenericToolView(
                arguments: arguments,
                output: output,
                details: details,
                wrapsText: wrapsText
            )
        case .running:
            ToolRunningLine()
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        case .empty(let message, let isFailure):
            Text(message)
                .font(Typography.body)
                .foregroundStyle(isFailure ? Color.red : Color.secondary)
                .padding(12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }
}

/// Parses raw tool diffs and computes Myers intra-line highlights off `@MainActor`
/// so opening a large tool diff artifact never blocks the UI thread.
private struct AsyncInlineDiffArtifactView: View {
    var diff: String
    var wrapsText: Bool
    var language: SyntaxLanguage

    @State private var displayItems: [DiffDisplayItem] = []
    @State private var wordHighlights: [Int: [DiffUTF16Range]] = [:]
    @State private var isLoading = true

    private var taskKey: String {
        "\(diff.utf8.count)::\(diff.hashValue)::\(language.family.rawValue)"
    }

    var body: some View {
        Group {
            if isLoading {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    InlineUnifiedDiffRows(
                        displayItems: displayItems,
                        language: language,
                        wordHighlights: wordHighlights,
                        wrapsText: wrapsText
                    )
                }
            }
        }
        .background(AppTheme.background)
        .task(id: taskKey) {
            isLoading = true
            let raw = diff
            let result = await Task.detached(priority: .userInitiated) { () -> ([DiffDisplayItem], [Int: [DiffUTF16Range]]) in
                let lines = InspectorArtifactRendering.parseDiff(raw)
                let highlights = DiffWordHighlighter.highlights(for: lines)
                return (lines.map(DiffDisplayItem.line), highlights)
            }.value
            guard !Task.isCancelled else { return }
            displayItems = result.0
            wordHighlights = result.1
            isLoading = false
        }
    }
}

struct InspectorTerminalView: View {
    var command: String?
    var output: String?
    var isRunning: Bool
    var wrapsText: Bool

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        GeometryReader { geometry in
            ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    if let command {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text("$")
                                .foregroundStyle(Color.green)
                            Text(command)
                                .foregroundStyle(.primary)
                                .fixedSize(horizontal: !wrapsText, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.bottom, output == nil && !isRunning ? 0 : 8)
                    }

                    if let output {
                        Text(ANSIParser.attributed(
                            output,
                            scheme: colorScheme,
                            baseFont: Typography.codeBlockCompact,
                            defaultForeground: Color.primary.opacity(0.82)
                        ))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: !wrapsText, vertical: false)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }

                    if isRunning {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text("Running…").foregroundStyle(.secondary)
                        }
                        .padding(.top, 8)
                    }
                }
                .font(Typography.codeBlockCompact)
                .padding(12)
                .frame(minWidth: geometry.size.width, alignment: .topLeading)
            }
        }
        .background(AppTheme.background)
    }
}

struct InspectorGenericToolView: View {
    var arguments: String?
    var output: String?
    var details: String?
    var wrapsText: Bool

    var body: some View {
        GeometryReader { geometry in
            ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    InspectorGenericSection(title: "Arguments", text: arguments, language: SyntaxLanguage(identifier: "json"), wrapsText: wrapsText)
                    InspectorGenericSection(title: "Output", text: output, language: .plain, wrapsText: wrapsText)
                    InspectorGenericSection(title: "Structured result", text: details, language: SyntaxLanguage(identifier: "json"), wrapsText: wrapsText)
                }
                .frame(minWidth: geometry.size.width, alignment: .leading)
            }
        }
        .background(AppTheme.background)
    }
}

struct InspectorCodemodeView: View {
    var code: String?
    var run: CodemodeNestedRun?
    var output: String?
    var isRunning: Bool
    var wrapsText: Bool
    var onOpenNestedDiff: ((String) -> Void)? = nil

    @State private var isScriptExpanded: Bool
    @State private var isOutputExpanded = true

    init(
        code: String?,
        run: CodemodeNestedRun?,
        output: String?,
        isRunning: Bool,
        wrapsText: Bool,
        onOpenNestedDiff: ((String) -> Void)? = nil
    ) {
        self.code = code
        self.run = run
        self.output = output
        self.isRunning = isRunning
        self.wrapsText = wrapsText
        self.onOpenNestedDiff = onOpenNestedDiff
        // When nested calls are present, show them immediately and keep the raw
        // JS script one click away; when no nested calls exist yet, show the script.
        let hasCalls = !(run?.calls.isEmpty ?? true)
        self._isScriptExpanded = State(initialValue: !hasCalls)
    }

    var body: some View {
        GeometryReader { geometry in
            ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    if let run, !run.calls.isEmpty {
                        nestedCallsSection(run)
                    }

                    if let code, !code.isEmpty {
                        collapsibleSection(
                            title: "Script",
                            icon: "code",
                            isExpanded: $isScriptExpanded
                        ) {
                            Text(InspectorArtifactRendering.highlightedText(
                                code,
                                language: SyntaxLanguage(identifier: "javascript")
                            ))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: !wrapsText, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
                        }
                    }

                    if let output, !output.isEmpty {
                        collapsibleSection(
                            title: "Output",
                            icon: "terminal",
                            isExpanded: $isOutputExpanded
                        ) {
                            Text(InspectorArtifactRendering.highlightedText(output, language: .plain))
                                .textSelection(.enabled)
                                .fixedSize(horizontal: !wrapsText, vertical: true)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .padding(.bottom, 12)
                        }
                    }

                    if isRunning {
                        HStack(spacing: 7) {
                            ProgressView().controlSize(.small)
                            Text("Running…")
                                .font(Typography.notice)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                    }
                }
                .frame(minWidth: geometry.size.width, alignment: .leading)
            }
        }
        .background(AppTheme.background)
    }

    private func nestedCallsSection(_ run: CodemodeNestedRun) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Text("Nested calls")
                    .font(Typography.noticeSemibold)
                    .foregroundStyle(.secondary)
                Text(verbatim: "(\(run.totalCount))")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tertiary)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 6)

            VStack(alignment: .leading, spacing: 6) {
                ForEach(run.calls) { call in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            HugeIcon(name: QuietFamily.stepIcon(forToolName: call.name), size: 13)
                                .foregroundStyle(call.status.isFailure ? Color.red : Color.secondary)
                            Text(QuietFamily.stepLabel(forToolName: call.name))
                                .font(Typography.noticeSemibold)
                            let target = call.targetSummary
                            if !target.isEmpty {
                                Text(verbatim: target)
                                    .font(Typography.codeBlockCompact)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                            Spacer(minLength: 4)
                            if let change = call.fileChange,
                               (change.additions ?? 0) > 0 || (change.deletions ?? 0) > 0 {
                                DiffStatView(additions: change.additions, deletions: change.deletions)
                            }
                            if let ms = call.durationMs {
                                Text(Format.duration(ms / 1000.0))
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                            }
                            if call.status == .error {
                                StatusPill(text: "Failed", systemImage: "cancel-circle", tint: .red)
                            } else if call.status == .cancelled {
                                StatusPill(text: "Cancelled", systemImage: "slash", tint: .orange)
                            } else if call.status == .running {
                                ProgressView().controlSize(.mini)
                            }
                            if let onOpenNestedDiff, SessionWriteDiffBuilder.isFileWriteTool(call.name) {
                                DiffCircularIconButton(
                                    iconName: "arrow-up-right-01",
                                    iconSize: 11.5,
                                    diameter: 22,
                                    help: "Review this tool's diff",
                                    action: { onOpenNestedDiff(call.id) }
                                )
                            }
                        }

                        if let error = call.error, !error.isEmpty {
                            Text(verbatim: error)
                                .font(Typography.codeBlockCompact)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.leading, 19)
                        }

                        if let diff = call.diff, !diff.isEmpty {
                            ActionCodeBlock(text: diff, language: .diff)
                                .padding(.leading, 19)
                        } else if let out = call.output, !out.isEmpty {
                            CollapsibleText(text: out, lineLimit: 8, language: .plain)
                                .padding(.leading, 19)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .background(
                        AppTheme.composerContextFill.opacity(0.7),
                        in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                    )
                }

                if run.omitted > 0 {
                    Text(L10n.string("… \(run.omitted) more calls"))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .padding(.horizontal, 4)
                }
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 12)

            Divider()
        }
    }

    private func collapsibleSection<Content: View>(
        title: LocalizedStringKey,
        icon: String,
        isExpanded: Binding<Bool>,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { isExpanded.wrappedValue.toggle() }
            } label: {
                HStack(spacing: 6) {
                    HugeIcon(name: "arrow-right-01", size: 12)
                        .foregroundStyle(.tertiary)
                        .rotationEffect(.degrees(isExpanded.wrappedValue ? 90 : 0))
                    HugeIcon(name: icon, size: 13)
                        .foregroundStyle(.secondary)
                    Text(title)
                        .font(Typography.noticeSemibold)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            if isExpanded.wrappedValue {
                content()
            }

            Divider()
        }
    }
}

private struct InspectorGenericSection: View {
    var title: LocalizedStringKey
    var text: String?
    var language: SyntaxLanguage
    var wrapsText: Bool

    var body: some View {
        if let text {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.top, 10)
                .padding(.bottom, 5)
            Text(InspectorArtifactRendering.highlightedText(text, language: language))
                .font(Typography.codeBlockCompact)
                .textSelection(.enabled)
                .fixedSize(horizontal: !wrapsText, vertical: false)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
        }
    }
}

/// Machine-text block used inside inspector artifacts (diffs, command output, file reads).
struct ActionCodeBlock: View {
    var text: String
    var language: SyntaxLanguage
    var isPlain: Bool = false

    var body: some View {
        if isPlain {
            SyntaxText(text: text, language: language, font: Typography.codeBlockCompact)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            SyntaxText(text: text, language: language, font: Typography.codeBlockCompact)
                .padding(9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.black.opacity(0.28), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.06))
                )
        }
    }
}

/// Placeholder shown in inspector tool views while a step is streaming without output yet.
struct ToolRunningLine: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text("Running…")
                .font(Typography.body)
                .foregroundStyle(.secondary)
        }
    }
}
