//
//  IOSConversationView.swift
//  PiCodeIOS
//
//  Live streaming conversation view for a remote `pi-daemon` session styled to
//  match desktop Pie: `#FFFFFF`/`#171717` canvas, `BuildPromptHero` landing,
//  desktop user bubbles, block-level Markdown with copyable fenced code cards,
//  soft-tinted tool-call badges, understated collapsible thinking rails, floating
//  double-bezel composer with tucked approval/queue tray, and jump-to-latest pill.
//

import PhotosUI
import PieCore
import SwiftUI
import UIKit

struct IOSConversationView: View {
    @Bindable var model: IOSAppModel
    @Bindable var sessionStore: RemoteSessionStore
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
                host: sessionStore.host,
                supervisor: sessionStore.supervisor,
                cwd: sessionStore.transcript.cwd,
                projects: dashboard?.projects ?? [],
                onSendReviewComment: { comment in
                    if draftText.isEmpty {
                        draftText = comment
                    } else {
                        draftText += "\n\n" + comment
                    }
                }
            )
            .environment(\.locale, model.effectiveLocale)
            .preferredColorScheme(model.resolvedColorScheme)
        }
        .sheet(isPresented: $isControlsSheetPresented) {
            IOSSessionControlsSheet(
                model: model,
                sessionStore: sessionStore,
                models: dashboard?.models ?? []
            )
            .environment(\.locale, model.effectiveLocale)
            .preferredColorScheme(model.resolvedColorScheme)
        }
        .onChange(of: selectedPhotoItems) { _, newItems in
            Task { await loadPickedPhotos(newItems) }
        }
        .task {
            await sessionStore.connect()
        }
        .onDisappear {
            if model.speechDictation.isListening(for: composerDictationTargetID) {
                model.speechDictation.stop()
            }
        }
    }

    private var composerDictationTargetID: String {
        "ios-composer-\(sessionStore.host.id)-\(sessionStore.sessionID)"
    }

    private var sessionTitle: String {
        if let derived = sessionStore.transcript.derivedTitle, !derived.isEmpty {
            return derived
        }
        let cwd = sessionStore.transcript.cwd
        if !cwd.isEmpty {
            return URL(fileURLWithPath: cwd).lastPathComponent
        }
        return IOSL10n.string("Remote Session")
    }

    private var projectDisplayName: String? {
        let cwd = sessionStore.transcript.cwd.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cwd.isEmpty {
            let name = URL(fileURLWithPath: cwd).lastPathComponent
            if !name.isEmpty, name != "/" {
                return name
            }
        }
        return sessionStore.host.displayName.isEmpty ? nil : sessionStore.host.displayName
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

                if case .reconnecting = sessionStore.connectionState {
                    Button("Retry") {
                        Task { await sessionStore.retryConnection() }
                    }
                    .font(.caption2.weight(.semibold))
                    .buttonStyle(.bordered)
                    .controlSize(.mini)
                } else if case .disconnected = sessionStore.connectionState {
                    Button("Retry") {
                        Task { await sessionStore.retryConnection() }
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

    private var connectionColor: Color {
        switch sessionStore.connectionState {
        case .live: return .green
        case .connecting, .syncingSnapshot, .reconnecting: return .orange
        case .disconnected: return .red
        }
    }

    private var connectionLabel: String {
        switch sessionStore.connectionState {
        case .live(_, let seq):
            return IOSL10n.string("\(sessionStore.host.displayName) · Live (#\(seq))")
        case .connecting:
            return IOSL10n.string("Connecting to \(sessionStore.host.displayName)…")
        case .syncingSnapshot:
            return IOSL10n.string("Syncing transcript…")
        case .reconnecting(let attempt, _):
            return IOSL10n.string("Reconnecting (#\(attempt))…")
        case .disconnected:
            return IOSL10n.string("Disconnected")
        }
    }

    // MARK: - Transcript Timeline & Floating Composer

    private var transcriptSegments: [RemoteTranscriptSegment] {
        RemoteTranscriptTurnBuilder.buildSegments(
            from: sessionStore.transcript.messages,
            isSessionStreaming: sessionStore.transcript.isStreaming,
            thinkingDisplayMode: model.thinkingDisplayMode
        )
    }

    private var streamingScrollSignature: Int {
        guard let last = sessionStore.transcript.messages.last else { return 0 }
        var hasher = Hasher()
        hasher.combine(sessionStore.transcript.messages.count)
        hasher.combine(last.text.count)
        hasher.combine(last.thinking.count)
        hasher.combine(last.toolCalls.count)
        return hasher.finalize()
    }

    private struct TranscriptScrollMetrics: Equatable {
        var isNearBottom: Bool
        var visibleHeight: CGFloat
    }

    private var transcriptScrollArea: some View {
        let segments = transcriptSegments
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    if segments.isEmpty {
                        IOSBuildPromptHero(
                            projectName: projectDisplayName,
                            hostName: sessionStore.host.displayName,
                            cwd: sessionStore.transcript.cwd
                        )
                        .frame(maxWidth: .infinity)
                        .padding(.top, 96)
                        .padding(.bottom, 32)
                    } else {
                        ForEach(segments) { segment in
                            IOSTranscriptSegmentView(
                                segment: segment,
                                thinkingDisplayMode: model.thinkingDisplayMode
                            )
                            .id(segment.id)
                        }
                    }

                    if let error = sessionStore.actionError ?? sessionStore.transcript.lastError {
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
                if viewportShrank && (autoScrollPinned || isComposerFocused) && !segments.isEmpty {
                    // Keyboard rose or multiline composer grew: keep chat pinned above the composer
                    // instead of letting the reduced viewport flip `autoScrollPinned` to false.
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
                guard !segments.isEmpty, autoScrollPinned || isComposerFocused else { return }
                autoScrollPinned = true
                keyboardScrollToken &+= 1
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                guard !segments.isEmpty, autoScrollPinned || isComposerFocused else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
            .onChange(of: keyboardScrollToken) { _, _ in
                guard !segments.isEmpty else { return }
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
                if !hasPerformedInitialScroll && !segments.isEmpty {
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
                if !hasPerformedInitialScroll && !segments.isEmpty {
                    hasPerformedInitialScroll = true
                    proxy.scrollTo("transcript-bottom-anchor", anchor: .bottom)
                }
            }
        }
    }

    private var floatingComposerContainer: some View {
        VStack(spacing: 8) {
            if !sessionStore.transcript.messages.isEmpty && !autoScrollPinned {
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
                sessionStore: sessionStore,
                models: dashboard?.models ?? [],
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
                    Task { await sessionStore.sendSteer(text: text) }
                },
                onFollowUp: { text in
                    model.speechDictation.stop()
                    Task { await sessionStore.sendFollowUp(text: text) }
                },
                onPause: {
                    Task { await sessionStore.pause() }
                },
                onResume: {
                    Task { await sessionStore.resumeOrContinue() }
                },
                onAbandonRecovery: {
                    Task { await sessionStore.abandonInterrupted() }
                },
                onAbort: {
                    model.speechDictation.stop()
                    Task { await sessionStore.abort() }
                },
                onFocusChange: { focused in
                    isComposerFocused = focused
                    if focused && !sessionStore.transcript.messages.isEmpty {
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
        if model.speechDictation.isListening(for: composerDictationTargetID) {
            model.speechDictation.stop()
        }
        let text = draftText
        let attachments = pendingAttachments.map { (data: $0.data, mimeType: $0.mimeType) }
        draftText = ""
        pendingAttachments = []
        selectedPhotoItems = []
        autoScrollPinned = true
        Task { await sessionStore.sendPrompt(text: text, attachments: attachments) }
    }

    private func loadPickedPhotos(_ items: [PhotosPickerItem]) async {
        var loaded: [IOSPendingImageAttachment] = []
        for (index, item) in items.enumerated() {
            if let data = try? await item.loadTransferable(type: Data.self) {
                let image = UIImage(data: data)
                // Re-encode large images as JPEG for mobile bandwidth efficiency.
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

// MARK: - Turn-Folded Transcript Segments & Collapsible Process Rail (Desktop Parity)

private struct IOSTranscriptSegmentView: View {
    let segment: RemoteTranscriptSegment
    let thinkingDisplayMode: RemoteThinkingDisplayMode

    var body: some View {
        switch segment {
        case .userMessage(let message):
            HStack {
                Spacer(minLength: 42)
                Text(verbatim: message.text)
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

        case .systemNotice(let message):
            HStack {
                Spacer()
                Text(verbatim: IOSL10n.localizeSystemMessage(message.text))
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

        case .processGroup(let group):
            IOSProcessGroupView(
                group: group,
                thinkingDisplayMode: thinkingDisplayMode
            )

        case .assistantProse(_, let text, let isStreaming, let isError):
            VStack(alignment: .leading, spacing: 10) {
                if !text.isEmpty {
                    IOSMarkdownContentView(
                        raw: text,
                        isError: isError
                    )
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = text
                        } label: {
                            Label("Copy Response", systemImage: "doc.on.doc")
                        }
                    }
                }

                if isStreaming {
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

/// Zero-ghosting accordion container for `LazyVStack` rows: animates true
/// layout height `0 <-> fullHeight` while clipping content flush at the bottom
/// edge (eliminating SwiftUI `.transition` text overlap / smearing), and
/// unmounts collapsed content once closed.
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
    let group: RemoteProcessGroup
    let thinkingDisplayMode: RemoteThinkingDisplayMode

    /// Explicit user disclosure override; `nil` follows automatic desktop-parity
    /// behavior (minimalist collapsed rail on settled turns; live preview while thinking).
    @State private var userExpandedOverride: Bool?

    private var isTurnSummary: Bool {
        group.headerStyle == .turnSummary
    }

    private var isExpanded: Bool {
        if let override = userExpandedOverride {
            return override
        }
        return thinkingDisplayMode == .expanded && group.hasThinking
    }

    private var shouldShowLivePreview: Bool {
        !isExpanded
            && group.isLive
            && group.liveThinkingPreview != nil
            && group.runningToolCall == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            headerButton

            IOSCollapsibleSection(isExpanded: isExpanded) {
                expandedBody
                    .padding(.top, 6)
            }

            IOSCollapsibleSection(isExpanded: shouldShowLivePreview) {
                if let preview = group.liveThinkingPreview {
                    liveThinkingPreviewView(preview)
                        .padding(.top, 6)
                }
            }
        }
    }

    /// Understated, borderless header matching desktop Pie's `.group-header`
    /// (`background: none; border: none; padding: 2px 0`).
    private var headerButton: some View {
        Button {
            userExpandedOverride = !isExpanded
        } label: {
            HStack(spacing: isTurnSummary ? 5 : 8) {
                if !isTurnSummary {
                    leadingBadge
                }

                Text(verbatim: primaryHeadline)
                    .font(.system(size: 13.5, weight: .medium))
                    .foregroundStyle(
                        !isTurnSummary && group.failedToolCount > 0 && !group.isLive
                            ? IOSTheme.errorForeground
                            : IOSTheme.secondaryForeground
                    )
                    .lineLimit(1)
                    .truncationMode(.tail)

                if let subtitle = inlineSubtitle {
                    Text(verbatim: subtitle)
                        .font(
                            group.singleDirectToolCall != nil
                                ? .system(size: 12, design: .monospaced)
                                : .system(size: 12.5)
                        )
                        .foregroundStyle(IOSTheme.tertiaryForeground)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if !isTurnSummary {
                    if group.isLive, let startedAt = group.startedAt {
                        TimelineView(.periodic(from: .now, by: 0.5)) { context in
                            let elapsed = context.date.timeIntervalSince(startedAt)
                            if elapsed >= 0.5 {
                                Text(verbatim: IOSL10n.processDuration(elapsed))
                                    .font(.system(size: 11.5).monospacedDigit())
                                    .foregroundStyle(IOSTheme.tertiaryForeground)
                            }
                        }
                    } else if let duration = group.durationSeconds {
                        Text(verbatim: IOSL10n.processDuration(duration))
                            .font(.system(size: 11.5).monospacedDigit())
                            .foregroundStyle(IOSTheme.tertiaryForeground)
                    }
                }

                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(IOSTheme.tertiaryForeground)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(.easeOut(duration: 0.18), value: isExpanded)

                if !isTurnSummary && group.failedToolCount > 0 && !group.isLive {
                    HStack(spacing: 3) {
                        Image(systemName: "xmark.circle")
                            .font(.system(size: 10.5))
                        Text(verbatim: IOSL10n.string("\(group.failedToolCount) failed"))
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
            if let direct = group.singleDirectToolCall {
                return IOSTheme.toolVisuals(for: direct.name, isError: direct.status == .failed)
            }
            if let running = group.runningToolCall {
                return IOSTheme.toolVisuals(for: running.name, isError: false)
            }
            if group.failedToolCount > 0 {
                return ("exclamationmark.circle", IOSTheme.errorForeground)
            }
            if group.isThinkingOnly {
                return ("lightbulb", IOSTheme.secondaryForeground)
            }
            if let firstTool = group.toolCalls.first {
                return IOSTheme.toolVisuals(for: firstTool.name, isError: false)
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

            if group.isLive {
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

    private var primaryHeadline: String {
        if isTurnSummary {
            return IOSL10n.turnFoldSummaryTitle(
                isThinkingOnly: group.isThinkingOnly,
                duration: group.durationSeconds,
                actionCount: group.actionCount
            )
        }

        if group.isLive {
            if let running = group.runningToolCall {
                return IOSL10n.runningToolVerb(for: running.name)
            }
            if let focus = group.focusHeadline {
                return focus
            }
            return IOSL10n.string("Thinking…")
        }

        if let direct = group.singleDirectToolCall {
            return direct.name
        }

        if group.isThinkingOnly {
            if let focus = group.focusHeadline {
                return focus
            }
            return IOSL10n.string("Thought")
        }

        if let focus = group.focusHeadline {
            return focus
        }

        let toolSummary = IOSL10n.toolFamilySummary(group.toolFamilyCounts)
        if !toolSummary.isEmpty {
            return toolSummary
        }
        return IOSL10n.string("Worked")
    }

    private var inlineSubtitle: String? {
        guard !isTurnSummary else { return nil }
        if group.isLive, let running = group.runningToolCall, !running.argumentsPreview.isEmpty {
            return running.argumentsPreview
        }
        if let direct = group.singleDirectToolCall, !direct.argumentsPreview.isEmpty {
            return direct.argumentsPreview
        }
        if !group.isThinkingOnly, group.focusHeadline != nil {
            let summary = IOSL10n.toolFamilySummary(group.toolFamilyCounts)
            if !summary.isEmpty {
                return "· \(summary)"
            }
        }
        return nil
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
        // Direct single-step expansion (no redundant nested header row),
        // matching desktop `groupHasDirectToolDetail` / `groupHasDirectThinkingDetail`.
        if let directTool = group.singleDirectToolCall {
            toolDetailBody(for: directTool)
                .padding(.leading, 12)
                .overlay(alignment: .leading) {
                    Rectangle()
                        .fill(IOSTheme.cardStroke.opacity(0.85))
                        .frame(width: 2)
                        .padding(.vertical, 2)
                }
                .padding(.leading, 10)
        } else if let directThought = group.singleDirectThinkingText {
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
            .padding(.leading, isTurnSummary ? 4 : 10)
        } else {
            let showThinkingLabel = !group.isThinkingOnly
            VStack(alignment: .leading, spacing: 10) {
                ForEach(group.steps) { step in
                    switch step {
                    case .thinking(_, let text, let isStreaming):
                        VStack(alignment: .leading, spacing: 4) {
                            if showThinkingLabel {
                                HStack(spacing: 5) {
                                    Image(systemName: "lightbulb")
                                        .font(.system(size: 10.5, weight: .medium))
                                    Text(verbatim: isStreaming ? IOSL10n.string("Thinking") : IOSL10n.string("Thought"))
                                        .font(.system(size: 11, weight: .semibold))
                                }
                                .foregroundStyle(IOSTheme.tertiaryForeground)
                            }
                            IOSMarkdownContentView(
                                raw: text,
                                isError: false,
                                baseFontSize: 13,
                                foreground: IOSTheme.secondaryForeground
                            )
                        }

                    case .commentary(_, let text):
                        IOSMarkdownContentView(raw: text, isError: false)
                            .opacity(0.88)

                    case .toolCall(let call):
                        IOSToolCallRow(call: call)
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
            .padding(.leading, isTurnSummary ? 4 : 10)
        }
    }

    @ViewBuilder
    private func toolDetailBody(for call: RemoteToolCallRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if !call.argumentsPreview.isEmpty {
                Text(verbatim: call.argumentsPreview)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(IOSTheme.secondaryForeground)
                    .textSelection(.enabled)
            }
            if !call.outputText.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    Text(verbatim: String(call.outputText.prefix(2000)))
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(call.status == .failed ? IOSTheme.errorForeground : IOSTheme.foreground)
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

// MARK: - Tool Call Row (Matched to Desktop Hybrid Tool Badge Hierarchy)

private struct IOSToolCallRow: View {
    let call: RemoteToolCallRecord
    @State private var isExpanded = false

    private var visuals: (symbol: String, tint: Color) {
        IOSTheme.toolVisuals(for: call.name, isError: call.status == .failed)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                isExpanded.toggle()
            } label: {
                HStack(spacing: 8) {
                    toolBadge

                    Text(verbatim: call.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(call.status == .failed ? IOSTheme.errorForeground : IOSTheme.secondaryForeground)
                        .lineLimit(1)

                    if !call.argumentsPreview.isEmpty {
                        Text(verbatim: call.argumentsPreview)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(IOSTheme.tertiaryForeground)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }

                    Spacer(minLength: 4)

                    if let ms = call.durationMs {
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
                    if !call.argumentsPreview.isEmpty {
                        Text(verbatim: call.argumentsPreview)
                            .font(.system(size: 12, design: .monospaced))
                            .foregroundStyle(IOSTheme.secondaryForeground)
                            .textSelection(.enabled)
                    }
                    if !call.outputText.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            Text(verbatim: String(call.outputText.prefix(2000)))
                                .font(.system(size: 12, design: .monospaced))
                                .foregroundStyle(call.status == .failed ? IOSTheme.errorForeground : IOSTheme.foreground)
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

            if call.status == .running {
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
    @Bindable var sessionStore: RemoteSessionStore
    let models: [RemoteModelOption]
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    private let thinkingLevels = ["off", "minimal", "low", "medium", "high", "xhigh"]

    var body: some View {
        let _ = locale
        NavigationStack {
            Form {
                Section("Session Info") {
                    LabeledContent("Host", value: sessionStore.host.displayName)
                    LabeledContent("Directory", value: sessionStore.transcript.cwd)
                    LabeledContent("Profile", value: IOSL10n.profileLabel(sessionStore.transcript.profile))
                }

                Section("Reasoning effort") {
                    Picker("Thinking", selection: Binding(
                        get: { sessionStore.transcript.thinkingLevel },
                        set: { next in Task { await sessionStore.setThinkingLevel(next) } }
                    )) {
                        ForEach(thinkingLevels, id: \.self) { level in
                            Text(verbatim: level.iosLocalizedReasoningEffort).tag(level)
                        }
                    }
                    .pickerStyle(.segmented)

                    Picker("Thinking Process", selection: $model.thinkingDisplayMode) {
                        ForEach(RemoteThinkingDisplayMode.allCases) { mode in
                            Text(verbatim: mode.iosLabel).tag(mode)
                        }
                    }
                }

                if sessionStore.canChangePermissionMode {
                    Section("Permission Mode") {
                        Picker("Mode", selection: Binding(
                            get: { IOSPermissionMode(wireValue: sessionStore.transcript.permissionMode) },
                            set: { next in Task { await sessionStore.setPermissionMode(next.rawValue) } }
                        )) {
                            ForEach(IOSPermissionMode.popoverRiskOrder) { mode in
                                Text(verbatim: mode.title).tag(mode)
                            }
                        }
                    }
                }

                if !models.isEmpty {
                    Section("Model") {
                        ForEach(models) { option in
                            Button {
                                Task {
                                    await sessionStore.setModel(provider: option.provider, modelID: option.modelID)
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
                                    if sessionStore.transcript.modelLabel == option.id {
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
