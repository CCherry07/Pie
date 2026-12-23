//
//  VisualReplyThemeBridge.swift
//  PiCode
//
//  macOS `AppTheme` / `ResolvedThemePalette` bridge for `PieCore.VisualReplyPalette`.
//

import Foundation
import PieCore

extension VisualReplyPalette {
    static func from(_ resolved: ResolvedThemePalette) -> VisualReplyPalette {
        VisualReplyPalette(
            isDark: resolved.isDark,
            background: resolved.background.hexString,
            surface: resolved.elevated.hexString,
            foreground: resolved.isDark
                ? resolved.foreground.cssRGBA(alpha: 0.92)
                : resolved.foreground.hexString,
            secondaryForeground: resolved.secondaryForegroundCSS,
            border: resolved.borderCSS,
            accent: resolved.accent.hexString
        )
    }

    static var light: VisualReplyPalette {
        from(ResolvedThemePalette.resolve(configuration: .init(), isDark: false))
    }

    static var dark: VisualReplyPalette {
        from(ResolvedThemePalette.resolve(configuration: .init(), isDark: true))
    }
}
