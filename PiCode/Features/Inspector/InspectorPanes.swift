//
//  InspectorPanes.swift
//  PiCode
//
//  Line-numbered read-only code viewer and Pi bash terminal pane.
//

import AppKit
import SwiftUI

/// Line-numbered, syntax-highlighted, read-only file view.
struct CodeViewer: View {
    var text: String
    var language: SyntaxLanguage
    var highlightLine: Int?
    var wrapsText = false

    @State private var cachedLines: [String] = []
    @State private var cachedTextSignature: (count: Int, hash: Int) = (-1, 0)

    var body: some View {
        ScrollViewReader { proxy in
            GeometryReader { geometry in
                ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(cachedLines.indices, id: \.self) { index in
                            let line = cachedLines[index]
                            HStack(alignment: .top, spacing: 8) {
                                Text("\(index + 1)")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.tertiary)
                                    .frame(width: 42, alignment: .trailing)
                                Text(InspectorArtifactRendering.highlightedText(line, language: language))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: !wrapsText, vertical: false)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            .padding(.vertical, 0.5)
                            .padding(.trailing, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(highlightLine == index + 1 ? Color.accentColor.opacity(0.12) : .clear)
                            .id(index + 1)
                        }
                    }
                    .frame(minWidth: geometry.size.width, alignment: .leading)
                    .padding(.vertical, 6)
                }
            }
            .onAppear {
                syncLinesIfNeeded()
                scroll(proxy)
            }
            .onChange(of: text) { _, _ in syncLinesIfNeeded() }
            .onChange(of: highlightLine) { _, _ in scroll(proxy) }
        }
        .background(AppTheme.background)
    }

    private func syncLinesIfNeeded() {
        let sig = (text.utf8.count, text.hashValue)
        guard sig != cachedTextSignature else { return }
        cachedTextSignature = sig
        cachedLines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func scroll(_ proxy: ScrollViewProxy) {
        guard let highlightLine else { return }
        proxy.scrollTo(highlightLine, anchor: .center)
    }
}

// MARK: - Terminal

/// Pi's bash surface. Every command goes through Pi's own `bash` tool, so what
/// the user runs here and what the agent ran share one history in one session.
struct TerminalPane: View {
    var controller: PiSessionController

    @State private var command = ""
    @State private var expandedIds: Set<String> = []

    var body: some View {
        VStack(spacing: 0) {
            history
            Divider()
            input
        }
    }

    private var history: some View {
        Group {
            if commands.isEmpty {
                EmptyStateView(
                    systemImage: "terminal",
                    title: "No commands yet",
                    message: "Run a command here, or let Pi run one — both show up in this list."
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(commands.reversed()) { item in
                            bashCard(item)
                        }
                    }
                    .padding(10)
                }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func bashCard(_ item: TranscriptItem) -> some View {
        let id = item.toolCallId ?? item.id
        let isExpanded = expandedIds.contains(id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                HugeIcon(name: statusIcon(item.toolStatus))
                    .foregroundStyle(statusColor(item.toolStatus))
                    .imageScale(.small)
                Text("$ " + item.text)
                    .font(.system(.caption, design: .monospaced))
                    .lineLimit(isExpanded ? nil : 1)
                    .textSelection(.enabled)
                Spacer(minLength: 0)
                if let exitCode = exitCode(from: item) {
                    Text("exit \(exitCode)")
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(exitCode == 0 ? Color.secondary : Color.red)
                }
                CopyButton(text: item.toolOutput ?? "", help: "Copy output")
            }
            if let output = item.toolOutput, !output.isEmpty {
                Text(ANSIParser.plainText(output))
                    .font(.system(.caption2, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(isExpanded ? nil : 5)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            let expandLabel: LocalizedStringKey = isExpanded ? "Show less" : "Show all"
            Button(expandLabel) {
                if isExpanded { expandedIds.remove(id) } else { expandedIds.insert(id) }
            }
            .buttonStyle(.link)
            .font(.caption2)
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.25), in: RoundedRectangle(cornerRadius: 8))
    }

    private var input: some View {
        HStack(spacing: 8) {
            Text("$")
                .font(.system(.body, design: .monospaced))
                .foregroundStyle(.tertiary)
            TextField("ls -la", text: $command)
                .textFieldStyle(.plain)
                .font(.system(.body, design: .monospaced))
                .onSubmit(run)
            if isRunning {
                Button("Stop") { Task { await controller.abortBash() } }
                    .buttonStyle(.settingsPill)
            }
            Button("Run", action: run)
                .buttonStyle(.settingsPillProminent)
                .disabled(command.trimmingCharacters(in: .whitespaces).isEmpty || isRunning)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var commands: [TranscriptItem] {
        controller.items.filter { $0.toolName == "bash" }
    }

    private var isRunning: Bool {
        commands.contains { !$0.toolStatus.isTerminal }
    }

    private func run() {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !isRunning else { return }
        command = ""
        Task { await controller.runBash(trimmed) }
    }

    private func exitCode(from item: TranscriptItem) -> Int? {
        guard let details = item.toolDetails else { return nil }
        return details.int("exitCode") ?? details.int("exit_code")
    }

    private func statusIcon(_ status: ToolStatus) -> String {
        switch status {
        case .pending: return "clock-01"
        case .running: return "circle-dashed"
        case .success: return "checkmark-circle-01"
        case .failure: return "cancel-circle"
        case .cancelled: return "slash"
        }
    }

    private func statusColor(_ status: ToolStatus) -> Color {
        switch status {
        case .success: return .green
        case .failure: return .red
        case .cancelled: return .orange
        default: return .secondary
        }
    }
}
