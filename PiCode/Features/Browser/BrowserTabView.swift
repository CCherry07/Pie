//
//  BrowserTabView.swift
//  PiCode
//
//  Full developer browser surface rendered inside either the right-hand
//  Inspector tab or the standalone `BrowserWindowScene`. Keeps the web canvas
//  and address chrome on opaque `AppTheme.background`, reserving Liquid Glass
//  strictly for floating controls (Find Bar, Element Picker confirmation bar).
//

import AppKit
import SwiftUI

struct BrowserTabView: View {
    @Bindable var tab: ManagedBrowserTab
    @Bindable var state: AppState
    var isPoppedOutWindow: Bool = false

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @FocusState private var isAddressFieldFocused: Bool
    @FocusState private var isFindFieldFocused: Bool

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            navigationBar
            progressStrip
            if tab.isAgentControlling || tab.isAgentControlPaused {
                agentControlBanner
            }
            canvasArea
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            if tab.isDiagnosticsDrawerVisible {
                diagnosticsDrawerSlot
            }
        }
        .background(AppTheme.background)
        .background(
            BrowserShortcutMonitor(
                isEnabled: true,
                handlers: BrowserShortcutHandlers(
                    onFocusAddressBar: {
                        isAddressFieldFocused = true
                    },
                    onReload: { fromOrigin in
                        tab.reload(fromOrigin: fromOrigin)
                    },
                    onToggleFind: {
                        tab.isFindBarVisible.toggle()
                        if tab.isFindBarVisible {
                            isFindFieldFocused = true
                        } else {
                            tab.clearFind()
                        }
                    },
                    onBack: { tab.goBack() },
                    onForward: { tab.goForward() },
                    onZoomIn: { tab.adjustZoom(by: 0.1) },
                    onZoomOut: { tab.adjustZoom(by: -0.1) },
                    onZoomReset: { tab.resetZoom() },
                    onToggleElementPicker: {
                        tab.setElementPickerActive(!tab.isElementPickerActive)
                    }
                )
            )
        )
        .onChange(of: tab.isFindBarVisible) { _, visible in
            if visible {
                isFindFieldFocused = true
            }
        }
        .onAppear {
            state.browserSessions.markActive(tabID: tab.id)
        }
        .onDisappear {
            tab.pauseMediaIfPlaying()
        }
    }

    // MARK: - Phase 3 Agent Control Status Bar

    private var agentControlBanner: some View {
        let isPaused = tab.isAgentControlPaused
        let accent: Color = isPaused ? .orange : .accentColor

        return HStack(spacing: 8) {
            Circle()
                .fill(accent)
                .frame(width: 7, height: 7)

            Text(
                isPaused
                    ? L10n.string("Agent control paused — you have control")
                    : L10n.string("Agent is controlling this tab")
            )
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)

            if !isPaused, let action = tab.agentControlAction, !action.isEmpty {
                Text(verbatim: "· \(action)")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }

            Spacer(minLength: 8)

            if isPaused {
                Button("Resume Agent") {
                    tab.resumeAgentControl()
                }
                .buttonStyle(.settingsPillProminent)
            } else {
                Button("Pause") {
                    tab.pauseAgentControl()
                }
                .buttonStyle(.settingsPill)

                Button("Take Over") {
                    tab.takeOverFromAgent()
                    isAddressFieldFocused = true
                }
                .buttonStyle(.settingsPillProminent)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(AppTheme.composerFill)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(accent.opacity(0.35))
                .frame(height: 1)
        }
    }

    // MARK: - Navigation & tool chrome

    private var navigationBar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 2) {
                toolbarIconButton(
                    icon: "arrow-left-01",
                    help: "Back (⌘[)",
                    disabled: !tab.canGoBack
                ) {
                    tab.goBack()
                }

                toolbarIconButton(
                    icon: "arrow-right-01",
                    help: "Forward (⌘])",
                    disabled: !tab.canGoForward
                ) {
                    tab.goForward()
                }

                toolbarIconButton(
                    icon: tab.isLoading ? "cancel-circle" : "refresh",
                    help: tab.isLoading ? "Stop loading" : "Reload (⌘R)"
                ) {
                    if tab.isLoading {
                        tab.stopLoading()
                    } else {
                        tab.reload()
                    }
                }
            }

            addressField

            HStack(spacing: 3) {
                viewportMenu

                toolbarIconButton(
                    icon: "magic-wand-01",
                    help: tab.isElementPickerActive ? "Stop Picking Element (⇧⌘C)" : "Pick Element for AI (⇧⌘C)",
                    isActive: tab.isElementPickerActive
                ) {
                    tab.setElementPickerActive(!tab.isElementPickerActive)
                }

                screenshotMenu

                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        tab.isDiagnosticsDrawerVisible.toggle()
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        HugeIcon(name: "terminal", size: 13)
                            .foregroundStyle(tab.isDiagnosticsDrawerVisible ? Color.accentColor : Color.secondary)
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                        if tab.errorCount > 0 {
                            Circle()
                                .fill(Color.red)
                                .frame(width: 6, height: 6)
                                .offset(x: -2, y: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
                .help(tab.errorCount > 0
                      ? LocalizedStringKey("Console & Network (\(tab.errorCount) errors)")
                      : LocalizedStringKey("Toggle Console & Network Drawer"))
                .accessibilityLabel("Toggle Console & Network Drawer")

                if isPoppedOutWindow {
                    toolbarIconButton(
                        icon: "layout-align-right",
                        help: "Dock back into Inspector"
                    ) {
                        state.dockBackBrowserTab()
                    }
                } else {
                    toolbarIconButton(
                        icon: "arrow-up-right-01",
                        help: "Pop out to standalone Browser window"
                    ) {
                        state.popOutBrowserTab(tab.id)
                    }
                }
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 36)
        .background(AppTheme.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.6))
                .frame(height: 0.5)
        }
    }

    private var addressField: some View {
        HStack(spacing: 5) {
            securityBadge
            TextField(L10n.string("Enter URL or :port (e.g. :5173)"), text: $tab.addressText)
                .textFieldStyle(.plain)
                .font(.system(size: 12, design: .monospaced))
                .focused($isAddressFieldFocused)
                .onSubmit {
                    submitAddress()
                }
                .accessibilityLabel("Address bar")

            if tab.profileMode == .ephemeral {
                Text("Ephemeral")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1.5)
                    .background(AppTheme.sidebarRowHighlight, in: Capsule())
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 24)
        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .stroke(isAddressFieldFocused ? Color.accentColor.opacity(0.6) : AppTheme.cardStroke.opacity(0.8), lineWidth: isAddressFieldFocused ? 1 : 0.6)
        )
    }

    @ViewBuilder
    private var securityBadge: some View {
        if let url = tab.currentURL, url.absoluteString != "about:blank" {
            if tab.isLocalDevPage {
                Text("Local")
                    .font(.system(size: 9.5, weight: .semibold))
                    .foregroundStyle(Color.accentColor)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 1)
                    .background(Color.accentColor.opacity(0.12), in: Capsule())
            } else {
                HugeIcon(name: tab.hasOnlySecureContent ? "lock" : "lock-open", size: 11)
                    .foregroundStyle(tab.hasOnlySecureContent ? Color.secondary : Color.orange)
            }
        } else {
            HugeIcon(name: "globe", size: 11)
                .foregroundStyle(.tertiary)
        }
    }

    private var viewportMenu: some View {
        Menu {
            Section("Viewport") {
                ForEach(BrowserViewportPreset.allCases) { preset in
                    Button {
                        tab.setViewportPreset(preset)
                    } label: {
                        HStack {
                            Text(preset.label)
                            if tab.viewportPreset == preset {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                }
            }

            Divider()

            Section("Zoom (\(Int((tab.pageZoom * 100).rounded()))%)") {
                Button("Zoom In (⌘+)") { tab.adjustZoom(by: 0.1) }
                Button("Zoom Out (⌘-)") { tab.adjustZoom(by: -0.1) }
                Button("Actual Size (⌘0)") { tab.resetZoom() }
            }

            Divider()

            Button("Find in Page (⌘F)") {
                tab.isFindBarVisible = true
                isFindFieldFocused = true
            }
            Button("Reload Ignoring Cache (⇧⌘R)") {
                tab.reload(fromOrigin: true)
            }
            Button("New Ephemeral Browser Tab") {
                state.openBrowserTab(url: tab.currentURL, profileMode: .ephemeral)
            }
            Button("Clear Site Data & Reload") {
                Task { await tab.clearSiteData() }
            }

            if let url = tab.currentURL, url.absoluteString != "about:blank" {
                Divider()
                Button("Copy Page URL") {
                    state.copyToPasteboard(url.absoluteString)
                }
                Button("Open in Default Browser") {
                    WorkspaceLauncher.openWebURL(url.absoluteString)
                }
            }
        } label: {
            HStack(spacing: 3) {
                Text(verbatim: tab.viewportPreset.shortLabel)
                    .font(.system(size: 10.5, weight: .medium))
                HugeIcon(name: "settings-02", size: 11)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(AppTheme.sidebarRowHighlight.opacity(0.6), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Viewport, zoom, and browser options")
    }

    private var screenshotMenu: some View {
        Menu {
            Button {
                Task { await state.sendBrowserScreenshot(tabID: tab.id, clipRect: nil, promptBlock: nil, to: .main) }
            } label: {
                Label("Send Screenshot to Main", huge: "message-01")
            }
            .disabled(tab.currentURL == nil)

            Button {
                Task { await state.sendBrowserScreenshot(tabID: tab.id, clipRect: nil, promptBlock: nil, to: .sidecar) }
            } label: {
                Label("Send Screenshot to Sidecar", huge: "message-multiple-01")
            }
            .disabled(tab.currentURL == nil)

            Divider()

            Button {
                Task { await state.copyBrowserScreenshotToPasteboard(tabID: tab.id) }
            } label: {
                Label("Copy Screenshot PNG", huge: "copy-01")
            }
            .disabled(tab.currentURL == nil)
        } label: {
            HugeIcon(name: "image-01", size: 13)
                .foregroundStyle(tab.currentURL == nil ? Color.secondary.opacity(0.45) : Color.secondary)
                .frame(width: 24, height: 24)
                .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Capture screenshot for AI")
        .accessibilityLabel("Capture screenshot for AI")
    }

    @ViewBuilder
    private var progressStrip: some View {
        if tab.isLoading && tab.estimatedProgress > 0 && tab.estimatedProgress < 1 {
            GeometryReader { geo in
                Rectangle()
                    .fill(Color.accentColor)
                    .frame(width: max(8, geo.size.width * tab.estimatedProgress), height: 2)
                    .animation(.easeOut(duration: 0.15), value: tab.estimatedProgress)
            }
            .frame(height: 2)
        }
    }

    // MARK: - Canvas & overlays

    private var canvasArea: some View {
        ZStack(alignment: .topTrailing) {
            if tab.currentURL == nil {
                BrowserEmptyStartView(tab: tab, state: state)
            } else if let errorText = tab.lastLoadError {
                loadErrorView(errorText)
            } else {
                GeometryReader { proxy in
                    let effectiveZoom = computedZoom(for: proxy.size.width)
                    if let logicalWidth = tab.viewportPreset.logicalWidth {
                        let renderedWidth = min(proxy.size.width, logicalWidth * effectiveZoom)
                        HStack(spacing: 0) {
                            Spacer(minLength: 0)
                            BrowserWebViewHost(
                                tab: tab,
                                colorScheme: colorScheme,
                                effectiveZoom: effectiveZoom
                            )
                            .frame(
                                width: renderedWidth,
                                height: tab.viewportPreset.logicalHeight.map { min(proxy.size.height, $0 * effectiveZoom) }
                            )
                            .frame(maxHeight: .infinity)
                            .overlay(
                                Rectangle()
                                    .stroke(AppTheme.cardStroke.opacity(0.6), lineWidth: 0.5)
                            )
                            Spacer(minLength: 0)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(AppTheme.elevated.opacity(0.45))
                    } else {
                        BrowserWebViewHost(
                            tab: tab,
                            colorScheme: colorScheme,
                            effectiveZoom: tab.pageZoom
                        )
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }

            if tab.isFindBarVisible {
                findBarOverlay
                    .padding(12)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }

            if let picked = tab.lastPickedElement {
                VStack {
                    Spacer(minLength: 0)
                    elementPickerBarSlot(picked)
                        .padding(12)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    private var findBarOverlay: some View {
        HStack(spacing: 6) {
            HugeIcon(name: "search-01", size: 12)
                .foregroundStyle(.secondary)
            TextField(L10n.string("Find in page"), text: $tab.findQuery)
                .textFieldStyle(.plain)
                .font(.caption)
                .frame(width: 170)
                .focused($isFindFieldFocused)
                .onChange(of: tab.findQuery) { _, newValue in
                    tab.find(newValue, backwards: false)
                }
                .onSubmit {
                    tab.find(tab.findQuery, backwards: false)
                }

            if let matched = tab.findMatchFound, !tab.findQuery.isEmpty {
                Text(matched ? L10n.string("Found") : L10n.string("No match"))
                    .font(.caption2)
                    .foregroundStyle(matched ? Color.secondary : Color.orange)
            }

            Button {
                tab.find(tab.findQuery, backwards: true)
            } label: {
                HugeIcon(name: "arrow-up-01", size: 11)
            }
            .buttonStyle(.borderless)
            .help("Previous match")

            Button {
                tab.find(tab.findQuery, backwards: false)
            } label: {
                HugeIcon(name: "arrow-down-01", size: 11)
            }
            .buttonStyle(.borderless)
            .help("Next match")

            Button {
                tab.clearFind()
            } label: {
                HugeIcon(name: "cancel-circle", size: 12)
            }
            .buttonStyle(.borderless)
            .help("Close find bar (Esc)")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 12, style: .continuous),
            interactive: true,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }

    private func loadErrorView(_ errorText: String) -> some View {
        VStack(spacing: 12) {
            HugeIcon(name: "alert-01", size: 28)
                .foregroundStyle(.orange)
            Text("Could not load page")
                .font(.headline)
            Text(verbatim: errorText)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 360)
                .textSelection(.enabled)

            HStack(spacing: 8) {
                Button("Retry") {
                    tab.reload(fromOrigin: true)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                if let url = tab.currentURL {
                    Button("Open in Default Browser") {
                        WorkspaceLauncher.openWebURL(url.absoluteString)
                    }
                    .controlSize(.small)
                }

                Button("Ask Sidecar") {
                    let msg = "Failed to load `\(tab.currentURL?.absoluteString ?? tab.addressText)`:\n```text\n\(errorText)\n```"
                    Task { await state.sendBrowserDiagnostics(tabID: tab.id, markdown: msg, to: .sidecar) }
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }

    @ViewBuilder
    private var diagnosticsDrawerSlot: some View {
        BrowserDiagnosticsDrawer(tab: tab, state: state)
    }

    @ViewBuilder
    private func elementPickerBarSlot(_ element: BrowserPickedElement) -> some View {
        BrowserElementPickerBar(element: element, tab: tab, state: state)
    }

    private func computedZoom(for availableWidth: CGFloat) -> CGFloat {
        let presetZoom = tab.viewportPreset.recommendedZoom(forAvailableWidth: availableWidth)
        return min(max(presetZoom * tab.pageZoom, 0.35), 2.0)
    }

    private func submitAddress() {
        if tab.loadUserInput(tab.addressText) {
            isAddressFieldFocused = false
        } else {
            state.showToast(L10n.string("Enter a valid http(s) URL or local port (for example :5173)"))
        }
    }

    private func toolbarIconButton(
        icon: String,
        help: LocalizedStringKey,
        disabled: Bool = false,
        isActive: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HugeIcon(name: icon, size: 13)
                .foregroundStyle(isActive ? Color.accentColor : (disabled ? Color.secondary.opacity(0.35) : Color.secondary))
                .frame(width: 24, height: 24)
                .background {
                    if isActive {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(Color.accentColor.opacity(0.14))
                    }
                }
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .help(help)
    }
}

// MARK: - Empty start surface

struct BrowserEmptyStartView: View {
    @Bindable var tab: ManagedBrowserTab
    @Bindable var state: AppState

    private var detectedURLs: [URL] {
        state.browserSessions.detectedDevURLs(forSessionKey: tab.sessionKey)
    }

    private var recentURLs: [URL] {
        state.browserSessions.recentURLs(forProjectPath: tab.projectPath)
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        HugeIcon(name: "globe", size: 18)
                            .foregroundStyle(.secondary)
                        Text("Browser Preview")
                            .font(.headline)
                    }
                    Text("Preview local dev servers or docs beside your conversation. Type a URL or shorthand port like :5173 in the address bar.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }

                if !detectedURLs.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Detected Dev Servers")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        FlowChips(urls: detectedURLs, icon: "terminal") { url in
                            tab.load(url)
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Quick Ports")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    HStack(spacing: 6) {
                        ForEach([3000, 5173, 4321, 8080], id: \.self) { port in
                            Button {
                                _ = tab.loadUserInput(":\(port)")
                            } label: {
                                Text(verbatim: "localhost:\(port)")
                                    .font(.system(size: 11.5, design: .monospaced))
                                    .foregroundStyle(.primary)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 5)
                                    .background(AppTheme.elevated, in: Capsule())
                                    .overlay(
                                        Capsule()
                                            .stroke(AppTheme.cardStroke, lineWidth: 0.5)
                                    )
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }

                if !recentURLs.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Recent in This Project")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        VStack(spacing: 2) {
                            ForEach(recentURLs, id: \.absoluteString) { url in
                                Button {
                                    tab.load(url)
                                } label: {
                                    HStack(spacing: 8) {
                                        HugeIcon(name: "globe", size: 12)
                                            .foregroundStyle(.secondary)
                                        Text(verbatim: url.absoluteString)
                                            .font(.system(size: 12, design: .monospaced))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .truncationMode(.middle)
                                        Spacer(minLength: 0)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 6)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .background(AppTheme.elevated, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .stroke(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.5)
                        )
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 520, alignment: .leading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }
}

private struct FlowChips: View {
    var urls: [URL]
    var icon: String
    var onSelect: (URL) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(urls, id: \.absoluteString) { url in
                    Button {
                        onSelect(url)
                    } label: {
                        HStack(spacing: 5) {
                            HugeIcon(name: icon, size: 11)
                            Text(verbatim: LocalDevURLDetector.compactLabel(for: url))
                                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                        }
                        .foregroundStyle(Color.accentColor)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.12), in: Capsule())
                        .overlay(
                            Capsule()
                                .stroke(Color.accentColor.opacity(0.3), lineWidth: 0.5)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}
