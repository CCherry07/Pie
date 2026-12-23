//
//  SessionView.swift
//  PiCode
//
//  One active session: transcript, trust gate, and the composer.
//
//  The composer *floats over* the transcript rather than sitting under it. It is
//  the only thing at the bottom of the window, and the transcript keeps the whole
//  height behind it — so a long conversation is never pushed up by the prompt
//  box, and the box never grows past two lines (§6). Nothing is rendered below
//  the composer: the facts a footer used to repeat (runtime, model, thinking,
//  context, tool counts, git branch, extension status) are in the inspector's
//  Context pane. The live status — streaming, compacting, retrying — is in the
//  transcript's own footer; the queue sits directly above the composer, because
//  it is the next thing the user is about to send, not something to scroll past.
//

import SwiftUI

/// Discrete responsive layout metrics derived from the session pane width so
/// resizing splits or windows only invalidates `SessionView.body` when crossing
/// an actual density breakpoint instead of on every pixel.
private struct SessionLayoutMetrics: Equatable {
    var horizontalPadding: CGFloat
    var composerTier: ComposerLayoutTier
    var composerBottomPadding: CGFloat

    static func resolve(forPaneWidth width: CGFloat, isCompactPane: Bool) -> SessionLayoutMetrics {
        let horizontalPadding = ConversationLayout.responsiveHorizontalPadding(
            forPaneWidth: width,
            isSidecar: isCompactPane
        )
        let effectiveWidth = width > 0
            ? max(0, width - horizontalPadding * 2)
            : (isCompactPane ? 406 : 680)
        let composerTier = ComposerLayoutTier.resolve(
            availableWidth: effectiveWidth,
            isSidecar: isCompactPane
        )
        let composerBottomPadding: CGFloat = (isCompactPane || (width > 0 && width < 460)) ? 12 : 16
        return SessionLayoutMetrics(
            horizontalPadding: horizontalPadding,
            composerTier: composerTier,
            composerBottomPadding: composerBottomPadding
        )
    }
}

/// Non-observable box holding the composer's latest top Y coordinate in `paneSpace`
/// solely for the first-prompt flight animation, so vertical drags (terminal/window
/// resize) never invalidate `SessionView.body`.
@MainActor
private final class ComposerTopTracker {
    var top: CGFloat = 0
}

/// Distinguishes the primary workspace chat, interactive Sidecar companion chats,
/// and read-only subagent session views sharing the same `SessionView` + `ConversationView` stack.
enum SessionPresentationRole: Equatable, Sendable {
    case main
    case sidecar
    case subagentReadOnly

    var isReadOnly: Bool { self == .subagentReadOnly }
    var isCompactPane: Bool { self == .sidecar || self == .subagentReadOnly }
}

struct SessionView: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var composerFocusTick: Int
    var role: SessionPresentationRole = .main
    /// Optional known starting pane width (e.g. Sidecar floating panel or Inspector width)
    /// so Frame 1 already uses the final responsive padding and composer layout tier
    /// without a Frame 2 layout snap mid-transition.
    var initialPaneWidth: CGFloat? = nil

    @State private var composerHeight: CGFloat = 0
    @State private var composerTopTracker = ComposerTopTracker()
    @State private var measuredLayoutMetrics: SessionLayoutMetrics?
    /// Whether the empty-chat landing is drawn: the question with the composer
    /// right under it, both centred in the pane. It trails `isLanding` so the
    /// change can be animated (or not) depending on what caused it.
    @State private var showsLanding: Bool?
    /// The controller `showsLanding` was last synced for; a landing change that
    /// comes with a different controller is a session switch, not a send.
    @State private var landingControllerID: ObjectIdentifier?
    /// The first prompt of a new chat while it flies from the composer to the
    /// top of the transcript. The transcript is hidden until it lands.
    @State private var flyingPrompt: FlyingPrompt?
    /// Allows expanding folded secondary tray sections (annotations/queue) while
    /// an urgent approval/trust prompt is active; resets automatically once resolved.
    @State private var isSecondaryTrayExpandedDuringUrgent = false
    @State private var isExecutingPlan = false
    @State private var isTakingOverBackground = false
    @State private var daemonApprovalNotes: [String: String] = [:]
    @State private var resolvingDaemonApprovalIDs: Set<String> = []

    private nonisolated static let paneSpace = "picode-session-pane"
    private static let landingAnimation = Animation.spring(response: 0.5, dampingFraction: 0.86)

    /// The transcript's own backdrop, so the fade under the composer hides
    /// scrolled-away rows in the colour they were already drawn on.
    private var backdrop: Color { AppTheme.background }
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private var resolvedLayoutMetrics: SessionLayoutMetrics {
        measuredLayoutMetrics ?? SessionLayoutMetrics.resolve(
            forPaneWidth: initialPaneWidth ?? 0,
            isCompactPane: role.isCompactPane
        )
    }

    private var effectiveComposerHeight: CGFloat {
        composerHeight > 0 ? composerHeight : (role.isCompactPane ? 96 : 104)
    }

    private var responsiveHorizontalPadding: CGFloat {
        resolvedLayoutMetrics.horizontalPadding
    }

    private var responsiveComposerTier: ComposerLayoutTier {
        resolvedLayoutMetrics.composerTier
    }

    private var composerBottomPadding: CGFloat {
        resolvedLayoutMetrics.composerBottomPadding
    }

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        return VStack(spacing: 0) {
            if !role.isReadOnly && showsConnectionBanner {
                connectionBanner
                    .padding(.horizontal, responsiveHorizontalPadding)
                    .padding(.top, 10)
            }

            ConversationView(state: state, controller: controller,
                             bottomInset: role.isReadOnly ? 16 : (effectiveComposerHeight + composerBottomPadding),
                             role: role)
                // Keep the warm WKWebView alive across session switches so changing
                // chats reuses the running WebContent process instead of cold-booting
                // a new WebView (~500ms saved on every sidebar click).
                // Hidden, not removed, while the landing shows and while the
                // first prompt is in flight: the transcript keeps measuring
                // itself, and its first row appears exactly where the flying
                // copy lands.
                .opacity((!role.isReadOnly && (isShowingLanding || flyingPrompt != nil)) ? 0 : 1)
                .overlay(alignment: .bottom) {
                    if !role.isReadOnly {
                        composerFade
                    }
                }
                .overlay {
                    if !role.isReadOnly {
                        composerLayer
                    }
                }
                .overlay(alignment: .top) {
                    if !role.isReadOnly {
                        promptFlight
                    }
                }
                .coordinateSpace(name: Self.paneSpace)
        }
        .environment(\.conversationHorizontalPadding, responsiveHorizontalPadding)
        .environment(\.composerLayoutTier, responsiveComposerTier)
        .onGeometryChange(for: SessionLayoutMetrics?.self) { proxy in
            let width = proxy.size.width
            guard width.isFinite, width > 0 else { return nil }
            return SessionLayoutMetrics.resolve(forPaneWidth: width, isCompactPane: role.isCompactPane)
        } action: { newMetrics in
            if let newMetrics, measuredLayoutMetrics != newMetrics {
                measuredLayoutMetrics = newMetrics
            }
        }
        // Notifications no longer float over the transcript: the content header's
        // bell opens them in the right panel, where the list has the full height
        // of the column and cannot cover the conversation.
        .animation(.easeInOut(duration: 0.18), value: controller.trustState)
        .onAppear { syncLanding() }
        .onChange(of: isLanding) { wasLanding, landing in
            syncLanding(sent: wasLanding && !landing)
        }
    }

    // MARK: - Landing

    /// An empty chat with nothing left to load: the question and the composer
    /// sit together in the middle of the pane until the first prompt is sent.
    private var isLanding: Bool {
        if role.isReadOnly { return false }
        let waitingForOpen = role == .main
            && state.sessionOpeningKey == state.selectedSessionKey
            && state.sessionOpenRevision != state.sessionOpenCompletedRevision
        return !controller.hasTranscriptItems
            && !controller.isLoadingTranscriptHistory
            && !waitingForOpen
    }

    private var isShowingLanding: Bool { showsLanding ?? isLanding }

    /// Follows `isLanding`. Sending the first prompt animates: the composer
    /// drops to the bottom while the prompt flies from it to the top of the
    /// transcript. Anything else — opening another session, a failed send
    /// putting the chat back to empty — just changes the layout.
    private func syncLanding(sent: Bool = false) {
        let controllerID = ObjectIdentifier(controller)
        defer { landingControllerID = controllerID }
        guard landingControllerID == controllerID, showsLanding != nil else {
            showsLanding = isLanding
            return
        }

        if sent, controller.items.count == 1,
           let first = controller.items.first, first.kind == .user {
            let parsed = PromptContextCodec.parse(first.text)
            let flight = FlyingPrompt(
                text: parsed.userText,
                contexts: parsed.contexts,
                from: composerTopTracker.top + 8
            )
            flyingPrompt = flight
            withAnimation(Self.landingAnimation) { showsLanding = false }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(550))
                guard flyingPrompt?.id == flight.id else { return }
                withAnimation(.easeOut(duration: 0.15)) { flyingPrompt = nil }
            }
        } else {
            flyingPrompt = nil
            withAnimation(Self.landingAnimation) { showsLanding = isLanding }
        }
    }

    /// The composer, at the bottom of the pane in a conversation and under the
    /// question in the middle of it in an empty chat. It is the same view in
    /// both places (only the spacers around it come and go), so it keeps its
    /// focus and draft while it moves.
    private var composerLayer: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 0)
            if isShowingLanding {
                if role == .sidecar {
                    SidecarPromptHero(
                        projectName: controller.projectName,
                        isLinkedToMain: state.isActiveSidecarLinkedToMain
                    )
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .offset(y: -10)))
                } else {
                    BuildPromptHero(projectName: controller.projectName)
                        .padding(.bottom, 6)
                        .transition(.opacity.combined(with: .offset(y: -16)))
                }
            }
            ConversationColumn { composerStack }
            if isShowingLanding {
                Spacer(minLength: 0)
            }
        }
    }

    @ViewBuilder
    private var promptFlight: some View {
        if let flyingPrompt {
            FlyingPromptBubble(prompt: flyingPrompt, to: 12, animation: Self.landingAnimation)
                .allowsHitTesting(false)
                .transition(.opacity)
        }
    }

    // MARK: - Floating composer

    /// The fade sits *behind* the box, in the transcript's colours, and clicks
    /// anywhere on it go through to the transcript. The landing has nothing
    /// under the box to fade, so it is drawn only in a conversation.
    ///
    /// The box is put in `ConversationColumn`, the same column the transcript's
    /// rows are in, so it is exactly as wide as the text it floats over instead
    /// of as wide as the pane.
    private var composerFade: some View {
        let bottomOpacity: Double = reduceTransparency ? 1.0 : 0.65
        let fadeHeight: CGFloat = reduceTransparency ? (composerHeight + 28) : min(max(composerHeight, 48), 96)
        return LinearGradient(
            colors: [backdrop.opacity(0), backdrop.opacity(bottomOpacity)],
            startPoint: .top,
            endPoint: .bottom
        )
        .frame(height: fadeHeight)
        .opacity(isShowingLanding ? 0 : 1)
        .allowsHitTesting(false)
    }

    /// The widgets an extension set. Both placements are drawn above the box:
    /// PiCode has nothing below the composer any more (§6), and a widget that is
    /// received but never shown is worse than one in the other slot.
    private var composerStack: some View {
        VStack(spacing: 8) {
            ComposerView(
                state: state,
                controller: controller,
                focusTick: composerFocusTick,
                role: role,
                tray: hasTrayContent ? AnyView(trayContent) : nil,
                onOpenContext: { state.openSettings(tab: .sessions) }
            )
        }
        .padding(.top, 8)
        .padding(.bottom, composerBottomPadding)
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { newHeight in
            if newHeight.isFinite, abs(newHeight - composerHeight) > 0.5 {
                composerHeight = newHeight
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.frame(in: .named(Self.paneSpace)).minY
        } action: { minY in
            if minY.isFinite {
                composerTopTracker.top = minY
            }
        }
    }

    // MARK: - Tray

    /// Crash / interrupted-tool recovery stays as a tray banner because it surfaces
    /// unresolved tools and a Discard option; normal Paused and Stopped turns surface
    /// directly as a Play button in the composer's primary action slot.
    private var showsRunResumeBanner: Bool {
        role == .main
            && !controller.hasPendingWork
            && !controller.isSubmittingPrompt
            && controller.connection.isConnected
            && controller.pendingRecovery != nil
    }

    private var showsPlanExecuteBanner: Bool {
        PlanExecutePolicy.shouldDisplayBanner(
            hasCompletedPlanTurn: controller.showsPlanExecuteBanner,
            isMainRole: role == .main,
            supportsPermissions: controller.supportsPermissions,
            permissionMode: controller.permissionMode,
            hasPendingWork: controller.hasPendingWork,
            hasPendingPermissionRequest: !controller.pendingPermissionRequests.isEmpty
        )
    }

    private var trayCollapsePolicy: ComposerTrayCollapsePolicy {
        ComposerTrayCollapsePolicy(
            hasUrgentPrompt: !controller.pendingPermissionRequests.isEmpty
                || !controller.pendingDaemonApprovals.isEmpty
                || controller.isBackgroundDaemonSession
                || needsTrustDecision,
            pendingAnnotationCount: role == .main ? controller.reviewAnnotations.count : 0,
            queuedMessageCount: controller.queue.count,
            showsPlanExecute: showsPlanExecuteBanner,
            userExpandedSecondary: isSecondaryTrayExpandedDuringUrgent
        )
    }

    /// Everything the agent has to say above the composer, drawn in the
    /// composer's tray: one light, borderless band tucked behind the box.
    private var trayContent: some View {
        let policy = trayCollapsePolicy
        return VStack(alignment: .leading, spacing: 0) {
            if controller.isBackgroundDaemonSession || !controller.pendingDaemonApprovals.isEmpty {
                backgroundDaemonTray
            }

            if !controller.pendingPermissionRequests.isEmpty {
                PermissionApprovalBanner(controller: controller)
            }

            ExtensionWidgetStrip(controller: controller, placement: .aboveEditor)
            ExtensionWidgetStrip(controller: controller, placement: .belowEditor)

            if let notice = controller.compatibilityNotices.last {
                BannerView(
                    level: .info,
                    title: "Pi offered a surface PiCode cannot render: \(notice.surface)",
                    verbatimMessage: notice.detail
                )
            }

            if needsTrustDecision {
                ProjectTrustPrompt(controller: controller)
            } else if controller.trustState == .untrusted {
                UntrustedProjectNotice(controller: controller)
            }

            if policy.shouldCollapseSecondary {
                collapsedSecondaryTrayStrip(parts: policy.collapsedSummaryParts)
            } else {
                if policy.hasUrgentPrompt && policy.hasSecondaryContent {
                    HStack(spacing: 6) {
                        Spacer(minLength: 0)
                        Button("Collapse queued items") {
                            isSecondaryTrayExpandedDuringUrgent = false
                        }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 2)
                }

                if showsRunResumeBanner {
                    runResumeBanner
                }

                if showsPlanExecuteBanner {
                    planExecuteBanner
                }

                if role == .main, !controller.reviewAnnotations.isEmpty {
                    PendingAnnotationsTrayView(state: state, controller: controller)
                }

                if !controller.queue.isEmpty {
                    queuedPrompts
                }
            }
        }
        .onChange(of: policy.hasUrgentPrompt) { _, urgent in
            if !urgent && isSecondaryTrayExpandedDuringUrgent {
                isSecondaryTrayExpandedDuringUrgent = false
            }
        }
    }

    private func collapsedSecondaryTrayStrip(parts: [String]) -> some View {
        HStack(spacing: 8) {
            HugeIcon(name: "task-add-01", size: 12)
                .foregroundStyle(.secondary)
            Text(verbatim: parts.joined(separator: " · "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            Spacer(minLength: 4)
            Button("Show") {
                isSecondaryTrayExpandedDuringUrgent = true
            }
            .font(.caption.weight(.medium))
            .buttonStyle(.borderless)
            .foregroundStyle(AppTheme.accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }

    private var planExecuteBanner: some View {
        HStack(spacing: 8) {
            HugeIcon(name: "list-checks", size: 14)
                .foregroundStyle(AppTheme.accent)

            Text("Plan ready")
                .font(Typography.noticeSemibold)
                .foregroundStyle(.primary)

            Spacer(minLength: 4)

            Button {
                guard !isExecutingPlan else { return }
                isExecutingPlan = true
                Task {
                    _ = await controller.executeCurrentPlan(mode: .acceptEdits)
                    isExecutingPlan = false
                }
            } label: {
                Text("Execute (Accept Edits)")
            }
            .buttonStyle(.settingsPillProminent)
            .disabled(isExecutingPlan)

            Button {
                guard !isExecutingPlan else { return }
                isExecutingPlan = true
                Task {
                    _ = await controller.executeCurrentPlan(mode: .auto)
                    isExecutingPlan = false
                }
            } label: {
                Text("Execute (Auto)")
            }
            .buttonStyle(.settingsPill)
            .disabled(isExecutingPlan)

            Button("Keep Planning") {
                controller.dismissPlanExecuteBanner()
                state.run(.focusComposer)
            }
            .buttonStyle(.borderless)
            .font(.caption)
            .foregroundStyle(.secondary)
            .disabled(isExecutingPlan)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var runResumeBanner: some View {
        let recovery = controller.pendingRecovery
        let isPaused = controller.isSuspended
        let iconName = recovery != nil ? "exclamationmark.triangle.fill" : (isPaused ? "pause.circle.fill" : "play.circle.fill")
        let tint: Color = (recovery != nil || isPaused) ? .orange : AppTheme.accent
        let title: String = {
            if recovery != nil {
                return L10n.string("Run interrupted")
            }
            if isPaused {
                return L10n.string("Paused")
            }
            return L10n.string("Stopped before finishing")
        }()
        let subtitle: String? = {
            if let recovery {
                return recovery.summaryText
            }
            if isPaused {
                return controller.suspendReason?.summary
            }
            return nil
        }()
        let actionLabel = (recovery != nil || isPaused) ? L10n.string("Resume") : L10n.string("Continue")

        return HStack(spacing: 8) {
            Image(systemName: iconName)
                .font(.system(size: 13.5, weight: .semibold))
                .foregroundStyle(tint)

            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: title)
                    .font(Typography.noticeSemibold)
                    .foregroundStyle(.primary)
                if let subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if recovery != nil {
                Button("Discard") {
                    Task { await controller.abandonInterrupted() }
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            Button {
                Task { await controller.resumeOrContinue() }
            } label: {
                Text(verbatim: actionLabel)
            }
            .buttonStyle(.settingsPillProminent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    @ViewBuilder
    private var backgroundDaemonTray: some View {
        VStack(alignment: .leading, spacing: 8) {
            if controller.isBackgroundDaemonSession {
                HStack(spacing: 8) {
                    HugeIcon(name: "globe", size: 13)
                        .foregroundStyle(AppTheme.accent)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Background Daemon Session")
                            .font(Typography.noticeSemibold)
                            .foregroundStyle(.primary)
                        Text("Live read-only stream. Take over to convert this into a full interactive session.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    if controller.canWriteSession {
                        Button {
                            guard !isTakingOverBackground else { return }
                            isTakingOverBackground = true
                            Task {
                                _ = await controller.takeoverBackgroundSession()
                                isTakingOverBackground = false
                            }
                        } label: {
                            if isTakingOverBackground {
                                ProgressView().controlSize(.mini)
                            } else {
                                Text("Take Over")
                            }
                        }
                        .buttonStyle(.settingsPillProminent)
                        .disabled(isTakingOverBackground)
                    }
                }
            }

            ForEach(controller.pendingDaemonApprovals) { approval in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Image(systemName: "shield.lefthalf.filled")
                            .font(.system(size: 12))
                            .foregroundStyle(.orange)
                        Text(verbatim: approval.toolName)
                            .font(.system(size: 12, weight: .semibold, design: .monospaced))
                        Text(verbatim: approval.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(2)
                        Spacer(minLength: 0)
                    }

                    if controller.canDecideApprovals {
                        HStack(spacing: 6) {
                            TextField(
                                L10n.string("Optional note…"),
                                text: Binding(
                                    get: { daemonApprovalNotes[approval.id] ?? "" },
                                    set: { daemonApprovalNotes[approval.id] = $0 }
                                )
                            )
                            .textFieldStyle(.roundedBorder)
                            .font(.caption)

                            let isResolving = resolvingDaemonApprovalIDs.contains(approval.id)
                            Button("Approve") {
                                resolveInlineDaemonApproval(approval, action: "approve")
                            }
                            .buttonStyle(.settingsPillProminent)
                            .disabled(isResolving)

                            Button("Approve Session") {
                                resolveInlineDaemonApproval(approval, action: "approve_session")
                            }
                            .buttonStyle(.settingsPill)
                            .disabled(isResolving)

                            Button("Reject") {
                                resolveInlineDaemonApproval(approval, action: "reject")
                            }
                            .buttonStyle(.settingsPill)
                            .disabled(isResolving)
                        }
                    } else {
                        Text("Approval requires owner or approver permissions.")
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(8)
                .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(AppTheme.cardStroke, lineWidth: 0.75))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }

    private func resolveInlineDaemonApproval(_ approval: RemotePendingApproval, action: String) {
        guard !resolvingDaemonApprovalIDs.contains(approval.id) else { return }
        resolvingDaemonApprovalIDs.insert(approval.id)
        let rawNote = daemonApprovalNotes[approval.id]?.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = (rawNote?.isEmpty == false) ? rawNote : nil
        Task {
            await controller.resolveDaemonApproval(id: approval.id, action: action, note: note)
            resolvingDaemonApprovalIDs.remove(approval.id)
            daemonApprovalNotes.removeValue(forKey: approval.id)
            if let hostID = controller.remoteTarget?.hostID,
               let host = state.remoteHosts.hosts.first(where: { $0.id == hostID }) {
                await state.remoteCatalog.refresh(host: host, remoteHosts: state.remoteHosts)
            }
        }
    }

    private var hasTrayContent: Bool {
        controller.isBackgroundDaemonSession
            || !controller.pendingDaemonApprovals.isEmpty
            || !controller.pendingPermissionRequests.isEmpty
            || !(controller.extensionWidgets[.aboveEditor] ?? [:]).isEmpty
            || !(controller.extensionWidgets[.belowEditor] ?? [:]).isEmpty
            || !controller.compatibilityNotices.isEmpty
            || needsTrustDecision
            || controller.trustState == .untrusted
            || showsRunResumeBanner
            || showsPlanExecuteBanner
            || (role == .main && !controller.reviewAnnotations.isEmpty)
            || !controller.queue.isEmpty
    }

    // MARK: - Queue

    /// Prompts typed while Pi was busy, in the order Pi will take them: steers
    /// first, then follow-ups. They stack directly above the composer, so a
    /// prompt that is still waiting its turn can never scroll out of sight — and
    /// "one after another" is visible as a numbered list rather than implied.
    private var queuedPrompts: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                HugeIcon(name: "task-add-01")
                    .imageScale(.small)
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                Button("Clear") { Task { await controller.clearQueue() } }
                    .font(Typography.notice)
                    .buttonStyle(.borderless)
                    .help("Drop everything Pi has queued")
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 6)

            queuedMessageList
                .padding(.bottom, 5)
        }
    }

    /// A short queue grows to fit; a long one scrolls rather than shouldering the
    /// composer off the bottom of the window.
    @ViewBuilder
    private var queuedMessageList: some View {
        let rows = VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(queuedMessages.enumerated()), id: \.element.id) { index, message in
                if index > 0 {
                    Divider().padding(.leading, 32)
                }
                queuedMessageRow(position: index + 1, message)
            }
        }
        if queuedMessages.count > 3 {
            ScrollView { rows }
                .frame(maxHeight: 140)
        } else {
            rows
        }
    }

    private func queuedMessageRow(position: Int, _ message: QueuedPrompt) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text("\(position)")
                .font(Typography.notice.monospacedDigit())
                .foregroundStyle(.tertiary)
                .frame(width: 16, alignment: .trailing)
            VStack(alignment: .leading, spacing: 1) {
                Text(PromptContextCodec.cleanPromptSummary(from: message.text, limit: 160) ?? message.text)
                    .font(Typography.notice)
                    .lineLimit(2)
                    .truncationMode(.tail)
                Text(message.kind.caption)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 0)
            queueActions(for: message)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 5)
    }

    /// The three things a queued message can have done to it, as icon buttons so
    /// the row still reads as a line of text. Steering is offered only for a
    /// follow-up: a steering message is already going in at the current tool
    /// boundary, so steering it again would move it for no reason.
    @ViewBuilder
    private func queueActions(for message: QueuedPrompt) -> some View {
        HStack(spacing: 2) {
            if message.kind == .followUp {
                queueButton("arrow-up-right-01", help: "Steer into the current turn") {
                    Task { await controller.act(on: .steer, message: message.text) }
                }
            }
            queueButton("edit-02", help: "Edit in the composer") {
                Task { await controller.act(on: .edit, message: message.text) }
            }
            queueButton("delete-01", help: "Remove from the queue") {
                Task { await controller.act(on: .remove, message: message.text) }
            }
        }
    }

    private func queueButton(
        _ systemImage: String,
        help: LocalizedStringKey,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HugeIcon(name: systemImage)
                .imageScale(.small)
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help(help)
        .accessibilityLabel(help)
    }

    private var queuedMessages: [QueuedPrompt] {
        controller.queue.steering.map { QueuedPrompt(id: $0.id, text: $0.text, kind: .steer) }
            + controller.queue.followUp.map { QueuedPrompt(id: $0.id, text: $0.text, kind: .followUp) }
    }

    private struct QueuedPrompt: Identifiable {
        enum Kind {
            case steer, followUp

            var caption: String {
                switch self {
                case .steer: return L10n.string("steers this turn")
                case .followUp: return L10n.string("runs after this turn")
                }
            }
        }

        var id: UUID
        var text: String
        var kind: Kind
    }

    // MARK: - Connection

    private var showsConnectionBanner: Bool {
        switch controller.connection {
        case .disconnected, .failed: return true
        default: return false
        }
    }

    private var needsTrustDecision: Bool {
        controller.trustState == .asked
    }

    private var connectionBanner: some View {
        BannerView(
            level: .warning,
            verbatimTitle: connectionTitle,
            verbatimMessage: connectionMessage,
            actionTitle: "Restart \(controller.harness.displayName)",
            action: { Task { await controller.restart() } }
        )
    }

    private var connectionTitle: String {
        switch controller.connection {
        case .failed: return L10n.string("\(controller.harness.displayName) could not start")
        case .disconnected(let reason):
            if let reason {
                return L10n.string("\(controller.harness.displayName) stopped (\(reason))")
            }
            return L10n.string("\(controller.harness.displayName) stopped")
        default: return controller.connection.label
        }
    }

    private var connectionMessage: String? {
        switch controller.connection {
        case .failed(let message): return message
        case .disconnected: return L10n.string("The session transcript is still shown. Restart to continue working in this session.")
        default: return nil
        }
    }
}

// MARK: - First prompt flight

struct FlyingPrompt: Equatable {
    let id = UUID()
    var text: String
    var contexts: [PromptContext] = []
    /// The composer's text line, in the pane's coordinates.
    var from: CGFloat
}

/// A copy of the first prompt that travels from where it was typed — leading
/// edge, in the composer — to where the transcript draws it: a bubble on the
/// trailing edge at the top. It is drawn like `TranscriptRowView`'s user row so
/// the hand-off to the real row is invisible.
private struct FlyingPromptBubble: View {
    var prompt: FlyingPrompt
    var to: CGFloat
    var animation: Animation

    @Environment(\.colorScheme) private var colorScheme
    @State private var landed = false

    var body: some View {
        ConversationColumn {
            VStack(alignment: .leading, spacing: 6) {
                if !prompt.contexts.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        ForEach(prompt.contexts) { ctx in
                            let isQuote = ctx.kind == .quote || ctx.kind == .annotations || ctx.kind == .browserContext
                            HStack(spacing: 6) {
                                Image(systemName: isQuote ? "quote.opening" : "arrow.turn.up.left")
                                    .font(.system(size: 10, weight: isQuote ? .bold : .medium))
                                    .foregroundStyle(isQuote ? AppTheme.promptContextQuoteTint : .secondary)
                                Text(verbatim: flyingPillText(for: ctx))
                                    .font(.system(size: 12.5, weight: .medium))
                                    .foregroundStyle(isQuote ? AppTheme.promptContextQuoteTint : .primary.opacity(0.85))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Spacer(minLength: 4)
                                Text(L10n.string("Show"))
                                    .font(.system(size: 12, weight: .medium))
                                    .foregroundStyle(.primary.opacity(0.75))
                            }
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(AppTheme.promptContextPillFill, in: Capsule())
                        }
                    }
                }
                if !prompt.text.isEmpty {
                    Text(prompt.text)
                        .font(TranscriptStyle.text)
                        .lineSpacing(TranscriptStyle.lineSpacing)
                        .fixedSize(horizontal: false, vertical: true)
                        .multilineTextAlignment(.leading)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(TranscriptStyle.userBubbleFill(colorScheme).opacity(landed ? 1 : 0),
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(maxWidth: 520, alignment: .trailing)
            .frame(maxWidth: .infinity, alignment: landed ? .trailing : .leading)
        }
        .offset(y: landed ? to : prompt.from)
        .onAppear {
            withAnimation(animation) { landed = true }
        }
    }

    private func flyingPillText(for ctx: PromptContext) -> String {
        if let prefix = ctx.pillPrefixText, !prefix.isEmpty {
            if !ctx.preview.isEmpty && ctx.preview != prefix {
                return ctx.kind == .sidecarLinked ? "\(prefix) “\(ctx.preview)”" : "\(prefix) · \(ctx.preview)"
            }
            return prefix
        }
        return ctx.preview
    }
}

private struct SidecarPromptHero: View {
    var projectName: String
    var isLinkedToMain: Bool

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 6) {
                HugeIcon(name: "message-multiple-01", size: 15)
                    .foregroundStyle(.secondary)
                Text("Sidecar")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.primary)
            }
            Text(
                isLinkedToMain
                    ? "Explore questions alongside \(projectName) without crowding your main chat."
                    : "Standalone workspace thread for \(projectName)."
            )
            .font(.caption)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)
        }
        .padding(.horizontal, 18)
    }
}
