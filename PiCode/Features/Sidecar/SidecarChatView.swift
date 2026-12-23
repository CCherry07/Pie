//
//  SidecarChatView.swift
//  PiCode
//
//  Full-capability Sidecar companion chat view shared by both the in-window
//  floating macOS 27 Liquid Glass panel and the popped-out standalone window.
//  Renders the exact same `SessionView` (`ConversationView` + `ComposerView`)
//  as Main Chat on an opaque reading surface inside Liquid Glass chrome.
//

import SwiftUI

struct SidecarChatView: View {
    enum Mode: Equatable {
        case dockedFloating
        case inspectorTab
        case poppedOutWindow

        var sidecarPresentation: SidecarPresentation {
            switch self {
            case .dockedFloating: return .dockedFloating
            case .inspectorTab: return .inspectorTab
            case .poppedOutWindow: return .poppedOutWindow
            }
        }
    }

    @Bindable var state: AppState
    var mode: Mode
    var threadID: UUID? = nil
    var overlayHost: SidecarOverlayHost = .mainPane
    var initialPaneWidth: CGFloat? = nil
    var onHeaderDragChanged: ((CGSize) -> Void)? = nil
    var onHeaderDragEnded: ((CGSize) -> Void)? = nil

    @State private var isMoreHovered = false
    @State private var syncedFocusTick = 0

    private var isCurrentActivePresentation: Bool {
        switch mode {
        case .dockedFloating:
            return state.sidecarOverlayPresentation(for: overlayHost) == .dockedFloating
        case .inspectorTab:
            guard state.sidecarPresentation == .inspectorTab,
                  let resolvedThreadID else { return false }
            return state.activeInspectorWorkspace.activeTab == .sidecar(id: resolvedThreadID)
        case .poppedOutWindow:
            return state.sidecarPresentation == .poppedOutWindow
        }
    }

    private var resolvedThreadID: UUID? {
        if let threadID { return threadID }
        if mode == .dockedFloating {
            return state.sidecarOverlayThreadID(for: overlayHost)
        }
        return state.sidecarOverlayThreadID(for: .mainPane) ?? state.activeSidecarID
    }

    private var switcherThreads: [SidecarThread] {
        if mode == .dockedFloating, let tabID = overlayHost.inspectorTabID {
            let scoped = state.sidecarThreads(anchoredToInspectorTabID: tabID)
            if !scoped.isEmpty { return scoped }
        }
        return state.activeSidecarThreads
    }

    private var resolvedController: PiSessionController? {
        if let id = resolvedThreadID {
            return state.sidecarController(for: id)
        }
        return state.activeSidecarController
    }

    private var isResolvedBusy: Bool {
        resolvedController?.hasPendingWork == true
    }

    private var isResolvedLinked: Bool {
        state.isSidecarLinkedToMain(for: resolvedThreadID)
    }

    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.5)

            chatBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
        }
        .background(mode == .inspectorTab ? AppTheme.background : Color.clear)
        .onAppear {
            if isCurrentActivePresentation {
                syncedFocusTick = state.sidecarComposerFocusTick
            }
        }
        .onChange(of: state.sidecarComposerFocusTick) { _, newValue in
            if isCurrentActivePresentation {
                syncedFocusTick = newValue
            }
        }
        .onChange(of: isCurrentActivePresentation) { _, active in
            if active {
                syncedFocusTick = state.sidecarComposerFocusTick
            }
        }
        .task(id: sidecarAttachKey) {
            guard isCurrentActivePresentation else { return }
            if state.activeController != nil {
                _ = await state.ensureSidecarController(for: resolvedThreadID)
                resolvedController?.markAttentionRead()
            }
        }
    }

    private var sidecarAttachKey: String {
        let presentation = mode == .dockedFloating
            ? state.sidecarOverlayPresentation(for: overlayHost).rawValue
            : state.sidecarPresentation.rawValue
        return "\(state.selectedSessionKey ?? "none")::\(overlayHost.key)::\(resolvedThreadID?.uuidString ?? "active")::\(presentation)"
    }

    // MARK: - Header bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            if mode == .inspectorTab {
                HStack(spacing: 6) {
                    linkedContextTogglePill

                    if isResolvedBusy {
                        Circle()
                            .fill(AppTheme.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Running")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    HugeIcon(name: "message-multiple-01", size: 14)
                        .foregroundStyle(.secondary)

                    if switcherThreads.count > 1 {
                        threadSwitcherMenu
                    } else {
                        Text(verbatim: resolvedThreadID.map { state.sidecarTitle(for: $0) } ?? L10n.string("Sidecar"))
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }

                    if isResolvedBusy {
                        Circle()
                            .fill(AppTheme.accent)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Running")
                    }

                    if let projectName = state.activeController?.projectName {
                        Text(verbatim: projectName)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .layoutPriority(-1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .gesture(headerDragGesture)

                linkedContextTogglePill
            }

            DiffCircularIconButton(
                iconName: "arrow-left-02",
                iconSize: 13,
                diameter: 24,
                isDisabled: state.sidecarLatestConclusion(for: resolvedThreadID) == nil,
                help: "Send latest reply to main composer"
            ) {
                state.sendSidecarConclusionToMain(from: resolvedThreadID)
            }

            moreMenu

            switch mode {
            case .poppedOutWindow:
                pinButton

                DiffCircularIconButton(
                    iconName: "sidebar-right",
                    iconSize: 12.5,
                    diameter: 24,
                    help: "Dock in right tab"
                ) {
                    state.dockSidecarInInspector(threadID: resolvedThreadID)
                }

                DiffCircularIconButton(
                    iconName: "shrink",
                    iconSize: 12,
                    diameter: 24,
                    help: "Dock inside main window"
                ) {
                    state.dockSidecar(threadID: resolvedThreadID)
                }

            case .inspectorTab:
                floatPanelButton

                minimizeButton

                DiffCircularIconButton(
                    iconName: "arrow-up-right-01",
                    iconSize: 13,
                    diameter: 24,
                    help: "Pop out Sidecar window"
                ) {
                    state.popOutSidecar(threadID: resolvedThreadID)
                }

            case .dockedFloating:
                DiffCircularIconButton(
                    iconName: "sidebar-right",
                    iconSize: 12.5,
                    diameter: 24,
                    help: "Dock in right tab"
                ) {
                    state.dockSidecarInInspector(threadID: resolvedThreadID)
                }

                minimizeButton

                DiffCircularIconButton(
                    iconName: "arrow-up-right-01",
                    iconSize: 13,
                    diameter: 24,
                    help: "Pop out Sidecar window"
                ) {
                    state.popOutSidecar(threadID: resolvedThreadID)
                }

                DiffCircularIconButton(
                    iconName: "cancel-circle",
                    iconSize: 13,
                    diameter: 24,
                    help: "Close Sidecar"
                ) {
                    state.closeSidecar(in: overlayHost)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 8)
        .frame(height: mode == .inspectorTab ? 36 : 40)
    }

    private var headerDragGesture: some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .global)
            .onChanged { value in
                onHeaderDragChanged?(value.translation)
            }
            .onEnded { value in
                onHeaderDragEnded?(value.translation)
            }
    }

    private func startSiblingSidecarThread() {
        Task {
            if mode == .dockedFloating, let tabID = overlayHost.inspectorTabID {
                _ = await state.startNewSidecarThread(
                    origin: .inspectorTab,
                    anchorTabID: tabID,
                    preferredPresentation: .dockedFloating,
                    focusComposer: true
                )
            } else {
                _ = await state.startNewSidecarThread(
                    preferredPresentation: mode.sidecarPresentation,
                    focusComposer: true
                )
            }
        }
    }

    private var threadSwitcherMenu: some View {
        let currentTitle = resolvedThreadID.map { state.sidecarTitle(for: $0) } ?? L10n.string("Sidecar")
        let threads = switcherThreads
        return Menu {
            ForEach(threads) { thread in
                let isSelected = thread.id == resolvedThreadID
                Button {
                    state.selectSidecarThread(
                        thread.id,
                        in: mode == .dockedFloating ? overlayHost : nil
                    )
                } label: {
                    let status = state.sidecarPillStatus(for: thread.id)
                    let suffix: String = {
                        switch status {
                        case .thinking: return " · …"
                        case .replyReady: return " · ●"
                        case .needsInput, .failed: return " · !"
                        case .idle: return ""
                        }
                    }()
                    Text(verbatim: (isSelected ? "✓ " : "") + state.sidecarTitle(for: thread.id) + suffix)
                }
            }

            Divider()

            Button("New Sidecar Thread") {
                startSiblingSidecarThread()
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: currentTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: "(\(threads.count))")
                    .font(.system(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
                HugeIcon(name: "arrow-down-01", size: 9)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
    }

    private var linkedContextTogglePill: some View {
        let isLinked = isResolvedLinked
        return Button {
            state.toggleSidecarLinkedContext(for: resolvedThreadID)
        } label: {
            HStack(spacing: 4) {
                Circle()
                    .fill(isLinked ? AppTheme.diffAddedAccent : Color.secondary.opacity(0.45))
                    .frame(width: 5.5, height: 5.5)
                Text(isLinked ? "Linked" : "Standalone")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundStyle(isLinked ? Color.primary : Color.secondary)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                Capsule()
                    .fill(isLinked ? AppTheme.diffAddedAccent.opacity(0.12) : AppTheme.sidebarRowHighlight.opacity(0.65))
            )
            .overlay(
                Capsule()
                    .stroke(
                        isLinked ? AppTheme.diffAddedAccent.opacity(0.28) : AppTheme.cardStroke.opacity(0.5),
                        lineWidth: 0.5
                    )
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help(
            isLinked
                ? LocalizedStringKey("Linked to main chat context (read-only summary). Click for standalone.")
                : LocalizedStringKey("Standalone thread. Click to link main chat context.")
        )
    }

    private var moreMenu: some View {
        Menu {
            Button("New Sidecar Thread") {
                startSiblingSidecarThread()
            }
            .disabled(state.activeController == nil)

            Button("Sync Main Context Now") {
                state.syncMainContextToSidecar(for: resolvedThreadID)
            }
            .disabled(resolvedController == nil || state.activeController == nil)

            Divider()

            if mode != .inspectorTab {
                Button("Dock in Right Tab") {
                    state.dockSidecarInInspector(threadID: resolvedThreadID)
                }
                .disabled(state.activeController == nil)
            } else {
                Button("Float as Panel") {
                    state.dockSidecar(threadID: resolvedThreadID)
                }
                .disabled(state.activeController == nil)
            }

            Button("Minimize to Capsule") {
                state.minimizeSidecar(in: mode == .dockedFloating ? overlayHost : .mainPane)
            }
            .disabled(state.activeController == nil)

            Button("Promote to Regular Session") {
                Task { await state.promoteActiveSidecarToMainSession(threadID: resolvedThreadID) }
            }
            .disabled(!state.canPromoteSidecar(for: resolvedThreadID) || isResolvedBusy)

            if let id = resolvedThreadID, switcherThreads.count > 1 {
                Divider()
                Button("Close This Sidecar", role: .destructive) {
                    state.closeSidecarThread(id)
                }
            }
        } label: {
            HugeIcon(name: "more-horizontal", size: 13)
                .foregroundStyle(isMoreHovered ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isMoreHovered ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isMoreHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isMoreHovered)
        .help("Sidecar actions")
        .accessibilityLabel("Sidecar actions")
    }

    private var floatPanelButton: some View {
        DiffCircularIconButton(
            systemImage: "rectangle.inset.bottomright.filled",
            iconSize: 12,
            diameter: 24,
            help: "Float as panel"
        ) {
            state.dockSidecar(threadID: resolvedThreadID)
        }
    }

    private var minimizeButton: some View {
        DiffCircularIconButton(
            systemImage: "minus",
            iconSize: 11.5,
            diameter: 24,
            help: "Minimize to capsule (⌥⌘L)"
        ) {
            state.minimizeSidecar(in: mode == .dockedFloating ? overlayHost : .mainPane)
        }
    }

    private var pinButton: some View {
        DiffCircularIconButton(
            systemImage: state.isSidecarAlwaysOnTop ? "pin.fill" : "pin",
            iconSize: 11.5,
            diameter: 24,
            isActive: state.isSidecarAlwaysOnTop,
            help: state.isSidecarAlwaysOnTop ? "Unpin window from top" : "Keep Sidecar window on top"
        ) {
            state.toggleSidecarAlwaysOnTop()
        }
    }

    // MARK: - Body

    @ViewBuilder
    private var chatBody: some View {
        if let sidecar = resolvedController {
            SessionView(
                state: state,
                controller: sidecar,
                composerFocusTick: syncedFocusTick,
                role: .sidecar,
                initialPaneWidth: initialPaneWidth
            )
        } else if state.activeController != nil {
            VStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text("Starting Sidecar…")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(
                systemImage: "message-multiple-01",
                title: "No active session",
                message: "Open a session first to start a Sidecar chat."
            )
        }
    }
}
