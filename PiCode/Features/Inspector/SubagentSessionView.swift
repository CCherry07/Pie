//
//  SubagentSessionView.swift
//  PiCode
//
//  Read-only subagent session pane hosted as a dynamic right-Inspector tab,
//  mirroring Sidecar's visual rhythm and full conversation rendering without
//  an input composer.
//

import SwiftUI

struct SubagentSessionView: View {
    @Bindable var state: AppState
    let agentID: String

    private var summary: SubagentSessionSummary? {
        state.subagentSummary(for: agentID)
    }

    private var controller: PiSessionController? {
        state.subagentController(for: agentID)
    }

    private var titleText: String {
        summary?.displayTitle ?? L10n.string("Subagent")
    }

    private var lifecycle: SubagentLifecycleState {
        summary?.state ?? .completed
    }

    private var statusColor: Color {
        if lifecycle == .suspending || lifecycle == .suspended { return .orange }
        if lifecycle.isLive { return AppTheme.accent }
        if lifecycle.isFailure { return AppTheme.diffRemovedAccent }
        return AppTheme.diffAddedAccent
    }

    private var hasReportToSend: Bool {
        if let reply = controller?.latestAssistantResponseText,
           !reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        if let report = summary?.lastReportSummary,
           !report.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return false
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            headerBar
            Divider().opacity(0.55)
            transcriptBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
        }
        .background(AppTheme.background)
        .onAppear {
            if controller == nil {
                state.openSubagentSession(agentID)
            } else {
                state.refreshSubagentSession(agentID)
            }
        }
    }

    // MARK: - Header

    private var headerBar: some View {
        HStack(spacing: 7) {
            HugeIcon(name: "user-multiple", size: 13.5)
                .foregroundStyle(.secondary)

            Text(verbatim: titleText)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)

            statusBadge

            readOnlyBadge

            if let tokens = summary?.totalTokens, tokens > 0 {
                Text(verbatim: Format.tokens(tokens))
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.tertiary)
                    .fixedSize()
            }

            Spacer(minLength: 4)

            if lifecycle.canPause {
                Button {
                    Task { await state.pauseSubagent(agentID) }
                } label: {
                    Image(systemName: "pause.fill")
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 24, height: 24)
                        .background(Circle().fill(AppTheme.sidebarRowHighlight.opacity(0.65)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Pause subagent at next safepoint")
            } else if lifecycle.isPaused {
                Button {
                    Task { await state.resumeSubagent(agentID) }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 9.5, weight: .semibold))
                        Text("Resume")
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3.5)
                    .background(Capsule().fill(AppTheme.accent))
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .help("Resume paused subagent")
            }

            if hasReportToSend {
                DiffCircularIconButton(
                    iconName: "arrow-left-02",
                    iconSize: 13,
                    diameter: 24,
                    help: "Send subagent findings to main composer"
                ) {
                    state.sendSubagentReportToMain(from: agentID)
                }
            }

            DiffCircularIconButton(
                iconName: "refresh",
                iconSize: 12.5,
                diameter: 24,
                help: "Refresh subagent transcript"
            ) {
                state.refreshSubagentSession(agentID)
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 36)
        .background(AppTheme.background)
    }

    private var statusBadge: some View {
        HStack(spacing: 4) {
            Circle()
                .fill(statusColor)
                .frame(width: 6, height: 6)
            Text(verbatim: lifecycle.label)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(statusColor)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(statusColor.opacity(0.11)))
        .fixedSize()
    }

    private var readOnlyBadge: some View {
        HStack(spacing: 3.5) {
            HugeIcon(name: "lock", size: 10)
            Text("Read-only")
                .font(.system(size: 11, weight: .medium))
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 7)
        .padding(.vertical, 2.5)
        .background(Capsule().fill(AppTheme.sidebarRowHighlight.opacity(0.65)))
        .fixedSize()
    }

    // MARK: - Body

    @ViewBuilder
    private var transcriptBody: some View {
        if let controller, controller.hasTranscriptItems {
            SessionView(
                state: state,
                controller: controller,
                composerFocusTick: 0,
                role: .subagentReadOnly
            )
        } else if lifecycle.isLive {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Subagent is starting…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                systemImage: "user-multiple",
                title: "No subagent transcript yet",
                message: "This subagent has not written any visible turns yet."
            )
        }
    }
}
