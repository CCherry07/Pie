//
//  SidecarFloatingPanelView.swift
//  PiCode
//
//  In-window macOS 27 Liquid Glass Sidecar host rendered inside `RootView`'s
//  detail workspace. Smoothly morphs between the expanded draggable/resizable
//  floating chat panel (`.dockedFloating`) and a compact draggable Liquid Glass
//  status capsule (`.minimizedPill`) via `PiGlassMorphContainer`.
//

import AppKit
import SwiftUI

struct SidecarFloatingPanelView: View {
    @Bindable var state: AppState
    var host: SidecarOverlayHost = .mainPane

    private static let minWidth: CGFloat = 360
    private static let maxWidth: CGFloat = 640
    private static let minHeight: CGFloat = 380
    private static let edgeInset: CGFloat = 14
    private static let outerCornerRadius: CGFloat = 20
    private static let defaultPillSize = CGSize(width: 112, height: 36)
    static let maxPillWidth: CGFloat = 340

    @Namespace private var morphNamespace
    @State private var liveDragTranslation: CGSize = .zero
    @State private var livePillDragTranslation: CGSize = .zero
    @State private var measuredPillSize: CGSize = defaultPillSize
    @State private var resizeStartSize: CGSize?
    @State private var isLeadingEdgeHovered = false
    @State private var isTopEdgeHovered = false

    private var presentation: SidecarPresentation {
        state.sidecarOverlayPresentation(for: host)
    }

    private var hostPanelSize: CGSize {
        switch host {
        case .mainPane: return state.sidecarPanelSize
        case .inspectorTab: return state.inspectorSidecarPanelSize
        }
    }

    private func setHostPanelSize(_ size: CGSize) {
        switch host {
        case .mainPane: state.sidecarPanelSize = size
        case .inspectorTab: state.inspectorSidecarPanelSize = size
        }
    }

    private var hostPanelOffset: CGSize {
        switch host {
        case .mainPane: return state.sidecarPanelOffset
        case .inspectorTab: return state.inspectorSidecarPanelOffset
        }
    }

    private func setHostPanelOffset(_ offset: CGSize) {
        switch host {
        case .mainPane: state.sidecarPanelOffset = offset
        case .inspectorTab: state.inspectorSidecarPanelOffset = offset
        }
    }

    private var hostPillOffset: CGSize {
        switch host {
        case .mainPane: return state.sidecarPillOffset
        case .inspectorTab: return state.inspectorSidecarPillOffset
        }
    }

    private func setHostPillOffset(_ offset: CGSize) {
        switch host {
        case .mainPane: state.sidecarPillOffset = offset
        case .inspectorTab: state.inspectorSidecarPillOffset = offset
        }
    }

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

    /// Exact stadium/capsule point containment check so hover and click activation
    /// only trigger when the pointer is strictly inside the rounded capsule silhouette.
    nonisolated static func isPointInsideCapsule(_ point: CGPoint, in rect: CGRect) -> Bool {
        guard rect.width > 0, rect.height > 0, rect.contains(point) else { return false }
        let radius = min(rect.width, rect.height) / 2
        let leftCenterX = rect.minX + radius
        let rightCenterX = rect.maxX - radius
        let centerY = rect.midY

        if point.x >= leftCenterX && point.x <= rightCenterX {
            return true
        }
        let cx = point.x < leftCenterX ? leftCenterX : rightCenterX
        let dx = point.x - cx
        let dy = point.y - centerY
        return (dx * dx + dy * dy) <= (radius * radius)
    }

    var body: some View {
        GeometryReader { geometry in
            let containerSize = geometry.size
            let clampedPanelSize = resolvedSize(in: containerSize)
            let clampedPanelOffset = Self.clampedOffset(
                baseOffset: hostPanelOffset,
                extraTranslation: liveDragTranslation,
                itemSize: clampedPanelSize,
                in: containerSize,
                edgeInset: Self.edgeInset
            )
            let clampedPillOffset = Self.clampedOffset(
                baseOffset: hostPillOffset,
                extraTranslation: livePillDragTranslation,
                itemSize: measuredPillSize,
                in: containerSize,
                edgeInset: Self.edgeInset
            )
            let availablePillMaxWidth = min(
                Self.maxPillWidth,
                max(160, containerSize.width - Self.edgeInset * 2)
            )

            // Position via real layout margins (trailing/bottom padding >= edgeInset)
            // instead of `.offset(...)` so AppKit tracking areas, Liquid Glass surfaces,
            // and hit-testing always match the exact rendered bounds with zero phantom area.
            ZStack(alignment: .bottomTrailing) {
                Color.clear
                    .allowsHitTesting(false)

                PiGlassMorphContainer(spacing: 0) {
                    if presentation == .dockedFloating {
                        panelChrome(size: clampedPanelSize, containerSize: containerSize)
                            .frame(width: clampedPanelSize.width, height: clampedPanelSize.height)
                            .piGlassMorphID("sidecar-shell", in: morphNamespace)
                            .padding(.trailing, Self.edgeInset - clampedPanelOffset.width)
                            .padding(.bottom, Self.edgeInset - clampedPanelOffset.height)
                            .transition(.scale(scale: 0.92, anchor: .bottomTrailing).combined(with: .opacity))
                    } else if presentation == .minimizedPill {
                        SidecarMinimizedPillView(
                            state: state,
                            host: host,
                            maxWidth: availablePillMaxWidth,
                            onDragChanged: { translation in
                                livePillDragTranslation = translation
                            },
                            onDragEnded: { translation in
                                setHostPillOffset(Self.clampedOffset(
                                    baseOffset: hostPillOffset,
                                    extraTranslation: translation,
                                    itemSize: measuredPillSize,
                                    in: containerSize,
                                    edgeInset: Self.edgeInset
                                ))
                                livePillDragTranslation = .zero
                            },
                            onRestingSizeChanged: { newSize in
                                if newSize.width > 0 && newSize.height > 0 {
                                    measuredPillSize = newSize
                                }
                            }
                        )
                        .piGlassMorphID("sidecar-shell", in: morphNamespace)
                        .padding(.trailing, Self.edgeInset - clampedPillOffset.width)
                        .padding(.bottom, Self.edgeInset - clampedPillOffset.height)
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
            overlayHost: host,
            onHeaderDragChanged: { translation in
                liveDragTranslation = translation
            },
            onHeaderDragEnded: { translation in
                let committed = Self.clampedOffset(
                    baseOffset: hostPanelOffset,
                    extraTranslation: translation,
                    itemSize: size,
                    in: containerSize,
                    edgeInset: Self.edgeInset
                )
                setHostPanelOffset(committed)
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
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let base = resizeStartSize ?? size
                            if resizeStartSize == nil { resizeStartSize = base }
                            let bounds = sizeBounds(in: containerSize)
                            let proposed = base.width - value.translation.width
                            var updated = hostPanelSize
                            updated.width = min(max(proposed, bounds.minW), bounds.maxW)
                            setHostPanelSize(updated)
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
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let base = resizeStartSize ?? size
                            if resizeStartSize == nil { resizeStartSize = base }
                            let bounds = sizeBounds(in: containerSize)
                            let proposed = base.height - value.translation.height
                            var updated = hostPanelSize
                            updated.height = min(max(proposed, bounds.minH), bounds.maxH)
                            setHostPanelSize(updated)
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
                    DragGesture(minimumDistance: 1, coordinateSpace: .global)
                        .onChanged { value in
                            let base = resizeStartSize ?? size
                            if resizeStartSize == nil { resizeStartSize = base }
                            let bounds = sizeBounds(in: containerSize)
                            let nextW = min(max(base.width - value.translation.width, bounds.minW), bounds.maxW)
                            let nextH = min(max(base.height - value.translation.height, bounds.minH), bounds.maxH)
                            setHostPanelSize(CGSize(width: nextW, height: nextH))
                        }
                        .onEnded { _ in
                            resizeStartSize = nil
                        }
                )
        }
    }

    private func sizeBounds(in container: CGSize) -> (minW: CGFloat, maxW: CGFloat, minH: CGFloat, maxH: CGFloat) {
        let availableW = max(240, container.width - Self.edgeInset * 2)
        let availableH = max(240, container.height - Self.edgeInset * 2 - 20)
        let minW = min(Self.minWidth, availableW)
        let maxW = max(minW, min(Self.maxWidth, availableW))
        let minH = min(Self.minHeight, availableH)
        let maxH = max(minH, availableH)
        return (minW, maxW, minH, maxH)
    }

    private func resolvedSize(in container: CGSize) -> CGSize {
        let bounds = sizeBounds(in: container)
        let preferred = hostPanelSize
        return CGSize(
            width: min(max(preferred.width, bounds.minW), bounds.maxW),
            height: min(max(preferred.height, bounds.minH), bounds.maxH)
        )
    }
}

// MARK: - Minimized macOS 27 Liquid Glass Capsule

private struct SidecarMinimizedPillView: View {
    @Bindable var state: AppState
    var host: SidecarOverlayHost
    var maxWidth: CGFloat
    var onDragChanged: (CGSize) -> Void
    var onDragEnded: (CGSize) -> Void
    var onRestingSizeChanged: (CGSize) -> Void

    @State private var isHovered = false
    @State private var isDragging = false

    private var threadID: UUID? {
        state.sidecarOverlayThreadID(for: host)
    }

    private var snapshot: SidecarPillSnapshot {
        state.sidecarPillSnapshot(for: host)
    }

    var body: some View {
        MaxWidthHuggingLayout(maxWidth: maxWidth) {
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
                .gesture(
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .onChanged { value in
                            let distance = hypot(value.translation.width, value.translation.height)
                            if isDragging || distance >= 4 {
                                isDragging = true
                                onDragChanged(value.translation)
                            }
                        }
                        .onEnded { value in
                            if isDragging {
                                onDragEnded(value.translation)
                                isDragging = false
                            } else {
                                state.expandSidecarOverlay(in: host, focusComposer: true)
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
                                Task { await state.interruptActiveSidecar(threadID: threadID) }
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
                                state.sendSidecarConclusionToMain(from: threadID)
                            }
                        }

                        if host.inspectorTabID != nil {
                            DiffCircularIconButton(
                                iconName: "sidebar-right",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Dock in right tab"
                            ) {
                                state.dockSidecarInInspector(threadID: threadID)
                            }

                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Pop out Sidecar window"
                            ) {
                                state.popOutSidecar(threadID: threadID)
                            }
                        } else if state.lastExpandedSidecarPresentation == .inspectorTab {
                            DiffCircularIconButton(
                                systemImage: "rectangle.inset.bottomright.filled",
                                iconSize: 11,
                                diameter: 22,
                                help: "Float as panel"
                            ) {
                                state.dockSidecar(threadID: threadID)
                            }

                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Pop out Sidecar window"
                            ) {
                                state.popOutSidecar(threadID: threadID)
                            }
                        } else if state.lastExpandedSidecarPresentation == .poppedOutWindow {
                            DiffCircularIconButton(
                                systemImage: "rectangle.inset.bottomright.filled",
                                iconSize: 11,
                                diameter: 22,
                                help: "Float as panel"
                            ) {
                                state.dockSidecar(threadID: threadID)
                            }

                            DiffCircularIconButton(
                                iconName: "sidebar-right",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Dock in right tab"
                            ) {
                                state.dockSidecarInInspector(threadID: threadID)
                            }
                        } else {
                            DiffCircularIconButton(
                                iconName: "sidebar-right",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Dock in right tab"
                            ) {
                                state.dockSidecarInInspector(threadID: threadID)
                            }

                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Pop out Sidecar window"
                            ) {
                                state.popOutSidecar(threadID: threadID)
                            }
                        }

                        DiffCircularIconButton(
                            iconName: "cancel-circle",
                            iconSize: 11.5,
                            diameter: 22,
                            help: "Close Sidecar"
                        ) {
                            state.closeSidecar(in: host)
                        }
                    }
                    .padding(.trailing, 7)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
        }
        .background(
            CapsuleHoverTrackingView(isFrozen: isDragging) { hovering in
                guard hovering != isHovered else { return }
                withAnimation(.easeOut(duration: 0.18)) {
                    isHovered = hovering
                }
            }
        )
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            if !isHovered {
                onRestingSizeChanged(newSize)
            }
        }
        .clipShape(Capsule())
        .contentShape(Capsule())
        .overlay {
            Capsule()
                .stroke(
                    isHovered ? Color.primary.opacity(0.14) : Color.clear,
                    lineWidth: 0.75
                )
                .allowsHitTesting(false)
        }
        .piGlassSurface(
            in: Capsule(),
            interactive: false,
            tint: statusTint,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: fallbackStrokeColor,
            fallbackShadow: AppTheme.composerShadow
        )
        .shadow(color: AppTheme.composerShadow.opacity(0.55), radius: 14, y: 6)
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

// MARK: - Content-Hugging Max-Width Layout

/// Proposes at most `maxWidth` to its child and adopts the child's exact returned
/// size without greedily expanding to `maxWidth` (unlike `.frame(maxWidth:)`).
struct MaxWidthHuggingLayout: Layout {
    var maxWidth: CGFloat

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard let subview = subviews.first else { return .zero }
        let cappedWidth = min(proposal.width ?? maxWidth, maxWidth)
        return subview.sizeThatFits(ProposedViewSize(width: cappedWidth, height: proposal.height))
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        subviews.first?.place(at: bounds.origin, proposal: ProposedViewSize(bounds.size))
    }
}

// MARK: - Pixel-Exact Capsule Hover Tracker

/// AppKit-backed hover tracker restricted strictly to the capsule's exact rounded
/// geometry (`isPointInsideCapsule`). Immune to SwiftUI `.onHover` false positives
/// during transitions/morphing or shadow/container overflow, and never intercepts clicks.
private struct CapsuleHoverTrackingView: NSViewRepresentable {
    var isFrozen: Bool
    var onHoverChanged: (Bool) -> Void

    func makeNSView(context: Context) -> TrackingNSView {
        let view = TrackingNSView()
        view.isFrozen = isFrozen
        view.onHoverChanged = onHoverChanged
        return view
    }

    func updateNSView(_ nsView: TrackingNSView, context: Context) {
        let wasFrozen = nsView.isFrozen
        nsView.isFrozen = isFrozen
        nsView.onHoverChanged = onHoverChanged
        if wasFrozen && !isFrozen {
            nsView.reconcilePointerState()
        }
    }

    final class TrackingNSView: NSView {
        private static let exitGraceSeconds: TimeInterval = 0.14

        var isFrozen = false
        var onHoverChanged: ((Bool) -> Void)?

        private var hasInstalledTrackingArea = false
        private var lastReportedHover = false
        nonisolated(unsafe) private var pendingExitWorkItem: DispatchWorkItem?
        nonisolated(unsafe) private var resignObserver: NSObjectProtocol?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            // Install a single `.inVisibleRect` tracking area once. AppKit keeps
            // `.inVisibleRect` synced automatically during frame animations without
            // tearing down and re-adding the area (which would emit synthetic
            // `mouseExited`/`mouseEntered` events on every animation frame and cause jitter).
            guard !hasInstalledTrackingArea else { return }
            let options: NSTrackingArea.Options = [
                .mouseEnteredAndExited,
                .mouseMoved,
                .activeInKeyWindow,
                .inVisibleRect
            ]
            addTrackingArea(NSTrackingArea(rect: .zero, options: options, owner: self, userInfo: nil))
            hasInstalledTrackingArea = true
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
                self.resignObserver = nil
            }
            if let window {
                resignObserver = NotificationCenter.default.addObserver(
                    forName: NSWindow.didResignKeyNotification,
                    object: window,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated {
                        self?.cancelPendingExit()
                        self?.report(false)
                    }
                }
            } else {
                cancelPendingExit()
                report(false)
            }
        }

        deinit {
            pendingExitWorkItem?.cancel()
            if let resignObserver {
                NotificationCenter.default.removeObserver(resignObserver)
            }
        }

        override func mouseEntered(with event: NSEvent) {
            reconcile(locationInWindow: event.locationInWindow)
        }

        override func mouseMoved(with event: NSEvent) {
            reconcile(locationInWindow: event.locationInWindow)
        }

        override func mouseExited(with event: NSEvent) {
            guard !isFrozen else { return }
            // Verify pointer is actually outside the capsule before scheduling exit;
            // synthetic exits fired during width expansion are ignored cleanly.
            if isCurrentPointerInside(gracePadding: 3) {
                cancelPendingExit()
                return
            }
            scheduleExit()
        }

        func reconcilePointerState() {
            guard let window, window.isKeyWindow else {
                cancelPendingExit()
                report(false)
                return
            }
            reconcile(locationInWindow: window.mouseLocationOutsideOfEventStream)
        }

        private func isCurrentPointerInside(gracePadding: CGFloat) -> Bool {
            guard let window, window.isKeyWindow else { return false }
            let localPoint = convert(window.mouseLocationOutsideOfEventStream, from: nil)
            let checkRect = gracePadding > 0 ? bounds.insetBy(dx: -gracePadding, dy: -gracePadding) : bounds
            return SidecarFloatingPanelView.isPointInsideCapsule(localPoint, in: checkRect)
        }

        private func reconcile(locationInWindow: NSPoint) {
            guard !isFrozen else { return }
            guard let window, window.isKeyWindow else {
                cancelPendingExit()
                report(false)
                return
            }
            let localPoint = convert(locationInWindow, from: nil)
            // Strict capsule check for entering; 3pt hysteresis cushion while already hovered.
            let checkRect = lastReportedHover ? bounds.insetBy(dx: -3, dy: -3) : bounds
            let inside = SidecarFloatingPanelView.isPointInsideCapsule(localPoint, in: checkRect)
            if inside {
                cancelPendingExit()
                report(true)
            } else if lastReportedHover {
                scheduleExit()
            }
        }

        private func scheduleExit() {
            guard lastReportedHover, pendingExitWorkItem == nil else { return }
            let work = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.pendingExitWorkItem = nil
                    guard !self.isFrozen else { return }
                    if !self.isCurrentPointerInside(gracePadding: 2) {
                        self.report(false)
                    }
                }
            }
            pendingExitWorkItem = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.exitGraceSeconds, execute: work)
        }

        private func cancelPendingExit() {
            pendingExitWorkItem?.cancel()
            pendingExitWorkItem = nil
        }

        private func report(_ hovering: Bool) {
            guard hovering != lastReportedHover else { return }
            lastReportedHover = hovering
            onHoverChanged?(hovering)
        }
    }
}
