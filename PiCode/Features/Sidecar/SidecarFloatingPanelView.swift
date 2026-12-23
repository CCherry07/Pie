//
//  SidecarFloatingPanelView.swift
//  PiCode
//
//  In-window macOS 27 Liquid Glass Sidecar host rendered inside `RootView`'s
//  detail workspace, right-Inspector tabs, and popped-out Browser windows.
//  Uses a single continuous morphing Liquid Glass shell so transitions between
//  the expanded floating panel (`.dockedFloating`) and compact draggable capsule
//  (`.minimizedPill`) interpolate geometry, corner radius, and position seamlessly
//  without reflowing `WKWebView` or ghosting separate glass surfaces, while
//  cross-mode transitions (`.inspectorTab`, `.poppedOutWindow`, `.hidden`) glide
//  in spatially coherent directions on both entrance and exit.
//

import AppKit
import SwiftUI

/// Spatially coherent enter/exit transform for `SidecarFloatingPanelView`.
struct SidecarOverlayMotionSpec: Equatable, Sendable {
    var offset: CGSize
    var scale: CGFloat
    var anchor: UnitPoint
}

/// Non-observable reference snapshot keeping the last visible overlay geometry
/// frozen while exiting (e.g., as the right Inspector slides open and narrows
/// `detailPane`) without triggering extra SwiftUI state mutations during `body`.
@MainActor
private final class SidecarOverlayGeometrySnapshot {
    var panelSize: CGSize?
    var containerSize: CGSize = .zero
    var offset: CGSize?
    var threadID: UUID?
}

/// Equatable barrier around `SidecarChatView` inside `SidecarFloatingPanelView`
/// so dragging the floating panel's header or resizing its edges never rebuilds
/// `SidecarChatView` -> `SessionView` -> `ComposerView` on every drag pixel.
private struct EquatableSidecarPanelContent: View, @MainActor Equatable {
    var state: AppState
    var host: SidecarOverlayHost
    var threadID: UUID?
    var initialPaneWidth: CGFloat
    var onHeaderDragChanged: (CGSize) -> Void
    var onHeaderDragEnded: (CGSize) -> Void

    static func == (lhs: EquatableSidecarPanelContent, rhs: EquatableSidecarPanelContent) -> Bool {
        lhs.state === rhs.state
            && lhs.host == rhs.host
            && lhs.threadID == rhs.threadID
            && abs(lhs.initialPaneWidth - rhs.initialPaneWidth) < 0.5
    }

    var body: some View {
        SidecarChatView(
            state: state,
            mode: .dockedFloating,
            threadID: threadID,
            overlayHost: host,
            initialPaneWidth: initialPaneWidth,
            onHeaderDragChanged: onHeaderDragChanged,
            onHeaderDragEnded: onHeaderDragEnded
        )
    }
}

struct SidecarFloatingPanelView: View {
    @Bindable var state: AppState
    var host: SidecarOverlayHost = .mainPane

    private static let minWidth: CGFloat = 360
    private static let maxWidth: CGFloat = 640
    private static let minHeight: CGFloat = 380
    private static let edgeInset: CGFloat = 14
    private static let outerCornerRadius: CGFloat = 20
    private static let pillHeight: CGFloat = 36
    private static let defaultPillSize = CGSize(width: 112, height: pillHeight)
    static let maxPillWidth: CGFloat = 340

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var liveDragTranslation: CGSize = .zero
    @State private var livePillDragTranslation: CGSize = .zero
    @State private var isDraggingPill = false
    @State private var isPillHovered = false
    @State private var measuredLivePillSize: CGSize = defaultPillSize
    @State private var measuredRestingPillSize: CGSize = defaultPillSize
    @State private var hasMeasuredPillSize = false
    @State private var resizeStartSize: CGSize?
    @State private var liveResizeSize: CGSize?
    @State private var isLeadingEdgeHovered = false
    @State private var isTopEdgeHovered = false

    @State private var lastVisibleOverlayPresentation: SidecarPresentation = .dockedFloating
    @State private var keepShellMountedForExit = false
    @State private var keepPanelMountedForCollapse = false
    @State private var keepPillMountedForExpand = false
    @State private var isPanelVisualVisible = true
    @State private var isPillVisualVisible = true
    @State private var isInMorphWindow = false
    @State private var exitCleanupTask: Task<Void, Never>?
    @State private var collapseCleanupTask: Task<Void, Never>?
    @State private var expandPillCleanupTask: Task<Void, Never>?
    @State private var morphWindowTask: Task<Void, Never>?
    @State private var geometrySnapshot = SidecarOverlayGeometrySnapshot()

    private var presentation: SidecarPresentation {
        state.sidecarOverlayPresentation(for: host)
    }

    private var transition: SidecarPresentationTransition {
        state.sidecarOverlayTransition(for: host)
    }

    private var shellGeometryAnimation: Animation {
        SidecarCoordinator.presentationAnimation(for: transition, reduceMotion: reduceMotion)
    }

    private var overlayExitAnimation: Animation {
        if reduceMotion { return .easeOut(duration: 0.16) }
        switch transition.motionKind {
        case .inspectorEdge:
            return .spring(duration: 0.30, bounce: 0.0)
        case .standaloneWindow:
            return .spring(duration: 0.28, bounce: 0.0)
        case .appearDismiss, .overlayMorph:
            return .spring(duration: 0.26, bounce: 0.0)
        }
    }

    private func panelContentFadeAnimation(appearing: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.14) }
        return appearing
            ? .easeOut(duration: 0.22).delay(0.06)
            : .easeOut(duration: 0.11)
    }

    private func pillContentFadeAnimation(appearing: Bool) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.14) }
        return appearing
            ? .easeOut(duration: 0.18).delay(0.10)
            : .easeOut(duration: 0.10)
    }

    /// Pure directional motion helper shared by overlay entrances and exits so both
    /// directions remain spatially aligned with the destination/source surface.
    nonisolated static func motionSpec(
        for motionKind: SidecarPresentationTransition.MotionKind,
        isPill: Bool,
        isExit: Bool,
        reduceMotion: Bool
    ) -> SidecarOverlayMotionSpec {
        if reduceMotion {
            return SidecarOverlayMotionSpec(offset: .zero, scale: 1.0, anchor: .center)
        }
        switch motionKind {
        case .overlayMorph:
            return SidecarOverlayMotionSpec(
                offset: .zero,
                scale: isPill ? 0.90 : 0.94,
                anchor: .bottomTrailing
            )
        case .inspectorEdge:
            return SidecarOverlayMotionSpec(
                offset: CGSize(width: isPill ? 22 : 28, height: 0),
                scale: isPill ? 0.90 : 0.95,
                anchor: .trailing
            )
        case .standaloneWindow:
            return SidecarOverlayMotionSpec(
                offset: CGSize(width: isPill ? 10 : 16, height: isPill ? -14 : -18),
                scale: isPill ? 0.90 : 0.95,
                anchor: .topTrailing
            )
        case .appearDismiss:
            return SidecarOverlayMotionSpec(
                offset: CGSize(width: 0, height: isPill ? 10 : (isExit ? 12 : 14)),
                scale: isPill ? 0.88 : 0.94,
                anchor: .bottomTrailing
            )
        }
    }

    private func overlayInsertionTransition(isPill: Bool) -> AnyTransition {
        if reduceMotion {
            return .asymmetric(insertion: .opacity, removal: .identity)
        }
        let spec = Self.motionSpec(
            for: transition.motionKind,
            isPill: isPill,
            isExit: false,
            reduceMotion: false
        )
        let insertion = AnyTransition.offset(spec.offset)
            .combined(with: .scale(scale: spec.scale, anchor: spec.anchor))
            .combined(with: .opacity)
        return .asymmetric(insertion: insertion, removal: .identity)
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
        let shouldMountShell = presentation.isInMainWindowOverlay || keepShellMountedForExit
        let isExitingOverlay = !presentation.isInMainWindowOverlay && keepShellMountedForExit
        let effectiveMode: SidecarPresentation = presentation.isInMainWindowOverlay
            ? presentation
            : lastVisibleOverlayPresentation
        let isPanel = effectiveMode == .dockedFloating

        ZStack {
            Color.clear
                .allowsHitTesting(false)

            if shouldMountShell {
                GeometryReader { geometry in
                    let containerSize = geometry.size
                    let livePanelSize = resolvedSize(in: containerSize)
                    let livePanelOffset = Self.clampedOffset(
                        baseOffset: hostPanelOffset,
                        extraTranslation: liveDragTranslation,
                        itemSize: livePanelSize,
                        in: containerSize,
                        edgeInset: Self.edgeInset
                    )
                    let livePillOffset = Self.clampedOffset(
                        baseOffset: hostPillOffset,
                        extraTranslation: livePillDragTranslation,
                        itemSize: measuredRestingPillSize,
                        in: containerSize,
                        edgeInset: Self.edgeInset
                    )
                    let availablePillMaxWidth = min(
                        Self.maxPillWidth,
                        max(160, containerSize.width - Self.edgeInset * 2)
                    )
                    let liveOffset = isPanel ? livePanelOffset : livePillOffset
                    let liveThreadID = state.sidecarOverlayThreadID(for: host)

                    let panelFrameSize: CGSize = {
                        if isExitingOverlay, let frozen = geometrySnapshot.panelSize {
                            return frozen
                        }
                        return livePanelSize
                    }()
                    let activeOffset: CGSize = {
                        if isExitingOverlay, let frozen = geometrySnapshot.offset {
                            return frozen
                        }
                        return liveOffset
                    }()
                    let effectiveThreadID: UUID? = {
                        if isExitingOverlay, let frozen = geometrySnapshot.threadID {
                            return frozen
                        }
                        return liveThreadID
                    }()

                    let _ = {
                        geometrySnapshot.containerSize = containerSize
                        if presentation.isInMainWindowOverlay {
                            geometrySnapshot.panelSize = livePanelSize
                            geometrySnapshot.offset = liveOffset
                            geometrySnapshot.threadID = liveThreadID
                        }
                    }()

                    // Position via real layout margins (trailing/bottom padding >= edgeInset)
                    // instead of `.offset(...)` so AppKit tracking areas, Liquid Glass surfaces,
                    // and hit-testing always match the exact rendered bounds with zero phantom area.
                    ZStack(alignment: .bottomTrailing) {
                        Color.clear
                            .allowsHitTesting(false)

                        morphingShell(
                            effectiveMode: effectiveMode,
                            isExitingOverlay: isExitingOverlay,
                            panelFrameSize: panelFrameSize,
                            containerSize: containerSize,
                            availablePillMaxWidth: availablePillMaxWidth,
                            threadID: effectiveThreadID
                        )
                        .transition(overlayInsertionTransition(isPill: !isPanel))
                        .padding(.trailing, Self.edgeInset - activeOffset.width)
                        .padding(.bottom, Self.edgeInset - activeOffset.height)
                        .animation(shellGeometryAnimation, value: effectiveMode)
                    }
                    .animation(shellGeometryAnimation, value: shouldMountShell)
                }
            }
        }
        .allowsHitTesting(presentation.isInMainWindowOverlay)
        .onAppear {
            syncInitialOverlayLifecycle(for: presentation)
        }
        .onChange(of: presentation) { oldValue, newValue in
            handlePresentationChange(from: oldValue, to: newValue)
        }
        .onDisappear {
            cancelPendingLifecycleTasks()
        }
    }

    @ViewBuilder
    private func morphingShell(
        effectiveMode: SidecarPresentation,
        isExitingOverlay: Bool,
        panelFrameSize: CGSize,
        containerSize: CGSize,
        availablePillMaxWidth: CGFloat,
        threadID: UUID?
    ) -> some View {
        let isPanel = effectiveMode == .dockedFloating
        let pillWidth = min(max(measuredLivePillSize.width, 96), availablePillMaxWidth)
        let shellSize = isPanel
            ? panelFrameSize
            : CGSize(width: pillWidth, height: Self.pillHeight)
        let shellCornerRadius: CGFloat = isPanel ? Self.outerCornerRadius : Self.pillHeight / 2
        let shellShape = RoundedRectangle(cornerRadius: shellCornerRadius, style: .continuous)

        let shouldMountPanelContent = (presentation == .dockedFloating) || keepPanelMountedForCollapse
        let shouldMountPillContent = !isPanel || keepPillMountedForExpand
        let pillStatus: SidecarPillStatus = isPanel ? .idle : state.sidecarPillStatus(for: threadID)
        let exitSpec = Self.motionSpec(
            for: transition.motionKind,
            isPill: !isPanel,
            isExit: true,
            reduceMotion: reduceMotion
        )

        Color.clear
            .frame(width: shellSize.width, height: shellSize.height)
            .overlay(alignment: .top) {
                if shouldMountPanelContent {
                    panelContent(
                        size: panelFrameSize,
                        containerSize: containerSize,
                        threadID: threadID
                    )
                    .frame(width: panelFrameSize.width, height: panelFrameSize.height)
                    .scaleEffect(isPanelVisualVisible || reduceMotion ? 1.0 : 0.96, anchor: .top)
                    .opacity(isPanelVisualVisible ? 1 : 0)
                    .allowsHitTesting(presentation == .dockedFloating)
                    .accessibilityHidden(presentation != .dockedFloating)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if shouldMountPillContent {
                    SidecarMinimizedPillContentView(
                        state: state,
                        host: host,
                        threadID: threadID,
                        maxWidth: availablePillMaxWidth,
                        isHovered: isPillHovered,
                        onDragChanged: { translation in
                            isDraggingPill = true
                            livePillDragTranslation = translation
                        },
                        onDragEnded: { translation in
                            setHostPillOffset(Self.clampedOffset(
                                baseOffset: hostPillOffset,
                                extraTranslation: translation,
                                itemSize: measuredRestingPillSize,
                                in: containerSize,
                                edgeInset: Self.edgeInset
                            ))
                            livePillDragTranslation = .zero
                            isDraggingPill = false
                        },
                        onSizeChanged: { newSize, hovered in
                            handlePillSizeMeasurement(newSize, isHovered: hovered)
                        }
                    )
                    .fixedSize(horizontal: true, vertical: false)
                    .scaleEffect(isPillVisualVisible || reduceMotion ? 1.0 : 0.92, anchor: .bottomLeading)
                    .opacity(isPillVisualVisible ? 1 : 0)
                    .allowsHitTesting(presentation == .minimizedPill)
                    .accessibilityHidden(presentation != .minimizedPill)
                }
            }
            .clipShape(shellShape)
            .overlay {
                shellShape
                    .stroke(
                        (!isPanel && isPillHovered) ? Color.primary.opacity(0.14) : Color.clear,
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .overlay {
                if presentation == .dockedFloating {
                    panelResizeHandles(size: panelFrameSize, containerSize: containerSize)
                }
            }
            .background {
                if presentation == .minimizedPill {
                    CapsuleHoverTrackingView(isFrozen: isDraggingPill) { hovering in
                        guard hovering != isPillHovered else { return }
                        withAnimation(SidecarCoordinator.pillContentAnimation(reduceMotion: reduceMotion)) {
                            isPillHovered = hovering
                        }
                    }
                }
            }
            .contentShape(shellShape)
            .piGlassSurface(
                in: shellShape,
                interactive: false,
                tint: isPanel ? nil : Self.pillStatusTint(for: pillStatus),
                fallbackFill: AppTheme.elevated,
                fallbackStroke: isPanel ? AppTheme.cardStroke : Self.pillFallbackStrokeColor(for: pillStatus),
                fallbackShadow: AppTheme.composerShadow
            )
            .animation(shellGeometryAnimation, value: effectiveMode)
            .animation(SidecarCoordinator.pillContentAnimation(reduceMotion: reduceMotion), value: pillStatus)
            .scaleEffect(isExitingOverlay && !reduceMotion ? exitSpec.scale : 1.0, anchor: exitSpec.anchor)
            .offset(isExitingOverlay && !reduceMotion ? exitSpec.offset : .zero)
            .opacity(isExitingOverlay ? 0 : 1)
            .animation(overlayExitAnimation, value: isExitingOverlay)
    }

    // MARK: - Overlay Lifecycle & Interrupted-Animation Management

    private func syncInitialOverlayLifecycle(for current: SidecarPresentation) {
        if current.isInMainWindowOverlay {
            lastVisibleOverlayPresentation = current
            keepShellMountedForExit = true
            keepPanelMountedForCollapse = (current == .dockedFloating)
            keepPillMountedForExpand = (current == .minimizedPill)
            isPanelVisualVisible = (current == .dockedFloating)
            isPillVisualVisible = (current == .minimizedPill)
        } else {
            keepShellMountedForExit = false
            keepPanelMountedForCollapse = false
            keepPillMountedForExpand = false
            isPanelVisualVisible = true
            isPillVisualVisible = true
            isPillHovered = false
        }
    }

    private func handlePresentationChange(from oldValue: SidecarPresentation, to newValue: SidecarPresentation) {
        if newValue.isInMainWindowOverlay {
            exitCleanupTask?.cancel()
            exitCleanupTask = nil
            lastVisibleOverlayPresentation = newValue
            keepShellMountedForExit = true

            if newValue == .dockedFloating {
                collapseCleanupTask?.cancel()
                collapseCleanupTask = nil
                keepPanelMountedForCollapse = true
                isPillHovered = false

                if oldValue == .minimizedPill {
                    markMorphWindowActive()
                    keepPillMountedForExpand = true
                    withAnimation(pillContentFadeAnimation(appearing: false)) {
                        isPillVisualVisible = false
                    }
                    withAnimation(panelContentFadeAnimation(appearing: true)) {
                        isPanelVisualVisible = true
                    }
                    scheduleExpandPillCleanup()
                } else {
                    expandPillCleanupTask?.cancel()
                    expandPillCleanupTask = nil
                    keepPillMountedForExpand = false
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        isPanelVisualVisible = true
                        isPillVisualVisible = false
                    }
                }
            } else if newValue == .minimizedPill {
                expandPillCleanupTask?.cancel()
                expandPillCleanupTask = nil
                keepPillMountedForExpand = false

                if oldValue == .dockedFloating {
                    markMorphWindowActive()
                    keepPanelMountedForCollapse = true
                    withAnimation(panelContentFadeAnimation(appearing: false)) {
                        isPanelVisualVisible = false
                    }
                    withAnimation(pillContentFadeAnimation(appearing: true)) {
                        isPillVisualVisible = true
                    }
                    scheduleCollapsePanelCleanup()
                } else {
                    collapseCleanupTask?.cancel()
                    collapseCleanupTask = nil
                    keepPanelMountedForCollapse = false
                    var tx = Transaction()
                    tx.disablesAnimations = true
                    withTransaction(tx) {
                        isPanelVisualVisible = false
                        isPillVisualVisible = true
                    }
                }
            }
        } else if keepShellMountedForExit {
            // Exiting overlay -> hold shell mounted briefly while directional exit runs,
            // then unmount without animation once invisible so WKWebView recycles cleanly.
            collapseCleanupTask?.cancel()
            collapseCleanupTask = nil
            expandPillCleanupTask?.cancel()
            expandPillCleanupTask = nil
            scheduleExitCleanup()
        }
    }

    private func markMorphWindowActive() {
        morphWindowTask?.cancel()
        isInMorphWindow = true
        let durationMs: UInt64 = reduceMotion ? 170 : 380
        morphWindowTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: durationMs * 1_000_000)
            guard !Task.isCancelled else { return }
            isInMorphWindow = false
            morphWindowTask = nil
        }
    }

    private func scheduleCollapsePanelCleanup() {
        collapseCleanupTask?.cancel()
        let delayMs: UInt64 = reduceMotion ? 160 : 170
        collapseCleanupTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard !Task.isCancelled, presentation == .minimizedPill else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                keepPanelMountedForCollapse = false
            }
            collapseCleanupTask = nil
        }
    }

    private func scheduleExpandPillCleanup() {
        expandPillCleanupTask?.cancel()
        let delayMs: UInt64 = reduceMotion ? 150 : 150
        expandPillCleanupTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard !Task.isCancelled, presentation == .dockedFloating else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                keepPillMountedForExpand = false
            }
            expandPillCleanupTask = nil
        }
    }

    private func scheduleExitCleanup() {
        exitCleanupTask?.cancel()
        let delayMs: UInt64 = reduceMotion ? 180 : 330
        exitCleanupTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: delayMs * 1_000_000)
            guard !Task.isCancelled, !presentation.isInMainWindowOverlay else { return }
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                keepShellMountedForExit = false
                keepPanelMountedForCollapse = false
                keepPillMountedForExpand = false
                isPanelVisualVisible = true
                isPillVisualVisible = true
                isPillHovered = false
            }
            exitCleanupTask = nil
        }
    }

    private func cancelPendingLifecycleTasks() {
        exitCleanupTask?.cancel()
        exitCleanupTask = nil
        collapseCleanupTask?.cancel()
        collapseCleanupTask = nil
        expandPillCleanupTask?.cancel()
        expandPillCleanupTask = nil
        morphWindowTask?.cancel()
        morphWindowTask = nil
    }

    private func handlePillSizeMeasurement(_ newSize: CGSize, isHovered: Bool) {
        guard newSize.width > 0 && newSize.height > 0 else { return }
        if !isHovered {
            measuredRestingPillSize = newSize
        }
        let changed = abs(newSize.width - measuredLivePillSize.width) > 0.5
            || abs(newSize.height - measuredLivePillSize.height) > 0.5
        guard changed else {
            hasMeasuredPillSize = true
            return
        }
        if !hasMeasuredPillSize {
            hasMeasuredPillSize = true
            if isInMorphWindow {
                withAnimation(shellGeometryAnimation) {
                    measuredLivePillSize = newSize
                }
            } else {
                measuredLivePillSize = newSize
            }
            return
        }
        let anim = isInMorphWindow
            ? shellGeometryAnimation
            : SidecarCoordinator.pillContentAnimation(reduceMotion: reduceMotion)
        withAnimation(anim) {
            measuredLivePillSize = newSize
        }
    }

    // MARK: - Panel Content & Resize Handles

    private func panelContent(size: CGSize, containerSize: CGSize, threadID: UUID?) -> some View {
        EquatableSidecarPanelContent(
            state: state,
            host: host,
            threadID: threadID,
            initialPaneWidth: hostPanelSize.width,
            onHeaderDragChanged: { translation in
                liveDragTranslation = translation
            },
            onHeaderDragEnded: { translation in
                let latestPanelSize = geometrySnapshot.panelSize ?? size
                let latestContainerSize = geometrySnapshot.containerSize.width > 0
                    ? geometrySnapshot.containerSize
                    : containerSize
                let committed = Self.clampedOffset(
                    baseOffset: hostPanelOffset,
                    extraTranslation: translation,
                    itemSize: latestPanelSize,
                    in: latestContainerSize,
                    edgeInset: Self.edgeInset
                )
                setHostPanelOffset(committed)
                liveDragTranslation = .zero
            }
        )
        .equatable()
    }

    @ViewBuilder
    private func panelResizeHandles(size: CGSize, containerSize: CGSize) -> some View {
        Color.clear
            .allowsHitTesting(false)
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
                                var updated = liveResizeSize ?? hostPanelSize
                                updated.width = min(max(proposed, bounds.minW), bounds.maxW)
                                liveResizeSize = updated
                            }
                            .onEnded { value in
                                if let base = resizeStartSize {
                                    let bounds = sizeBounds(in: containerSize)
                                    var updated = liveResizeSize ?? hostPanelSize
                                    updated.width = min(max(base.width - value.translation.width, bounds.minW), bounds.maxW)
                                    setHostPanelSize(updated)
                                } else if let liveResizeSize {
                                    setHostPanelSize(liveResizeSize)
                                }
                                resizeStartSize = nil
                                liveResizeSize = nil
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
                                var updated = liveResizeSize ?? hostPanelSize
                                updated.height = min(max(proposed, bounds.minH), bounds.maxH)
                                liveResizeSize = updated
                            }
                            .onEnded { value in
                                if let base = resizeStartSize {
                                    let bounds = sizeBounds(in: containerSize)
                                    var updated = liveResizeSize ?? hostPanelSize
                                    updated.height = min(max(base.height - value.translation.height, bounds.minH), bounds.maxH)
                                    setHostPanelSize(updated)
                                } else if let liveResizeSize {
                                    setHostPanelSize(liveResizeSize)
                                }
                                resizeStartSize = nil
                                liveResizeSize = nil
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
                                liveResizeSize = CGSize(width: nextW, height: nextH)
                            }
                            .onEnded { value in
                                if let base = resizeStartSize {
                                    let bounds = sizeBounds(in: containerSize)
                                    let nextW = min(max(base.width - value.translation.width, bounds.minW), bounds.maxW)
                                    let nextH = min(max(base.height - value.translation.height, bounds.minH), bounds.maxH)
                                    setHostPanelSize(CGSize(width: nextW, height: nextH))
                                } else if let liveResizeSize {
                                    setHostPanelSize(liveResizeSize)
                                }
                                resizeStartSize = nil
                                liveResizeSize = nil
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
        let preferred = liveResizeSize ?? hostPanelSize
        return CGSize(
            width: min(max(preferred.width, bounds.minW), bounds.maxW),
            height: min(max(preferred.height, bounds.minH), bounds.maxH)
        )
    }

    private static func pillStatusTint(for status: SidecarPillStatus) -> Color? {
        switch status {
        case .thinking: return AppTheme.accent.opacity(0.08)
        case .replyReady: return AppTheme.diffAddedAccent.opacity(0.09)
        case .needsInput: return Color.orange.opacity(0.10)
        case .failed: return AppTheme.diffRemovedAccent.opacity(0.10)
        case .idle: return nil
        }
    }

    private static func pillFallbackStrokeColor(for status: SidecarPillStatus) -> Color {
        switch status {
        case .thinking: return AppTheme.accent.opacity(0.4)
        case .replyReady: return AppTheme.diffAddedAccent.opacity(0.45)
        case .needsInput: return Color.orange.opacity(0.5)
        case .failed: return AppTheme.diffRemovedAccent.opacity(0.5)
        case .idle: return AppTheme.cardStroke
        }
    }
}

// MARK: - Minimized macOS 27 Liquid Glass Capsule Content

private struct SidecarMinimizedPillContentView: View {
    @Bindable var state: AppState
    var host: SidecarOverlayHost
    var threadID: UUID? = nil
    var maxWidth: CGFloat
    var isHovered: Bool
    var onDragChanged: (CGSize) -> Void
    var onDragEnded: (CGSize) -> Void
    var onSizeChanged: (CGSize, Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isDragging = false

    private var resolvedThreadID: UUID? {
        threadID ?? state.sidecarOverlayThreadID(for: host)
    }

    private var snapshot: SidecarPillSnapshot {
        state.sidecarPillSnapshot(for: resolvedThreadID)
    }

    private var pillContentAnimation: Animation {
        SidecarCoordinator.pillContentAnimation(reduceMotion: reduceMotion)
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
                            .foregroundStyle(AppTheme.accent)
                            .padding(.horizontal, 5.5)
                            .padding(.vertical, 1.5)
                            .background(
                                Capsule()
                                    .fill(AppTheme.accent.opacity(0.16))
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
                                Task { await state.interruptActiveSidecar(threadID: resolvedThreadID) }
                            }
                        } else if snapshot.canSendConclusionToMain {
                            DiffCircularIconButton(
                                iconName: "arrow-left-02",
                                iconSize: 11.5,
                                diameter: 22,
                                hoverTint: AppTheme.accent,
                                help: "Send latest reply to main composer",
                                accessibilityLabel: "Send latest reply to main composer"
                            ) {
                                state.sendSidecarConclusionToMain(from: resolvedThreadID)
                            }
                        }

                        if host.inspectorTabID != nil {
                            DiffCircularIconButton(
                                iconName: "sidebar-right",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Dock in right tab"
                            ) {
                                state.dockSidecarInInspector(threadID: resolvedThreadID)
                            }

                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Pop out Sidecar window"
                            ) {
                                state.popOutSidecar(threadID: resolvedThreadID)
                            }
                        } else if state.lastExpandedSidecarPresentation == .inspectorTab {
                            DiffCircularIconButton(
                                systemImage: "rectangle.inset.bottomright.filled",
                                iconSize: 11,
                                diameter: 22,
                                help: "Float as panel"
                            ) {
                                state.dockSidecar(threadID: resolvedThreadID)
                            }

                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Pop out Sidecar window"
                            ) {
                                state.popOutSidecar(threadID: resolvedThreadID)
                            }
                        } else if state.lastExpandedSidecarPresentation == .poppedOutWindow {
                            DiffCircularIconButton(
                                systemImage: "rectangle.inset.bottomright.filled",
                                iconSize: 11,
                                diameter: 22,
                                help: "Float as panel"
                            ) {
                                state.dockSidecar(threadID: resolvedThreadID)
                            }

                            DiffCircularIconButton(
                                iconName: "sidebar-right",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Dock in right tab"
                            ) {
                                state.dockSidecarInInspector(threadID: resolvedThreadID)
                            }
                        } else {
                            DiffCircularIconButton(
                                iconName: "sidebar-right",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Dock in right tab"
                            ) {
                                state.dockSidecarInInspector(threadID: resolvedThreadID)
                            }

                            DiffCircularIconButton(
                                iconName: "arrow-up-right-01",
                                iconSize: 11.5,
                                diameter: 22,
                                help: "Pop out Sidecar window"
                            ) {
                                state.popOutSidecar(threadID: resolvedThreadID)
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
                    .transition(
                        reduceMotion
                            ? .opacity
                            : .opacity.combined(with: .scale(scale: 0.88, anchor: .trailing))
                    )
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { newSize in
            onSizeChanged(newSize, isHovered)
        }
        .animation(pillContentAnimation, value: snapshot)
        .animation(pillContentAnimation, value: isHovered)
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
                    .foregroundStyle(AppTheme.accent)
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
                .foregroundStyle(AppTheme.accent)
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
