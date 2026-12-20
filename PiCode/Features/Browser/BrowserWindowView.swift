//
//  BrowserWindowView.swift
//  PiCode
//
//  Standalone popped-out companion Browser window (`BrowserWindowScene`),
//  hosting the exact same live `ManagedBrowserTab` & `PiWebView` instance as
//  the right-hand Inspector with zero reload, optional Always-on-Top window
//  level, tab switching, and one-click Dock Back.
//

import AppKit
import SwiftUI

struct BrowserWindowView: View {
    @Bindable var state: AppState
    @Environment(\.openWindow) private var openWindow
    @Environment(\.locale) private var locale

    private var activeTab: ManagedBrowserTab? {
        if let poppedID = state.poppedOutBrowserTabID,
           let tab = state.browserSessions.tab(id: poppedID) {
            return tab
        }
        if let key = state.activeInspectorWorkspaceKey,
           let fallback = state.browserSessions.tabs(forSessionKey: key).last {
            return fallback
        }
        return nil
    }

    private var siblingTabs: [ManagedBrowserTab] {
        if let activeTab {
            return state.browserSessions.tabs(forSessionKey: activeTab.sessionKey)
        }
        if let key = state.activeInspectorWorkspaceKey {
            return state.browserSessions.tabs(forSessionKey: key)
        }
        return []
    }

    var body: some View {
        let _ = locale
        VStack(spacing: 0) {
            windowTabBar
            if let tab = activeTab {
                let browserTabID = InspectorTab.browser(id: tab.id).id
                BrowserTabView(tab: tab, state: state, isPoppedOutWindow: true)
                    .id(tab.id)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        if state.showsInspectorTabSidecarOverlay(for: browserTabID) {
                            SidecarFloatingPanelView(
                                state: state,
                                host: .inspectorTab(tabID: browserTabID)
                            )
                            .id(browserTabID)
                        }
                    }
                    .animation(
                        .spring(response: 0.28, dampingFraction: 0.88),
                        value: state.inspectorTabSidecarOverlayPresentation(for: browserTabID)
                    )
            } else {
                EmptyStateView(
                    systemImage: "globe",
                    title: "No Browser Tab Open",
                    message: "Open a local dev server or create a new tab to preview beside your workspace."
                )
            }
        }
        .background(AppTheme.background)
        .navigationTitle(activeTab?.displayTabTitle ?? L10n.string("Browser"))
        .background(
            BrowserWindowConfigurator(
                isAlwaysOnTop: state.isBrowserAlwaysOnTop,
                onWillClose: { state.handleBrowserWindowDidClose() }
            )
        )
        .onAppear {
            state.sceneRouter.registerOpenWindow(openWindow)
            if state.poppedOutBrowserTabID == nil, let tab = activeTab {
                state.poppedOutBrowserTabID = tab.id
            }
        }
    }

    private var windowTabBar: some View {
        HStack(spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 3) {
                    ForEach(siblingTabs) { sibling in
                        let isSelected = sibling.id == activeTab?.id
                        HStack(spacing: 5) {
                            Button {
                                state.poppedOutBrowserTabID = sibling.id
                            } label: {
                                HStack(spacing: 5) {
                                    HugeIcon(name: "globe", size: 11)
                                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                                    Text(verbatim: sibling.displayTabTitle)
                                        .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                                        .lineLimit(1)
                                        .frame(maxWidth: 160, alignment: .leading)
                                    if sibling.errorCount > 0 {
                                        Circle()
                                            .fill(Color.red)
                                            .frame(width: 5, height: 5)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)

                            Button {
                                state.closeInspectorTab(.browser(id: sibling.id))
                            } label: {
                                HugeIcon(name: "cancel-circle", size: 11)
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.plain)
                            .help("Close tab")
                        }
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                        .padding(.leading, 9)
                        .padding(.trailing, 6)
                        .padding(.vertical, 4)
                        .background {
                            if isSelected {
                                Capsule()
                                    .fill(AppTheme.settingsCard)
                                    .overlay(
                                        Capsule()
                                            .stroke(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.5)
                                    )
                            } else {
                                Capsule()
                                    .fill(AppTheme.sidebarRowHighlight.opacity(0.45))
                            }
                        }
                    }
                }
            }

            Button {
                let created = state.openBrowserTab(url: nil, activateInInspector: false)
                if let created {
                    state.poppedOutBrowserTabID = created.id
                }
            } label: {
                HugeIcon(name: "add-01", size: 12)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help("New Browser Tab")

            Spacer(minLength: 4)

            Button {
                state.setBrowserAlwaysOnTop(!state.isBrowserAlwaysOnTop)
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: state.isBrowserAlwaysOnTop ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                    Text(state.isBrowserAlwaysOnTop ? "Pinned" : "Pin")
                        .font(.caption)
                }
                .foregroundStyle(state.isBrowserAlwaysOnTop ? Color.accentColor : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    (state.isBrowserAlwaysOnTop ? Color.accentColor.opacity(0.14) : AppTheme.sidebarRowHighlight.opacity(0.55)),
                    in: Capsule()
                )
            }
            .buttonStyle(.plain)
            .help("Keep Browser window floating above other windows")

            Button {
                state.dockBackBrowserTab()
            } label: {
                HStack(spacing: 4) {
                    HugeIcon(name: "layout-align-right", size: 11)
                    Text("Dock Back")
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.primary)
                .padding(.horizontal, 9)
                .padding(.vertical, 4)
                .background(AppTheme.sidebarRowHighlight.opacity(0.75), in: Capsule())
            }
            .buttonStyle(.plain)
            .help("Return this browser tab to the main window Inspector")
        }
        .padding(.horizontal, 10)
        .frame(height: 34)
        .background(AppTheme.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.55))
                .frame(height: 0.5)
        }
    }
}

private struct BrowserWindowConfigurator: NSViewRepresentable {
    var isAlwaysOnTop: Bool
    var onWillClose: () -> Void

    func makeNSView(context: Context) -> BrowserWindowObserverNSView {
        let view = BrowserWindowObserverNSView()
        view.isAlwaysOnTop = isAlwaysOnTop
        view.onWillClose = onWillClose
        return view
    }

    func updateNSView(_ nsView: BrowserWindowObserverNSView, context: Context) {
        nsView.isAlwaysOnTop = isAlwaysOnTop
        nsView.onWillClose = onWillClose
        nsView.applyWindowLevel()
    }
}

private final class BrowserWindowObserverNSView: NSView {
    var isAlwaysOnTop = false
    var onWillClose: (() -> Void)?
    private var closeObserver: NSObjectProtocol?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        removeObserver()
        guard let window else { return }
        applyWindowLevel()
        closeObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification,
            object: window,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.onWillClose?()
            }
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeObserver()
        }
        super.viewWillMove(toWindow: newWindow)
    }

    func applyWindowLevel() {
        guard let window else { return }
        let desiredLevel: NSWindow.Level = isAlwaysOnTop ? .floating : .normal
        if window.level != desiredLevel {
            window.level = desiredLevel
        }
    }

    private func removeObserver() {
        if let closeObserver {
            NotificationCenter.default.removeObserver(closeObserver)
            self.closeObserver = nil
        }
    }
}
