//
//  LiquidGlass.swift
//  PiCode
//
//  Shared macOS 27 Liquid Glass surface modifier for floating control layers
//  with automatic high-contrast solid fallback when Reduce Transparency is enabled.
//
//  Strict boundary: ONLY use on floating controls and navigation chrome — never
//  on high-density reading/editing surfaces (transcript, editor, diff, terminal).
//

import SwiftUI

private struct PiReduceTransparencyOverrideKey: EnvironmentKey {
    static let defaultValue = false
}

private struct PiAppearanceRevisionKey: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    /// In-app override to render Liquid Glass surfaces with high-contrast solid
    /// fallbacks even when macOS system Reduce Transparency is off.
    var piReduceTransparencyOverride: Bool {
        get { self[PiReduceTransparencyOverrideKey.self] }
        set { self[PiReduceTransparencyOverrideKey.self] = newValue }
    }

    /// Monotonically incremented whenever typography, font family, or syntax
    /// theme settings change so reading surfaces re-evaluate cleanly.
    var piAppearanceRevision: Int {
        get { self[PiAppearanceRevisionKey.self] }
        set { self[PiAppearanceRevisionKey.self] = newValue }
    }
}

struct PiGlassSurfaceModifier<S: Shape>: ViewModifier {
    var shape: S
    var interactive: Bool = false
    var tint: Color? = nil
    var fallbackFill: Color
    var fallbackStroke: Color? = AppTheme.cardStroke
    var fallbackShadow: Color? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride

    func body(content: Content) -> some View {
        if reduceTransparency || reduceTransparencyOverride {
            content
                .background(fallbackFill, in: shape)
                .overlay {
                    if let fallbackStroke {
                        shape.stroke(fallbackStroke, lineWidth: 1)
                    }
                }
                .shadow(
                    color: fallbackShadow ?? .clear,
                    radius: fallbackShadow == nil ? 0 : 10,
                    y: fallbackShadow == nil ? 0 : 4
                )
        } else {
            let base = Glass.regular
            let tinted = tint.map { base.tint($0) } ?? base
            let glass = interactive ? tinted.interactive() : tinted
            content
                .glassEffect(glass, in: shape)
        }
    }
}

extension View {
    /// Applies native macOS 27 Liquid Glass to a floating control layer while
    /// falling back to high-contrast solid `AppTheme` tokens when Reduce
    /// Transparency is active.
    func piGlassSurface<S: Shape>(
        in shape: S,
        interactive: Bool = false,
        tint: Color? = nil,
        fallbackFill: Color,
        fallbackStroke: Color? = AppTheme.cardStroke,
        fallbackShadow: Color? = nil
    ) -> some View {
        modifier(
            PiGlassSurfaceModifier(
                shape: shape,
                interactive: interactive,
                tint: tint,
                fallbackFill: fallbackFill,
                fallbackStroke: fallbackStroke,
                fallbackShadow: fallbackShadow
            )
        )
    }

    /// Associates a floating Liquid Glass element with a shared morph identity inside
    /// `PiGlassMorphContainer`, falling back cleanly when Reduce Transparency is enabled.
    func piGlassMorphID<ID: Hashable & Sendable>(_ id: ID, in namespace: Namespace.ID) -> some View {
        modifier(PiGlassMorphIDModifier(id: id, namespace: namespace))
    }
}

private struct PiGlassMorphIDModifier<ID: Hashable & Sendable>: ViewModifier {
    var id: ID
    var namespace: Namespace.ID
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride

    func body(content: Content) -> some View {
        if reduceTransparency || reduceTransparencyOverride {
            content
        } else {
            content.glassEffectID(id, in: namespace)
        }
    }
}

/// Wraps morphing macOS 27 Liquid Glass sibling surfaces in `GlassEffectContainer`,
/// automatically bypassing glass compositing when Reduce Transparency is active.
struct PiGlassMorphContainer<Content: View>: View {
    var spacing: CGFloat = 24
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.piReduceTransparencyOverride) private var reduceTransparencyOverride

    var body: some View {
        if reduceTransparency || reduceTransparencyOverride {
            content()
        } else {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        }
    }
}
