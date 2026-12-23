//
//  IOSApprovalsView.swift
//  PiCodeIOS
//
//  Unified Approvals Center combining live Interactive tool permission prompts
//  and Background `pi-daemon` task approvals with tactile one-tap actions.
//

import PieCore
import SwiftUI
import UIKit

struct IOSApprovalsView: View {
    @Bindable var model: IOSAppModel
    @Environment(\.locale) private var locale
    @State private var revisingItem: RemoteUnifiedApprovalItem?
    @State private var revisionNote = ""

    var body: some View {
        let _ = locale
        Group {
            if let host = model.selectedHost, let dash = model.dashboard(for: host) {
                approvalsList(host: host, dashboard: dash)
            } else {
                ContentUnavailableView(
                    "No Paired Host",
                    systemImage: "checkmark.shield",
                    description: Text("Pair a remote host to review tool and background approvals from iOS.")
                )
            }
        }
        .navigationTitle("Approvals")
    }

    private func approvalsList(host: HostDescriptor, dashboard: RemoteHostDashboardStore) -> some View {
        let canApprove = host.scopes.contains(.approvalDecide)

        return List {
            if !canApprove {
                Section {
                    Label(
                        "Observer device: read-only visibility. Pair as Approver or Owner to decide approvals.",
                        systemImage: "eye"
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            }

            if let err = dashboard.lastError {
                Section {
                    Label(IOSL10n.localizeActionMessage(err), systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }
            }

            if dashboard.approvals.isEmpty {
                Section {
                    ContentUnavailableView {
                        Label("All Clear", systemImage: "checkmark.seal.fill")
                    } description: {
                        Text("No pending interactive or background approvals on \(host.displayName).")
                    }
                    .listRowBackground(Color.clear)
                }
            } else {
                Section(IOSL10n.string("Pending (\(dashboard.approvals.count))")) {
                    ForEach(dashboard.approvals) { item in
                        approvalCard(item, host: host, dashboard: dashboard, canApprove: canApprove)
                    }
                }
            }
        }
        .refreshable {
            await dashboard.refreshApprovals()
        }
        .task(id: host.id) {
            await dashboard.refreshApprovals()
        }
        .sheet(item: $revisingItem) { item in
            NavigationStack {
                Form {
                    Section("Revision Instructions") {
                        TextField("Tell the agent how to adjust this action…", text: $revisionNote, axis: .vertical)
                            .lineLimit(3...6)
                    }
                }
                .navigationTitle("Revise Approval")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") {
                            revisingItem = nil
                            revisionNote = ""
                        }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Send") {
                            let note = revisionNote.trimmingCharacters(in: .whitespacesAndNewlines)
                            Task {
                                await dashboard.resolveApproval(item, action: "revise", note: note.isEmpty ? nil : note)
                                revisingItem = nil
                                revisionNote = ""
                            }
                        }
                        .disabled(revisionNote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
    }

    private func approvalCard(
        _ item: RemoteUnifiedApprovalItem,
        host: HostDescriptor,
        dashboard: RemoteHostDashboardStore,
        canApprove: Bool
    ) -> some View {
        let toolName = item.payload.string("toolName") ?? item.payload.string("tool") ?? item.kind
        let summary = item.payload.string("summary")
            ?? item.payload.string("reason")
            ?? item.payload.string("command")
            ?? toolName
        let risk = item.payload.string("risk") ?? "medium"

        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: item.profile == .interactive ? "bolt.shield.fill" : "clock.badge.exclamationmark")
                    .foregroundStyle(riskColor(risk))
                Text(toolName)
                    .font(.headline)
                Spacer()
                Text(verbatim: IOSL10n.profileLabel(item.profile))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.secondary.opacity(0.14), in: Capsule())
                Text(verbatim: IOSL10n.riskLabel(risk))
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(riskColor(risk).opacity(0.15), in: Capsule())
                    .foregroundStyle(riskColor(risk))
            }

            Text(verbatim: summary)
                .font(.subheadline)
                .foregroundStyle(.primary)

            if let detail = primaryDetail(from: item.payload) {
                Text(verbatim: detail)
                    .font(.system(.caption, design: .monospaced))
                    .padding(8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                    .textSelection(.enabled)
            }

            Text("Session: \(item.sessionId)")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)

            if canApprove {
                HStack(spacing: 8) {
                    Button {
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        Task { await dashboard.resolveApproval(item, action: "approve") }
                    } label: {
                        Text("Approve")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .controlSize(.small)

                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await dashboard.resolveApproval(item, action: "approve_session") }
                    } label: {
                        Text("Session")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    if item.profile == .background {
                        Button("Revise") {
                            revisingItem = item
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }

                    Button(role: .destructive) {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        Task { await dashboard.resolveApproval(item, action: "reject") }
                    } label: {
                        Text("Deny")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }
        }
        .padding(.vertical, 6)
    }

    private func riskColor(_ risk: String) -> Color {
        switch risk.lowercased() {
        case "high": return .red
        case "low": return .blue
        default: return .orange
        }
    }

    private func primaryDetail(from payload: RemoteJSONValue) -> String? {
        let args = payload["args"] ?? payload
        if let cmd = args.string("command") ?? args.string("cmd"), !cmd.isEmpty { return cmd }
        if let path = args.string("path") ?? args.string("file_path") ?? args.string("filePath"), !path.isEmpty { return path }
        return nil
    }
}
