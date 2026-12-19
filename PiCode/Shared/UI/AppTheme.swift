//
//  AppTheme.swift
//  PiCode
//
//  PiCode's background palette.
//
//  The light appearance keeps the system's own window backgrounds. The dark
//  appearance uses two flat greys, so that stacked surfaces stay legible without
//  leaning on vibrancy:
//
//    - `background` — #171717. The base the app sits on: the transcript, the
//      content header's band, the terminal panel, the package browser.
//    - `elevated`   — #1E1E1E. One step above the base, for the columns and
//      cards laid on top of it: the sidebar, the inspector, the settings cards.
//
//  Both resolve per appearance through `NSColor(name:)`, so a single view has no
//  `colorScheme` checks and the two values live in exactly one place.
//

import AppKit
import SwiftUI

enum AppTheme {
    /// The base background: #171717 in the dark appearance, the system's text
    /// background in the light one.
    static let background = adaptive(dark: 0x171717, light: NSColor(white: 1, alpha: 1))

    /// A surface one step above the base: #1E1E1E in the dark appearance, the
    /// system's text background in the light one.
    static let elevated = adaptive(dark: 0x1E1E1E, light: NSColor(white: 0.98, alpha: 1))

    /// The composer box: #262626 in the dark appearance and pure white in the
    /// light one, one gentle step above the elevated surface.
    static let composerFill = adaptive(
        dark: 0x262626,
        light: NSColor(white: 1, alpha: 1)
    )

    /// The composer's top inner highlight: a faint 1px sheen along the upper
    /// edge in dark mode and a crisp highlight in light mode.
    static let composerTopHighlight = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07)
            : NSColor(white: 1, alpha: 0.6)
    })

    /// The composer's outline: a faint light edge on the dark box, a grey
    /// hairline on the white one.
    static let composerStroke = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.04)
            : NSColor(white: 0, alpha: 0.10)
    })

    /// The composer's drop shadow: deep on dark, soft on light.
    static let composerShadow = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 0, alpha: 0.25)
            : NSColor(white: 0, alpha: 0.07)
    })

    /// The composer's disabled send circle: soft neutral pill calibrated for
    /// macOS's `.disabled(true)` dimming so the glyph stays legible in both
    /// light and dark appearances.
    static let composerSendDisabledFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.22)
            : NSColor(white: 0, alpha: 0.20)
    })

    /// The emphasised pill button: white on dark, near-black on light.
    static let prominentPillFill = adaptive(dark: 0xFFFFFF, light: NSColor(white: 0.1, alpha: 1))
    static let prominentPillText = adaptive(dark: 0x111111, light: NSColor(white: 1, alpha: 1))

    /// The cards on a settings page: a step above the page in the dark
    /// appearance, white with a hairline in the light one.
    static let settingsCard = adaptive(dark: 0x1E1E1E, light: NSColor(white: 1, alpha: 1))

    /// The window's own chrome: the band behind the traffic lights, the icon
    /// rail, and the thin frame around the content card. One step lighter than
    /// the sidebar so the card reads as set into it.
    /// Translucent, so the window's vibrancy (`WindowVibrancy`) shows through
    /// the way it does through a Finder sidebar.
    static let chrome = translucent(dark: 0x333333, light: NSColor(white: 0.945, alpha: 1), alpha: 0.55)
    /// `chrome` as it reads over the window's vibrancy, for where there is no
    /// vibrancy to show through (fullscreen).
    static let chromeOpaque = adaptive(dark: 0x2A2A2A, light: NSColor(white: 0.93, alpha: 1))

    /// The sessions sidebar and the settings menu column: the elevated surface's
    /// tint, translucent so the window's vibrancy shows through.
    static let sidebar = translucent(dark: 0x1E1E1E, light: NSColor(white: 0.98, alpha: 1), alpha: 0.6)

    /// The selected icon in the rail, and the selected row in the sidebar.
    static let railSelection = adaptive(dark: 0x444444, light: NSColor(white: 0.898, alpha: 1))

    /// The context strip the composer sits on (project, runtime, branch).
    static let composerContextFill = adaptive(dark: 0x1F1F1F, light: NSColor(white: 0.96, alpha: 1))

    /// The hairline around the content card and between its panes.
    static let cardStroke = adaptive(dark: 0x3c3c3c, light: NSColor(white: 0.90, alpha: 1))

    /// The pill behind an inline code span: a low-opacity tint so dense prose
    /// lists stay legible without competing with surrounding text.
    static let inlineCodeFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.07)
            : NSColor(white: 0, alpha: 0.05)
    })

    /// Low-saturation Zed-style diff fills and markers.
    static let diffAddedFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.18, green: 0.56, blue: 0.30, alpha: 0.12)
            : NSColor(srgbRed: 0.13, green: 0.55, blue: 0.26, alpha: 0.09)
    })

    static let diffRemovedFill = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.74, green: 0.24, blue: 0.26, alpha: 0.12)
            : NSColor(srgbRed: 0.76, green: 0.18, blue: 0.20, alpha: 0.09)
    })

    static let diffAddedAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.39, green: 0.69, blue: 0.48, alpha: 1)
            : NSColor(srgbRed: 0.15, green: 0.52, blue: 0.28, alpha: 1)
    })

    static let diffRemovedAccent = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0.80, green: 0.40, blue: 0.42, alpha: 1)
            : NSColor(srgbRed: 0.72, green: 0.20, blue: 0.22, alpha: 1)
    })

    /// A hovered or active row in the sidebar: a faint lift of the primary
    /// colour, a touch lighter in the light appearance so it reads as a tint of
    /// the column rather than a grey block.
    static let sidebarRowHighlight = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(white: 1, alpha: 0.08)
            : NSColor(white: 0, alpha: 0.055)
    })

    /// The icon on an error notice: red in the dark appearance, the label colour
    /// in the light one.
    static let errorCardIcon = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor.systemRed
            : NSColor.labelColor
    })

    /// `adaptive`, at `alpha` opacity in both appearances.
    static func translucent(dark: UInt32, light: NSColor, alpha: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(rgb: dark).withAlphaComponent(alpha)
                : light.withAlphaComponent(alpha)
        })
    }

    /// `dark` in the dark appearance, `light` in the light one. The provider is
    /// consulted every time AppKit needs the colour, so a system appearance
    /// change repaints without PiCode tracking it.
    static func adaptive(dark: UInt32, light: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                ? NSColor(rgb: dark)
                : light
        })
    }
}

/// The sidebar column's fill: a translucent tint over the window's vibrancy,
/// so the desktop behind the window shows through as it does in Finder.
struct SidebarColumnBackground: ViewModifier {
    func body(content: Content) -> some View {
        content
            .scrollContentBackground(.hidden)
            .background(AppTheme.sidebar)
    }
}

/// The window's own backdrop: the system's behind-window blur, the standard
/// macOS translucency. It dims with the window when the window is inactive.
/// The chrome and the sidebar are tinted over it; the conversation pane stays
/// opaque so the transcript keeps its contrast.
struct WindowVibrancy: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// Interactive titlebar surface for `.hiddenTitleBar` windows whose SwiftUI
/// chrome extends into the top band via `.ignoresSafeArea()`.
///
/// With a transparent full-size titlebar, AppKit routes clicks in the header
/// strip to the `NSHostingView` rather than `NSTitlebarView`, which suppresses
/// native double-click zoom/minimize. Placing this surface behind the leading
/// and trailing header buttons restores both smooth window dragging and the
/// user's configured macOS titlebar double-click action (`AppleActionOnDoubleClick`).
struct TitlebarDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> TitlebarDragNSView {
        TitlebarDragNSView()
    }

    func updateNSView(_ nsView: TitlebarDragNSView, context: Context) {}
}

final class TitlebarDragNSView: NSView {
    private var pendingMouseDown: NSEvent?
    private var isPendingDoubleClick = false

    override var mouseDownCanMoveWindow: Bool { true }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        pendingMouseDown = nil
        isPendingDoubleClick = false
    }

    override func mouseDown(with event: NSEvent) {
        pendingMouseDown = event
        isPendingDoubleClick = (event.clickCount == 2)
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = pendingMouseDown else { return }
        let dx = event.locationInWindow.x - down.locationInWindow.x
        let dy = event.locationInWindow.y - down.locationInWindow.y
        if hypot(dx, dy) >= 2 {
            pendingMouseDown = nil
            isPendingDoubleClick = false
            window?.performDrag(with: down)
        }
    }

    override func mouseUp(with event: NSEvent) {
        let shouldHandleDoubleClick = isPendingDoubleClick
        pendingMouseDown = nil
        isPendingDoubleClick = false
        guard shouldHandleDoubleClick else { return }

        let localPoint = convert(event.locationInWindow, from: nil)
        guard bounds.contains(localPoint),
              let window,
              !window.styleMask.contains(.fullScreen) else { return }

        performTitlebarDoubleClickAction(in: window)
    }

    private func performTitlebarDoubleClickAction(in window: NSWindow) {
        let defaults = UserDefaults.standard
        if let action = defaults.string(forKey: "AppleActionOnDoubleClick") {
            switch action {
            case "None":
                return
            case "Minimize":
                window.performMiniaturize(nil)
            default:
                window.performZoom(nil)
            }
        } else if defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") {
            window.performMiniaturize(nil)
        } else {
            window.performZoom(nil)
        }
    }
}

extension NSColor {
    /// An opaque sRGB colour from `0xRRGGBB`.
    convenience init(rgb: UInt32) {
        self.init(
            srgbRed: CGFloat((rgb >> 16) & 0xff) / 255,
            green: CGFloat((rgb >> 8) & 0xff) / 255,
            blue: CGFloat(rgb & 0xff) / 255,
            alpha: 1
        )
    }
}
