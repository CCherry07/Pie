//
//  BrowserWebViewHost.swift
//  PiCode
//
//  Zero-reload `NSViewRepresentable` container for a live `ManagedBrowserTab`.
//  Safely reparents `tab.webView` between the right-hand Inspector and the
//  standalone `BrowserWindowScene` without destroying or reloading the page.
//

import AppKit
import SwiftUI

struct BrowserWebViewHost: NSViewRepresentable {
    var tab: ManagedBrowserTab
    var colorScheme: ColorScheme
    var effectiveZoom: CGFloat
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    final class Coordinator {
        weak var attachedWebView: PiWebView?
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> BrowserContainerNSView {
        let _ = appearanceRevision
        let container = BrowserContainerNSView()
        attach(tab.webView, to: container, coordinator: context.coordinator)
        return container
    }

    func updateNSView(_ container: BrowserContainerNSView, context: Context) {
        let _ = appearanceRevision
        attach(tab.webView, to: container, coordinator: context.coordinator)
        tab.webView.applyTheme(colorScheme: colorScheme)
        if abs(tab.webView.pageZoom - effectiveZoom) > 0.005 {
            tab.webView.pageZoom = effectiveZoom
        }
    }

    static func dismantleNSView(_ container: BrowserContainerNSView, coordinator: Coordinator) {
        // Only detach if the webView still belongs to this container. If another
        // surface (e.g. BrowserWindowView) already reparented it, leave it untouched.
        if let webView = coordinator.attachedWebView, webView.superview === container {
            webView.removeFromSuperview()
        }
        coordinator.attachedWebView = nil
    }

    @MainActor
    private func attach(_ webView: PiWebView, to container: BrowserContainerNSView, coordinator: Coordinator) {
        if let previous = coordinator.attachedWebView, previous !== webView, previous.superview === container {
            previous.removeFromSuperview()
        }
        if webView.superview !== container {
            webView.removeFromSuperview()
            webView.translatesAutoresizingMaskIntoConstraints = false
            container.addSubview(webView)
            NSLayoutConstraint.activate([
                webView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
                webView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
                webView.topAnchor.constraint(equalTo: container.topAnchor),
                webView.bottomAnchor.constraint(equalTo: container.bottomAnchor)
            ])
        }
        coordinator.attachedWebView = webView
    }
}

final class BrowserContainerNSView: NSView {
    override var isFlipped: Bool { true }
}
