//
//  InspectorView.swift
//  PiCode
//
//  The right panel: a session-scoped multi-tab workspace with pinned Changes
//  and Context tabs plus horizontally scrollable dynamic tabs for files,
//  diffs, and tool artifacts. Clicking the titlebar bell replaces the tab bar
//  with `NotificationsPanel`.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InspectorView: View {
    @Bindable var state: AppState
    @AppStorage("inspectorTextWrap") private var wrapsText = true
    @Environment(\.locale) private var locale

    var body: some View {
        let _ = locale
        return Group {
            if state.isNotificationsVisible {
                NotificationsPanel(state: state)
            } else if let controller = state.activeController {
                let workspace = state.activeInspectorWorkspace
                VStack(spacing: 0) {
                    InspectorTabBar(state: state, controller: controller, workspace: workspace)
                    tabContent(workspace: workspace, controller: controller)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .background(
                    InspectorCloseShortcutMonitor(
                        isEnabled: !state.isNotificationsVisible,
                        onCloseTab: { state.closeActiveDynamicInspectorTab() }
                    )
                )
            } else {
                EmptyStateView(
                    systemImage: "layout-align-right",
                    title: "Nothing selected",
                    message: "Click a change, a file, a command, or a tool result in the conversation to open it here."
                )
            }
        }
        .frame(maxHeight: .infinity)
        .background(AppTheme.background)
    }

    @ViewBuilder
    private func tabContent(workspace: InspectorWorkspace, controller: PiSessionController) -> some View {
        switch workspace.activeTab {
        case .changes:
            ChangesPane(state: state, controller: controller)
        case .context:
            ContextPane(state: state, controller: controller)
        case .sidecar(let threadID):
            SidecarChatView(state: state, mode: .inspectorTab, threadID: threadID)
                .id(threadID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .subagent(let agentID):
            SubagentSessionView(state: state, agentID: agentID)
                .id(agentID)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .file(let path):
            CodeEditorTabView(
                path: path,
                line: workspace.pendingHighlightLine,
                jumpToken: state.fileJumpRevision,
                controller: controller,
                state: state,
                wrapsText: $wrapsText
            )
            .id("\(ObjectIdentifier(controller))::\(CanonicalPath.of(path))")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .diff(let path, let source):
            DiffReviewView(
                path: path,
                source: source,
                controller: controller,
                state: state,
                wrapsText: $wrapsText
            )
            .id("\(ObjectIdentifier(controller))::\(path)::\(source.rawValue)")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .tool(let itemId):
            VStack(spacing: 0) {
                ArtifactSubHeader(
                    tab: workspace.activeTab,
                    controller: controller,
                    state: state,
                    wrapsText: $wrapsText
                )
                if let item = state.resolveToolItem(id: itemId, in: controller) {
                    let toolName = item.toolName ?? L10n.string("Tool")
                    InspectorToolArtifactView(item: item, wrapsText: wrapsText)
                        .annotationSurface(
                            .toolOutput(itemID: item.id, toolName: toolName),
                            in: state.annotationSurfaces
                        )
                        .contextMenu {
                            Button("Annotate Selection…") {
                                if let snap = state.captureActiveSelection() {
                                    state.presentQuickAnnotation(for: snap)
                                } else if let fallback = item.toolOutput ?? item.commandText, !fallback.isEmpty {
                                    let snap = TextSelectionSnapshot(
                                        source: .toolOutput(itemID: item.id, toolName: toolName),
                                        selectedText: fallback,
                                        screenRect: .zero,
                                        windowNumber: NSApp.keyWindow?.windowNumber ?? 0
                                    )
                                    state.presentQuickAnnotation(for: snap)
                                }
                            }
                            Button("Ask Sidecar") {
                                if let snap = state.captureActiveSelection() {
                                    Task { await state.sendSelection(snap, note: nil, to: .sidecar) }
                                } else if let fallback = item.toolOutput ?? item.commandText, !fallback.isEmpty {
                                    let snap = TextSelectionSnapshot(
                                        source: .toolOutput(itemID: item.id, toolName: toolName),
                                        selectedText: fallback,
                                        screenRect: .zero,
                                        windowNumber: NSApp.keyWindow?.windowNumber ?? 0
                                    )
                                    Task { await state.sendSelection(snap, note: nil, to: .sidecar) }
                                }
                            }
                            Button("Quote in Main Chat") {
                                if let snap = state.captureActiveSelection() {
                                    Task { await state.sendSelection(snap, note: nil, to: .main) }
                                } else if let fallback = item.toolOutput ?? item.commandText, !fallback.isEmpty {
                                    let snap = TextSelectionSnapshot(
                                        source: .toolOutput(itemID: item.id, toolName: toolName),
                                        selectedText: fallback,
                                        screenRect: .zero,
                                        windowNumber: NSApp.keyWindow?.windowNumber ?? 0
                                    )
                                    Task { await state.sendSelection(snap, note: nil, to: .main) }
                                }
                            }
                        }
                } else {
                    EmptyStateView(
                        systemImage: "folder-open",
                        title: "Not available",
                        message: "This call is no longer part of the conversation."
                    )
                }
            }
        case .browser(let id):
            if let tab = state.browserSessions.tab(id: id) {
                if state.poppedOutBrowserTabID == id {
                    browserPoppedOutPlaceholder(tab: tab)
                } else {
                    BrowserTabView(tab: tab, state: state, isPoppedOutWindow: false)
                        .id(tab.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            } else {
                EmptyStateView(
                    systemImage: "globe",
                    title: "Browser",
                    message: "This browser tab is no longer available."
                )
            }
        }
    }

    private func browserPoppedOutPlaceholder(tab: ManagedBrowserTab) -> some View {
        VStack(spacing: 12) {
            HugeIcon(name: "globe", size: 28)
                .foregroundStyle(.secondary)
            Text("Showing in standalone Browser window")
                .font(.headline)
            Text(verbatim: tab.currentURL?.absoluteString ?? tab.displayTabTitle)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
            HStack(spacing: 8) {
                Button("Bring Back Here") {
                    state.dockBackBrowserTab()
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)

                Button("Focus Window") {
                    state.sceneRouter.openBrowserWindow()
                }
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }
}

// MARK: - Scoped ⌘W handler

/// Intercepts `⌘W` only when keyboard focus or the last pointer interaction is
/// inside the inspector panel so pressing `⌘W` closes the active dynamic tab
/// (and never closes pinned tabs) without swallowing window-close elsewhere.
private struct InspectorCloseShortcutMonitor: NSViewRepresentable {
    var isEnabled: Bool
    var onCloseTab: () -> Void

    func makeNSView(context: Context) -> InspectorMonitorNSView {
        let view = InspectorMonitorNSView()
        view.isEnabled = isEnabled
        view.onCloseTab = onCloseTab
        return view
    }

    func updateNSView(_ nsView: InspectorMonitorNSView, context: Context) {
        nsView.isEnabled = isEnabled
        nsView.onCloseTab = onCloseTab
    }
}

private final class InspectorMonitorNSView: NSView {
    var isEnabled = true
    var onCloseTab: (() -> Void)?

    private var keyMonitor: Any?
    private var mouseMonitor: Any?
    private var lastClickInside = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil {
            installMonitorsIfNeeded()
        } else {
            removeMonitors()
            lastClickInside = false
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil {
            removeMonitors()
            lastClickInside = false
        }
        super.viewWillMove(toWindow: newWindow)
    }

    private func installMonitorsIfNeeded() {
        if mouseMonitor == nil {
            mouseMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                guard let self, let window = self.window, event.window === window else { return event }
                let rectInWindow = self.convert(self.bounds, to: nil)
                self.lastClickInside = rectInWindow.contains(event.locationInWindow)
                return event
            }
        }
        if keyMonitor == nil {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                guard let self, self.isEnabled, let window = self.window, event.window === window else {
                    return event
                }
                let flags = event.modifierFlags
                    .intersection(.deviceIndependentFlagsMask)
                    .subtracting([.capsLock, .numericPad, .function])
                guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" else {
                    return event
                }
                guard self.isFocusInsideInspector(in: window) else {
                    return event
                }
                self.onCloseTab?()
                return nil
            }
        }
    }

    private func removeMonitors() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
        if let mouseMonitor {
            NSEvent.removeMonitor(mouseMonitor)
            self.mouseMonitor = nil
        }
    }

    private func isFocusInsideInspector(in window: NSWindow) -> Bool {
        let inspectorRect = convert(bounds, to: nil)
        guard !inspectorRect.isEmpty else { return false }

        if let responderView = window.firstResponder as? NSView {
            let responderRect = responderView.convert(responderView.bounds, to: nil)
            // Ignore the root hosting view that spans the entire window; rely on
            // the most recent click location in that case.
            let spansWholeWindow = responderRect.width >= window.frame.width * 0.9
            if !spansWholeWindow && !responderRect.isEmpty {
                return inspectorRect.intersects(responderRect)
            }
        }
        return lastClickInside
    }
}

// MARK: - Tab bar

struct InspectorTabBar: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var workspace: InspectorWorkspace

    @State private var draggingTab: InspectorTab?
    @State private var isTabMenuHovered = false

    var body: some View {
        let dynamicTabs = workspace.dynamicTabs
        HStack(spacing: 0) {
            HStack(spacing: 2) {
                pinnedTab(.changes, title: "Changes", icon: "edit-02", badgeCount: controller.reviewAnnotations.count)
                pinnedTab(.context, title: "Context", icon: "chart-01", badgeCount: 0)
            }
            .padding(.leading, 8)
            .padding(.trailing, dynamicTabs.isEmpty ? 8 : 6)
            .fixedSize(horizontal: true, vertical: false)

            if !dynamicTabs.isEmpty {
                Rectangle()
                    .fill(AppTheme.cardStroke.opacity(0.6))
                    .frame(width: 0.5, height: 16)
                    .padding(.trailing, 4)

                ScrollViewReader { proxy in
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 2) {
                            ForEach(dynamicTabs) { tab in
                                let hasOtherTabs = dynamicTabs.count > 1
                                let hasTabsToRight = !workspace.dynamicTabsToRight(of: tab).isEmpty
                                InspectorDynamicTabChip(
                                    tab: tab,
                                    isActive: workspace.activeTab == tab,
                                    isDirty: isDirty(tab),
                                    isLoading: isLoading(tab),
                                    errorBadgeCount: errorBadgeCount(tab),
                                    statusDotColor: statusDotColor(for: tab),
                                    isBeingDragged: draggingTab == tab,
                                    hasOtherDynamicTabs: hasOtherTabs,
                                    hasTabsToRight: hasTabsToRight,
                                    title: tabTitle(tab),
                                    subtitleTag: tabSubtitleTag(tab),
                                    tooltip: tabTooltip(tab),
                                    systemImage: tabIcon(tab),
                                    fileIconPath: tabFileIconPath(tab),
                                    canReveal: absolutePath(for: tab) != nil,
                                    browserTabID: browserTabID(tab),
                                    onSelect: { state.openInspectorTab(tab, line: nil) },
                                    onClose: { state.closeInspectorTab(tab) },
                                    onCloseOthers: { state.closeOtherInspectorTabs(except: tab) },
                                    onCloseToRight: { state.closeInspectorTabsToRight(of: tab) },
                                    onCloseAll: { state.closeAllDynamicInspectorTabs() },
                                    onFloatSidecar: tab.sidecarThreadID.map { id in { state.dockSidecar(threadID: id) } },
                                    onMinimizeSidecar: tab.sidecarThreadID != nil ? { state.minimizeSidecar() } : nil,
                                    onPopOutSidecar: tab.sidecarThreadID.map { id in { state.popOutSidecar(threadID: id) } },
                                    onReveal: {
                                        if let path = absolutePath(for: tab) {
                                            WorkspaceLauncher.reveal(path)
                                        }
                                    },
                                    onCopyRelativePath: {
                                        if let path = absolutePath(for: tab) {
                                            state.copyToPasteboard(
                                                InspectorPathHelper.relativePath(of: path, from: controller.projectPath)
                                            )
                                        }
                                    },
                                    onPopOutBrowser: { id in
                                        state.popOutBrowserTab(id)
                                    },
                                    onDuplicateBrowser: { id in
                                        if let source = state.browserSessions.tab(id: id) {
                                            _ = state.openBrowserTab(url: source.currentURL, profileMode: source.profileMode)
                                        }
                                    },
                                    onCopyBrowserURL: { id in
                                        if let url = state.browserSessions.tab(id: id)?.currentURL {
                                            state.copyToPasteboard(url.absoluteString)
                                        }
                                    },
                                    onOpenBrowserExternal: { id in
                                        if let url = state.browserSessions.tab(id: id)?.currentURL {
                                            WorkspaceLauncher.openWebURL(url.absoluteString)
                                        }
                                    }
                                )
                                .id(tab.id)
                                .onDrag {
                                    draggingTab = tab
                                    return NSItemProvider(object: tab.id as NSString)
                                }
                                .onDrop(
                                    of: [.plainText],
                                    delegate: InspectorTabDropDelegate(
                                        targetTab: tab,
                                        draggingTab: $draggingTab,
                                        onMove: { source, target in
                                            state.moveInspectorTab(source, to: target)
                                        }
                                    )
                                )
                            }
                        }
                        .padding(.trailing, 4)
                    }
                    .onChange(of: workspace.activeTab) { _, active in
                        guard !active.isPinned else { return }
                        withAnimation(.easeInOut(duration: 0.16)) {
                            proxy.scrollTo(active.id, anchor: .center)
                        }
                    }
                }

                tabOverflowMenu(dynamicTabs: dynamicTabs)
                    .padding(.leading, 2)
                    .padding(.trailing, 6)
            } else {
                Spacer(minLength: 0)
            }

            Button {
                _ = state.openBrowserTab()
            } label: {
                HugeIcon(name: "globe", size: 12)
                    .foregroundStyle(.secondary)
                    .frame(width: 24, height: 24)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.trailing, 6)
            .help("New Browser Tab (⌥⌘B)")
            .accessibilityLabel("New Browser Tab")
        }
        .frame(height: 38)
        .background(AppTheme.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke.opacity(0.55))
                .frame(height: 0.5)
        }
        .onHover { _ in
            if draggingTab != nil && NSEvent.pressedMouseButtons == 0 {
                draggingTab = nil
            }
        }
        .onChange(of: dynamicTabs) { _, tabs in
            if let current = draggingTab, !tabs.contains(current) {
                draggingTab = nil
            }
        }
    }

    private func tabOverflowMenu(dynamicTabs: [InspectorTab]) -> some View {
        let activeDynamic: InspectorTab? = workspace.activeTab.isPinned ? nil : workspace.activeTab
        let hasOtherTabs = activeDynamic != nil && dynamicTabs.count > 1
        let hasTabsToRight = activeDynamic.map { !workspace.dynamicTabsToRight(of: $0).isEmpty } ?? false

        return Menu {
            if let activeDynamic {
                Button("Close Tab") {
                    state.closeInspectorTab(activeDynamic)
                }

                Button("Close Other Tabs") {
                    state.closeOtherInspectorTabs(except: activeDynamic)
                }
                .disabled(!hasOtherTabs)

                Button("Close Tabs to the Right") {
                    state.closeInspectorTabsToRight(of: activeDynamic)
                }
                .disabled(!hasTabsToRight)

                Divider()
            }

            Button("Close All Tabs") {
                state.closeAllDynamicInspectorTabs()
            }
            .disabled(dynamicTabs.isEmpty)
        } label: {
            HugeIcon(name: "more-horizontal", size: 13)
                .foregroundStyle(isTabMenuHovered ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .background(
                    Circle()
                        .fill(isTabMenuHovered ? AppTheme.sidebarRowHighlight.opacity(0.8) : Color.clear)
                )
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isTabMenuHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isTabMenuHovered)
        .help("Tab actions")
        .accessibilityLabel("Tab actions")
    }

    private func pinnedTab(
        _ tab: InspectorTab,
        title: LocalizedStringKey,
        icon: String,
        badgeCount: Int
    ) -> some View {
        InspectorPinnedTabChip(
            title: title,
            icon: icon,
            badgeCount: badgeCount,
            isActive: workspace.activeTab == tab,
            action: { state.openInspectorTab(tab, line: nil) }
        )
        .contextMenu {
            if !workspace.dynamicTabs.isEmpty {
                Button("Close All Tabs") {
                    state.closeAllDynamicInspectorTabs()
                }
            }
        }
    }

    private func isDirty(_ tab: InspectorTab) -> Bool {
        guard case .file(let path) = tab else { return false }
        return state.sharedDocuments.buffer(for: path)?.isDirty == true
    }

    private func isLoading(_ tab: InspectorTab) -> Bool {
        guard case .browser(let id) = tab else { return false }
        return state.browserSessions.tab(id: id)?.isLoading == true
    }

    private func errorBadgeCount(_ tab: InspectorTab) -> Int {
        guard case .browser(let id) = tab else { return 0 }
        return state.browserSessions.tab(id: id)?.errorCount ?? 0
    }

    private func browserTabID(_ tab: InspectorTab) -> UUID? {
        guard case .browser(let id) = tab else { return nil }
        return id
    }

    private func statusDotColor(for tab: InspectorTab) -> Color? {
        switch tab {
        case .sidecar(let threadID):
            switch state.sidecarPillStatus(for: threadID) {
            case .thinking: return Color.accentColor
            case .replyReady: return AppTheme.diffAddedAccent
            case .needsInput: return Color.orange
            case .failed: return AppTheme.diffRemovedAccent
            case .idle: return nil
            }
        case .subagent(let agentID):
            guard let summary = state.subagentSummary(for: agentID, in: controller) else { return nil }
            if summary.isLive { return Color.accentColor }
            if summary.state.isFailure { return AppTheme.diffRemovedAccent }
            return AppTheme.diffAddedAccent
        default:
            return nil
        }
    }

    private func tabTitle(_ tab: InspectorTab) -> String {
        switch tab {
        case .changes: return L10n.string("Changes")
        case .context: return L10n.string("Context")
        case .sidecar(let threadID): return state.sidecarTitle(for: threadID)
        case .subagent(let agentID): return state.subagentTitle(for: agentID)
        case .file(let path): return (path as NSString).lastPathComponent
        case .diff(let path, _): return (path as NSString).lastPathComponent
        case .tool(let itemId):
            guard let item = state.resolveToolItem(id: itemId, in: controller) else {
                return L10n.string("Tool")
            }
            if item.kind == .toolCall {
                return item.commandText == nil ? (item.toolName ?? L10n.string("Tool")) : L10n.string("Command")
            }
            return item.toolName ?? L10n.string("Tool result")
        case .browser(let id):
            return state.browserSessions.tab(id: id)?.displayTabTitle ?? L10n.string("Browser")
        }
    }

    private func tabSubtitleTag(_ tab: InspectorTab) -> String? {
        if case .browser(let id) = tab {
            if state.poppedOutBrowserTabID == id {
                return L10n.string("Window")
            }
            if state.browserSessions.tab(id: id)?.profileMode == .ephemeral {
                return L10n.string("Temp")
            }
            return nil
        }
        guard case .diff(_, let source) = tab else { return nil }
        switch source {
        case .workingTree: return nil
        case .staged: return L10n.string("Staged")
        case .sessionWrite: return L10n.string("Session")
        }
    }

    private func tabTooltip(_ tab: InspectorTab) -> String {
        switch tab {
        case .diff(let path, let source):
            return "\(InspectorPathHelper.relativePath(of: path, from: controller.projectPath)) · \(source.label)"
        case .file(let path):
            return InspectorPathHelper.relativePath(of: path, from: controller.projectPath)
        case .browser(let id):
            if let url = state.browserSessions.tab(id: id)?.currentURL?.absoluteString, url != "about:blank" {
                return url
            }
            return tabTitle(tab)
        case .subagent(let agentID):
            return "\(state.subagentTitle(for: agentID)) · \(L10n.string("Read-only"))"
        case .tool:
            return tabTitle(tab)
        case .changes, .context, .sidecar:
            return tabTitle(tab)
        }
    }

    private func tabIcon(_ tab: InspectorTab) -> String {
        switch tab {
        case .changes: return "edit-02"
        case .context: return "chart-01"
        case .sidecar: return "message-multiple-01"
        case .subagent: return "user-multiple"
        case .file: return "note-01"
        case .diff: return "edit-02"
        case .tool(let itemId):
            guard let item = state.resolveToolItem(id: itemId, in: controller) else { return "wrench-01" }
            return QuietFamily.of(item)?.systemImage ?? "wrench-01"
        case .browser:
            return "globe"
        }
    }

    private func tabFileIconPath(_ tab: InspectorTab) -> String? {
        switch tab {
        case .file(let path): return path
        case .diff(let path, _): return path
        case .changes, .context, .sidecar, .subagent, .tool, .browser: return nil
        }
    }

    private func absolutePath(for tab: InspectorTab) -> String? {
        switch tab {
        case .file(let path):
            return path
        case .diff(let path, _):
            return InspectorPathHelper.absolutePath(for: path, projectPath: controller.projectPath)
        case .tool(let itemId):
            guard let item = state.resolveToolItem(id: itemId, in: controller),
                  let rawPath = item.toolFilePath else { return nil }
            return InspectorPathHelper.absolutePath(for: rawPath, projectPath: controller.projectPath)
        case .changes, .context, .sidecar, .subagent, .browser:
            return nil
        }
    }
}

private struct InspectorPinnedTabChip: View {
    var title: LocalizedStringKey
    var icon: String
    var badgeCount: Int
    var isActive: Bool
    var action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                HugeIcon(name: icon, size: 13)
                Text(title)
                    .font(.system(size: 12, weight: isActive ? .medium : .regular))
                    .lineLimit(1)
                if badgeCount > 0 {
                    Text(verbatim: "\(badgeCount)")
                        .font(.system(size: 10, weight: .semibold).monospacedDigit())
                        .foregroundStyle(isActive ? Color.primary : Color.secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            Capsule()
                                .fill(isActive ? AppTheme.railSelection : AppTheme.sidebarRowHighlight)
                        )
                }
            }
            .foregroundStyle(isActive ? Color.primary : (isHovering ? Color.primary.opacity(0.88) : Color.secondary))
            .padding(.horizontal, 9)
            .padding(.vertical, 5)
            .background {
                if isActive {
                    Capsule()
                        .fill(AppTheme.settingsCard)
                        .overlay(
                            Capsule()
                                .stroke(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.5)
                        )
                        .shadow(color: Color.black.opacity(0.06), radius: 1.5, y: 0.5)
                } else if isHovering {
                    Capsule()
                        .fill(AppTheme.sidebarRowHighlight.opacity(0.55))
                }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .animation(.easeOut(duration: 0.12), value: isHovering)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

private struct InspectorTabDropDelegate: DropDelegate {
    let targetTab: InspectorTab
    @Binding var draggingTab: InspectorTab?
    let onMove: (InspectorTab, InspectorTab) -> Void

    func dropEntered(info: DropInfo) {
        guard let source = draggingTab, source != targetTab else { return }
        withAnimation(.spring(response: 0.24, dampingFraction: 0.86)) {
            onMove(source, targetTab)
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingTab = nil
        return true
    }
}

private struct InspectorDynamicTabChip: View {
    var tab: InspectorTab
    var isActive: Bool
    var isDirty: Bool
    var isLoading: Bool = false
    var errorBadgeCount: Int = 0
    var statusDotColor: Color? = nil
    var isBeingDragged: Bool = false
    var hasOtherDynamicTabs: Bool = false
    var hasTabsToRight: Bool = false
    var title: String
    var subtitleTag: String?
    var tooltip: String
    var systemImage: String
    var fileIconPath: String?
    var canReveal: Bool
    var browserTabID: UUID? = nil
    var onSelect: () -> Void
    var onClose: () -> Void
    var onCloseOthers: () -> Void
    var onCloseToRight: () -> Void
    var onCloseAll: () -> Void
    var onFloatSidecar: (() -> Void)? = nil
    var onMinimizeSidecar: (() -> Void)? = nil
    var onPopOutSidecar: (() -> Void)? = nil
    var onReveal: () -> Void
    var onCopyRelativePath: () -> Void
    var onPopOutBrowser: ((UUID) -> Void)? = nil
    var onDuplicateBrowser: ((UUID) -> Void)? = nil
    var onCopyBrowserURL: ((UUID) -> Void)? = nil
    var onOpenBrowserExternal: ((UUID) -> Void)? = nil

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 5) {
            Button(action: onSelect) {
                HStack(spacing: 5) {
                    if isLoading {
                        ProgressView()
                            .controlSize(.mini)
                            .scaleEffect(0.7)
                            .frame(width: 12, height: 12)
                    } else if let fileIconPath {
                        FileTypeIcon(path: fileIconPath, size: 14)
                    } else {
                        HugeIcon(name: systemImage, size: 12)
                            .foregroundStyle(isActive ? Color.primary : Color.secondary)
                    }
                    Text(verbatim: title)
                        .font(.system(size: 12, weight: isActive ? .medium : .regular))
                        .lineLimit(1)
                        .frame(maxWidth: browserTabID != nil ? 140 : nil, alignment: .leading)
                    if errorBadgeCount > 0 {
                        Circle()
                            .fill(Color.red)
                            .frame(width: 5, height: 5)
                    }
                    if let subtitleTag {
                        Text(verbatim: subtitleTag)
                            .font(.system(size: 10))
                            .foregroundStyle(.tertiary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            ZStack {
                if isHovering || (isActive && !isDirty) {
                    Button(action: onClose) {
                        HugeIcon(name: "cancel-circle", size: 12)
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Close tab")
                    .accessibilityLabel("Close tab")
                } else if isDirty {
                    Circle()
                        .fill(Color.primary.opacity(0.8))
                        .frame(width: 6, height: 6)
                        .accessibilityLabel("Unsaved changes")
                } else if let statusDotColor {
                    Circle()
                        .fill(statusDotColor)
                        .frame(width: 6, height: 6)
                }
            }
            .frame(width: 14, height: 14)
        }
        .foregroundStyle(isActive ? Color.primary : Color.secondary)
        .padding(.leading, 10)
        .padding(.trailing, 6)
        .padding(.vertical, 5)
        .background {
            if isActive {
                Capsule()
                    .fill(AppTheme.settingsCard)
                    .overlay(
                        Capsule()
                            .stroke(AppTheme.cardStroke.opacity(0.8), lineWidth: 0.5)
                    )
                    .shadow(color: Color.black.opacity(0.06), radius: 1.5, y: 0.5)
            } else if isHovering {
                Capsule()
                    .fill(AppTheme.sidebarRowHighlight.opacity(0.55))
            }
        }
        .contentShape(Capsule())
        .opacity(isBeingDragged ? 0.55 : 1)
        .onHover { isHovering = $0 }
        .help(tooltip)
        .contextMenu {
            Button("Close", action: onClose)
            Button("Close Others", action: onCloseOthers)
                .disabled(!hasOtherDynamicTabs)
            Button("Close Tabs to the Right", action: onCloseToRight)
                .disabled(!hasTabsToRight)
            Button("Close All Tabs", action: onCloseAll)
            if let onFloatSidecar, let onMinimizeSidecar, let onPopOutSidecar {
                Divider()
                Button("Float as Panel", action: onFloatSidecar)
                Button("Minimize to Capsule", action: onMinimizeSidecar)
                Button("Pop out Sidecar window", action: onPopOutSidecar)
            }
            if canReveal {
                Divider()
                Button("Reveal in Finder", action: onReveal)
                Button("Copy Relative Path", action: onCopyRelativePath)
            }
            if let browserTabID {
                Divider()
                Button("Pop Out to Window") { onPopOutBrowser?(browserTabID) }
                Button("Duplicate Tab") { onDuplicateBrowser?(browserTabID) }
                Button("Copy Page URL") { onCopyBrowserURL?(browserTabID) }
                Button("Open in Default Browser") { onOpenBrowserExternal?(browserTabID) }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(isActive ? .isSelected : [])
    }
}

// MARK: - Dynamic artifact sub-header

private struct ArtifactSubHeader: View {
    var tab: InspectorTab
    var controller: PiSessionController
    var state: AppState
    @Binding var wrapsText: Bool

    var body: some View {
        HStack(spacing: 8) {
            if let subtitle = sourceBadge {
                Text(verbatim: subtitle)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(AppTheme.sidebarRowHighlight, in: Capsule())
            }

            Text(verbatim: displayPath)
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .help(displayPath)

            Spacer(minLength: 4)

            if let absolute = absolutePath {
                if case .diff = tab {
                    Button {
                        state.openInspectorTab(.file(path: absolute), line: nil)
                    } label: {
                        HugeIcon(name: "note-01", size: 13)
                    }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.secondary)
                    .help("Edit file")
                    .accessibilityLabel("Edit file")
                }
                CopyButton(
                    text: InspectorPathHelper.relativePath(of: absolute, from: controller.projectPath),
                    help: "Copy Relative Path"
                )
                Button {
                    WorkspaceLauncher.reveal(absolute)
                } label: {
                    HugeIcon(name: "folder-02", size: 13)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
                .help("Reveal in Finder")
                .accessibilityLabel("Reveal in Finder")
            }

            Menu {
                Toggle(isOn: $wrapsText) {
                    Label("Text Wrap", huge: "text-align-left")
                }
            } label: {
                HugeIcon(name: "settings-02", size: 13)
                    .foregroundStyle(.secondary)
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Viewer settings")
            .accessibilityLabel("Viewer settings")
        }
        .padding(.horizontal, 12)
        .frame(height: 28)
        .background(AppTheme.background)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)
        }
    }

    private var sourceBadge: String? {
        guard case .diff(_, let source) = tab else { return nil }
        return source.label
    }

    private var absolutePath: String? {
        switch tab {
        case .file(let path):
            return path
        case .diff(let path, _):
            return InspectorPathHelper.absolutePath(for: path, projectPath: controller.projectPath)
        case .tool(let itemId):
            guard let item = state.resolveToolItem(id: itemId, in: controller),
                  let rawPath = item.toolFilePath else { return nil }
            return InspectorPathHelper.absolutePath(for: rawPath, projectPath: controller.projectPath)
        case .changes, .context, .sidecar, .subagent, .browser:
            return nil
        }
    }

    private var displayPath: String {
        if let absolute = absolutePath {
            return InspectorPathHelper.relativePath(of: absolute, from: controller.projectPath)
        }
        if case .tool(let itemId) = tab,
           let item = state.resolveToolItem(id: itemId, in: controller) {
            return item.commandText == nil ? (item.toolName ?? L10n.string("Tool")) : L10n.string("Command")
        }
        return L10n.string("Tool")
    }
}

// MARK: - Notifications

/// The notification list, shown where the tab bar and active pane live when the
/// content header's bell is on.
struct NotificationsPanel: View {
    @Bindable var state: AppState

    private var controller: PiSessionController? { state.activeController }
    private var notifications: [ExtensionNotification] { controller?.notifications ?? [] }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            HugeIcon(name: "notification-01")
                .imageScale(.small)
                .foregroundStyle(.secondary)
                .frame(width: 16, alignment: .center)

            Text("Notifications")
                .font(Typography.body)
                .lineLimit(1)

            Spacer(minLength: 0)

            if !notifications.isEmpty {
                Button("Clear All") { controller?.dismissAllNotifications() }
                    .font(.caption)
                    .buttonStyle(.borderless)
                    .help("Dismiss every notification in this session")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 38)
        .background(AppTheme.elevated)
        .overlay(alignment: .bottom) {
            Rectangle()
                .fill(AppTheme.cardStroke)
                .frame(height: 1)
        }
    }

    @ViewBuilder
    private var content: some View {
        if notifications.isEmpty {
            EmptyStateView(
                systemImage: "notification-circle",
                title: "No notifications",
                message: "Messages Pi extensions send with `notify` appear here instead of over the conversation."
            )
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(notifications.reversed()) { notification in
                        row(notification)
                        Rectangle()
                            .fill(AppTheme.cardStroke.opacity(0.6))
                            .frame(height: 1)
                            .padding(.leading, 38)
                    }
                }
            }
            .background(AppTheme.background)
        }
    }

    private func row(_ notification: ExtensionNotification) -> some View {
        HStack(alignment: .top, spacing: 9) {
            HugeIcon(name: notification.level.systemImage)
                .imageScale(.small)
                .foregroundStyle(tint(notification.level))
                .frame(width: 16, alignment: .center)
                .padding(.top, 1)

            VStack(alignment: .leading, spacing: 2) {
                Text(notification.message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                HStack(spacing: 6) {
                    if let source = notification.sourceName {
                        Text(source)
                    }
                    Text(Format.relativeTime(notification.timestamp))
                }
                .font(.caption2)
                .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            Button {
                controller?.dismissNotification(notification.id)
            } label: {
                HugeIcon(name: "cancel-circle")
                    .font(.caption2)
            }
            .buttonStyle(.borderless)
            .foregroundStyle(.tertiary)
            .help("Dismiss")
            .accessibilityLabel("Dismiss notification")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .accessibilityElement(children: .combine)
    }

    private func tint(_ level: ExtensionNotification.Level) -> Color {
        switch level {
        case .info: return .accentColor
        case .warning: return .orange
        case .error: return .red
        }
    }
}

// MARK: - Changes

struct ChangesPane: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    @State private var showsSessionChanges = true

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .safeAreaBar(edge: .top, spacing: 0) {
                header
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 6)
            }
            .background(AppTheme.background)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            DiffSegmentedControl(
                selection: $showsSessionChanges,
                options: [
                    DiffSegmentedOption(value: true, title: "Session"),
                    DiffSegmentedOption(value: false, title: "Git")
                ],
                expandsHorizontally: true
            )

            HStack(spacing: 8) {
                if let branch = controller.git.branch {
                    Label(verbatim: branch, huge: "git-branch")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                DiffStatView(additions: additions, deletions: deletions)
                Spacer(minLength: 0)
                DiffCircularIconButton(
                    iconName: "refresh",
                    iconSize: 12,
                    diameter: 22,
                    help: "Refresh changes"
                ) {
                    Task { await controller.refreshGit(immediately: true) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .piGlassSurface(
            in: RoundedRectangle(cornerRadius: 14, style: .continuous),
            interactive: false,
            fallbackFill: AppTheme.elevated,
            fallbackStroke: AppTheme.cardStroke,
            fallbackShadow: AppTheme.composerShadow
        )
    }

    @ViewBuilder
    private var content: some View {
        if showsSessionChanges {
            let items = controller.sessionChanges
            if items.isEmpty {
                EmptyStateView(
                    systemImage: "checkmark-circle-01",
                    title: "No files touched yet",
                    message: "Files Pi edits during this session appear here."
                )
            } else {
                changeList(sections: [(title: nil, source: .sessionWrite, items: items)])
            }
        } else {
            let gitChanges = controller.git.changes
            if gitChanges.isEmpty {
                EmptyStateView(
                    systemImage: "checkmark-circle-01",
                    title: "Working tree clean",
                    message: "Nothing to commit in this project."
                )
            } else {
                let stagedItems = gitChanges.filter(\.hasStagedChanges)
                let unstagedItems = gitChanges.filter {
                    $0.hasUnstagedChanges || $0.status == .untracked || (!$0.hasStagedChanges && !$0.hasUnstagedChanges)
                }
                let sections: [(title: LocalizedStringKey?, source: DiffSource, items: [GitFileChange])] = {
                    if !stagedItems.isEmpty && !unstagedItems.isEmpty {
                        return [
                            (title: "Staged", source: .staged, items: stagedItems),
                            (title: "Working Tree", source: .workingTree, items: unstagedItems)
                        ]
                    } else if !stagedItems.isEmpty {
                        return [(title: "Staged", source: .staged, items: stagedItems)]
                    } else {
                        return [(title: nil, source: .workingTree, items: unstagedItems)]
                    }
                }()
                changeList(sections: sections)
            }
        }
    }

    private func changeList(
        sections: [(title: LocalizedStringKey?, source: DiffSource, items: [GitFileChange])]
    ) -> some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(Array(sections.enumerated()), id: \.offset) { sectionIndex, section in
                    if let title = section.title {
                        HStack(spacing: 6) {
                            Text(title)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(verbatim: "\(section.items.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 12)
                        .padding(.top, sectionIndex == 0 ? 10 : 14)
                        .padding(.bottom, 4)
                    }
                    ForEach(section.items, id: \.path) { change in
                        let rowSource = section.source
                        let absPath = InspectorPathHelper.absolutePath(for: change.path, projectPath: controller.projectPath)
                        let gitMatch = controller.git.changes.first { $0.path == change.path }
                        ChangeRow(
                            change: change,
                            occurrences: occurrences[change.path] ?? 1,
                            showsStagedBadge: rowSource == .staged,
                            isActive: state.activeInspectorWorkspace.activeTab == .diff(path: change.path, source: rowSource),
                            onOpenDiff: {
                                state.openInspectorTab(.diff(path: change.path, source: rowSource), line: nil)
                            },
                            onOpenFile: {
                                state.openInspectorTab(.file(path: absPath), line: nil)
                            }
                        )
                        .contextMenu {
                            if rowSource == .sessionWrite {
                                Button("View Session Diff") {
                                    state.openInspectorTab(.diff(path: change.path, source: .sessionWrite), line: nil)
                                }
                                if let gitMatch {
                                    if gitMatch.hasUnstagedChanges || gitMatch.status == .untracked {
                                        Button("View Working Tree Diff") {
                                            state.openInspectorTab(.diff(path: change.path, source: .workingTree), line: nil)
                                        }
                                    }
                                    if gitMatch.hasStagedChanges {
                                        Button("View Staged Diff") {
                                            state.openInspectorTab(.diff(path: change.path, source: .staged), line: nil)
                                        }
                                    }
                                }
                            } else {
                                if change.hasUnstagedChanges || change.status == .untracked {
                                    Button("View Working Tree Diff") {
                                        state.openInspectorTab(.diff(path: change.path, source: .workingTree), line: nil)
                                    }
                                }
                                if change.hasStagedChanges {
                                    Button("View Staged Diff") {
                                        state.openInspectorTab(.diff(path: change.path, source: .staged), line: nil)
                                    }
                                }
                            }
                            Button("Edit File") {
                                state.openInspectorTab(.file(path: absPath), line: nil)
                            }
                            Divider()
                            Button("Reveal in Finder") {
                                WorkspaceLauncher.reveal(absPath)
                            }
                            Button("Copy Relative Path") {
                                state.copyToPasteboard(change.path)
                            }
                        }
                    }
                }
            }
            .padding(.vertical, 6)
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .background(AppTheme.background)
    }

    // MARK: - Data

    private var activeSummaryChanges: [GitFileChange] {
        showsSessionChanges ? controller.sessionChanges : controller.git.changes
    }

    private var occurrences: [String: Int] {
        var counts: [String: Int] = [:]
        for change in controller.recentFileChanges where change.kind != .read {
            counts[change.path, default: 0] += 1
        }
        return counts
    }

    private var additions: Int? {
        let values = activeSummaryChanges.compactMap(\.additions)
        return values.isEmpty ? nil : values.reduce(0, +)
    }

    private var deletions: Int? {
        let values = activeSummaryChanges.compactMap(\.deletions)
        return values.isEmpty ? nil : values.reduce(0, +)
    }
}

struct ChangeRow: View {
    var change: GitFileChange
    var occurrences: Int = 1
    var showsStagedBadge: Bool = false
    var isActive: Bool = false
    var onOpenDiff: () -> Void = {}
    var onOpenFile: () -> Void = {}

    @State private var isHovering = false

    var body: some View {
        HStack(spacing: 8) {
            Button(action: onOpenDiff) {
                HStack(spacing: 7) {
                    Text(change.status.rawValue)
                        .font(.caption.monospaced().weight(.semibold))
                        .foregroundStyle(statusColor)
                        .frame(width: 14)
                    FileTypeIcon(path: change.path, size: 15)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(fileName)
                            .font(.callout)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !directory.isEmpty {
                            Text(directory)
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                    }
                    Spacer(minLength: 4)
                    DiffStatView(additions: change.additions, deletions: change.deletions)
                    if showsStagedBadge {
                        HugeIcon(name: "seal", size: 12)
                            .foregroundStyle(.tertiary)
                            .help("Staged")
                    }
                    if occurrences > 1 {
                        Text("×\(occurrences)")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.tertiary)
                            .help("Pi touched this file \(occurrences) times this session")
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)

            DiffCircularIconButton(
                iconName: "note-01",
                iconSize: 12,
                diameter: 22,
                help: "Edit file",
                action: onOpenFile
            )
            .opacity(isHovering || isActive ? 1 : 0.45)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isActive ? AppTheme.sidebarRowHighlight : (isHovering ? AppTheme.sidebarRowHighlight.opacity(0.55) : .clear))
                .padding(.horizontal, 6)
        )
        .onHover { isHovering = $0 }
        .help(change.status.label)
    }

    private var fileName: String { (change.path as NSString).lastPathComponent }
    private var directory: String { (change.path as NSString).deletingLastPathComponent }

    private var statusColor: Color {
        switch change.status {
        case .added, .untracked: return AppTheme.diffAddedAccent
        case .deleted: return AppTheme.diffRemovedAccent
        case .conflicted: return .orange
        case .renamed, .copied: return .blue
        default: return .secondary
        }
    }
}

// MARK: - Path helpers

enum InspectorPathHelper {
    static func absolutePath(for path: String, projectPath: String) -> String {
        path.isAbsolutePath
            ? path
            : (projectPath as NSString).appendingPathComponent(path)
    }

    static func relativePath(of path: String, from projectPath: String) -> String {
        guard path.isAbsolutePath else { return path }
        let root = projectPath.hasSuffix("/") ? projectPath : projectPath + "/"
        if path.hasPrefix(root) {
            return String(path.dropFirst(root.count))
        }
        let canonicalRoot = CanonicalPath.of(projectPath)
        let canonicalPath = CanonicalPath.of(path)
        let prefix = canonicalRoot.hasSuffix("/") ? canonicalRoot : canonicalRoot + "/"
        if canonicalPath.hasPrefix(prefix) {
            return String(canonicalPath.dropFirst(prefix.count))
        }
        return path.abbreviatingHomeDirectory
    }
}

// MARK: - Diff rendering

struct DiffView: View {
    var diff: String
    var wrapsText = false

    var body: some View {
        GeometryReader { geometry in
            ScrollView(wrapsText ? .vertical : [.vertical, .horizontal]) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(lines) { line in
                        HStack(alignment: .firstTextBaseline, spacing: 0) {
                            Text(line.oldLine.map { String($0) } ?? "")
                                .frame(width: 42, alignment: .trailing)
                                .padding(.trailing, 8)
                                .foregroundStyle(.tertiary)
                                .background(line.gutterBackground)

                            Text(line.newLine.map { String($0) } ?? "")
                                .frame(width: 42, alignment: .trailing)
                                .padding(.trailing, 8)
                                .foregroundStyle(.tertiary)
                                .background(line.gutterBackground)

                            Text(line.marker)
                                .frame(width: 20, alignment: .center)
                                .foregroundStyle(line.markerColor)

                            Text(line.text)
                                .foregroundStyle(line.foreground)
                                .fixedSize(horizontal: !wrapsText, vertical: false)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.trailing, 12)
                        }
                        .font(Typography.codeBlockCompact)
                        .frame(maxWidth: .infinity, minHeight: 19, alignment: .leading)
                        .background(line.background)
                        .textSelection(.enabled)
                    }
                }
                .frame(minWidth: geometry.size.width, alignment: .leading)
            }
        }
        .background(AppTheme.background)
    }

    private var lines: [GitDiffLine] { InspectorArtifactRendering.parseDiff(diff) }
}
