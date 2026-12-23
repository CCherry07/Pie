//
//  RemoteApprovalsPopoverView.swift
//  PiCode
//
//  Unified approvals inbox popover for a paired remote `pi-daemon` host.
//  Interactive approvals jump directly into the live remote session; background
//  daemon approvals resolve inline (`Approve`, `Approve Session`, `Reject`) with
//  an optional note and immediately refresh `RemoteHostsCatalog`.
//

import PieCore
import SwiftUI

struct RemoteApprovalsPopoverView: View {
    @Bindable var state: AppState
    let host: HostDescriptor
    @Environment(\.dismiss) private var dismiss

    @State private var notesByApprovalID: [String: String] = [:]
    @State private var resolvingIDs: Set<String> = []
    @State private var actionError: String?

    private var approvals: [RemoteUnifiedApprovalItem] {
        state.remoteCatalog.approvals(for: host.id)
    }

    private var sessionsByID: [String: RemoteUnifiedSessionSummary] {
        Dictionary(
            uniqueKeysWithValues: state.remoteCatalog
                .sessions(for: host.id)
                .map { ($0.sessionId, $0) }
        )
    }

    private var canDecideApprovals: Bool {
        host.scopes.contains(.approvalDecide)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            Divider()

            if let actionError {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.caption)
                        .foregroundStyle(.orange)
                    Text(actionError)
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Button {
                        self.actionError = nil
                    } label: {
                        Image(systemName: "xmark")
                            .font(.caption2)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.orange.opacity(0.08))
                Divider()
            }

            if approvals.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "checkmark.shield")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                    Text(L10n.string("No pending approvals"))
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        ForEach(approvals) { item in
                            approvalRow(item)
                        }
                    }
                    .padding(12)
                }
                .frame(maxHeight: 360)
            }
        }
        .frame(width: 360)
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(systemName: "shield.lefthalf.filled")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.orange)

            VStack(alignment: .leading, spacing: 1) {
                Text(L10n.string("Pending Approvals"))
                    .font(.system(size: 13, weight: .semibold))
                Text(host.displayName)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            if state.remoteCatalog.isLoading(host.id) {
                ProgressView().controlSize(.mini)
            } else {
                Button {
                    Task {
                        await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help(L10n.string("Refresh"))
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    @ViewBuilder
    private func approvalRow(_ item: RemoteUnifiedApprovalItem) -> some View {
        let session = sessionsByID[item.sessionId]
        let sessionLabel = session?.resolvedTitle ?? session?.projectDisplayName ?? String(item.sessionId.prefix(12))
        let resolvedCwd = session?.cwd ?? item.payload.string("cwd") ?? ""

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(item.profile == .interactive ? L10n.string("Interactive") : L10n.string("Background"))
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(item.profile == .interactive ? .blue : .orange)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1.5)
                    .background(
                        (item.profile == .interactive ? Color.blue : Color.orange).opacity(0.14),
                        in: Capsule()
                    )

                Text(sessionLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)

                Spacer(minLength: 4)

                Button(L10n.string("Open")) {
                    Task {
                        await state.openRemoteSession(
                            host: host,
                            sessionID: item.sessionId,
                            cwd: resolvedCwd,
                            initialProfile: item.profile
                        )
                        dismiss()
                    }
                }
                .buttonStyle(.link)
                .font(.caption)
            }

            if item.profile == .interactive {
                interactiveApprovalBody(item, resolvedCwd: resolvedCwd)
            } else {
                backgroundApprovalBody(item)
            }
        }
        .padding(10)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .stroke(Color.primary.opacity(0.08), lineWidth: 1)
        )
    }

    private func interactiveApprovalBody(_ item: RemoteUnifiedApprovalItem, resolvedCwd: String) -> some View {
        let summary = item.payload.string("summary")
            ?? item.payload.string("title")
            ?? item.payload.string("toolName")
            ?? item.kind

        return VStack(alignment: .leading, spacing: 6) {
            Text(summary)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            HStack {
                Spacer()
                Button {
                    Task {
                        await state.openRemoteSession(
                            host: host,
                            sessionID: item.sessionId,
                            cwd: resolvedCwd,
                            initialProfile: .interactive
                        )
                        dismiss()
                    }
                } label: {
                    Label(L10n.string("Review in Session"), systemImage: "arrow.up.right.square")
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
            }
        }
    }

    @ViewBuilder
    private func backgroundApprovalBody(_ item: RemoteUnifiedApprovalItem) -> some View {
        let parsed = RemotePendingApproval(json: item.payload)
        let toolName = parsed?.toolName ?? item.payload.string("toolName") ?? item.kind
        let summary = parsed?.summary ?? item.payload.string("summary") ?? toolName
        let argsJSON = parsed?.canonicalArgsJSON ?? item.payload.string("canonicalArgsJson") ?? ""
        let isResolving = resolvingIDs.contains(item.id)

        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Text(toolName)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.primary)
            }

            Text(summary)
                .font(.callout)
                .foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)

            if !argsJSON.isEmpty {
                Text(argsJSON)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
                    .padding(6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }

            if canDecideApprovals {
                TextField(
                    L10n.string("Optional note…"),
                    text: Binding(
                        get: { notesByApprovalID[item.id] ?? "" },
                        set: { notesByApprovalID[item.id] = $0 }
                    )
                )
                .textFieldStyle(.roundedBorder)
                .controlSize(.small)
                .disabled(isResolving)

                HStack(spacing: 6) {
                    Button(L10n.string("Approve")) {
                        Task { await resolveBackgroundApproval(item, action: "approve") }
                    }
                    .controlSize(.small)
                    .buttonStyle(.borderedProminent)
                    .disabled(isResolving)

                    Button(L10n.string("Approve Session")) {
                        Task { await resolveBackgroundApproval(item, action: "approve_session") }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(isResolving)

                    Spacer(minLength: 4)

                    Button(L10n.string("Reject"), role: .destructive) {
                        Task { await resolveBackgroundApproval(item, action: "reject") }
                    }
                    .controlSize(.small)
                    .buttonStyle(.bordered)
                    .disabled(isResolving)

                    if isResolving {
                        ProgressView().controlSize(.mini)
                    }
                }
            } else {
                Text(L10n.string("Read-only access — approval decisions require Approver or Owner scope."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func resolveBackgroundApproval(_ item: RemoteUnifiedApprovalItem, action: String) async {
        guard let supervisor = state.remoteHosts.supervisor(for: host.id) else {
            actionError = L10n.string("Remote host connection is unavailable.")
            return
        }
        actionError = nil
        resolvingIDs.insert(item.id)
        defer { resolvingIDs.remove(item.id) }

        let noteText = (notesByApprovalID[item.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            await supervisor.start()
            _ = try await supervisor.resolveDaemonApproval(
                approvalID: item.id,
                action: action,
                note: noteText.isEmpty ? nil : noteText
            )
            notesByApprovalID.removeValue(forKey: item.id)
            await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
        } catch {
            actionError = error.localizedDescription
        }
    }
}
