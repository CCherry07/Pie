//
//  BranchSummarySheet.swift
//  PiCode
//
//  Modal sheet for switching to another session tree node via `navigate_tree`
//  while summarizing the abandoned branch and optionally attaching a label.
//

import SwiftUI

struct BranchSummarySheet: View {
    var controller: PiSessionController
    var targetNode: PiTreeNode
    var onFinish: () -> Void

    @State private var customInstructions = ""
    @State private var replaceInstructions = false
    @State private var label = ""
    @State private var isRunning = false
    @Environment(\.locale) private var locale

    private var trimmedInstructions: String {
        customInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var trimmedLabel: String {
        label.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var isDisabled: Bool {
        isRunning || controller.runtime.isBusy || controller.isChangingBranch
    }

    var body: some View {
        let _ = locale
        return SheetScaffold(
            title: "Switch & Summarize Branch",
            message: "Pi summarizes the branch you are leaving before switching the active leaf to this node. All history stays intact in the session tree.",
            primaryTitle: isRunning ? "Switching…" : "Switch & Summarize",
            isPrimaryDisabled: isDisabled,
            onCancel: onFinish,
            onPrimary: submit
        ) {
            VStack(alignment: .leading, spacing: 12) {
                targetPreview

                VStack(alignment: .leading, spacing: 5) {
                    Text("Custom instructions (optional)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextEditor(text: $customInstructions)
                        .font(.system(.body, design: .monospaced))
                        .frame(minHeight: 88, maxHeight: 140)
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(AppTheme.cardStroke))
                    Text("Leave empty to use Pi's default branch summary prompt.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }

                Toggle("Replace default instructions", isOn: $replaceInstructions)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .disabled(trimmedInstructions.isEmpty)

                VStack(alignment: .leading, spacing: 5) {
                    Text("Bookmark label (optional)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                    TextField("For example: before refactor", text: $label)
                        .textFieldStyle(.roundedBorder)
                }
            }
        }
    }

    private var targetPreview: some View {
        HStack(spacing: 8) {
            HugeIcon(name: targetNode.entry.systemImage)
                .imageScale(.small)
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(targetNode.label ?? targetNode.entry.displayLabel)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: String(targetNode.entry.id.prefix(12)))
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(AppTheme.cardStroke, lineWidth: 1)
        )
    }

    private func submit() {
        guard !isDisabled else { return }
        Task {
            isRunning = true
            let succeeded = await controller.navigateTree(
                entryId: targetNode.entry.id,
                summarize: true,
                customInstructions: trimmedInstructions.isEmpty ? nil : trimmedInstructions,
                replaceInstructions: trimmedInstructions.isEmpty ? false : replaceInstructions,
                label: trimmedLabel.isEmpty ? nil : trimmedLabel
            )
            isRunning = false
            if succeeded {
                onFinish()
            }
        }
    }
}
