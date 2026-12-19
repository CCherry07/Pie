//
//  ComposerTokenHighlightPlugin.swift
//  PiCode
//
//  STTextView plugin applying ephemeral TextKit 2 rendering attributes to
//  leading `/command` and `@path` tokens.
//
//  Rendering attributes live strictly on `NSTextLayoutManager`; this plugin
//  never mutates `NSTextContentStorage` / `NSTextStorage`, keeping undo stacks
//  and plain-text copy completely untouched.
//

import AppKit
import STTextView

@MainActor
final class ComposerTokenHighlightPlugin: STPlugin {
    typealias Coordinator = HighlightCoordinator

    private weak var coordinator: HighlightCoordinator?

    init() {}

    func makeCoordinator(context: CoordinatorContext) -> HighlightCoordinator {
        HighlightCoordinator()
    }

    func setUp(context: any Context) {
        let coordinator = context.coordinator
        self.coordinator = coordinator
        coordinator.attach(to: context.textView)

        context.events.onDidChangeText { [weak coordinator] _, _ in
            coordinator?.refreshHighlights(force: true)
        }

        context.events.onDidLayoutViewport { [weak coordinator] _ in
            coordinator?.refreshHighlights(force: false)
        }
    }

    func tearDown() {
        coordinator?.detach()
        coordinator = nil
    }

    @MainActor
    final class HighlightCoordinator {
        private weak var textView: STTextView?
        private var appearanceObservation: NSKeyValueObservation?
        private var lastAppliedText: String?
        private var lastAppliedAppearance: NSAppearance.Name?
        private var isApplying = false

        func attach(to textView: STTextView) {
            self.textView = textView
            appearanceObservation?.invalidate()
            appearanceObservation = textView.observe(\.effectiveAppearance, options: [.new]) { [weak self] _, _ in
                Task { @MainActor [weak self] in
                    self?.refreshHighlights(force: false)
                }
            }
            refreshHighlights(force: true)
        }

        func detach() {
            appearanceObservation?.invalidate()
            appearanceObservation = nil

            if let textView {
                let tlm = textView.textLayoutManager
                let docRange = tlm.documentRange
                if !docRange.isEmpty {
                    tlm.removeRenderingAttribute(.foregroundColor, for: docRange)
                    tlm.removeRenderingAttribute(.backgroundColor, for: docRange)
                    tlm.invalidateRenderingAttributes(for: docRange)
                    textView.needsLayout = true
                }
            }

            textView = nil
            lastAppliedText = nil
            lastAppliedAppearance = nil
        }

        func refreshHighlights(force: Bool) {
            guard !isApplying, let textView else { return }

            let appearance = textView.effectiveAppearance
            let appearanceName = appearance.bestMatch(from: [.aqua, .darkAqua]) ?? .aqua
            let text = textView.text ?? ""

            if !force && text == lastAppliedText && appearanceName == lastAppliedAppearance {
                return
            }

            isApplying = true
            defer { isApplying = false }

            lastAppliedText = text
            lastAppliedAppearance = appearanceName

            let tlm = textView.textLayoutManager
            let tcm = textView.textContentManager
            let docRange = tlm.documentRange
            guard !docRange.isEmpty else { return }

            tlm.removeRenderingAttribute(.foregroundColor, for: docRange)
            tlm.removeRenderingAttribute(.backgroundColor, for: docRange)

            let matches = ComposerTriggerScanner.highlightTokens(in: text)
            if !matches.isEmpty {
                let palette = TokenPalette.resolve(for: appearance, isDark: appearanceName == .darkAqua)
                let docLength = (text as NSString).length

                for match in matches {
                    guard match.utf16Range.location >= 0,
                          match.utf16Range.length > 0,
                          NSMaxRange(match.utf16Range) <= docLength,
                          let textRange = NSTextRange(match.utf16Range, in: tcm) else {
                        continue
                    }

                    let style: TokenStyle
                    switch match.kind {
                    case .command:
                        style = palette.command
                    case .fileMention:
                        style = palette.fileMention
                    }

                    tlm.addRenderingAttribute(.foregroundColor, value: style.foreground, for: textRange)
                    tlm.addRenderingAttribute(.backgroundColor, value: style.background, for: textRange)
                }
            }

            tlm.invalidateRenderingAttributes(for: docRange)
            textView.needsLayout = true
        }
    }
}

private struct TokenStyle {
    let foreground: NSColor
    let background: NSColor
}

private struct TokenPalette {
    let command: TokenStyle
    let fileMention: TokenStyle

    /// Materializes concrete sRGB colors for `appearance` so CoreText/TextKit 2
    /// never holds stale dynamic colors across light/dark mode switches.
    static func resolve(for appearance: NSAppearance, isDark: Bool) -> TokenPalette {
        var resolvedAccent = NSColor.systemBlue
        appearance.performAsCurrentDrawingAppearance {
            resolvedAccent = NSColor.controlAccentColor.usingColorSpace(.sRGB) ?? NSColor.systemBlue
        }

        let commandForeground: NSColor
        let commandBackground: NSColor
        let fileForeground: NSColor
        let fileBackground: NSColor

        if isDark {
            // Tuned for contrast against AppTheme.composerFill (#343434).
            commandForeground = resolvedAccent.blended(withFraction: 0.30, of: .white) ?? resolvedAccent
            commandBackground = resolvedAccent.withAlphaComponent(0.20)
            fileForeground = NSColor(srgbRed: 0.48, green: 0.83, blue: 0.76, alpha: 1)
            fileBackground = NSColor(srgbRed: 0.48, green: 0.83, blue: 0.76, alpha: 0.16)
        } else {
            // Tuned for contrast against AppTheme.composerFill (#FFFFFF).
            commandForeground = resolvedAccent.blended(withFraction: 0.15, of: .black) ?? resolvedAccent
            commandBackground = resolvedAccent.withAlphaComponent(0.11)
            fileForeground = NSColor(srgbRed: 0.06, green: 0.45, blue: 0.38, alpha: 1)
            fileBackground = NSColor(srgbRed: 0.06, green: 0.45, blue: 0.38, alpha: 0.10)
        }

        return TokenPalette(
            command: TokenStyle(foreground: commandForeground, background: commandBackground),
            fileMention: TokenStyle(foreground: fileForeground, background: fileBackground)
        )
    }
}
