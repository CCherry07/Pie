//
//  SidecarFloatingPanelView.swift
//  PiCode
//
//  In-window draggable and edge-resizable macOS 27 Liquid Glass Sidecar panel
//  anchored inside `RootView`'s detail workspace.
//

import SwiftUI

struct SidecarFloatingPanelView: View {
    @Bindable var state: AppState

    private static let minWidth: CGFloat = 360
    private static let maxWidth: CGFloat = 640
    private static let minHeight: CGFloat = 380
    private static let edgeInset: CGFloat = 14
    private static let outerCornerRadius: CGFloat = 20

    @State private var liveDragTranslation: CGSize = .zero
    @State private var resizeStartSize: CGSize?
    @State private var isLeadingEdgeHovered = false
    @State private var isTopEdgeHovered = false

    var body: some View {
        GeometryReader { geometry in
            let containerSize = geometry.size
            let clampedSize = resolvedSize(in: containerSize)
            let clampedOffset = resolvedOffset(
                panelSize: clampedSize,
                in: containerSize,
                extraTranslation: liveDragTranslation
            )

            ZStack(alignment: .bottomTrailing) {
                Color.clear
                    .allowsHitTesting(false)

                panelChrome(size: clampedSize, containerSize: containerSize)
                    .frame(width: clampedSize.width, height: clampedSize.height)
                    .offset(clampedOffset)
                    .padding(Self.edgeInset)
                    .transition(.move(edge: .trailing).combined(with: .opacity))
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
                let committed = resolvedOffset(
                    panelSize: size,
                    in: containerSize,
                    extraTranslation: translation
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

    private func resolvedOffset(
        panelSize: CGSize,
        in container: CGSize,
        extraTranslation: CGSize
    ) -> CGSize {
        let maxLeft = max(0, container.width - panelSize.width - Self.edgeInset * 2)
        let maxUp = max(0, container.height - panelSize.height - Self.edgeInset * 2)
        let rawX = state.sidecarPanelOffset.width + extraTranslation.width
        let rawY = state.sidecarPanelOffset.height + extraTranslation.height
        return CGSize(
            width: min(0, max(-maxLeft, rawX)),
            height: min(0, max(-maxUp, rawY))
        )
    }
}
