//
//  PermissionApprovalBanner.swift
//  PiCode
//
//  Inline, non-blocking tool approval banner presented in the composer tray
//  when `pi --mode rpc` emits `permission_request`. Keeps transcript scrolling,
//  Diff/Code inspection, and abort controls completely unblocked.
//

import AppKit
import SwiftUI

struct PermissionApprovalBanner: View {
    @Bindable var controller: PiSessionController

    @State private var expandedRequestID: String?
    @State private var rejectingRequestID: String?
    @State private var rejectReason = ""
    @FocusState private var isRejectReasonFocused: Bool
    @Environment(\.locale) private var locale
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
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

                if let preview = request.inlinePreview {
                    inlinePreviewView(preview, expanded: showDetails)
                } else if let detail = request.primaryDetail, detail != request.summary {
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
                        .focused($isRejectReasonFocused)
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
            .background(
                PermissionApprovalShortcutMonitor(
                    isEnabled: true,
                    onKey: { event in
                        handleShortcut(event, for: request, showDetails: showDetails, showRejectReason: showRejectReason)
                    }
                )
            )
            .onChange(of: request.id) { _, _ in
                rejectReason = ""
                rejectingRequestID = nil
                isRejectReasonFocused = false
            }
        }
    }

    // MARK: - Inline Previews

    @ViewBuilder
    private func inlinePreviewView(_ preview: PiPermissionInlinePreview, expanded: Bool) -> some View {
        switch preview {
        case .shellCommand(_, let segments, let hasRiskyMatch):
            VStack(alignment: .leading, spacing: 4) {
                if hasRiskyMatch {
                    HStack(spacing: 5) {
                        HugeIcon(name: "alert-01", size: 11)
                            .foregroundStyle(.red)
                        Text("Potentially destructive command segments highlighted")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.red)
                    }
                }
                shellCommandText(segments)
                    .font(.system(size: 12, design: .monospaced))
                    .lineLimit(expanded ? 12 : 3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 7)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        (hasRiskyMatch ? Color.red.opacity(0.45) : AppTheme.cardStroke.opacity(0.8)),
                        lineWidth: 0.75
                    )
            )

        case .fileDiff(let path, let lines, let truncatedCount):
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 6) {
                    HugeIcon(name: "edit-02", size: 11)
                        .foregroundStyle(.secondary)
                    Text(verbatim: path)
                        .font(.system(size: 11, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 4)
                    if truncatedCount > 0 {
                        Text(L10n.string("+\(truncatedCount) more lines"))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 9)
                .padding(.vertical, 5)

                Divider().opacity(0.5)

                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                        HStack(alignment: .top, spacing: 6) {
                            Text(verbatim: diffPrefix(for: line.kind))
                                .font(.system(size: 11, weight: .semibold, design: .monospaced))
                                .foregroundStyle(diffPrefixColor(for: line.kind))
                                .frame(width: 10, alignment: .leading)
                            Text(verbatim: line.text.isEmpty ? " " : line.text)
                                .font(.system(size: 11, design: .monospaced))
                                .foregroundStyle(diffTextColor(for: line.kind))
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 9)
                        .padding(.vertical, 1.5)
                        .background(diffRowBackground(for: line.kind))
                    }
                }
                .padding(.vertical, 3)
            }
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(AppTheme.background)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.75)
            )
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        }
    }

    private func shellCommandText(_ segments: [PiPermissionShellSegment]) -> Text {
        var result = AttributedString()
        for segment in segments {
            var piece = AttributedString(segment.text)
            if segment.isRisky {
                piece.foregroundColor = .red
                piece.backgroundColor = Color.red.opacity(0.14)
                piece.font = .system(size: 12, weight: .semibold, design: .monospaced)
            } else {
                piece.foregroundColor = .secondary
            }
            result.append(piece)
        }
        return Text(result)
    }

    private func diffPrefix(for kind: PiPermissionDiffLine.Kind) -> String {
        switch kind {
        case .added: return "+"
        case .removed: return "-"
        case .context: return " "
        }
    }

    private func diffPrefixColor(for kind: PiPermissionDiffLine.Kind) -> Color {
        switch kind {
        case .added: return AppTheme.diffAddedAccent
        case .removed: return AppTheme.diffRemovedAccent
        case .context: return .secondary
        }
    }

    private func diffTextColor(for kind: PiPermissionDiffLine.Kind) -> Color {
        switch kind {
        case .added, .removed: return .primary
        case .context: return .secondary
        }
    }

    private func diffRowBackground(for kind: PiPermissionDiffLine.Kind) -> Color {
        switch kind {
        case .added: return AppTheme.diffAddedAccent.opacity(0.10)
        case .removed: return AppTheme.diffRemovedAccent.opacity(0.10)
        case .context: return .clear
        }
    }

    // MARK: - Header & Actions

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
            Button {
                controller.respondToPermission(request, decision: .allowOnce)
            } label: {
                approvalButtonLabel(L10n.string("Allow Once"), keyHint: "Y")
            }
            .buttonStyle(.settingsPillProminent)
            .help(L10n.string("Allow once (Y or ⌥⌘Y)"))

            Button {
                controller.respondToPermission(request, decision: .allowSession)
            } label: {
                approvalButtonLabel(L10n.string("Allow for Session"), keyHint: "S")
            }
            .buttonStyle(.settingsPill)
            .help(L10n.string("Allow for this session (S or ⌥⌘S)"))

            if let rule = request.suggestedRule {
                Button {
                    controller.respondToPermission(request, decision: .allowAlways(rule: rule))
                } label: {
                    approvalButtonLabel(L10n.string("Always Allow"), keyHint: "A")
                }
                .buttonStyle(.settingsPill)
                .help(L10n.string("Remember allow rule: \(rule) (A)"))
            } else {
                Button {
                    controller.respondToPermission(request, decision: .allowAlways(rule: nil))
                } label: {
                    approvalButtonLabel(L10n.string("Always Allow"), keyHint: "A")
                }
                .buttonStyle(.settingsPill)
                .help(L10n.string("Remember allow rule for `\(request.toolName)` (A)"))
            }

            Button {
                if showRejectReason {
                    submitReject(for: request)
                } else {
                    controller.respondToPermission(request, decision: .reject(reason: nil))
                }
            } label: {
                approvalButtonLabel(L10n.string("Reject"), keyHint: "N")
            }
            .buttonStyle(.settingsPill)
            .help(L10n.string("Reject tool call (N or ⌥⌘N)"))

            Button(showRejectReason ? "Hide Reason" : "Reason…") {
                if showRejectReason {
                    rejectingRequestID = nil
                    isRejectReasonFocused = false
                } else {
                    rejectingRequestID = request.id
                    isRejectReasonFocused = true
                }
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .help(L10n.string("Reject with optional reason (R)"))

            Spacer(minLength: 4)

            if request.formattedArgumentsJSON != nil {
                Button(showDetails ? "Hide Details" : "Details") {
                    expandedRequestID = showDetails ? nil : request.id
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
                .help(L10n.string("Toggle raw tool arguments (D)"))
            }
        }
    }

    private func approvalButtonLabel(_ title: String, keyHint: String) -> some View {
        HStack(spacing: 5) {
            Text(verbatim: title)
            Text(verbatim: keyHint)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .opacity(0.65)
        }
    }

    // MARK: - Keyboard Handling

    private func handleShortcut(
        _ event: NSEvent,
        for request: PiPermissionApprovalRequest,
        showDetails: Bool,
        showRejectReason: Bool
    ) -> Bool {
        let flags = event.modifierFlags
            .intersection(.deviceIndependentFlagsMask)
            .subtracting([.capsLock, .numericPad, .function])
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""

        // Modifier shortcuts (`⌥⌘Y`, `⌥⌘S`, `⌥⌘N`) work even while the composer has focus.
        if flags == [.command, .option] {
            switch key {
            case "y":
                controller.respondToPermission(request, decision: .allowOnce)
                return true
            case "s":
                controller.respondToPermission(request, decision: .allowSession)
                return true
            case "n":
                controller.respondToPermission(request, decision: .reject(reason: nil))
                return true
            default:
                return false
            }
        }

        // Escape dismisses the open reject-reason field.
        if event.keyCode == 53, showRejectReason {
            rejectingRequestID = nil
            isRejectReasonFocused = false
            return true
        }

        // Single-letter shortcuts only fire when no editable text input owns focus.
        guard flags.isEmpty, !Self.isEditableTextFirstResponder() else {
            return false
        }

        switch key {
        case "y":
            controller.respondToPermission(request, decision: .allowOnce)
            return true
        case "s":
            controller.respondToPermission(request, decision: .allowSession)
            return true
        case "a":
            controller.respondToPermission(request, decision: .allowAlways(rule: request.suggestedRule))
            return true
        case "n":
            controller.respondToPermission(request, decision: .reject(reason: nil))
            return true
        case "r":
            if showRejectReason {
                rejectingRequestID = nil
                isRejectReasonFocused = false
            } else {
                rejectingRequestID = request.id
                isRejectReasonFocused = true
            }
            return true
        case "d":
            if request.formattedArgumentsJSON != nil {
                expandedRequestID = showDetails ? nil : request.id
                return true
            }
            return false
        default:
            return false
        }
    }

    private static func isEditableTextFirstResponder() -> Bool {
        guard let responder = NSApp.keyWindow?.firstResponder else { return false }
        if let textView = responder as? NSTextView {
            return textView.isEditable
        }
        if responder is NSText {
            return true
        }
        let className = NSStringFromClass(type(of: responder))
        if className.contains("STTextView") || className.contains("CodeEdit") || className.contains("Terminal") {
            return true
        }
        return false
    }

    private func submitReject(for request: PiPermissionApprovalRequest) {
        let trimmed = rejectReason.trimmingCharacters(in: .whitespacesAndNewlines)
        controller.respondToPermission(
            request,
            decision: .reject(reason: trimmed.isEmpty ? nil : trimmed)
        )
        rejectReason = ""
        rejectingRequestID = nil
        isRejectReasonFocused = false
    }

    private func riskTint(_ risk: PiPermissionRisk) -> Color {
        switch risk {
        case .high: return .red
        case .medium: return .orange
        case .low: return .blue
        }
    }
}

/// Window-scoped key monitor active only while `PermissionApprovalBanner` is mounted
/// in the key window and no modal sheet is presented above it.
private struct PermissionApprovalShortcutMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var onKey: (NSEvent) -> Bool

    func makeNSView(context: Context) -> MonitorView {
        let view = MonitorView()
        view.isEnabled = isEnabled
        view.onKey = onKey
        return view
    }

    func updateNSView(_ nsView: MonitorView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.onKey = onKey
    }

    static func dismantleNSView(_ nsView: MonitorView, coordinator: ()) {
        nsView.tearDown()
    }

    final class MonitorView: NSView {
        var isEnabled = false
        var onKey: ((NSEvent) -> Bool)?
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil {
                installIfNeeded()
            } else {
                tearDown()
            }
        }

        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow == nil {
                tearDown()
            }
            super.viewWillMove(toWindow: newWindow)
        }

        isolated deinit {
            tearDown()
        }

        private func installIfNeeded() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled,
                      let hostWindow = self.window,
                      hostWindow.isKeyWindow,
                      hostWindow.attachedSheet == nil,
                      event.window === hostWindow else {
                    return event
                }
                return (self.onKey?(event) == true) ? nil : event
            }
        }

        func tearDown() {
            if let token = monitor {
                NSEvent.removeMonitor(token)
                monitor = nil
            }
        }
    }
}
