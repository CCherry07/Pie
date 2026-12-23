//
//  IOSConversationView.swift
//  PiCodeIOS
//
//  Live streaming conversation view powered directly by `PieCore.PiSessionController`,
//  `ConversationTurn`, and `ProcessFocusNarrator`, styled to match desktop Pie:
//  `#FFFFFF`/`#171717` canvas, `BuildPromptHero` landing, desktop user bubbles,
//  block-level Markdown with copyable fenced code cards, soft-tinted tool-call
//  badges, understated collapsible thinking rails, floating double-bezel composer
//  with tucked approval/queue tray, and jump-to-latest pill.
//

import PhotosUI
import PieCore
import SwiftUI
import UIKit

struct IOSConversationView: View {
    @Bindable var model: IOSAppModel
    let host: HostDescriptor
    @Bindable var controller: PiSessionController
    var routeTitle: String? = nil
    var dashboard: RemoteHostDashboardStore?

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.locale) private var locale

    @State private var draftText = ""
    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var pendingAttachments: [IOSPendingImageAttachment] = []
    @State private var isInspectorPresented = false
    @State private var isControlsSheetPresented = false
    @State private var autoScrollPinned = true
    @State private var isComposerFocused = false
    @State private var hasPerformedInitialScroll = false
    @State private var scrollToBottomTick = 0
    @State private var keyboardScrollToken = 0
    @State private var keyboardAnimationDuration: Double = 0.25

    private var horizontalColumnPadding: CGFloat {
        horizontalSizeClass == .regular ? 22 : 14
    }

    private var composerHorizontalPadding: CGFloat {
        horizontalSizeClass == .regular ? 22 : 12
    }

    var body: some View {
        let _ = locale
        ZStack {
            IOSTheme.background
                .ignoresSafeArea()

            VStack(spacing: 0) {
                statusHeaderBar
                transcriptScrollArea
            }
        }
        .navigationTitle(sessionTitle)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(.hidden, for: .tabBar)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    isInspectorPresented = true
                } label: {
                    Image(systemName: "doc.text.magnifyingglass")
                }
                .accessibilityLabel("Inspect Git & Files")

                Button {
                    isControlsSheetPresented = true
                } label: {
                    Image(systemName: "slider.horizontal.3")
                }
                .accessibilityLabel("Session Controls")
            }
        }
        .sheet(isPresented: $isInspectorPresented) {
            IOSWorkspaceInspectorSheet(
                host: host,
                controller: controller,
                onSendReviewComment: controller.canWriteSession ? { comment in
                    if draftText.isEmpty {
                        draftText = comment
                    } else {
                        draftText += "\n\n" + comment
                    }
                } : nil
            )
            .environment(\.locale, model.effectiveLocale)
            .preferredColorScheme(model.resolvedColorScheme)
        }
        .sheet(isPresented: $isControlsSheetPresented) {
            IOSSessionControlsSheet(
                model: model,
                host: host,
                controller: controller,
                fallbackModels: dashboard?.models ?? []
            )
            .environment(\.locale, model.effectiveLocale)
            .preferredColorScheme(model.resolvedColorScheme)
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            Task { await loadPickedPhotos(newItems) }
        }
        .onChange(of: draftText) { _, newValue in
            controller.drafts.setText(newValue, for: controller.draftKey)
        }
        .task {
            let savedDraft = controller.drafts.text(for: controller.draftKey)
            if draftText.isEmpty && !savedDraft.isEmpty {
                draftText = savedDraft
            }
            if !controller.connection.isConnected && controller.connection != .starting {
                await controller.start()
            }
        }
        .onDisappear {
            if model.speechDictation.isListening(for: composerDictationTargetID) {
                model.speechDictation.stop()
            }
        }
    }

    private var composerDictationTargetID: String {
        "ios-composer-\(host.id)-\(controller.sessionId ?? controller.projectPath)"
    }

    private var sessionTitle: String {
        if let name = controller.sessionName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty {
            return name
        }
        if let routeTitle = routeTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !routeTitle.isEmpty {
            return routeTitle
        }
        if let firstPrompt = controller.firstUserMessageText,
           let clean = PromptContextCodec.cleanPromptSummary(from: firstPrompt, limit: 60),
           !clean.isEmpty {
            return clean
        }
        let cwd = controller.projectPath
        if !cwd.isEmpty {
            return URL(fileURLWithPath: cwd).lastPathComponent
        }
        return IOSL10n.string("Remote Session")
    }

    private var projectDisplayName: String? {
        let cwd = controller.projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cwd.isEmpty {
            let name = URL(fileURLWithPath: cwd).lastPathComponent
            if !name.isEmpty, name != "/" {
                return name
            }
        }
        return host.displayName.isEmpty ? nil : host.displayName
    }

    // MARK: - Subtle Status Header Bar

    private var statusHeaderBar: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Circle()
                    .fill(connectionColor)
                    .frame(width: 7.5, height: 7.5)

                Text(verbatim: connectionLabel)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(IOSTheme.secondaryForeground)
                    .lineLimit(1)

                Spacer()

                if showsRetryButton {
                    Button("Retry") {
                        Task { await controller.retryRemoteConnection() }
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                }
            }
            .padding(.horizontal, horizontalColumnPadding)
            .padding(.vertical, 6)
            .frame(maxWidth: IOSComposerMetrics.maxContentWidth + horizontalColumnPadding * 2)

            Rectangle()
                .fill(IOSTheme.cardStroke.opacity(0.65))
                .frame(height: 0.5)
        }
        .background(IOSTheme.background)
    }

    private var showsRetryButton: Bool {
        if let remoteState = controller.remoteConnectionState {
            switch remoteState {
            case .reconnecting, .disconnected: return true
            case .live, .connecting, .syncingSnapshot: return false
            }
        }
        return !controller.connection.isConnected && controller.connection != .starting
    }

    private var connectionColor: Color {
        if let remoteState = controller.remoteConnectionState {
            switch remoteState {
            case .live: return .green
            case .connecting, .syncingSnapshot, .reconnecting: return .orange
            case .disconnected: return .red
            }
        }
        switch controller.connection {
        case .connected: return .green
        case .starting, .idle: return .orange
        case .failed, .disconnected: return .red
        }
    }

    private var connectionLabel: String {
        if let remoteState = controller.remoteConnectionState {
            switch remoteState {
            case .live(_, let seq):
                return IOSL10n.string("\(host.displayName) · Live (#\(seq))")
            case .connecting:
                return IOSL10n.string("Connecting to \(host.displayName)…")
            case .syncingSnapshot:
                return IOSL10n.string("Syncing transcript…")
            case .reconnecting(let attempt, _):
                return IOSL10n.string("Reconnecting (#\(attempt))…")
            case .disconnected:
                return IOSL10n.string("Disconnected")
            }
        }
        switch controller.connection {
        case .connected:
            return IOSL10n.string("\(host.displayName) · Live (#\(UInt64(0)))")
        case .starting, .idle:
            return IOSL10n.string("Connecting to \(host.displayName)…")
        case .failed, .disconnected:
            return IOSL10n.string("Disconnected")
        }
    }

    // MARK: - Unified Turn-Centric Transcript Timeline & Floating Composer

    private var turns: [ConversationTurn] {
        controller.turns
    }

    private var hidingThinking: Bool {
        model.thinkingDisplayMode == .hidden
    }

    private var showsBottomThinkingIndicator: Bool {
        ConversationTurnBuilder.showsThinkingIndicator(
            turns: turns,
            hidingThinking: hidingThinking,
            hasPendingWork: controller.isActiveOrSubmitting || controller.isStreaming,
            hasStatusBlocker: !controller.pendingPermissionRequests.isEmpty
                || !controller.pendingDaemonApprovals.isEmpty
                || !controller.dialogs.isEmpty
        )
    }

    private var streamingScrollSignature: Int {
        var hasher = Hasher()
        hasher.combine(controller.items.count)
        if let last = controller.items.last {
            hasher.combine(last.id)
            hasher.combine(last.text.count)
            hasher.combine(last.toolOutput?.count ?? 0)
            hasher.combine(last.isStreaming)
        }
        return hasher.finalize()
    }

    private struct TranscriptScrollMetrics: Equatable {
        var isNearBottom: Bool
        var visibleHeight: CGFloat
    }

    private var transcriptScrollArea: some View {
        let currentTurns = turns
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if currentTurns.isEmpty {
                        IOSBuildPromptHero(
                            projectName: projectDisplayName,
                            hostName: host.displayName,
                            cwd: controller.projectPath
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.top, 96)
                        .padding(.bottom, 32)
                    } else {
                        ForEach(currentTurns) { turn in
                            IOSConversationTurnView(
                                turn: turn,
                                thinkingDisplayMode: model.thinkingDisplayMode,
                                subagentsByID: controller.subagentsByID
                            )
                            .id(turn.id)
                        }

                        if showsBottomThinkingIndicator {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(verbatim: IOSL10n.string("Thinking…"))
                                    .font(.caption)
                                    .foregroundStyle(IOSTheme.secondaryForeground)
                            }
                            .padding(.top, 2)
                        }
                    }

                    if let error = controller.lastError {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(IOSTheme.errorForeground)
                                .padding(.top, 1)
                            Text(verbatim: IOSL10n.localizeActionMessage(error))
                                .font(.footnote)
                                .foregroundStyle(IOSTheme.errorForeground)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(
                            IOSTheme.errorBackground,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                    }

                    Color.clear
                        .frame(height: 6)
                        .id("transcript-bottom-anchor")
                }
                .padding(.horizontal, horizontalColumnPadding)
                .padding(.top, 14)
                .padding(.bottom, 10)
                .frame(maxWidth: IOSComposerMetrics.maxContentWidth + horizontalColumnPadding * 2)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom, for: .sizeChanges)
            .scrollDismissesKeyboard(.interactively)
            .onScrollGeometryChange(for: TranscriptScrollMetrics.self) { geo in
                let visibleHeight = geo.visibleRect.height
                let distanceFromBottom = geo.contentSize.height - geo.visibleRect.maxY
                let fitsInViewport = geo.contentSize.height <= visibleHeight + 4
                return TranscriptScrollMetrics(
                    isNearBottom: fitsInViewport || distanceFromBottom <= 80,
                    visibleHeight: (visibleHeight * 2).rounded() / 2
                )
            } action: { oldMetrics, newMetrics in
                let viewportShrank = oldMetrics.visibleHeight > 0
                    && newMetrics.visibleHeight < oldMetrics.visibleHeight - 2
                if viewportShrank && (autoScrollPinned || isComposerFocused) && !currentTurns.isEmpty {
                    autoScrollPinned = true
                    withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
                        proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                    }
                    return
                }
                if autoScrollPinned != newMetrics.isNearBottom {
                    autoScrollPinned = newMetrics.isNearBottom
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                floatingComposerContainer
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { note in
                if let duration = note.userInfo?[UIResponder.keyboardAnimationDurationUserInfoKey] as? Double,
                   duration > 0 {
                    keyboardAnimationDuration = duration
                }
                guard !currentTurns.isEmpty, autoScrollPinned || isComposerFocused else { return }
                autoScrollPinned = true
                keyboardScrollToken &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard !currentTurns.isEmpty, autoScrollPinned || isComposerFocused else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: keyboardScrollToken) { _, _ in
                guard !currentTurns.isEmpty else { return }
                withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(80))
                    guard autoScrollPinned || isComposerFocused else { return }
                    withAnimation(.easeOut(duration: keyboardAnimationDuration)) {
                        proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                    }
                }
            }
            .onChange(of: streamingScrollSignature) { _, _ in
                if !hasPerformedInitialScroll && !currentTurns.isEmpty {
                    hasPerformedInitialScroll = true
                    autoScrollPinned = true
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                } else if autoScrollPinned {
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: scrollToBottomTick) { _, _ in
                autoScrollPinned = true
                withAnimation(.easeOut(duration: 0.22)) {
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
            .onAppear {
                if !hasPerformedInitialScroll && !currentTurns.isEmpty {
                    hasPerformedInitialScroll = true
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    private var floatingComposerContainer: some View {
        VStack(spacing: 8) {
            if !controller.items.isEmpty && !autoScrollPinned {
                Button {
                    scrollToBottomTick &+= 1
                } label: {
                    Image(systemName: "arrow.down")
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(IOSTheme.foreground)
                        .frame(width: 34, height: 34)
                        .background(IOSTheme.composerFill, in: Circle())
                        .overlay(
                            Circle()
                                .strokeBorder(IOSTheme.cardStroke, lineWidth: 0.85)
                        )
                        .shadow(color: IOSTheme.composerShadow, radius: 8, y: 3)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Jump to latest")
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            }

            IOSComposerView(
                controller: controller,
                fallbackModels: dashboard?.models ?? [],
                speechDictation: model.speechDictation,
                dictationTargetID: composerDictationTargetID,
                dictationLocale: model.dictationLocale,
                dictationPreferOnDevice: model.dictationPreferOnDevice,
                draftText: $draftText,
                selectedPhotoItems: $selectedPhotoItems,
                pendingAttachments: $pendingAttachments,
                onSend: sendCurrentDraft,
                onSteer: { text in
                    model.speechDictation.stop()
                    Task { _ = await controller.send(text: text, delivery: .steer, clearComposerDraft: false) }
                },
                onFollowUp: { text in
                    model.speechDictation.stop()
                    Task { _ = await controller.send(text: text, delivery: .followUp, clearComposerDraft: false) }
                },
                onPause: {
                    Task { await controller.pause() }
                },
                onResume: {
                    Task { await controller.resumeOrContinue() }
                },
                onAbandonRecovery: {
                    Task { await controller.abandonInterrupted() }
                },
                onAbort: {
                    model.speechDictation.stop()
                    Task { await controller.abort() }
                },
                onFocusChange: { focused in
                    isComposerFocused = focused
                    if focused && !controller.items.isEmpty {
                        autoScrollPinned = true
                    }
                }
            )
            .frame(maxWidth: IOSComposerMetrics.maxContentWidth)
            .padding(.horizontal, composerHorizontalPadding)
            .padding(.bottom, 8)
        }
        .padding(.top, 10)
        .frame(maxWidth: .infinity)
        .background {
            LinearGradient(
                stops: [
                    .init(color: IOSTheme.background.opacity(0), location: 0),
                    .init(color: IOSTheme.background.opacity(0.86), location: 0.34),
                    .init(color: IOSTheme.background, location: 0.72),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
            .allowsHitTesting(false)
        }
        .animation(.easeOut(duration: 0.16), value: autoScrollPinned)
    }

    private func sendCurrentDraft() {
        guard !controller.isSubmittingPrompt else { return }
        if model.speechDictation.isListening(for: composerDictationTargetID) {
            model.speechDictation.stop()
        }
        let text = draftText
        let attachmentsSnapshot = pendingAttachments
        autoScrollPinned = true
        Task {
            _ = await IOSComposerDraftSubmitter.submit(
                draftText: text,
                attachments: attachmentsSnapshot,
                performSend: { body, pieAttachments in
                    await controller.send(
                        text: body,
                        attachments: pieAttachments,
                        delivery: .automatic,
                        clearComposerDraft: true
                    )
                },
                onSuccessClear: {
                    if draftText == text {
                        draftText = ""
                    }
                    pendingAttachments = []
                    selectedPhotoItems = []
                }
            )
        }
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        var loaded: [IOSPendingImageAttachment] = []
        for (index, item) in items.enumerated() {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let image = UIImage(data: data)
                let jpegData = image?.jpegData(compressionQuality: 0.82) ?? data
                let fileName = IOSL10n.string("Image \(index + 1)")
                loaded.append(
                    IOSPendingImageAttachment(
                        fileName: fileName,
                        data: jpegData,
                        mimeType: image != nil ? "image/jpeg" : "application/octet-stream",
                        previewImage: image
                    )
                )
            }
        }
        pendingAttachments = loaded
    }
}

// MARK: - Draft Preservation Helper (Clears Only After Confirmed Send / Blob Upload)

@MainActor
enum IOSComposerDraftSubmitter {
    @discardableResult
    static func submit(
        draftText: String,
        attachments: [IOSPendingImageAttachment],
        performSend: (String, [PieCore.Attachment]) async -> Bool,
        onSuccessClear: () -> Void
    ) async -> Bool {
        let pieAttachments: [PieCore.Attachment] = attachments.map { item in
            PieCore.Attachment(
                kind: .image,
                fileName: item.fileName,
                mimeType: item.mimeType,
                byteSize: item.data.count,
                imageData: item.data.base64EncodedString()
            )
        }
        let sent = await performSend(draftText, pieAttachments)
        if sent {
            onSuccessClear()
        }
        return sent
    }
}

// MARK: - Empty Chat Hero (Matched to Desktop BuildPromptHero)

private struct IOSBuildPromptHero: View {
    var projectName: String?
    var hostName: String
    var cwd: String

    var body: some View {
        VStack(spacing: 10) {
            heroTitle
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(IOSTheme.foreground)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .minimumScaleFactor(0.8)

            if !cwd.isEmpty {
                Text(verbatim: "\(hostName) · \(cwd)")
                    .font(.caption.monospaced())
                    .foregroundStyle(IOSTheme.tertiaryForeground)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .padding(.horizontal, 20)
    }

    private var heroTitle: Text {
        guard let projectName, !projectName.isEmpty else {
            return Text("What should we build?")
        }
        let styledProject = Text(verbatim: projectName)
            .underline(true, pattern: .dot, color: IOSTheme.secondaryForeground)
        return Text("What should we build in \(styledProject)?")
    }
}

// MARK: - Turn-Centric Transcript Rendering (`ConversationTurn` + `ProcessFocusNarrator`)

private struct IOSConversationTurnView: View {
    let turn: ConversationTurn
    let thinkingDisplayMode: RemoteThinkingDisplayMode
    let subagentsByID: [String: SubagentSessionSummary]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let prompt = turn.prompt {
                let parsed = PromptContextCodec.parse(prompt.text)
                let displayText = parsed.userText.isEmpty ? prompt.text : parsed.userText
                HStack {
                    Spacer(minLength: 42)
                    Text(verbatim: displayText)
                        .font(.system(size: 15))
                        .lineSpacing(4)
                        .foregroundStyle(IOSTheme.foreground)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            IOSTheme.userBubble,
                            in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                        )
                        .frame(maxWidth: 520, alignment: .trailing)
                        .textSelection(.enabled)
                }
                .padding(.top, 4)
            }

            ForEach(turn.visibleSegments(hidingThinking: thinkingDisplayMode == .hidden)) { segment in
                switch segment {
                case .activityGroup(let row):
                    IOSProcessGroupView(
                        row: row,
                        thinkingDisplayMode: thinkingDisplayMode,
                        subagentsByID: subagentsByID
                    )

                case .assistantProse(let item):
                    let isError = item.stopReason == "error" || (item.errorMessage?.isEmpty == false)
                    let bodyText = item.text.isEmpty ? (item.errorMessage ?? "") : item.text
                    VStack(alignment: .leading, spacing: 10) {
                        if !bodyText.isEmpty {
                            IOSMarkdownContentView(
                                raw: bodyText,
                                isError: isError
                            )
                            .contextMenu {
                                Button {
                                    UIPasteboard.general.string = bodyText
                                } label: {
                                    Label("Copy Response", systemImage: "doc.on.doc")
                                }
                            }
                        }

                        if item.isStreaming {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text("Streaming…")
                                    .font(.caption)
                                    .foregroundStyle(IOSTheme.secondaryForeground)
                            }
                            .padding(.top, 2)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                case .notice(let item):
                    noticeRow(item)
                }
            }
        }
    }

    @ViewBuilder
    private func noticeRow(_ item: TranscriptItem) -> some View {
        let noticeText: String = {
            if item.kind == .compaction {
                return IOSL10n.string("Context compacted")
            }
            if !item.text.isEmpty {
                return IOSL10n.localizeSystemMessage(item.text)
            }
            return item.errorMessage ?? ""
        }()

        if !noticeText.isEmpty {
            if item.kind == .error {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(IOSTheme.errorForeground)
                        .padding(.top, 1)
                    Text(verbatim: noticeText)
                        .font(.footnote)
                        .foregroundStyle(IOSTheme.errorForeground)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    IOSTheme.errorBackground,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
            } else if item.kind != .turnDuration {
                HStack {
                    Spacer()
                    Text(verbatim: noticeText)
                        .font(.caption)
                        .foregroundStyle(IOSTheme.secondaryForeground)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 4)
                        .background(IOSTheme.composerContextFill, in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(IOSTheme.cardStroke.opacity(0.6), lineWidth: 0.5)
                        )
                    Spacer()
                }
            }
        }
    }
}

private struct IOSCollapsibleLayout: Layout {
    var progress: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let child = subviews.first else { return .zero }
        let full = child.sizeThatFits(proposal)
        return CGSize(width: full.width, height: max(0, full.height * progress))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let child = subviews.first else { return }
        let full = child.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
        child.place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: full.height)
        )
    }
}

private nonisolated struct IOSCollapsibleModifier: ViewModifier, Animatable {
    var progress: CGFloat

    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    @MainActor
    func body(content: Content) -> some View {
        IOSCollapsibleLayout(progress: progress) {
            content
        }
        .opacity(Double(min(1, progress * 1.35)))
        .clipped()
    }
}

private struct IOSCollapsibleSection<Content: View>: View {
    let isExpanded: Bool
    @ViewBuilder var content: () -> Content

    @State private var isMounted: Bool
    @State private var progress: CGFloat
    @State private var transitionTask: Task<Void, Never>?

    init(isExpanded: Bool, @ViewBuilder content: @escaping () -> Content) {
        self.isExpanded = isExpanded
        self.content = content
        _isMounted = State(initialValue: isExpanded)
        _progress = State(initialValue: isExpanded ? 1 : 0)
    }

    var body: some View {
        Group {
            if isMounted {
                content()
                    .modifier(IOSCollapsibleModifier(progress: progress))
            }
        }
        .onChange(of: isExpanded) { _, expanded in
            transitionTask?.cancel()
            if expanded {
                if !isMounted {
                    progress = 0
                    isMounted = true
                    transitionTask = Task { @MainActor in
                        await Task.yield()
                        guard !Task.isCancelled, isExpanded else { return }
                        withAnimation(.easeOut(duration: 0.22)) {
                            progress = 1
                        }
                    }
                } else {
                    withAnimation(.easeOut(duration: 0.22)) {
                        progress = 1
                    }
                }
            } else {
                withAnimation(.easeOut(duration: 0.18)) {
                    progress = 0
                }
                transitionTask = Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(210))
                    guard !Task.isCancelled, !isExpanded else { return }
                    isMounted = false
                }
            }
        }
    }
}

private struct IOSProcessGroupView: View {
    let row: TranscriptRow
    let thinkingDisplayMode: RemoteThinkingDisplayMode
    let subagentsByID: [String: SubagentSessionSummary]

    @State private var userExpandedOverride: Bool?

    private var includingThinking: Bool {
        thinkingDisplayMode != .hidden
    }

    private var summary: ProcessFocusSummary {
        ProcessFocusNarrator.summarize(
            row: row,
            includingThinking: includingThinking,
            subagentsByID: subagentsByID
        )
    }

    private var steps: [TranscriptItem] {
        row.steps(includingThinking: includingThinking)
    }

    private var failedToolCount: Int {
        row.visibleSteps.filter { $0.toolStatus == .failure }.count
    }

    private var singleDirectToolItem: TranscriptItem? {
        guard steps.count == 1, let only = steps.first, only.kind == .toolCall else { return nil }
        return only
    }

    private var singleDirectThinkingText: String? {
        guard steps.count == 1, let only = steps.first, only.kind == .thinking else { return nil }
        let trimmed = only.text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private var isExpanded: Bool {
        if let override = userExpandedOverride {
            return override
        }
        return thinkingDisplayMode == .expanded && !row.thinkingItems.isEmpty
    }

    private var liveThinkingPreview: String? {
        guard includingThinking, let streamingThought = row.streamingThinkingItem else { return nil }
        let trimmed = streamingThought.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let lines = trimmed.split(separator: "\n", omittingEmptySubsequences: true)
        return lines.suffix(3).joined(separator: "\n")
    }

    private var shouldShowLivePreview: Bool {
        !isExpanded
            && summary.isActive
            && liveThinkingPreview != nil
            && row.activeToolStep == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerButton

            IOSCollapsibleSection(isExpanded: isExpanded) {
                expandedBody
                    .padding(.top, 6)
            }

            IOSCollapsibleSection(isExpanded: shouldShowLivePreview) {
                if let preview = liveThinkingPreview {
                    liveThinkingPreviewView(preview)
                        .padding(.top, 6)
                }
            }
        }
    }

    private var headerButton: some View {
        Button {
            userExpandedOverride = !isExpanded
        } label: {
            HStack(spacing: 8) {
                leadingBadge

                Text(verbatim: summary.title)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(
                        failedToolCount > 0 && !summary.isActive
                            ? IOSTheme.errorForeground
                            : IOSTheme.secondaryForeground
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = summary.subtitle, !subtitle.isEmpty {
                    Text(verbatim: subtitle)
                        .font(
                            singleDirectToolItem != nil
                                ? .system(size: 12, design: .monospaced)
                                : .system(size: 12.5)
                        )
                        .foregroundStyle(IOSTheme.tertiaryForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if summary.isActive, let startedAt = summary.liveStartDate {
                    TimelineView(.periodic(from: .now, by: 0.5)) { context in
                        let elapsed = context.date.timeIntervalSince(startedAt)
                        if elapsed >= 0.5 {
                            Text(verbatim: IOSL10n.processDuration(elapsed))
                                .font(.system(size: 11.5).monospacedDigit())
                                .foregroundStyle(IOSTheme.tertiaryForeground)
                        }
                    }
                } else if let duration = summary.settledDuration, duration >= 0.5 {
                    Text(verbatim: IOSL10n.processDuration(duration))
                        .font(.system(size: 11.5).monospacedDigit())
                        .foregroundStyle(IOSTheme.tertiaryForeground)
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(IOSTheme.tertiaryForeground)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(.easeOut(duration: 0.18), value: isExpanded)

                if failedToolCount > 0 && !summary.isActive {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 10.5))
                        Text(verbatim: IOSL10n.string("\(failedToolCount) failed"))
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(IOSTheme.errorForeground)
                }

                Spacer(minLength: 0)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var leadingBadge: some View {
        let visual: (symbol: String, tint: Color) = {
            if let direct = singleDirectToolItem {
                return IOSTheme.toolVisuals(for: direct.toolName ?? "tool", isError: direct.toolStatus == .failure)
            }
            if let running = row.activeToolStep {
                return IOSTheme.toolVisuals(for: running.toolName ?? "tool", isError: false)
            }
            if failedToolCount > 0 {
                return ("exclamationmark.circle", IOSTheme.errorForeground)
            }
            if row.isThinkingOnly {
                return ("lightbulb", IOSTheme.secondaryForeground)
            }
            if let firstTool = row.visibleSteps.first {
                return IOSTheme.toolVisuals(for: firstTool.toolName ?? "tool", isError: false)
            }
            return ("sparkles", IOSTheme.secondaryForeground)
        }()

        ZStack {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(visual.tint.opacity(0.13))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(visual.tint.opacity(0.24), lineWidth: 0.75)
                )

            if summary.isActive {
                ProgressView()
                    .controlSize(.mini)
                    .tint(visual.tint)
            } else {
                Image(systemName: visual.symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(visual.tint)
            }
        }
        .frame(width: 22, height: 22)
    }

    private func liveThinkingPreviewView(_ preview: String) -> some View {
        Text(verbatim: preview)
            .font(.system(size: 12.5))
            .lineSpacing(2.5)
            .foregroundStyle(IOSTheme.tertiaryForeground)
            .lineLimit(3)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(IOSTheme.cardStroke.opacity(0.9))
                    .frame(width: 2)
                    .padding(.vertical, 2)
            }
            .padding(.leading, 10)
            .onTapGesture {
                userExpandedOverride = true
            }
    }

    @ViewBuilder
    private var expandedBody: some View {
        if let directTool = singleDirectToolItem {
            toolDetailBody(for: directTool)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(IOSTheme.cardStroke.opacity(0.85))
                        .frame(width: 2)
                        .padding(.vertical, 2)
                }
                .padding(.leading, 10)
        } else if let directThought = singleDirectThinkingText {
            IOSMarkdownContentView(
                raw: directThought,
                isError: false,
                baseFontSize: 13,
                foreground: IOSTheme.secondaryForeground
            )
            .padding(.leading, 12)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(IOSTheme.cardStroke.opacity(0.85))
                    .frame(width: 2)
                    .padding(.vertical, 2)
            }
            .padding(.leading, 10)
        } else {
            let showThinkingLabel = !row.isThinkingOnly
            VStack(alignment: .leading, spacing: 10) {
                ForEach(steps) { step in
                    if step.kind == .thinking {
                        VStack(alignment: .leading, spacing: 4) {
                            if showThinkingLabel {
                                HStack(spacing: 5) {
                                    Image(systemName: "lightbulb")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Text(verbatim: step.isStreaming ? IOSL10n.string("Thinking") : IOSL10n.string("Thought"))
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(IOSTheme.tertiaryForeground)
                            }
                            IOSMarkdownContentView(
                                raw: step.text,
                                isError: false,
                                baseFontSize: 13,
                                foreground: IOSTheme.secondaryForeground
                            )
                        }
                    } else if step.kind == .assistant {
                        IOSMarkdownContentView(raw: step.text, isError: false)
                            .opacity(0.88)
                    } else {
                        IOSToolCallRow(item: step)
                    }
                }
            }
            .padding(.leading, 12)
            .padding(.vertical, 2)
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(IOSTheme.cardStroke.opacity(0.85))
                    .frame(width: 2)
                    .padding(.vertical, 2)
            }
            .padding(.leading, 10)
        }
    }

    @ViewBuilder
    private func toolDetailBody(for item: TranscriptItem) -> some View {
        let argsPreview = iosToolArgumentsPreview(for: item)
        let output = item.toolOutput ?? ""
        VStack(alignment: .leading, spacing: 6) {
            if !argsPreview.isEmpty {
                Text(verbatim: argsPreview)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(IOSTheme.secondaryForeground)
                    .textSelection(.enabled)
            }
            if !output.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: String(output.prefix(2000)))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(item.toolStatus == .failure ? IOSTheme.errorForeground : IOSTheme.foreground)
                        .textSelection(.enabled)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    IOSTheme.codeBlockBackground,
                    in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(IOSTheme.cardStroke.opacity(0.75), lineWidth: 0.75)
                )
            }
        }
    }
}

private func iosToolArgumentsPreview(for item: TranscriptItem) -> String {
    guard let args = item.toolArguments, !args.isNull else { return "" }
    if let cmd = args.string("command") ?? args.string("cmd"), !cmd.isEmpty {
        return cmd.oneLinePreview(limit: 160)
    }
    if let path = args.string("path") ?? args.string("file_path") ?? args.string("filePath"), !path.isEmpty {
        return path
    }
    if let pattern = args.string("pattern") ?? args.string("query"), !pattern.isEmpty {
        return pattern.oneLinePreview(limit: 120)
    }
    let compact = args.prettyDescription.replacingOccurrences(of: "\n", with: " ")
    if compact == "{}" || compact == "null" { return "" }
    return compact.oneLinePreview(limit: 140)
}

// MARK: - Tool Call Row (Matched to Desktop Hybrid Tool Badge Hierarchy)

private struct IOSToolCallRow: View {
    let item: TranscriptItem
    @State private var isExpanded = false

    private var toolName: String {
        item.toolName ?? (item.kind == .subagentEvent ? "subagent" : "tool")
    }

    private var argsPreview: String {
        iosToolArgumentsPreview(for: item)
    }

    private var outputText: String {
        item.toolOutput ?? (item.kind == .subagentEvent ? item.text : "")
    }

    private var isFailed: Bool {
        item.toolStatus == .failure
    }

    private var isRunning: Bool {
        !item.toolStatus.isTerminal || item.isStreaming
    }

    private var visuals: (symbol: String, tint: Color) {
        IOSTheme.toolVisuals(for: toolName, isError: isFailed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    toolBadge

                    Text(verbatim: toolName)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(isFailed ? IOSTheme.errorForeground : IOSTheme.secondaryForeground)
                        .lineLimit(1)

                    if !argsPreview.isEmpty {
                        Text(verbatim: argsPreview)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(IOSTheme.tertiaryForeground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    if let ms = item.toolDurationMs {
                        Text(verbatim: String(format: "%.1fs", ms / 1000.0))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(IOSTheme.tertiaryForeground)
                    }

                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(IOSTheme.tertiaryForeground)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        .animation(.easeOut(duration: 0.18), value: isExpanded)
                }
                .padding(.vertical, 3)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            IOSCollapsibleSection(isExpanded: isExpanded) {
                VStack(alignment: .leading, spacing: 6) {
                    if !argsPreview.isEmpty {
                        Text(verbatim: argsPreview)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(IOSTheme.secondaryForeground)
                            .textSelection(.enabled)
                    }
                    if !outputText.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(verbatim: String(outputText.prefix(2000)))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(isFailed ? IOSTheme.errorForeground : IOSTheme.foreground)
                                .textSelection(.enabled)
                        }
                        .padding(10)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(
                            IOSTheme.codeBlockBackground,
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .strokeBorder(IOSTheme.cardStroke.opacity(0.75), lineWidth: 0.75)
                        )
                    }
                }
                .padding(.leading, 30)
                .padding(.top, 6)
            }
        }
    }

    private var toolBadge: some View {
        let tint = visuals.tint
        return ZStack {
            RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                .fill(tint.opacity(0.14))
                .overlay(
                    RoundedRectangle(cornerRadius: 6.5, style: .continuous)
                        .strokeBorder(tint.opacity(0.28), lineWidth: 0.75)
                )

            if isRunning {
                ProgressView()
                    .controlSize(.mini)
                    .tint(tint)
            } else {
                Image(systemName: visuals.symbol)
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(tint)
            }
        }
        .frame(width: 22, height: 22)
    }
}

// MARK: - Session Controls Sheet

private struct IOSSessionControlsSheet: View {
    @Bindable var model: IOSAppModel
    let host: HostDescriptor
    @Bindable var controller: PiSessionController
    let fallbackModels: [RemoteModelOption]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    private var availableThinkingLevels: [String] {
        controller.thinkingLevels.isEmpty
            ? ["off", "minimal", "low", "medium", "high", "xhigh"]
            : controller.thinkingLevels
    }

    private var effectiveModels: [RemoteModelOption] {
        if !controller.availableModels.isEmpty {
            return controller.availableModels.map {
                RemoteModelOption(provider: $0.provider, modelID: $0.id, name: $0.displayName)
            }
        }
        return fallbackModels
    }

    var body: some View {
        let _ = locale
        NavigationStack {
            Form {
                Section("Session Info") {
                    LabeledContent("Host", value: host.displayName)
                    LabeledContent("Directory", value: controller.projectPath)
                    LabeledContent("Profile", value: IOSL10n.profileLabel(controller.sessionProfile))
                }

                Section("Reasoning effort") {
                    Picker("Thinking", selection: Binding(
                        get: { controller.thinkingLevel ?? "off" },
                        set: { next in Task { await controller.setThinkingLevel(next) } }
                    )) {
                        ForEach(availableThinkingLevels, id: \.self) { level in
                            Text(verbatim: level.iosLocalizedReasoningEffort).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(!controller.canWriteSession)

                    Picker("Thinking Process", selection: $model.thinkingDisplayMode) {
                        ForEach(RemoteThinkingDisplayMode.allCases) { mode in
                            Text(verbatim: mode.iosLabel).tag(mode)
                        }
                    }
                }

                if controller.canChangePermissionMode {
                    Section("Permission Mode") {
                        Picker("Mode", selection: Binding(
                            get: { IOSPermissionMode(controller.permissionMode) },
                            set: { next in Task { await controller.setPermissionMode(next.piPermissionMode) } }
                        )) {
                            ForEach(IOSPermissionMode.popoverRiskOrder) { mode in
                                Text(verbatim: mode.title).tag(mode)
                            }
                        }
                    }
                }

                if !effectiveModels.isEmpty && controller.canWriteSession {
                    Section("Model") {
                        ForEach(effectiveModels) { option in
                            Button {
                                Task {
                                    await controller.setModel(provider: option.provider, modelID: option.modelID)
                                    dismiss()
                                }
                            } label: {
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(verbatim: option.name)
                                            .foregroundStyle(.primary)
                                        Text(verbatim: option.provider.iosPickerCapitalized)
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    if controller.model?.qualifiedID == option.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(IOSTheme.accent)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Session Controls")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
    }
}
