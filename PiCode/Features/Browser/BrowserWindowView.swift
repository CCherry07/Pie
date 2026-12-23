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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRevealed = false
    @State private var isAddTabHovered = false

    private var tabChipTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .scale(scale: 0.88).combined(with: .opacity)
    }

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
        let _ = state.preferences.appearanceRevision
        VStack(spacing: 0) {
            windowTabBar
            Color.clear
                .overlay {
                    ZStack {
                        if let tab = activeTab {
                            BrowserTabView(tab: tab, state: state, isPoppedOutWindow: true)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .transition(.opacity)
                                .id(tab.id)
                        } else {
                            EmptyStateView(
                                systemImage: "globe",
                                title: "No Browser Tab Open",
                                message: "Open a local dev server or create a new tab to preview beside your workspace."
                            )
                            .transition(.opacity)
                        }
                    }
                }
                .clipped()
                .overlay {
                    if let tab = activeTab {
                        let browserTabID = InspectorTab.browser(id: tab.id).id
                        SidecarFloatingPanelView(
                            state: state,
                            host: .inspectorTab(tabID: browserTabID)
                        )
                        .id(browserTabID)
                    }
                }
        }
        .scaleEffect(isRevealed || reduceMotion ? 1.0 : 0.985, anchor: .center)
        .opacity(isRevealed ? 1 : 0)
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
            withAnimation(InspectorCoordinator.standaloneWindowRevealAnimation(reduceMotion: reduceMotion)) {
                isRevealed = true
            }
        }
        .onDisappear {
            isRevealed = false
        }
    }

    private var windowTabBar: some View {
        HStack(spacing: 6) {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 3) {
                        ForEach(siblingTabs) { sibling in
                            BrowserWindowTabChip(
                                title: sibling.displayTabTitle,
                                isSelected: sibling.id == activeTab?.id,
                                errorCount: sibling.errorCount,
                                onSelect: {
                                    withAnimation(InspectorCoordinator.tabTransitionAnimation(reduceMotion: reduceMotion)) {
                                        state.poppedOutBrowserTabID = sibling.id
                                    }
                                },
                                onClose: {
                                    state.closeInspectorTab(.browser(id: sibling.id))
                                }
                            )
                            .id(sibling.id)
                            .transition(tabChipTransition)
                        }
                    }
                    .frame(minHeight: 34, alignment: .center)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .onChange(of: activeTab?.id) { _, activeID in
                    guard let activeID else { return }
                    withAnimation(InspectorCoordinator.tabChromeAnimation(reduceMotion: reduceMotion)) {
                        proxy.scrollTo(activeID, anchor: .center)
                    }
                }
            }

            Button {
                let created = state.openBrowserTab(url: nil, activateInInspector: false)
                if let created {
                    withAnimation(InspectorCoordinator.tabTransitionAnimation(reduceMotion: reduceMotion)) {
                        state.poppedOutBrowserTabID = created.id
                    }
                }
            } label: {
                HugeIcon(name: "add-01", size: 12)
                    .foregroundStyle(isAddTabHovered ? Color.primary : Color.secondary)
                    .frame(width: 24, height: 24)
                    .background(
                        Circle()
                            .fill(isAddTabHovered ? AppTheme.sidebarRowHighlight.opacity(0.8) : Color.clear)
                    )
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .onHover { isAddTabHovered = $0 }
            .animation(InspectorCoordinator.tabChromeAnimation(reduceMotion: reduceMotion), value: isAddTabHovered)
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
                .foregroundStyle(state.isBrowserAlwaysOnTop ? AppTheme.accent : Color.secondary)
                .padding(.horizontal, 8)
                .padding(.vertical, 4)
                .background(
                    (state.isBrowserAlwaysOnTop ? AppTheme.accent.opacity(0.14) : AppTheme.sidebarRowHighlight.opacity(0.55)),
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

private struct BrowserWindowTabChip: View {
    var title: String
    var isSelected: Bool
    var errorCount: Int
    var onSelect: () -> Void
    var onClose: () -> Void

    @State private var isHovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 5) {
                    HugeIcon(name: "globe", size: 11)
                        .foregroundStyle(isSelected ? Color.primary : Color.secondary)
                    Text(verbatim: title)
                        .font(.system(size: 11.5, weight: isSelected ? .medium : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: 160, alignment: .leading)
                    if errorCount > 0 {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 5, height: 5)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ZStack {
                if isHovering || isSelected {
                    Button(action: onClose) {
                        HugeIcon(name: "cancel-circle", size: 11)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close tab")
                    .accessibilityLabel("Close tab")
                    .transition(.opacity)
                }
            }
            .frame(width: 12, height: 12)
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
                    .shadow(color: Color.black.opacity(0.06), radius: 1.5, y: 0.5)
                    .transition(.opacity)
            } else if isHovering {
                Capsule()
                    .fill(AppTheme.sidebarRowHighlight.opacity(0.55))
                    .transition(.opacity)
            }
        }
        .contentShape(Capsule())
        .onHover { isHovering = $0 }
        .animation(InspectorCoordinator.tabChromeAnimation(reduceMotion: reduceMotion), value: isHovering)
        .animation(InspectorCoordinator.tabChromeAnimation(reduceMotion: reduceMotion), value: isSelected)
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
        if window.animationBehavior != .utilityWindow {
            window.animationBehavior = .utilityWindow
        }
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
