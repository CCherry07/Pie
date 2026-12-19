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
    }

    @Bindable var state: AppState
    var mode: Mode
    var threadID: UUID? = nil
    var onHeaderDragChanged: ((CGSize) -> Void)? = nil
    var onHeaderDragEnded: ((CGSize) -> Void)? = nil

    @State private var isMoreHovered = false
    @State private var isPinHovered = false
    @State private var isMinimizeHovered = false
    @State private var isFloatHovered = false

    private var resolvedThreadID: UUID? {
        threadID ?? state.activeSidecarID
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

    var body: some View {
        VStack(spacing: 0) {
            headerBar

            Rectangle()
                .fill(Color.primary.opacity(0.07))
                .frame(height: 0.5)

            chatBody
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(AppTheme.background)
        }
        .task(id: sidecarAttachKey) {
            if state.activeController != nil {
                _ = await state.ensureSidecarController(for: threadID)
                resolvedController?.markAttentionRead()
            }
        }
    }

    private var sidecarAttachKey: String {
        "\(state.selectedSessionKey ?? "none")::\(resolvedThreadID?.uuidString ?? "active")::\(state.sidecarPresentation.rawValue)"
    }

    // MARK: - Header bar

    private var headerBar: some View {
        HStack(spacing: 6) {
            if mode == .inspectorTab {
                HStack(spacing: 6) {
                    linkedContextTogglePill

                    if isResolvedBusy {
                        Circle()
                            .fill(Color.accentColor)
                            .frame(width: 6, height: 6)
                            .accessibilityLabel("Running")
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                HStack(spacing: 6) {
                    HugeIcon(name: "message-multiple-01", size: 14)
                        .foregroundStyle(.secondary)

                    if state.activeSidecarThreads.count > 1 {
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
                            .fill(Color.accentColor)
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
                    state.closeSidecar()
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

    private var threadSwitcherMenu: some View {
        let currentTitle = resolvedThreadID.map { state.sidecarTitle(for: $0) } ?? L10n.string("Sidecar")
        return Menu {
            ForEach(state.activeSidecarThreads) { thread in
                let isSelected = thread.id == resolvedThreadID
                Button {
                    state.selectSidecarThread(thread.id)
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
                Task { _ = await state.startNewSidecarThread(focusComposer: true) }
            }
        } label: {
            HStack(spacing: 4) {
                Text(verbatim: currentTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Text(verbatim: "(\(state.activeSidecarThreads.count))")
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
                Task { _ = await state.startNewSidecarThread(focusComposer: true) }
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
                state.minimizeSidecar()
            }
            .disabled(state.activeController == nil)

            Button("Promote to Regular Session") {
                Task { await state.promoteActiveSidecarToMainSession(threadID: resolvedThreadID) }
            }
            .disabled(!state.canPromoteSidecar(for: resolvedThreadID) || isResolvedBusy)

            if let id = resolvedThreadID, state.activeSidecarThreads.count > 1 {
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
        Button {
            state.dockSidecar(threadID: resolvedThreadID)
        } label: {
            Image(systemName: "rectangle.inset.bottomright.filled")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(isFloatHovered ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isFloatHovered ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isFloatHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isFloatHovered)
        .help("Float as panel")
        .accessibilityLabel("Float as panel")
    }

    private var minimizeButton: some View {
        Button {
            state.minimizeSidecar()
        } label: {
            Image(systemName: "minus")
                .font(.system(size: 11.5, weight: .semibold))
                .foregroundStyle(isMinimizeHovered ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isMinimizeHovered ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isMinimizeHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isMinimizeHovered)
        .help("Minimize to capsule (⌥⌘L)")
        .accessibilityLabel("Minimize to capsule (⌥⌘L)")
    }

    private var pinButton: some View {
        Button {
            state.toggleSidecarAlwaysOnTop()
        } label: {
            Image(systemName: state.isSidecarAlwaysOnTop ? "pin.fill" : "pin")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundStyle(
                    state.isSidecarAlwaysOnTop
                        ? Color.accentColor
                        : (isPinHovered ? Color.primary : Color.secondary)
                )
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(
                            state.isSidecarAlwaysOnTop
                                ? Color.accentColor.opacity(0.14)
                                : (isPinHovered ? AppTheme.sidebarRowHighlight.opacity(0.85) : Color.clear)
                        )
                )
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .onHover { isPinHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isPinHovered)
        .help(state.isSidecarAlwaysOnTop ? "Unpin window from top" : "Keep Sidecar window on top")
        .accessibilityLabel(state.isSidecarAlwaysOnTop ? "Unpin window from top" : "Keep Sidecar window on top")
    }

    // MARK: - Body

    @ViewBuilder
    private var chatBody: some View {
        if let sidecar = resolvedController {
            SessionView(
                state: state,
                controller: sidecar,
                composerFocusTick: state.sidecarComposerFocusTick,
                role: .sidecar
            )
            .id(ObjectIdentifier(sidecar))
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
