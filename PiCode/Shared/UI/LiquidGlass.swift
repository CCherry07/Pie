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

struct PiGlassSurfaceModifier<S: Shape>: ViewModifier {
    var shape: S
    var interactive: Bool = false
    var tint: Color? = nil
    var fallbackFill: Color
    var fallbackStroke: Color? = AppTheme.cardStroke
    var fallbackShadow: Color? = nil

    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func body(content: Content) -> some View {
        if reduceTransparency {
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
}
