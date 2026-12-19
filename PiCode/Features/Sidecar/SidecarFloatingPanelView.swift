//
//  SidecarFloatingPanelView.swift
//  PiCode
//
//  In-window macOS 27 Liquid Glass Sidecar host rendered inside `RootView`'s
//  detail workspace. Smoothly morphs between the expanded draggable/resizable
//  floating chat panel (`.dockedFloating`) and a compact draggable Liquid Glass
//  status capsule (`.minimizedPill`) via `PiGlassMorphContainer`.
//

import SwiftUI

struct SidecarFloatingPanelView: View {
    @Bindable var state: AppState

    private static let minWidth: CGFloat = 360
    private static let maxWidth: CGFloat = 640
    private static let minHeight: CGFloat = 380
    private static let edgeInset: CGFloat = 14
    private static let outerCornerRadius: CGFloat = 20
    private static let defaultPillSize = CGSize(width: 152, height: 36)

    @Namespace private var morphNamespace
    @State private var liveDragTranslation: CGSize = .zero
    @State private var livePillDragTranslation: CGSize = .zero
    @State private var measuredPillSize: CGSize = defaultPillSize
    @State private var resizeStartSize: CGSize?
    @State private var isLeadingEdgeHovered = false
    @State private var isTopEdgeHovered = false

    /// Pure clamping helper shared by both the expanded floating panel and the
    /// minimized capsule so neither can be dragged outside the main window.
    nonisolated static func clampedOffset(
        baseOffset: CGSize,
        extraTranslation: CGSize,
        itemSize: CGSize,
        in container: CGSize,
        edgeInset: CGFloat = 14
    ) -> CGSize {
        let maxLeft = max(0, container.width - itemSize.width - edgeInset * 2)
        let maxUp = max(0, container.height - itemSize.height - edgeInset * 2)
        let rawX = baseOffset.width + extraTranslation.width
        let rawY = baseOffset.height + extraTranslation.height
        return CGSize(
            width: min(0, max(-maxLeft, rawX)),
            height: min(0, max(-maxUp, rawY))
        )
    }

    var body: some View {
        GeometryReader { geometry in
            let containerSize = geometry.size
            let clampedPanelSize = resolvedSize(in: containerSize)
            let clampedPanelOffset = Self.clampedOffset(
                baseOffset: state.sidecarPanelOffset,
                extraTranslation: liveDragTranslation,
                itemSize: clampedPanelSize,
                in: containerSize,
                edgeInset: Self.edgeInset
            )
            let clampedPillOffset = Self.clampedOffset(
                baseOffset: state.sidecarPillOffset,
                extraTranslation: livePillDragTranslation,
                itemSize: measuredPillSize,
                in: containerSize,
                edgeInset: Self.edgeInset
            )

            ZStack(alignment: .bottomTrailing) {
                Color.clear
                    .allowsHitTesting(false)

                PiGlassMorphContainer(spacing: 24) {
                    if state.sidecarPresentation == .dockedFloating {
                        panelChrome(size: clampedPanelSize, containerSize: containerSize)
                            .frame(width: clampedPanelSize.width, height: clampedPanelSize.height)
                            .piGlassMorphID("sidecar-shell", in: morphNamespace)
                            .offset(clampedPanelOffset)
                            .padding(Self.edgeInset)
                            .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
                    } else if state.sidecarPresentation == .minimizedPill {
                        SidecarMinimizedPillView(
                            state: state,
                            onDragChanged: { translation in
                                livePillDragTranslation = translation
                            },
                            onDragEnded: { translation in
                                state.sidecarPillOffset = Self.clampedOffset(
                                    baseOffset: state.sidecarPillOffset,
                                    extraTranslation: translation,
                                    itemSize: measuredPillSize,
                                    in: containerSize,
                                    edgeInset: Self.edgeInset
                                )
                                livePillDragTranslation = .zero
                            }
                        )
                        .onGeometryChange(for: CGSize.self) { proxy in
                            proxy.size
                        } action: { newSize in
                            if newSize.width > 0 && newSize.height > 0 {
                                measuredPillSize = newSize
                            }
                        }
                        .piGlassMorphID("sidecar-shell", in: morphNamespace)
                        .offset(clampedPillOffset)
                        .padding(Self.edgeInset)
                        .transition(.scale(scale: 0.86, anchor: .bottomTrailing).combined(with: .opacity))
                    }
                }
            }
        }
    }

    private func panelChrome(size: CGSize, containerSize: CGSize) -> some View {
        let shape = RoundedRectangle(cornerRadius: Self.outerCornerRadius, style: .continuous)
        return SidecarChatView(
            state: state,
            mode: .dockedFloating,
            onHeaderDragChanged: { translation in
                liveDragTranslation = translation
            },
            onHeaderDragEnded: { translation in
                let committed = Self.clampedOffset(
                    baseOffset: state.sidecarPanelOffset,
                    extraTranslation: translation,
                    itemSize: size,
                    in: containerSize,
                    edgeInset: Self.edgeInset
                )
                state.sidecarPanelOffset = committed
                liveDragTranslation = .zero
            }
        )
        .clipShape(shape)
        .piGlassSurface(
            in: shape,
            interactive: false,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
        .shadow(color: AppTheme.composerShadow.opacity(0.65), radius: 22, y: 10)
        // Leading-edge horizontal resize handle
        .overlay(alignment: .leading) {
            Color.clear
                .frame(width: 8)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering != isLeadingEdgeHovered {
                        isLeadingEdgeHovered = hovering
                        if hovering { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() }
                    }
                }
                .onDisappear {
                    if isLeadingEdgeHovered {
                        isLeadingEdgeHovered = false
                        NSCursor.pop()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let base = resizeStartSize ?? size
                            if resizeStartSize == nil { resizeStartSize = base }
                            let maxW = max(Self.minWidth, min(Self.maxWidth, containerSize.width - Self.edgeInset * 2))
                            let proposed = base.width - value.translation.width
                            state.sidecarPanelSize.width = min(max(proposed, Self.minWidth), maxW)
                        }
                        .onEnded { _ in
                            resizeStartSize = nil
                        }
                )
        }
        // Top-edge vertical resize handle
        .overlay(alignment: .top) {
            Color.clear
                .frame(height: 6)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering != isTopEdgeHovered {
                        isTopEdgeHovered = hovering
                        if hovering { NSCursor.resizeUpDown.push() } else { NSCursor.pop() }
                    }
                }
                .onDisappear {
                    if isTopEdgeHovered {
                        isTopEdgeHovered = false
                        NSCursor.pop()
                    }
                }
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let base = resizeStartSize ?? size
                            if resizeStartSize == nil { resizeStartSize = base }
                            let maxH = max(Self.minHeight, containerSize.height - Self.edgeInset * 2 - 20)
                            let proposed = base.height - value.translation.height
                            state.sidecarPanelSize.height = min(max(proposed, Self.minHeight), maxH)
                        }
                        .onEnded { _ in
                            resizeStartSize = nil
                        }
                )
        }
        // Top-leading corner diagonal resize handle
        .overlay(alignment: .topLeading) {
            Color.clear
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 1)
                        .onChanged { value in
                            let base = resizeStartSize ?? size
                            if resizeStartSize == nil { resizeStartSize = base }
                            let maxW = max(Self.minWidth, min(Self.maxWidth, containerSize.width - Self.edgeInset * 2))
                            let maxH = max(Self.minHeight, containerSize.height - Self.edgeInset * 2 - 20)
                            let nextW = min(max(base.width - value.translation.width, Self.minWidth), maxW)
                            let nextH = min(max(base.height - value.translation.height, Self.minHeight), maxH)
                            state.sidecarPanelSize = CGSize(width: nextW, height: nextH)
                        }
                        .onEnded { _ in
                            resizeStartSize = nil
                        }
                )
        }
    }

    private func resolvedSize(in container: CGSize) -> CGSize {
        let maxW = max(Self.minWidth, min(Self.maxWidth, container.width - Self.edgeInset * 2))
        let maxH = max(Self.minHeight, container.height - Self.edgeInset * 2 - 20)
        return CGSize(
            width: min(max(state.sidecarPanelSize.width, Self.minWidth), maxW),
            height: min(max(state.sidecarPanelSize.height, Self.minHeight), maxH)
        )
    }
}

// MARK: - Minimized macOS 27 Liquid Glass Capsule

private struct SidecarMinimizedPillView: View {
    @Bindable var state: AppState
    var onDragChanged: (CGSize) -> Void
    var onDragEnded: (CGSize) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    private var snapshot: SidecarPillSnapshot {
        state.activeSidecarPillSnapshot
    }

    var body: some View {
        HStack(spacing: 6) {
            // Main clickable & draggable body — expands cleanly on click, moves freely on drag.
            HStack(spacing: 7) {
                leadingStatusIndicator

                pillPrimaryContent

                if snapshot.pendingAnnotationCount > 0 {
                    Text(verbatim: "\(snapshot.pendingAnnotationCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 5.5)
                        .padding(.vertical, 1.5)
                        .background(
                            Capsule()
                                .fill(Color.accentColor.opacity(0.16))
                        )
                } else if snapshot.status == .idle && snapshot.isLinked {
                    Circle()
                        .fill(AppTheme.diffAddedAccent.opacity(0.85))
                        .frame(width: 5, height: 5)
                }
            }
            .padding(.leading, 12)
            .padding(.trailing, isHovered ? 4 : 12)
            .frame(height: 36)
            .contentShape(Capsule())
            .onTapGesture {
                guard !isDragging else { return }
                state.openSidecar(focusComposer: true)
            }
            .gesture(
                DragGesture(minimumDistance: 4)
                    .onChanged { value in
                        isDragging = true
                        onDragChanged(value.translation)
                    }
                    .onEnded { value in
                        onDragEnded(value.translation)
                        DispatchQueue.main.async {
                            isDragging = false
                        }
                    }
            )
            .accessibilityLabel("Expand Sidecar")
            .help("Click to expand Sidecar (⌥⌘L) · Drag to reposition")

            if isHovered {
                HStack(spacing: 2) {
                    if snapshot.canStop {
                        DiffCircularIconButton(
                            iconName: "stop",
                            iconSize: 9.5,
                            diameter: 22,
                            hoverTint: AppTheme.diffRemovedAccent,
                            help: "Stop Sidecar",
                            accessibilityLabel: "Stop Sidecar"
                        ) {
                            Task { await state.interruptActiveSidecar() }
                        }
                    } else if snapshot.canSendConclusionToMain {
                        DiffCircularIconButton(
                            iconName: "arrow-left-02",
                            iconSize: 11.5,
                            diameter: 22,
                            hoverTint: Color.accentColor,
                            help: "Send latest reply to main composer",
                            accessibilityLabel: "Send latest reply to main composer"
                        ) {
                            state.sendSidecarConclusionToMain()
                        }
                    }

                    DiffCircularIconButton(
                        iconName: "arrow-up-right-01",
                        iconSize: 11.5,
                        diameter: 22,
                        help: "Pop out Sidecar window"
                    ) {
                        state.popOutSidecar()
                    }

                    DiffCircularIconButton(
                        iconName: "cancel-circle",
                        iconSize: 11.5,
                        diameter: 22,
                        help: "Close Sidecar"
                    ) {
                        state.closeSidecar()
                    }
                }
                .padding(.trailing, 7)
                .transition(.opacity.combined(with: .scale(scale: 0.85)))
            }
        }
        .frame(maxWidth: 380)
        .piGlassSurface(
            in: Capsule(),
            interactive: true,
            tint: statusTint,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: fallbackStrokeColor,
            fallbackShadow: AppTheme.composerShadow
        )
        .shadow(color: AppTheme.composerShadow.opacity(0.55), radius: 14, y: 6)
        .onHover { hovering in
            withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
                isHovered = hovering
            }
        }
        .animation(.spring(response: 0.26, dampingFraction: 0.88), value: snapshot)
    }

    @ViewBuilder
    private var pillPrimaryContent: some View {
        switch snapshot.status {
        case .thinking:
            thinkingContent

        case .replyReady:
            HStack(spacing: 5) {
                Text("Sidecar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()

                if let preview = snapshot.replyPreview {
                    Text(verbatim: "·")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: preview)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Reply ready")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppTheme.diffAddedAccent)
                        .lineLimit(1)
                }
            }

        case .needsInput:
            HStack(spacing: 5) {
                Text("Sidecar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()

                Text(verbatim: "·")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)

                if let dialogTitle = snapshot.dialogTitle {
                    Text(verbatim: dialogTitle)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.orange)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Input needed")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.orange)
                        .lineLimit(1)
                }
            }

        case .failed:
            HStack(spacing: 5) {
                Text("Sidecar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()

                Text(verbatim: "·")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)

                if let err = snapshot.errorPreview {
                    Text(verbatim: err)
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppTheme.diffRemovedAccent)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Text("Error")
                        .font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(AppTheme.diffRemovedAccent)
                        .lineLimit(1)
                }
            }

        case .idle:
            HStack(spacing: 5) {
                Text("Sidecar")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.primary)
                    .fixedSize()

                if isHovered, let preview = snapshot.replyPreview {
                    Text(verbatim: "·")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: preview)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .transition(.opacity)
                }
            }
        }
    }

    @ViewBuilder
    private var thinkingContent: some View {
        switch snapshot.activity {
        case .tool(let name, let detail):
            HStack(spacing: 5) {
                Text(verbatim: name)
                    .font(.system(size: 11.5, weight: .semibold, design: .monospaced))
                    .foregroundStyle(Color.accentColor)
                    .fixedSize()

                if let detail {
                    Text(verbatim: "·")
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tertiary)
                    Text(verbatim: detail)
                        .font(.system(size: 11.5, weight: .regular))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

        case .streamingReply(let preview):
            HStack(spacing: 5) {
                Text("Sidecar")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.primary)
                    .fixedSize()
                Text(verbatim: "·")
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(.tertiary)
                Text(verbatim: preview)
                    .font(.system(size: 11.5, weight: .regular))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

        case .compacting:
            Text("Sidecar · Compacting…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

        case .retrying:
            Text("Sidecar · Retrying…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)

        case .thinking, .none:
            Text("Sidecar · Thinking…")
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(.primary)
                .lineLimit(1)
        }
    }

    @ViewBuilder
    private var leadingStatusIndicator: some View {
        switch snapshot.status {
        case .thinking:
            ProgressView()
                .controlSize(.mini)
                .scaleEffect(0.78)
                .frame(width: 14, height: 14)

        case .replyReady:
            HugeIcon(name: "message-multiple-01", size: 13.5)
                .foregroundStyle(Color.accentColor)
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(AppTheme.diffAddedAccent)
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 2, y: -2)
                }

        case .needsInput:
            HugeIcon(name: "message-multiple-01", size: 13.5)
                .foregroundStyle(Color.orange)
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 2, y: -2)
                }

        case .failed:
            HugeIcon(name: "message-multiple-01", size: 13.5)
                .foregroundStyle(AppTheme.diffRemovedAccent)
                .overlay(alignment: .topTrailing) {
                    Circle()
                        .fill(AppTheme.diffRemovedAccent)
                        .frame(width: 5.5, height: 5.5)
                        .offset(x: 2, y: -2)
                }

        case .idle:
            HugeIcon(name: "message-multiple-01", size: 13.5)
                .foregroundStyle(.secondary)
        }
    }

    private var statusTint: Color? {
        switch snapshot.status {
        case .thinking: return Color.accentColor.opacity(0.08)
        case .replyReady: return AppTheme.diffAddedAccent.opacity(0.09)
        case .needsInput: return Color.orange.opacity(0.10)
        case .failed: return AppTheme.diffRemovedAccent.opacity(0.10)
        case .idle: return nil
        }
    }

    private var fallbackStrokeColor: Color {
        switch snapshot.status {
        case .thinking: return Color.accentColor.opacity(0.4)
        case .replyReady: return AppTheme.diffAddedAccent.opacity(0.45)
        case .needsInput: return Color.orange.opacity(0.5)
        case .failed: return AppTheme.diffRemovedAccent.opacity(0.5)
        case .idle: return AppTheme.cardStroke
        }
    }
}
