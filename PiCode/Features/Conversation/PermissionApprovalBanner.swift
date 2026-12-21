//
//  PermissionApprovalBanner.swift
//  PiCode
//
//  Inline, non-blocking tool approval banner presented in the composer tray
//  when `pi --mode rpc` emits `permission_request`. Keeps transcript scrolling,
//  Diff/Code inspection, and abort controls completely unblocked.
//

import SwiftUI

struct PermissionApprovalBanner: View {
    @Bindable var controller: PiSessionController

    @State private var expandedRequestID: String?
    @State private var rejectingRequestID: String?
    @State private var rejectReason = ""
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        if let request = controller.activePermissionRequest {
            let totalPending = controller.pendingPermissionRequests.count
            let showDetails = expandedRequestID == request.id
            let showRejectReason = rejectingRequestID == request.id

            VStack(alignment: .leading, spacing: 10) {
                headerRow(request: request, totalPending: totalPending)

                Text(verbatim: request.summary)
                    .font(Typography.notice)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)

                if let detail = request.primaryDetail, detail != request.summary {
                    Text(verbatim: detail)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(showDetails ? 12 : 2)
                        .textSelection(.enabled)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 6)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(AppTheme.background)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.75)
                        )
                }

                if showDetails, let formattedArgs = request.formattedArgumentsJSON {
                    ScrollView {
                        Text(verbatim: formattedArgs)
                            .font(.system(size: 11.5, design: .monospaced))
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 140)
                    .padding(8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(AppTheme.background)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.75)
                    )
                }

                if showRejectReason {
                    HStack(spacing: 8) {
                        TextField(
                            "Optional reason for denying this tool call…",
                            text: $rejectReason
                        )
                        .textFieldStyle(.roundedBorder)
                        .font(.callout)
                        .onSubmit {
                            submitReject(for: request)
                        }

                        Button("Send Denial") {
                            submitReject(for: request)
                        }
                        .buttonStyle(.settingsPill)
                    }
                }

                actionRow(request: request, showDetails: showDetails, showRejectReason: showRejectReason)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(AppTheme.composerFill)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(riskTint(request.risk).opacity(0.45), lineWidth: 1)
            )
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .onChange(of: request.id) { _, _ in
                rejectReason = ""
                rejectingRequestID = nil
            }
        }
    }

    private func headerRow(request: PiPermissionApprovalRequest, totalPending: Int) -> some View {
        HStack(spacing: 8) {
            HugeIcon(name: request.risk == .high ? "alert-01" : "shield-01")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(riskTint(request.risk))

            Text(
                request.isSubagent
                    ? L10n.string("Subagent permission request")
                    : L10n.string("Tool permission request")
            )
            .font(Typography.noticeSemibold)
            .foregroundStyle(.primary)

            Text(verbatim: request.toolName)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundStyle(.primary)
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(AppTheme.sidebarRowHighlight)
                )

            Text(verbatim: request.risk.label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(riskTint(request.risk))
                .padding(.horizontal, 6)
                .padding(.vertical, 2)
                .background(
                    Capsule(style: .continuous)
                        .fill(riskTint(request.risk).opacity(0.14))
                )

            if request.isSubagent {
                Label("Subagent", huge: "user-multiple")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(
                        Capsule(style: .continuous)
                            .fill(AppTheme.sidebarRowHighlight)
                    )
            }

            Spacer(minLength: 4)

            if totalPending > 1 {
                Text(L10n.string("1 of \(totalPending)"))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func actionRow(
        request: PiPermissionApprovalRequest,
        showDetails: Bool,
        showRejectReason: Bool
    ) -> some View {
        HStack(spacing: 8) {
            Button("Allow Once") {
                controller.respondToPermission(request, decision: .allowOnce)
            }
            .buttonStyle(.settingsPillProminent)

            Button("Allow for Session") {
                controller.respondToPermission(request, decision: .allowSession)
            }
            .buttonStyle(.settingsPill)

            if let rule = request.suggestedRule {
                Button("Always Allow") {
                    controller.respondToPermission(request, decision: .allowAlways(rule: rule))
                }
                .buttonStyle(.settingsPill)
                .help(L10n.string("Remember allow rule: \(rule)"))
            } else {
                Button("Always Allow") {
                    controller.respondToPermission(request, decision: .allowAlways(rule: nil))
                }
                .buttonStyle(.settingsPill)
                .help(L10n.string("Remember allow rule for `\(request.toolName)`"))
            }

            Button("Reject") {
                if showRejectReason {
                    submitReject(for: request)
                } else {
                    controller.respondToPermission(request, decision: .reject(reason: nil))
                }
            }
            .buttonStyle(.settingsPill)

            Button(showRejectReason ? "Hide Reason" : "Reason…") {
                if showRejectReason {
                    rejectingRequestID = nil
                } else {
                    rejectingRequestID = request.id
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)

            Spacer(minLength: 4)

            if request.formattedArgumentsJSON != nil {
                Button(showDetails ? "Hide Details" : "Details") {
                    expandedRequestID = showDetails ? nil : request.id
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }

    private func submitReject(for request: PiPermissionApprovalRequest) {
        let trimmed = rejectReason.trimmingCharacters(in: .whitespacesAndNewlines)
        controller.respondToPermission(
            request,
            decision: .reject(reason: trimmed.isEmpty ? nil : trimmed)
        )
        rejectReason = ""
        rejectingRequestID = nil
    }

    private func riskTint(_ risk: PiPermissionRisk) -> Color {
        switch risk {
        case .high: return .red
        case .medium: return .orange
        case .low: return .blue
        }
    }
}
