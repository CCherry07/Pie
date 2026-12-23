//
//  VisualPreviewInspectorView.swift
//  PiCode
//
//  Wide right-inspector tab for Stage 8B Visual Replies.
//  Renders the same strictly sandboxed `sandbox="allow-scripts"` Blob iframe
//  (no `allow-same-origin`, inner CSP `connect-src 'none'`) in full viewport
//  width, with Preview / Code toggle, Reload, Copy, and Save as `.html`/`.svg`.
//

import AppKit
import SwiftUI
import WebKit

struct VisualPreviewInspectorView: View {
    let artifact: VisualReplyArtifact
    let state: AppState

    @State private var displayMode: VisualReplyDisplayMode = .preview
    @State private var reloadToken: Int = 0
    @State private var didCopy = false
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.piAppearanceRevision) private var appearanceRevision

    var body: some View {
        let _ = locale
        let _ = appearanceRevision
        VStack(spacing: 0) {
            headerBar
            Divider()
            contentBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }

    private var headerBar: some View {
        HStack(spacing: 8) {
            HStack(spacing: 5) {
                HugeIcon(name: "magic-wand-01", size: 12.5)
                    .foregroundStyle(AppTheme.accent)
                Text(verbatim: artifact.title)
                    .font(.system(size: 12.5, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Text(verbatim: artifact.badgeLabel)
                .font(.system(size: 10.5, weight: .semibold, design: .monospaced))
                .foregroundStyle(.secondary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(
                    Capsule()
                        .fill(AppTheme.sidebarRowHighlight)
                )

            Text("Sandboxed")
                .font(.system(size: 10.5))
                .foregroundStyle(.tertiary)
                .padding(.horizontal, 6)
                .padding(.vertical, 1.5)
                .background(
                    Capsule()
                        .strokeBorder(AppTheme.cardStroke, lineWidth: 1)
                )

            Spacer(minLength: 8)

            HStack(spacing: 2) {
                modeSegmentButton(mode: .preview, title: L10n.string("Preview"), icon: "view")
                modeSegmentButton(mode: .code, title: L10n.string("Code"), icon: "code")
            }
            .padding(2)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(AppTheme.sidebarRowHighlight)
            )

            Button {
                displayMode = .preview
                reloadToken &+= 1
            } label: {
                HugeIcon(name: "refresh", size: 12.5)
                    .frame(width: 24, height: 22)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help(L10n.string("Reload preview"))
            .accessibilityLabel(L10n.string("Reload preview"))

            Button {
                WorkspaceLauncher.copyToPasteboard(artifact.code)
                didCopy = true
                Task {
                    try? await Task.sleep(for: .seconds(1.4))
                    didCopy = false
                }
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: didCopy ? "checkmark-circle-01" : "copy-01", size: 12)
                    Text(didCopy ? L10n.string("Copied") : L10n.string("Copy"))
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(didCopy ? AppTheme.diffAddedAccent : .secondary)
                .padding(.horizontal, 7)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(AppTheme.sidebarRowHighlight.opacity(0.6))
                )
            }
            .buttonStyle(.plain)

            Button {
                state.saveVisualArtifact(artifact)
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: "arrow-down-02", size: 12)
                    Text("Save…")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 8)
                .frame(height: 22)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(AppTheme.sidebarRowHighlight)
                )
            }
            .buttonStyle(.plain)
            .help(L10n.string("Save as file…"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .background(AppTheme.elevated)
    }

    private func modeSegmentButton(mode: VisualReplyDisplayMode, title: String, icon: String) -> some View {
        let isActive = displayMode == mode
        return Button {
            displayMode = mode
        } label: {
            HStack(spacing: 4) {
                HugeIcon(name: icon, size: 11.5)
                Text(verbatim: title)
                    .font(.system(size: 11, weight: isActive ? .semibold : .medium))
            }
            .foregroundStyle(isActive ? .primary : .secondary)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(isActive ? AppTheme.background : .clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var contentBody: some View {
        switch displayMode {
        case .preview:
            VisualPreviewWebView(
                artifact: artifact,
                palette: VisualReplyPalette.from(state.preferences.resolvedTheme(isDark: colorScheme == .dark)),
                reloadToken: reloadToken
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .code:
            ScrollView([.vertical, .horizontal]) {
                Text(verbatim: artifact.code)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(14)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppTheme.background)
        }
    }
}

// MARK: - Sandboxed Full-Viewport WKWebView

private struct VisualPreviewWebView: NSViewRepresentable {
    let artifact: VisualReplyArtifact
    let palette: VisualReplyPalette
    let reloadToken: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.setValue(false, forKey: "drawsBackground")
        context.coordinator.load(
            in: webView,
            artifact: artifact,
            palette: palette,
            reloadToken: reloadToken
        )
        return webView
    }

    func updateNSView(_ webView: WKWebView, context: Context) {
        context.coordinator.update(
            webView: webView,
            artifact: artifact,
            palette: palette,
            reloadToken: reloadToken
        )
    }

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate {
        private var loadedArtifactID: String?
        private var loadedCodeHash: String?
        private var lastPalette: VisualReplyPalette?
        private var lastReloadToken: Int = 0

        func load(
            in webView: WKWebView,
            artifact: VisualReplyArtifact,
            palette: VisualReplyPalette,
            reloadToken: Int
        ) {
            webView.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
            let html = VisualReplyClassifier.buildInspectorHostHTML(
                code: artifact.code,
                language: artifact.language,
                slotID: "inspector::\(artifact.id)",
                palette: palette
            )
            loadedArtifactID = artifact.id
            loadedCodeHash = VisualReplyClassifier.stableHash(artifact.code)
            lastPalette = palette
            lastReloadToken = reloadToken
            webView.loadHTMLString(html, baseURL: nil)
        }

        func update(
            webView: WKWebView,
            artifact: VisualReplyArtifact,
            palette: VisualReplyPalette,
            reloadToken: Int
        ) {
            let hash = VisualReplyClassifier.stableHash(artifact.code)
            if loadedArtifactID != artifact.id || loadedCodeHash != hash {
                load(in: webView, artifact: artifact, palette: palette, reloadToken: reloadToken)
                return
            }
            if reloadToken != lastReloadToken {
                lastReloadToken = reloadToken
                webView.evaluateJavaScript("window.__pieReloadInspectorVisual && window.__pieReloadInspectorVisual();", completionHandler: nil)
            }
            if lastPalette != palette {
                lastPalette = palette
                webView.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
                let payload: [String: Any] = [
                    "isDark": palette.isDark,
                    "vars": [
                        "--pie-bg": palette.background,
                        "--pie-surface": palette.surface,
                        "--pie-fg": palette.foreground,
                        "--pie-fg-2": palette.secondaryForeground,
                        "--pie-border": palette.border,
                        "--pie-accent": palette.accent
                    ]
                ]
                if let data = try? JSONSerialization.data(withJSONObject: payload),
                   let json = String(data: data, encoding: .utf8) {
                    webView.evaluateJavaScript("window.__pieSetInspectorVisualTheme && window.__pieSetInspectorVisualTheme(\(json));", completionHandler: nil)
                }
            }
        }

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.allow)
                return
            }
            let scheme = (url.scheme ?? "").lowercased()
            if scheme == "about" || scheme == "blob" {
                decisionHandler(.allow)
                return
            }
            decisionHandler(.cancel)
        }
    }
}
