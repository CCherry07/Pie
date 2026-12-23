//
//  PiWebView.swift
//  PiCode
//
//  AppKit `WKWebView` subclass for Pie's embedded developer browser panel:
//    - Keeps `isInspectable = true` so Safari Web Inspector works on demand.
//    - Matches `AppTheme.background` via `underPageBackgroundColor`.
//    - Augments (never replaces) WebKit's native context menu with Pie AI actions.
//    - Provides `WeakScriptMessageHandler` to eliminate `WKUserContentController`
//      retain cycles and ensure WebContent processes tear down cleanly on tab close.
//

import AppKit
import SwiftUI
import WebKit

/// Weak forwarding wrapper required because `WKUserContentController.add(_:name:)`
/// strongly retains its handler.
final class WeakScriptMessageHandler: NSObject, WKScriptMessageHandler {
    private weak var target: (any WKScriptMessageHandler)?

    init(_ target: any WKScriptMessageHandler) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(userContentController, didReceive: message)
    }
}

enum PiWebViewContextMenuAction: Int {
    case annotateSelection = 1
    case askSidecar = 2
    case quoteInMain = 3
    case toggleElementPicker = 4
    case sendScreenshotToMain = 5
    case sendScreenshotToSidecar = 6
    case copyPageURL = 7
    case openInExternalBrowser = 8
}

final class PiWebView: WKWebView {
    var cachedHasSelection = false
    var isElementPickerActive = false
    var onContextMenuAction: ((PiWebViewContextMenuAction) -> Void)?

    private var appliedColorScheme: ColorScheme?
    private var appliedThemeSignature: String?

    override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
        #if DEBUG
        isInspectable = true
        #else
        isInspectable = false
        #endif
        allowsBackForwardNavigationGestures = true
        allowsMagnification = true
        let initialScheme: ColorScheme = (NSApp?.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
            ? .dark
            : .light
        applyTheme(colorScheme: initialScheme, force: true)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    func applyTheme(colorScheme: ColorScheme, force: Bool = false) {
        let resolved = AppTheme.resolved(for: colorScheme)
        guard force || appliedColorScheme != colorScheme || appliedThemeSignature != resolved.signature else { return }
        appliedColorScheme = colorScheme
        appliedThemeSignature = resolved.signature
        let targetAppearance = NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
        if appearance?.name != targetAppearance?.name {
            appearance = targetAppearance
        }
        underPageBackgroundColor = resolved.background.nsColor()
    }

    /// Preserves all native WebKit context-menu items (including Inspect Element,
    /// Copy, Reload, Copy Link) and prepends Pie's AI workflow actions.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)

        var insertIndex = 0
        func insertItem(title: String, action: PiWebViewContextMenuAction, iconName: String) {
            let item = NSMenuItem(title: title, action: #selector(handlePieMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.tag = action.rawValue
            let img = NSImage.huge(iconName)
            img.size = NSSize(width: 14, height: 14)
            item.image = img
            menu.insertItem(item, at: insertIndex)
            insertIndex += 1
        }

        if cachedHasSelection {
            insertItem(title: L10n.string("Annotate Selection…"), action: .annotateSelection, iconName: "edit-02")
            insertItem(title: L10n.string("Ask Sidecar"), action: .askSidecar, iconName: "message-multiple-01")
            insertItem(title: L10n.string("Quote in Main Chat"), action: .quoteInMain, iconName: "message-01")
            menu.insertItem(.separator(), at: insertIndex)
            insertIndex += 1
        }

        insertItem(
            title: isElementPickerActive ? L10n.string("Stop Picking Element") : L10n.string("Pick Element for AI"),
            action: .toggleElementPicker,
            iconName: "magic-wand-01"
        )
        insertItem(title: L10n.string("Send Screenshot to Main"), action: .sendScreenshotToMain, iconName: "image-01")
        insertItem(title: L10n.string("Send Screenshot to Sidecar"), action: .sendScreenshotToSidecar, iconName: "message-multiple-01")
        insertItem(title: L10n.string("Copy Page URL"), action: .copyPageURL, iconName: "copy-01")
        insertItem(title: L10n.string("Open in Default Browser"), action: .openInExternalBrowser, iconName: "arrow-up-right-01")
        menu.insertItem(.separator(), at: insertIndex)
    }

    @objc
    private func handlePieMenuItem(_ sender: NSMenuItem) {
        guard let action = PiWebViewContextMenuAction(rawValue: sender.tag) else { return }
        onContextMenuAction?(action)
    }
}
