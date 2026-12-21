//
//  InspectorView.swift
//  PiCode
//
//  The right panel: a session-scoped multi-tab workspace with on-demand
//  closable tabs for Review, Terminal, Sidecar, Browser, files, diffs, and
//  tool artifacts, plus a `+` button to create new workspace tabs manually.
//  Clicking the titlebar bell replaces the tab bar with `NotificationsPanel`.
//

import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct InspectorView: View {
    @Bindable var state: AppState
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var wrapsTextBinding: Binding<Bool> {
        Binding(
            get: { state.preferences.inspectorTextWrap },
            set: { newValue in
                guard state.preferences.inspectorTextWrap != newValue else { return }
                state.preferences.inspectorTextWrap = newValue
                state.preferences.persist()
            }
        )
    }

    var body: some View {
        let _ = locale
        return Group {
            if state.isNotificationsVisible {
                NotificationsPanel(state: state)
            } else if let controller = state.activeController {
                let workspace = state.activeInspectorWorkspace
                VStack(spacing: 0) {
                    InspectorTabBar(state: state, controller: controller, workspace: workspace)
                    Color.clear
                        .overlay {
                            tabContent(workspace: workspace, controller: controller)
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                        .clipped()
                        .overlay {
                            if let activeTab = workspace.activeTab,
                               canHostTabSidecarOverlay(for: activeTab) {
                                SidecarFloatingPanelView(
                                    state: state,
                                    host: .inspectorTab(tabID: activeTab.id)
                                )
                                .id(activeTab.id)
                            }
                        }
                }
                .inspectorOriginContainer(in: state.annotationSurfaces)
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

    private func canHostTabSidecarOverlay(for tab: InspectorTab) -> Bool {
        if case .browser(let id) = tab, state.poppedOutBrowserTabID == id {
            return false
        }
        return true
    }

    private var sidecarTabTransition: AnyTransition {
        if reduceMotion { return .opacity }
        let transition = state.sidecarPresentationTransition
        let insertion: AnyTransition
        if transition.fromInspectorTabOverlay {
            insertion = .offset(y: 12)
                .combined(with: .scale(scale: 0.95, anchor: .bottomTrailing))
                .combined(with: .opacity)
        } else {
            switch transition.from {
            case .dockedFloating, .minimizedPill:
                insertion = .offset(x: -22).combined(with: .opacity)
            case .poppedOutWindow:
                insertion = .offset(y: -14)
                    .combined(with: .scale(scale: 0.97, anchor: .top))
                    .combined(with: .opacity)
            case .hidden:
                insertion = .offset(x: 14).combined(with: .opacity)
            case .inspectorTab:
                insertion = .identity
            }
        }
        return .asymmetric(insertion: insertion, removal: .opacity)
    }

    @ViewBuilder
    private func tabContent(workspace: InspectorWorkspace, controller: PiSessionController) -> some View {
        if let activeTab = workspace.activeTab {
            switch activeTab {
            case .changes:
                ChangesPane(state: state, controller: controller)
            case .files:
                RepoFilesPane(state: state, controller: controller)
            case .terminal(let tabID):
                InspectorTerminalTabView(tabID: tabID, state: state, controller: controller)
                    .id(tabID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .sidecar(let threadID):
                SidecarChatView(
                    state: state,
                    mode: .inspectorTab,
                    threadID: threadID,
                    initialPaneWidth: state.inspectorWidth
                )
                    .id(threadID)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .zIndex(1)
                    .transition(sidecarTabTransition)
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
                    wrapsText: wrapsTextBinding
                )
                .id("\(ObjectIdentifier(controller))::\(CanonicalPath.of(path))")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .diff(let path, let source):
                DiffReviewView(
                    path: path,
                    source: source,
                    controller: controller,
                    state: state,
                    wrapsText: wrapsTextBinding
                )
                .id("\(ObjectIdentifier(controller))::\(path)::\(source.rawValue)")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .turnReview(let paths, let prompt):
                TurnDiffReviewView(
                    paths: paths,
                    turnPrompt: prompt,
                    controller: controller,
                    state: state,
                    wrapsText: wrapsTextBinding
                )
                .id("\(ObjectIdentifier(controller))::turnReview::\(paths.joined(separator: "|"))")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            case .tool(let itemId):
                VStack(spacing: 0) {
                    ArtifactSubHeader(
                        tab: activeTab,
                        controller: controller,
                        state: state,
                        wrapsText: wrapsTextBinding
                    )
                    if let item = state.resolveToolItem(id: itemId, in: controller) {
                        let toolName = item.toolName ?? L10n.string("Tool")
                        InspectorToolArtifactView(
                            item: item,
                            wrapsText: state.preferences.inspectorTextWrap,
                            onOpenNestedDiff: { nestedCallId in
                                state.openToolDiff(itemId: item.id, nestedCallId: nestedCallId)
                            }
                        )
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
            case .toolDiff(let itemId, let nestedCallId):
                ToolDiffReviewView(
                    itemId: itemId,
                    nestedCallId: nestedCallId,
                    controller: controller,
                    state: state,
                    wrapsText: wrapsTextBinding
                )
                .id("\(ObjectIdentifier(controller))::toolDiff::\(itemId)::\(nestedCallId ?? "")")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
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
            case .visualPreview(let id):
                if let artifact = state.visualArtifact(for: id) {
                    VisualPreviewInspectorView(artifact: artifact, state: state)
                        .id(artifact.id)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    EmptyStateView(
                        systemImage: "magic-wand-01",
                        title: "Visual Preview",
                        message: "This visual preview is no longer available."
                    )
                }
            }
        } else {
            emptyWorkspaceView
        }
    }

    private var emptyWorkspaceView: some View {
        VStack(spacing: 16) {
            VStack(spacing: 6) {
                HugeIcon(name: "layout-align-right", size: 26)
                    .foregroundStyle(.tertiary)
                Text("No tabs open")
                    .font(.headline)
                Text("Use + in the tab bar to open a Sidecar chat, Terminal, Review, Files, or Browser tab.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 300)
            }

            PiGlassMorphContainer(spacing: 10) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        quickCreatePill("Sidecar", icon: "message-multiple-01") {
                            Task { await state.startNewSidecarThread(preferredPresentation: .inspectorTab) }
                        }
                        quickCreatePill("Terminal", icon: "terminal") {
                            _ = state.openTerminalTab()
                        }
                        quickCreatePill("Review", icon: "edit-02") {
                            state.openReviewTab()
                        }
                        quickCreatePill("Files", icon: "folder-02") {
                            state.openFilesTab()
                        }
                        quickCreatePill("Browser", icon: "globe") {
                            _ = state.openBrowserTab()
                        }
                    }

                    VStack(spacing: 8) {
                        HStack(spacing: 8) {
                            quickCreatePill("Sidecar", icon: "message-multiple-01") {
                                Task { await state.startNewSidecarThread(preferredPresentation: .inspectorTab) }
                            }
                            quickCreatePill("Terminal", icon: "terminal") {
                                _ = state.openTerminalTab()
                            }
                            quickCreatePill("Review", icon: "edit-02") {
                                state.openReviewTab()
                            }
                        }
                        HStack(spacing: 8) {
                            quickCreatePill("Files", icon: "folder-02") {
                                state.openFilesTab()
                            }
                            quickCreatePill("Browser", icon: "globe") {
                                _ = state.openBrowserTab()
                            }
                        }
                    }
                }
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
    }

    private func quickCreatePill(
        _ title: LocalizedStringKey,
        icon: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                HugeIcon(name: icon, size: 12)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .piGlassSurface(
                in: Capsule(),
                interactive: true,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: AppTheme.cardStroke
            )
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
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
/// without swallowing window-close elsewhere.
private struct InspectorCloseShortcutMonitor: View {
    var isEnabled: Bool
    var onCloseTab: () -> Void

    var body: some View {
        ScopedWindowKeyMonitor { event, inside in
            guard isEnabled, inside else { return false }
            let flags = event.modifierFlags
                .intersection(.deviceIndependentFlagsMask)
                .subtracting([.capsLock, .numericPad, .function])
            guard flags == .command, event.charactersIgnoringModifiers?.lowercased() == "w" else {
                return false
            }
            onCloseTab()
            return true
        }
    }
}

// MARK: - Tab bar

struct InspectorTabBar: View {
    @Bindable var state: AppState
    var controller: PiSessionController
    var workspace: InspectorWorkspace

    @State private var draggingTab: InspectorTab?
    @State private var isTabMenuHovered = false
    @State private var isAddMenuHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let dynamicTabs = workspace.dynamicTabs
        HStack(spacing: 0) {
            if !dynamicTabs.isEmpty {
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
                                    badgeCount: badgeCount(for: tab),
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
                                .transition(
                                    tab.sidecarThreadID != nil
                                        ? (reduceMotion ? .opacity : .scale(scale: 0.88).combined(with: .opacity))
                                        : .identity
                                )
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
                        .padding(.leading, 8)
                        .padding(.trailing, 4)
                    }
                    .onChange(of: workspace.activeTab) { _, active in
                        guard let active else { return }
                        withAnimation(.easeInOut(duration: 0.16)) {
                            proxy.scrollTo(active.id, anchor: .center)
                        }
                    }
                }
            } else {
                Spacer(minLength: 0)
            }

            HStack(spacing: 4) {
                addTabMenu
                if !dynamicTabs.isEmpty {
                    tabOverflowMenu(dynamicTabs: dynamicTabs)
                }
            }
            .padding(.leading, 4)
            .padding(.trailing, 8)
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

    private var addTabMenu: some View {
        Menu {
            Button {
                Task { await state.startNewSidecarThread(preferredPresentation: .inspectorTab) }
            } label: {
                Label("Sidecar Chat", huge: "message-multiple-01")
            }

            Button {
                _ = state.openTerminalTab()
            } label: {
                Label("Terminal", huge: "terminal")
            }

            Button {
                state.openReviewTab()
            } label: {
                Label("Review", huge: "edit-02")
            }

            Button {
                state.openFilesTab()
            } label: {
                Label("Files", huge: "folder-02")
            }

            Button {
                _ = state.openBrowserTab()
            } label: {
                Label("Browser", huge: "globe")
            }
        } label: {
            HugeIcon(name: "add-01", size: 13)
                .foregroundStyle(isAddMenuHovered ? Color.primary : Color.secondary)
                .frame(width: 24, height: 24)
                .piGlassSurface(
                    in: Circle(),
                    interactive: true,
                    fallbackFill: isAddMenuHovered ? AppTheme.railSelection : AppTheme.elevated,
                    fallbackStroke: AppTheme.cardStroke.opacity(0.75)
                )
                .contentShape(Circle())
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { isAddMenuHovered = $0 }
        .animation(.easeOut(duration: 0.12), value: isAddMenuHovered)
        .help("New tab (Sidecar, Terminal, Review, Browser)")
        .accessibilityLabel("New tab")
    }

    private func tabOverflowMenu(dynamicTabs: [InspectorTab]) -> some View {
        let activeDynamic: InspectorTab? = workspace.activeTab.flatMap { $0.isPinned ? nil : $0 }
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

    private func badgeCount(for tab: InspectorTab) -> Int {
        guard case .changes = tab else { return 0 }
        return controller.reviewAnnotations.count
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
            guard let overlay = state.sidecarTabOverlay(for: tab.id) else { return nil }
            switch state.sidecarPillStatus(for: overlay.activeThreadID) {
            case .thinking: return Color.accentColor
            case .replyReady: return AppTheme.diffAddedAccent
            case .needsInput: return Color.orange
            case .failed: return AppTheme.diffRemovedAccent
            case .idle: return nil
            }
        }
    }

    private func tabTitle(_ tab: InspectorTab) -> String {
        switch tab {
        case .changes: return L10n.string("Review")
        case .files: return L10n.string("Files")
        case .terminal(let id): return state.inspectorTerminalTitle(for: id)
        case .sidecar(let threadID): return state.sidecarTitle(for: threadID)
        case .subagent(let agentID): return state.subagentTitle(for: agentID)
        case .file(let path): return (path as NSString).lastPathComponent
        case .diff(let path, _): return (path as NSString).lastPathComponent
        case .turnReview: return L10n.string("Review")
        case .tool(let itemId):
            guard let item = state.resolveToolItem(id: itemId, in: controller) else {
                return L10n.string("Tool")
            }
            if item.kind == .toolCall {
                return item.commandText == nil ? (item.toolName ?? L10n.string("Tool")) : L10n.string("Command")
            }
            return item.toolName ?? L10n.string("Tool result")
        case .toolDiff(let itemId, let nestedCallId):
            guard let scoped = state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller) else {
                return L10n.string("Tool Diff")
            }
            if let path = scoped.filePath {
                return (path as NSString).lastPathComponent
            }
            return scoped.actionKind.badgeLabel
        case .browser(let id):
            return state.browserSessions.tab(id: id)?.displayTabTitle ?? L10n.string("Browser")
        case .visualPreview(let id):
            return state.visualArtifact(for: id)?.title ?? L10n.string("Visual Preview")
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
        if case .toolDiff(let itemId, let nestedCallId) = tab {
            return state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)?.actionKind.tabTag
        }
        guard case .diff(_, let source) = tab else { return nil }
        switch source {
        case .workingTree: return nil
        case .staged: return L10n.string("Staged")
        case .sessionWrite: return L10n.string("Session")
        case .branchDiff: return L10n.string("Branch")
        case .commitDiff: return L10n.string("Commit")
        }
    }

    private func tabTooltip(_ tab: InspectorTab) -> String {
        switch tab {
        case .diff(let path, let source):
            return "\(InspectorPathHelper.relativePath(of: path, from: controller.projectPath)) · \(source.label)"
        case .turnReview(let paths, let prompt):
            let names = paths.prefix(4).map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
            let list = paths.count > 4 ? "\(names) …" : names
            if let prompt, !prompt.isEmpty {
                return "\(prompt) · \(list)"
            }
            return list
        case .file(let path):
            return InspectorPathHelper.relativePath(of: path, from: controller.projectPath)
        case .browser(let id):
            if let url = state.browserSessions.tab(id: id)?.currentURL?.absoluteString, url != "about:blank" {
                return url
            }
            return tabTitle(tab)
        case .visualPreview(let id):
            if let artifact = state.visualArtifact(for: id) {
                return "\(artifact.title) · \(artifact.badgeLabel)"
            }
            return tabTitle(tab)
        case .subagent(let agentID):
            return "\(state.subagentTitle(for: agentID)) · \(L10n.string("Read-only"))"
        case .tool:
            return tabTitle(tab)
        case .toolDiff(let itemId, let nestedCallId):
            guard let scoped = state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller) else {
                return tabTitle(tab)
            }
            let target = scoped.filePath.map {
                InspectorPathHelper.relativePath(of: $0, from: controller.projectPath)
            } ?? scoped.actionKind.badgeLabel
            return "\(target) · \(scoped.actionKind.badgeLabel) (\(scoped.toolOriginLabel))"
        case .terminal(let id):
            let key = AppState.inspectorTerminalSessionKey(for: id)
            if let dir = state.terminalSessions.existingSession(for: key)?.currentDirectory, !dir.isEmpty {
                return dir.abbreviatingHomeDirectory
            }
            return tabTitle(tab)
        case .changes, .files, .sidecar:
            return tabTitle(tab)
        }
    }

    private func tabIcon(_ tab: InspectorTab) -> String {
        switch tab {
        case .changes: return "edit-02"
        case .files: return "folder-02"
        case .terminal: return "terminal"
        case .sidecar: return "message-multiple-01"
        case .subagent: return "user-multiple"
        case .file: return "note-01"
        case .diff: return "edit-02"
        case .turnReview: return "file-01"
        case .tool(let itemId):
            guard let item = state.resolveToolItem(id: itemId, in: controller) else { return "wrench-01" }
            return QuietFamily.of(item)?.systemImage ?? "wrench-01"
        case .toolDiff(let itemId, let nestedCallId):
            return state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)?.actionKind.systemImage ?? "edit-02"
        case .browser:
            return "globe"
        case .visualPreview:
            return "magic-wand-01"
        }
    }

    private func tabFileIconPath(_ tab: InspectorTab) -> String? {
        switch tab {
        case .file(let path): return path
        case .diff(let path, _): return path
        case .toolDiff(let itemId, let nestedCallId):
            return state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)?.filePath
        case .changes, .files, .turnReview, .terminal, .sidecar, .subagent, .tool, .browser, .visualPreview: return nil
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
        case .toolDiff(let itemId, let nestedCallId):
            guard let rawPath = state.resolveToolScopedDiff(itemId: itemId, nestedCallId: nestedCallId, in: controller)?.filePath else {
                return nil
            }
            return InspectorPathHelper.absolutePath(for: rawPath, projectPath: controller.projectPath)
        case .changes, .files, .turnReview, .terminal, .sidecar, .subagent, .browser, .visualPreview:
            return nil
        }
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
    var badgeCount: Int = 0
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

    private var sourceBadge: String? { nil }

    private var absolutePath: String? {
        guard case .tool(let itemId) = tab,
              let item = state.resolveToolItem(id: itemId, in: controller),
              let rawPath = item.toolFilePath else { return nil }
        return InspectorPathHelper.absolutePath(for: rawPath, projectPath: controller.projectPath)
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

// MARK: - Files

struct RepoFilesPane: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    @State private var expandedDirectories: Set<String> = []
    @State private var searchQuery = ""
    @State private var showsHiddenFiles = false
    @State private var refreshRevision = 0
    @State private var selectedPreviewFilePath: String?

    private var wrapsTextBinding: Binding<Bool> {
        Binding(
            get: { state.preferences.inspectorTextWrap },
            set: { newValue in
                guard state.preferences.inspectorTextWrap != newValue else { return }
                state.preferences.inspectorTextWrap = newValue
                state.preferences.persist()
            }
        )
    }

    @State private var cachedRepoRoot: String?
    @State private var cachedBadges: [String: RepoFileChangeBadge] = [:]
    @State private var cachedModifiedDirs: Set<String> = []
    @State private var hasResolvedRepo = false

    private var repoSnapshotKey: String {
        "\(controller.projectPath)::\(controller.git.isRepository)::\(controller.git.root ?? "")::\(controller.git.changes.count)::\(controller.git.lastUpdated?.timeIntervalSinceReferenceDate ?? 0)::\(controller.sessionChanges.count)::\(refreshRevision)"
    }

    var body: some View {
        VStack(spacing: 0) {
            if let repoRoot = cachedRepoRoot {
                toolbar

                Rectangle()
                    .fill(AppTheme.cardStroke)
                    .frame(height: 1)

                RepoAllFilesTreeView(
                    state: state,
                    controller: controller,
                    repoRoot: repoRoot,
                    includeHidden: showsHiddenFiles,
                    searchQuery: searchQuery,
                    refreshRevision: refreshRevision,
                    changesByCanonicalPath: cachedBadges,
                    modifiedDirectoryPaths: cachedModifiedDirs,
                    expandedDirectories: $expandedDirectories,
                    selectedPreviewPath: $selectedPreviewFilePath,
                    wrapsText: wrapsTextBinding
                )
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if hasResolvedRepo {
                EmptyStateView(
                    systemImage: "folder-02",
                    title: "No repository available",
                    message: "Open a project directory outside temporary locations to browse its files."
                )
            } else {
                ProgressView()
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AppTheme.background)
        .task(id: repoSnapshotKey) {
            let projectPath = controller.projectPath
            let gitState = controller.git
            let sessionChanges = controller.sessionChanges
            let gitChanges = controller.git.changes
            let computed = await Task.detached(priority: .userInitiated) {
                () -> (repoRoot: String?, badges: [String: RepoFileChangeBadge], modifiedDirs: Set<String>) in
                guard let repoRoot = RepoFileTreePolicy.eligibleRepositoryRoot(
                    projectPath: projectPath,
                    gitState: gitState
                ) else {
                    return (nil, [:], [])
                }
                let badges = Self.buildRepoChangeBadges(
                    repoRoot: repoRoot,
                    projectPath: projectPath,
                    sessionChanges: sessionChanges,
                    gitChanges: gitChanges
                )
                let modifiedDirs = ChangesFileTreeBuilder.modifiedDirectoryPaths(
                    for: badges.keys,
                    repoRoot: repoRoot
                )
                return (repoRoot, badges, modifiedDirs)
            }.value
            guard !Task.isCancelled else { return }
            cachedRepoRoot = computed.repoRoot
            cachedBadges = computed.badges
            cachedModifiedDirs = computed.modifiedDirs
            hasResolvedRepo = true
        }
        .onChange(of: controller.projectPath) { _, _ in
            expandedDirectories.removeAll()
            searchQuery = ""
            selectedPreviewFilePath = nil
            refreshRevision += 1
        }
    }

    private var toolbar: some View {
        HStack(spacing: 6) {
            HStack(spacing: 5) {
                HugeIcon(name: "search-01", size: 11)
                    .foregroundStyle(.tertiary)
                TextField("Filter repository files", text: $searchQuery)
                    .textFieldStyle(.plain)
                    .font(.caption)
                if !searchQuery.isEmpty {
                    Button {
                        searchQuery = ""
                    } label: {
                        HugeIcon(name: "cancel-circle", size: 11)
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.borderless)
                    .help("Clear filter")
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                Capsule()
                    .fill(Color.primary.opacity(0.055))
            )
            .overlay(
                Capsule()
                    .stroke(AppTheme.cardStroke.opacity(0.45), lineWidth: 0.5)
            )

            HStack(spacing: 2) {
                DiffCircularIconButton(
                    iconName: showsHiddenFiles ? "view" : "view-off",
                    iconSize: 12,
                    diameter: 22,
                    isActive: showsHiddenFiles,
                    help: "Show hidden files"
                ) {
                    showsHiddenFiles.toggle()
                }

                if !expandedDirectories.isEmpty && searchQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    DiffCircularIconButton(
                        iconName: "shrink",
                        iconSize: 11,
                        diameter: 22,
                        help: "Collapse all folders"
                    ) {
                        withAnimation(.easeInOut(duration: 0.14)) {
                            expandedDirectories.removeAll()
                        }
                    }
                }

                DiffCircularIconButton(
                    iconName: "refresh",
                    iconSize: 12,
                    diameter: 22,
                    help: "Refresh changes"
                ) {
                    refreshRevision += 1
                    Task { await controller.refreshGit(immediately: true) }
                }
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(AppTheme.elevated)
    }

    private nonisolated static func buildRepoChangeBadges(
        repoRoot: String,
        projectPath: String,
        sessionChanges: [GitFileChange],
        gitChanges: [GitFileChange]
    ) -> [String: RepoFileChangeBadge] {
        var map: [String: RepoFileChangeBadge] = [:]
        let canonicalRoot = RepoFileTreePolicy.canonicalRootNormalized(repoRoot)
        let canonicalProject = RepoFileTreePolicy.canonicalRootNormalized(projectPath)

        func insert(_ changes: [GitFileChange], sourceResolver: (GitFileChange) -> DiffSource) {
            for change in changes {
                guard let eligible = RepoFileTreePolicy.resolveEligibleFilePrecomputed(
                    path: change.path,
                    status: change.status,
                    canonicalRoot: canonicalRoot,
                    canonicalProject: canonicalProject
                ) else { continue }
                map[eligible.canonicalPath] = RepoFileChangeBadge(
                    change: change,
                    preferredSource: sourceResolver(change)
                )
            }
        }

        let gitSource: (GitFileChange) -> DiffSource = { change in
            (change.hasStagedChanges && !change.hasUnstagedChanges) ? .staged : .workingTree
        }

        insert(gitChanges, sourceResolver: gitSource)
        insert(sessionChanges, sourceResolver: { _ in .sessionWrite })
        return map
    }
}

// MARK: - Changes

struct ChangesPane: View {
    @Bindable var state: AppState
    var controller: PiSessionController

    private var wrapsTextBinding: Binding<Bool> {
        Binding(
            get: { state.preferences.inspectorTextWrap },
            set: { newValue in
                guard state.preferences.inspectorTextWrap != newValue else { return }
                state.preferences.inspectorTextWrap = newValue
                state.preferences.persist()
            }
        )
    }

    var body: some View {
        TurnDiffReviewView(
            scope: .workspace,
            controller: controller,
            state: state,
            wrapsText: wrapsTextBinding
        )
        .frame(maxWidth: .infinity, maxHeight: .infinity)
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

    static func normalizedDiffPath(for path: String, projectPath: String) -> String {
        if path.isAbsolutePath {
            let relative = relativePath(of: path, from: projectPath)
            return relative.hasPrefix("~") ? path : relative
        }
        return path
    }
}
