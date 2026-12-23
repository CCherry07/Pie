//
//  RootView.swift
//  PiCode
//
//  Native macOS 27 window shell: `NavigationSplitView` floating Liquid Glass
//  sidebar, native `.toolbar` Liquid Glass capsules, opaque high-contrast detail
//  workspace, and native `.inspector` right panel.
//

import AppKit
import QuartzCore
import SwiftUI

struct RootView: View {
    @Bindable var state: AppState

    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var composerFocusTick = 0
    @State private var sheet: RootSheet?

    @Environment(\.locale) private var locale
    @Environment(\.openWindow) private var openWindow
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = locale
        let _ = state.preferences.appearanceRevision
        NavigationSplitView(columnVisibility: $columnVisibility) {
            SidebarView(
                state: state,
                onOpenPalette: openPalette,
                onOpenSettings: { state.openSettings(tab: state.settingsTab) }
            )
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { newWidth in
                state.updateSidebarWidth(newWidth)
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 268, max: 380)
        } detail: {
            detailPane
                .frame(minWidth: AppState.minCenterColumnWidth, maxWidth: .infinity, maxHeight: .infinity)
                // Opaque high-contrast surface for reading, coding, diffing, and terminal.
                .background(AppTheme.background)
                .navigationTitle(detailNavigationTitle)
                .navigationSubtitle(detailNavigationSubtitle)
                .toolbar {
                    rootToolbarContent
                }
                .overlay {
                    if state.phase == .ready,
                       state.activeController != nil {
                        SidecarFloatingPanelView(state: state, host: .mainPane)
                    }
                }
                .background(
                    SelectionInteractionMonitor(
                        isEnabled: state.phase == .ready
                            && state.activeController != nil
                            && state.preferences.showSelectionActionPill
                            && state.activeQuickAnnotation == nil,
                        registry: state.annotationSurfaces,
                        onAnnotate: { snapshot in
                            state.presentQuickAnnotation(for: snapshot)
                        },
                        onAskSidecar: { snapshot in
                            Task { await state.sendSelection(snapshot, note: nil, to: .sidecar) }
                        },
                        onSendToMain: { snapshot in
                            Task { await state.sendSelection(snapshot, note: nil, to: .main) }
                        }
                    )
                )
                .overlay {
                    if let snapshot = state.activeQuickAnnotation {
                        QuickAnnotationOverlayView(state: state, snapshot: snapshot)
                    }
                }
                .animation(.spring(response: 0.24, dampingFraction: 0.88), value: state.activeQuickAnnotation != nil)
                .overlay(alignment: .bottom) { toast }
                .overlay(alignment: .top) { errorBanner }
        }
        .inspector(isPresented: inspectorPresentedBinding) {
            let inspectorMaxWidth = max(AppState.minInspectorWidth, state.currentInspectorMaxWidthCap)
            InspectorView(state: state)
                .onGeometryChange(for: CGFloat.self) { proxy in
                    proxy.size.width
                } action: { newWidth in
                    state.recordMeasuredInspectorWidth(newWidth)
                }
                .background(
                    InspectorSplitWidthSync(
                        inspector: state.inspector,
                        expandRevision: state.splitDiffExpandRevision,
                        targetWidth: state.inspectorExpandTargetWidth
                    )
                )
                .inspectorColumnWidth(
                    min: AppState.minInspectorWidth,
                    ideal: min(max(state.inspectorPreferredWidth, AppState.minInspectorWidth), inspectorMaxWidth),
                    max: inspectorMaxWidth
                )
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { newWidth in
            state.updateWindowWidth(newWidth)
        }
        .onAppear {
            state.sceneRouter.registerOpenWindow(openWindow)
            columnVisibility = state.isSidebarVisible ? .all : .detailOnly
            if state.consumePendingComposerFocus() {
                composerFocusTick += 1
            }
        }
        .onChange(of: state.isSidebarVisible) { _, visible in
            let desired: NavigationSplitViewVisibility = visible ? .all : .detailOnly
            if columnVisibility != desired {
                withAnimation(InspectorCoordinator.tabTransitionAnimation(reduceMotion: reduceMotion)) {
                    columnVisibility = desired
                }
            }
        }
        .onChange(of: columnVisibility) { _, visibility in
            let visible = (visibility != .detailOnly)
            if state.isSidebarVisible != visible {
                state.isSidebarVisible = visible
                state.clampInspectorWidth()
            }
        }
        .onChange(of: state.selectedSessionKey) { _, _ in
            if state.consumePendingComposerFocus() {
                composerFocusTick += 1
            }
        }
        .sheet(isPresented: Binding(
            get: { state.isOnboardingPresented && state.phase.isReady },
            set: { state.isOnboardingPresented = $0 }
        )) {
            VStack(spacing: 0) {
                PiSetupView(state: state)
                Divider()
                HStack {
                    Spacer()
                    Button("Done") {
                        state.isOnboardingPresented = false
                    }
                    .keyboardShortcut(.cancelAction)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
            }
            .frame(minWidth: 560, idealWidth: 640, minHeight: 480, idealHeight: 580)
        }
        .task {
            if state.phase == .starting { await state.launch() }
            #if DEBUG
            Task { await DebugRenderBench.runIfRequested(state: state) }
            if let wanted = ProcessInfo.processInfo.environment["PICODE_OPEN_SESSION"] {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                for _ in 0..<80 {
                    if let session = state.projects.lazy.flatMap(\.sessions)
                        .first(where: { $0.filePath?.hasSuffix(wanted) == true || $0.sessionId == wanted }) {
                        await state.open(session: session)
                        break
                    }
                    try? await Task.sleep(nanoseconds: 250_000_000)
                }
            }
            if ProcessInfo.processInfo.environment["PICODE_SNAPSHOT_ACTION"] == "newChat" {
                if let project = state.projects.first?.path {
                    await state.startNewSession(projectPath: project)
                }
            }
            #endif
        }
        .onDisappear {
            state.isInspectorVisible = false
            state.isNotificationsVisible = false
        }
        .onChange(of: state.commandTick) { _, _ in
            if let command = state.lastCommand { perform(command) }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case .palette:
                CommandPaletteView(state: state) { command in
                    self.sheet = nil
                    perform(command)
                }
            case .rename(let current):
                RenameSessionSheet(state: state, session: nil, currentName: current) { self.sheet = nil }
            case .renameChat(let session):
                RenameSessionSheet(state: state, session: session, currentName: session.displayName) { self.sheet = nil }
            case .compact:
                CompactSessionSheet(state: state) { self.sheet = nil }
            case .fork:
                ForkSessionSheet(state: state) { self.sheet = nil }
            case .delete(let session):
                DeleteSessionSheet(state: state, session: session) { self.sheet = nil }
            case .projectSettings(let project):
                ProjectSettingsSheet(state: state, project: project) { self.sheet = nil }
            case .deleteProject(let project):
                DeleteProjectSheet(state: state, project: project) { self.sheet = nil }
            case .createProject:
                CreateProjectSheet(state: state) { self.sheet = nil }
            case .workspaceEditor(let request):
                WorkspaceEditorSheet(state: state, request: request) { self.sheet = nil }
            case .newWorktree(let project):
                NewWorktreeSessionSheet(state: state, project: project) { self.sheet = nil }
            case .removeWorktree(let session):
                RemoveWorktreeSheet(state: state, session: session) { self.sheet = nil }
            case .restoreCheckpoint(let pending):
                RestoreCheckpointSheet(state: state, pending: pending) { self.sheet = nil }
            case .gitCommitPush:
                if let controller = state.activeController {
                    GitCommitPushPRSheet(state: state, controller: controller) { self.sheet = nil }
                }
            case .workOnPR(let project):
                WorkOnPRSheet(state: state, project: project) { self.sheet = nil }
            case .projectScripts(let project):
                ProjectScriptsSheet(state: state, project: project) { self.sheet = nil }
            }
        }
        .onChange(of: state.pendingNewWorktreeProject) { _, project in
            guard let project else { return }
            state.pendingNewWorktreeProject = nil
            sheet = .newWorktree(project)
        }
        .onChange(of: state.pendingWorktreeCleanup) { _, session in
            guard let session else { return }
            state.pendingWorktreeCleanup = nil
            sheet = .removeWorktree(session)
        }
        .onChange(of: state.pendingCheckpointRestore) { _, pending in
            guard let pending else { return }
            state.pendingCheckpointRestore = nil
            sheet = .restoreCheckpoint(pending)
        }
        .onChange(of: state.pendingWorkOnPRProject) { _, project in
            guard let project else { return }
            state.pendingWorkOnPRProject = nil
            sheet = .workOnPR(project)
        }
        .onChange(of: state.pendingProjectScriptsProject) { _, project in
            guard let project else { return }
            state.pendingProjectScriptsProject = nil
            sheet = .projectScripts(project)
        }
        .onChange(of: state.pendingProjectSettings) { _, project in
            guard let project else { return }
            state.pendingProjectSettings = nil
            sheet = .projectSettings(project)
        }
        .onChange(of: state.pendingWorkspaceEditor) { _, request in
            guard let request else { return }
            state.pendingWorkspaceEditor = nil
            sheet = .workspaceEditor(request)
        }
        .onChange(of: state.pendingProjectDeletion) { _, project in
            guard let project else { return }
            state.pendingProjectDeletion = nil
            sheet = .deleteProject(project)
        }
        .onChange(of: state.pendingSessionRename) { _, session in
            guard let session else { return }
            state.pendingSessionRename = nil
            sheet = .renameChat(session)
        }
        .overlay { ExtensionDialogHost(state: state) }
        .alert(
            "Legacy v3 session",
            isPresented: Binding(
                get: { state.legacyV3Notice != nil },
                set: { if !$0 { state.legacyV3Notice = nil } }
            ),
            presenting: state.legacyV3Notice
        ) { notice in
            Button("New v4 session") {
                let projectPath = notice.session.cwd
                state.legacyV3Notice = nil
                Task { await state.startNewSession(projectPath: projectPath) }
            }
            .keyboardShortcut(.defaultAction)
            Button("Dismiss", role: .cancel) {
                state.legacyV3Notice = nil
            }
        } message: { notice in
            Text("“\(notice.session.displayName)” uses the legacy v3 format, which pi-rs cannot resume. The file remains untouched on disk. Start a new v4 session to continue working in this project.")
        }
        .alert(
            "Unsaved changes",
            isPresented: Binding(
                get: { state.pendingDirtyClose != nil },
                set: { if !$0 { state.handleDirtyCloseAlertDismissed() } }
            ),
            presenting: state.pendingDirtyClose
        ) { pending in
            Button("Save") {
                state.confirmDirtyCloseSave(pending)
            }
            .keyboardShortcut(.defaultAction)
            Button("Discard Changes", role: .destructive) {
                state.confirmDirtyCloseDiscard(pending)
            }
            Button("Cancel", role: .cancel) {
                state.cancelDirtyClose()
            }
        } message: { pending in
            Text("“\(pending.fileName)” has unsaved changes. Save before closing this tab?")
        }
    }

    private var activeWorktreeSessionCandidate: SessionRef? {
        if let active = fallbackDeletionCandidate, active.isWorktreeSession {
            return active
        }
        if let controller = state.activeController,
           let wt = controller.worktreeIdentity {
            return SessionRef(
                id: controller.sessionId ?? wt.worktreePath,
                sessionId: controller.sessionId,
                filePath: controller.sessionFile,
                name: controller.sessionName,
                cwd: wt.worktreePath,
                createdAt: Date(),
                updatedAt: Date(),
                messageCount: 0,
                firstUserMessage: nil,
                parentSession: nil,
                isEphemeral: controller.sessionFile == nil,
                harnessID: controller.harness.id,
                mainRepositoryRoot: wt.mainRepositoryRoot,
                worktreeBranch: wt.branch
            )
        }
        return nil
    }

    private var sidecarToolbarHelp: LocalizedStringKey {
        if state.sidecarPresentation == .hidden,
           state.isInspectorPresentedInDetail,
           !state.isNotificationsVisible,
           let activeTabID = state.activeInspectorWorkspace.activeTab?.id,
           let tabOverlay = state.sidecarTabOverlay(for: activeTabID) {
            return tabOverlay.presentation == .dockedFloating
                ? "Minimize Sidecar (⌥⌘L)"
                : "Expand Sidecar (⌥⌘L)"
        }
        switch state.sidecarPresentation {
        case .hidden:
            return "Show Sidecar (⌥⌘L)"
        case .minimizedPill:
            return "Expand Sidecar (⌥⌘L)"
        case .dockedFloating, .poppedOutWindow:
            return "Minimize Sidecar (⌥⌘L)"
        case .inspectorTab:
            return state.isActiveSidecarDisplayedOnScreen
                ? "Minimize Sidecar (⌥⌘L)"
                : "Show Sidecar (⌥⌘L)"
        }
    }

    private func openPalette() {
        state.openPalette()
        sheet = .palette
    }

    // MARK: - Inspector binding

    private var inspectorPresentedBinding: Binding<Bool> {
        Binding(
            get: { state.isInspectorPresentedInDetail },
            set: { newValue in
                guard state.phase == .ready else { return }
                state.setInspectorVisible(newValue)
            }
        )
    }

    // MARK: - Navigation title & native toolbar

    private var detailNavigationTitle: String {
        if state.phase == .ready, let controller = state.activeController {
            return headerTitle(for: controller)
        }
        return "PiCode"
    }

    private var detailNavigationSubtitle: String {
        guard state.phase == .ready, let controller = state.activeController else {
            return ""
        }
        let title = headerTitle(for: controller)
        let project = controller.projectName
        let branch = controller.git.branch?.trimmingCharacters(in: .whitespacesAndNewlines)
        let hasDistinctProject = !project.isEmpty && project != title
        let hasBranch = branch?.isEmpty == false

        switch (hasDistinctProject, hasBranch) {
        case (true, true):
            return "\(project) · \(branch!)"
        case (true, false):
            return project
        case (false, true):
            return branch!
        case (false, false):
            return ""
        }
    }

    /// The conversation's own title when it has one — its name, else the opening
    /// message the sidebar shows — and the project's name only before either exists.
    private func headerTitle(for controller: PiSessionController) -> String {
        if let name = controller.sessionName, !name.trimmingCharacters(in: .whitespaces).isEmpty {
            return name
        }
        if let session = fallbackDeletionCandidate, session.isNamed || session.firstUserMessage?.isEmpty == false {
            return session.displayName
        }
        return controller.projectName
    }

    @ToolbarContentBuilder
    private var rootToolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                Task { await state.goBack() }
            } label: {
                HugeIcon(name: "arrow-left-01", size: 15)
            }
            .disabled(!state.canGoBack)
            .help("Back")
            .accessibilityLabel("Back")

            Button {
                Task { await state.goForward() }
            } label: {
                HugeIcon(name: "arrow-right-01", size: 15)
            }
            .disabled(!state.canGoForward)
            .help("Forward")
            .accessibilityLabel("Forward")
        }

        if state.phase == .ready && state.activeController != nil {
            ToolbarItemGroup(placement: .primaryAction) {
                SessionHeaderMenu(
                    isPinned: fallbackDeletionCandidate?.isPinned ?? false,
                    onCommand: perform,
                    onTogglePin: {
                        if let session = fallbackDeletionCandidate { state.togglePin(session: session) }
                    }
                )
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    state.toggleBrowser()
                } label: {
                    HugeIcon(name: "globe", size: 15)
                        .foregroundStyle((state.isBrowserTabActiveInInspector || state.poppedOutBrowserTabID != nil) ? AppTheme.accent : Color.primary)
                }
                .help(LocalizedStringKey("Toggle Browser (⌥⌘B)"))
                .accessibilityLabel(LocalizedStringKey("Toggle Browser (⌥⌘B)"))

                if state.canOpenSidecarForActiveSession {
                    Button {
                        state.toggleSidecar()
                    } label: {
                        HugeIcon(name: "message-multiple-01", size: 15)
                            .foregroundStyle(state.isActiveSidecarDisplayedOnScreen ? AppTheme.accent : Color.primary)
                            .overlay(alignment: .topTrailing) {
                                if state.anySidecarBusyForActiveSession {
                                    Circle()
                                        .fill(AppTheme.accent)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 2, y: -2)
                                } else if state.anySidecarAttentionForActiveSession {
                                    Circle()
                                        .fill(Color.orange)
                                        .frame(width: 6, height: 6)
                                        .offset(x: 2, y: -2)
                                }
                            }
                    }
                    .help(sidecarToolbarHelp)
                    .accessibilityLabel(sidecarToolbarHelp)
                }

                Button {
                    state.toggleNotifications()
                } label: {
                    HugeIcon(name: "notification-01", size: 15)
                        .overlay(alignment: .topTrailing) {
                            if state.unreadNotificationCount > 0 {
                                Circle()
                                    .fill(Color.red)
                                    .frame(width: 6, height: 6)
                                    .offset(x: 2, y: -2)
                            }
                        }
                }
                .help(state.isShowingNotifications ? LocalizedStringKey("Hide notifications") : LocalizedStringKey("Show notifications"))
                .accessibilityLabel(state.unreadNotificationCount > 0
                    ? LocalizedStringKey("Notifications, \(state.unreadNotificationCount) unread")
                    : LocalizedStringKey("Notifications"))

                Button {
                    state.toggleInspector()
                } label: {
                    HugeIcon(name: "layout-align-right", size: 15)
                }
                .help(state.isInspectorVisible ? "Hide the inspector (⌥⌘I)" : "Show the inspector (⌥⌘I)")
                .accessibilityLabel(state.isInspectorVisible ? "Hide the inspector (⌥⌘I)" : "Show the inspector (⌥⌘I)")
            }
        }
    }

    // MARK: - Detail pane

    @ViewBuilder
    private var detailPane: some View {
        detail
    }

    @ViewBuilder
    private var detail: some View {
        switch state.phase {
        case .starting:
            LaunchingView()
        case .needsPi:
            PiSetupView(state: state)
        case .ready:
            if let controller = state.activeController {
                VStack(spacing: 0) {
                    SessionView(state: state, controller: controller, composerFocusTick: composerFocusTick)
                    if state.isTerminalVisible {
                        TerminalPanel(state: state, controller: controller)
                            .transition(terminalPanelTransition)
                    }
                }
                .clipped()
            } else {
                WelcomeView(state: state)
            }
        }
    }

    private var terminalPanelTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .move(edge: .bottom).combined(with: .opacity)
    }

    private func toggleSidebar() {
        withAnimation(InspectorCoordinator.tabTransitionAnimation(reduceMotion: reduceMotion)) {
            state.isSidebarVisible.toggle()
            state.clampInspectorWidth()
        }
    }

    // MARK: - Overlays

    @ViewBuilder
    private var toast: some View {
        if let toast = state.toast {
            HStack(spacing: 10) {
                Text(toast)
                    .font(.callout)
                if let action = state.toastAction {
                    Button(action.title) {
                        let perform = action.perform
                        state.dismissToast()
                        perform()
                    }
                    .buttonStyle(.borderless)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(AppTheme.accent)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .piGlassSurface(
                in: Capsule(),
                interactive: state.toastAction != nil,
                fallbackFill: AppTheme.elevated,
                fallbackStroke: AppTheme.cardStroke
            )
            .padding(.bottom, 18)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }

    @ViewBuilder
    private var errorBanner: some View {
        if let message = state.errorBanner {
            BannerView(
                level: .error,
                title: "Something went wrong",
                verbatimMessage: message,
                onDismiss: { state.errorBanner = nil }
            )
            .padding(.top, 8)
            .frame(maxWidth: 620)
        }
    }

    // MARK: - Command dispatch

    private func perform(_ command: PaletteCommand) {
        let controller = state.activeController
        switch command {
        case .newSession:
            Task { await state.newChatInCurrentProject() }

        case .newWorktreeSession:
            Task { await state.newWorktreeChatInCurrentProject() }

        case .removeWorktree:
            if let session = state.pendingWorktreeCleanup ?? activeWorktreeSessionCandidate {
                state.pendingWorktreeCleanup = nil
                sheet = .removeWorktree(session)
            } else {
                state.showToast(L10n.string("The active session is not running in a linked Git worktree."))
            }

        case .gitCommitPush:
            guard let controller, controller.git.isRepository else {
                state.showToast(L10n.string("Open a Git repository session to commit or create a pull request."))
                return
            }
            sheet = .gitCommitPush

        case .workOnPR:
            if let project = state.selectedProject {
                sheet = .workOnPR(project)
            } else {
                state.showToast(L10n.string("Select a Git project first."))
            }

        case .createProject:
            sheet = .createProject
        case .createWorkspace:
            sheet = .workspaceEditor(PendingWorkspaceEditor(openAfterSave: true))

        case .addProject:
            Task { await state.addProject() }

        case .deleteProject:
            guard let project = state.selectedProject else { return }
            sheet = .deleteProject(project)

        case .refreshSessions:
            Task { await state.refreshIndex() }

        case .renameSession:
            guard let controller else { return }
            sheet = .rename(controller.sessionName ?? controller.displayTitle)
        case .cloneSession:
            Task { await controller?.cloneSession() }

        case .forkLatest:
            guard controller != nil else { return }
            sheet = .fork

        case .compactContext:
            Task { await controller?.compact() }

        case .compactWithInstructions:
            sheet = .compact

        case .exportSession:
            Task { await exportSession(controller) }

        case .deleteSession:
            guard let session = state.sessionPendingDeletion ?? fallbackDeletionCandidate else { return }
            state.sessionPendingDeletion = nil
            if state.preferences.confirmBeforeDeletingSessions {
                sheet = .delete(session)
            } else {
                state.delete(session: session)
            }

        case .focusComposer:
            if state.consumePendingComposerFocus() {
                composerFocusTick += 1
            } else if let snapshot = state.captureActiveSelection(), !snapshot.source.isDiff {
                state.presentQuickAnnotation(for: snapshot)
            } else {
                composerFocusTick += 1
            }

        case .findInConversation:
            state.requestTranscriptFind()

        case .jumpToNextAttentionSession:
            Task { await state.jumpToNextAttentionSession() }

        case .toggleDictation:
            state.toggleSpeechDictation()

        case .runProjectScript:
            if let project = state.selectedProject {
                sheet = .projectScripts(project)
            } else if let mainPath = controller?.mainProjectPath,
                      let project = state.project(for: mainPath) {
                sheet = .projectScripts(project)
            } else {
                state.showToast(L10n.string("Select a project first to run project scripts."))
            }

        case .interrupt:
            Task { await controller?.interrupt() }

        case .pauseRun:
            if let controller, controller.supportsSuspend {
                Task { await controller.pause() }
            } else {
                state.showToast(L10n.string("The connected Pi runtime does not support cooperative pause."))
            }

        case .resumeRun:
            Task { await controller?.resumeOrContinue() }

        case .abortRun:
            Task { await controller?.abort() }

        case .cycleModel:
            Task { await controller?.cycleModel() }

        case .cycleThinkingLevel:
            Task { await controller?.cycleThinkingLevel() }

        case .cyclePermissionMode:
            if let controller, controller.supportsPermissions {
                Task { await controller.cyclePermissionMode() }
            } else {
                state.showToast(L10n.string("The connected Pi runtime does not support interactive permission modes."))
            }

        case .toggleInspector:
            state.toggleInspector()

        case .openSessionInfo:
            state.openSessionInfoTab()

        case .toggleTerminal:
            state.toggleTerminal()

        case .toggleBrowser:
            state.toggleBrowser()

        case .newBrowserTab:
            _ = state.openBrowserTab()

        case .toggleSidebar:
            toggleSidebar()

        case .toggleSidecar:
            state.toggleSidecar()

        case .askSidecar:
            if let snapshot = state.captureActiveSelection() {
                Task { await state.sendSelection(snapshot, note: nil, to: .sidecar) }
            } else if NSApp.keyWindow?.identifier?.rawValue == SidecarWindowScene.id {
                Task {
                    _ = await state.startNewSidecarThread(
                        preferredPresentation: .poppedOutWindow,
                        focusComposer: true
                    )
                }
            } else {
                let origin = state.inferredSidecarTriggerOrigin()
                Task { _ = await state.startNewSidecarThread(origin: origin, focusComposer: true) }
            }

        case .copyTranscript:
            guard let controller else { return }
            state.copyToPasteboard(TranscriptExporter.plainText(controller.items))

        case .copyLastResponse:
            guard let controller else { return }
            if let text = controller.lastAssistantText, !text.isEmpty {
                state.copyToPasteboard(text)
            } else if let text = controller.items.last(where: { $0.kind == .assistant })?.text {
                state.copyToPasteboard(text)
            }

        case .openInTerminal:
            let path = controller?.projectPath ?? state.selectedProjectPath
            if let path { state.openTerminal(at: path) }

        case .openInVSCode:
            let path = controller?.projectPath ?? state.selectedProjectPath
            if let path { openProjectInVSCode(path) }

        case .revealInFinder:
            let path = controller?.projectPath ?? state.selectedProjectPath
            if let path { WorkspaceLauncher.reveal(path) }

        case .revealPiDirectory:
            let sessions = PiPaths.sessionsDirectory
            try? FileManager.default.createDirectory(at: sessions, withIntermediateDirectories: true)
            WorkspaceLauncher.reveal(PiPaths.agentDirectory.path)

        case .openSettings:
            state.openSettings(tab: state.settingsTab)

        case .appearanceSettings:
            state.openSettings(tab: .appearance)

        case .featuresSettings:
            state.openSettings(tab: .features)

        case .mcpSettings:
            state.openSettings(tab: .mcp)

        case .skillsSettings:
            state.openSettings(tab: .skills)

        case .pluginsSettings:
            state.openSettings(tab: .plugins)

        case .projectsSettings:
            state.openSettings(tab: .projects)

        case .gitSettings:
            state.openSettings(tab: .git)

        case .permissionsSettings:
            state.openSettings(tab: .permissions)

        case .providersSettings:
            state.openSettings(tab: .providers)

        case .usageBudgetSettings:
            state.openSettings(tab: .usageBudget)

        case .packages:
            state.openSettings(tab: .plugins)

        case .showPiSetup:
            state.isOnboardingPresented = true

        case .checkForPiUpdates:
            Task {
                await state.launch()
                if let installation = state.installation {
                    state.showToast(L10n.string("Pi \(installation.version) at \(installation.displayPath)"))
                }
            }
        }
    }

    /// The session a menu-driven delete applies to when no row was right-clicked.
    private var fallbackDeletionCandidate: SessionRef? {
        guard let sessionFile = state.activeController?.sessionFile else { return nil }
        return state.selectedProject?.sessions.first { $0.filePath == sessionFile }
    }

    private func openProjectInVSCode(_ path: String) {
        if !WorkspaceLauncher.openInVSCode(at: path) {
            state.showToast(L10n.string("Visual Studio Code isn't installed. Open the folder with another editor."))
        }
    }

    private func exportSession(_ controller: PiSessionController?) async {
        guard let controller else { return }
        let suggested = "\(controller.displayTitle.replacingOccurrences(of: "/", with: "-")).html"
        guard let path = WorkspaceLauncher.chooseSaveLocation(suggestedName: suggested, allowedType: "html") else { return }
        if let output = await controller.exportHTML(to: path) {
            state.showToast(L10n.string("Exported to \(output.abbreviatingHomeDirectory)"))
        }
    }
}

/// Synchronizes an already-open native SwiftUI `.inspector` column to at least
/// `targetWidth` when Split Diff requests extra width, using standard public
/// `NSSplitView` divider positioning so users remain free to drag narrower later.
private struct InspectorSplitWidthSync: NSViewRepresentable {
    var inspector: InspectorCoordinator
    var expandRevision: Int
    var targetWidth: CGFloat

    @MainActor
    final class Coordinator {
        var lastHandledRevision = 0
        var didConfigureHoldingPriority = false
        weak var inspector: InspectorCoordinator?
        weak var hostView: NSView?
        weak var cachedInspectorItem: NSSplitViewItem?
        weak var cachedSplitView: NSSplitView?

        func resolveSplitViewItemIfNeeded(from view: NSView) -> NSSplitViewItem? {
            if let cached = cachedInspectorItem {
                return cached
            }
            var responder: NSResponder? = view
            while let current = responder {
                if let splitVC = current as? NSSplitViewController,
                   let inspectorItem = splitVC.splitViewItems.last,
                   view.isDescendant(of: inspectorItem.viewController.view) {
                    cachedInspectorItem = inspectorItem
                    cachedSplitView = splitVC.splitView
                    return inspectorItem
                }
                responder = current.nextResponder
            }
            return nil
        }

        func configureInspectorItem(from view: NSView, maxWidthCap: CGFloat) -> Bool {
            guard let inspectorItem = resolveSplitViewItemIfNeeded(from: view) else {
                return false
            }
            let targetPriority = NSLayoutConstraint.Priority(260)
            if inspectorItem.holdingPriority < targetPriority {
                inspectorItem.holdingPriority = targetPriority
            }
            applyMaxThickness(maxWidthCap, to: inspectorItem)
            return true
        }

        func applyMaxThickness(_ maxWidthCap: CGFloat, to explicitItem: NSSplitViewItem? = nil) {
            let item = explicitItem ?? hostView.flatMap { resolveSplitViewItemIfNeeded(from: $0) }
            guard let item else { return }
            let clampedMax = max(AppState.minInspectorWidth, maxWidthCap)
            if abs(item.maximumThickness - clampedMax) > 0.5 {
                item.maximumThickness = clampedMax
            }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.isHidden = true
        context.coordinator.hostView = view
        bindMaxThicknessCallback(context: context)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.hostView = nsView
        bindMaxThicknessCallback(context: context)

        if !context.coordinator.didConfigureHoldingPriority {
            let coordinator = context.coordinator
            let inspector = self.inspector
            DispatchQueue.main.async { [weak nsView, weak coordinator, weak inspector] in
                guard let nsView, let coordinator, let inspector else { return }
                if coordinator.configureInspectorItem(from: nsView, maxWidthCap: inspector.currentMaxWidthCap) {
                    coordinator.didConfigureHoldingPriority = true
                }
            }
        } else {
            context.coordinator.applyMaxThickness(inspector.currentMaxWidthCap)
        }

        guard expandRevision != context.coordinator.lastHandledRevision else { return }
        context.coordinator.lastHandledRevision = expandRevision
        DispatchQueue.main.async { [weak nsView] in
            guard let nsView else { return }
            Self.expandInspectorIfNeeded(from: nsView, targetWidth: targetWidth)
        }
        // Retry once after NavigationSplitView sidebar-collapse animation settles on narrow windows.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) { [weak nsView] in
            guard let nsView else { return }
            Self.expandInspectorIfNeeded(from: nsView, targetWidth: targetWidth)
        }
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.inspector?.onSyncMaxWidthCap = nil
        coordinator.inspector = nil
        coordinator.hostView = nil
        coordinator.cachedInspectorItem = nil
        coordinator.cachedSplitView = nil
    }

    private func bindMaxThicknessCallback(context: Context) {
        let coordinator = context.coordinator
        if coordinator.inspector !== inspector {
            coordinator.inspector?.onSyncMaxWidthCap = nil
            coordinator.inspector = inspector
        }
        inspector.onSyncMaxWidthCap = { [weak coordinator] maxWidthCap in
            coordinator?.applyMaxThickness(maxWidthCap)
        }
    }

    @MainActor
    private static func expandInspectorIfNeeded(from view: NSView, targetWidth: CGFloat) {
        var candidate: NSView? = view.superview
        while let current = candidate {
            if let splitView = current as? NSSplitView,
               splitView.isVertical,
               splitView.arrangedSubviews.count >= 2,
               let trailing = splitView.arrangedSubviews.last,
               view.isDescendant(of: trailing) {
                if trailing.frame.width > 1, trailing.frame.width < targetWidth - 0.5 {
                    let dividerIndex = splitView.arrangedSubviews.count - 2
                    let desiredDividerPos = max(0, splitView.bounds.width - targetWidth - splitView.dividerThickness)
                    if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
                        splitView.setPosition(desiredDividerPos, ofDividerAt: dividerIndex)
                    } else {
                        NSAnimationContext.runAnimationGroup { context in
                            context.duration = 0.24
                            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                            context.allowsImplicitAnimation = true
                            splitView.setPosition(desiredDividerPos, ofDividerAt: dividerIndex)
                            splitView.layoutSubtreeIfNeeded()
                        }
                    }
                }
                return
            }
            candidate = current.superview
        }
    }
}

/// Sheets that need a value or an action from the current session.
enum RootSheet: Identifiable {
    case palette
    case rename(String)
    case renameChat(SessionRef)
    case compact
    case fork
    case delete(SessionRef)
    case projectSettings(ProjectGroup)
    case deleteProject(ProjectGroup)
    case createProject
    case workspaceEditor(PendingWorkspaceEditor)
    case newWorktree(ProjectGroup)
    case removeWorktree(SessionRef)
    case restoreCheckpoint(AppState.PendingCheckpointRestore)
    case gitCommitPush
    case workOnPR(ProjectGroup)
    case projectScripts(ProjectGroup)

    var id: String {
        switch self {
        case .palette: return "palette"
        case .rename: return "rename"
        case .renameChat(let session): return "rename-\(session.id)"
        case .compact: return "compact"
        case .fork: return "fork"
        case .delete(let session): return "delete-\(session.id)"
        case .projectSettings(let project): return "project-settings-\(project.id)"
        case .deleteProject(let project): return "delete-project-\(project.id)"
        case .createProject: return "create-project"
        case .workspaceEditor(let req): return "workspace-editor-\(req.id.uuidString)"
        case .newWorktree(let project): return "new-worktree-\(project.id)"
        case .removeWorktree(let session): return "remove-worktree-\(session.id)"
        case .restoreCheckpoint(let pending): return "restore-checkpoint-\(pending.id.uuidString)"
        case .gitCommitPush: return "git-commit-push"
        case .workOnPR(let project): return "work-on-pr-\(project.id)"
        case .projectScripts(let project): return "project-scripts-\(project.id)"
        }
    }
}

#if DEBUG
#Preview("Workspace · 简体中文") {
    PreviewHost(state: PreviewFixtures.makeAppState(language: .simplifiedChinese)) { state in
        RootView(state: state)
    }
    .frame(width: 1280, height: 800)
}

#Preview("Workspace · English") {
    PreviewHost(state: PreviewFixtures.makeAppState(language: .english)) { state in
        RootView(state: state)
    }
    .frame(width: 1280, height: 800)
}
#endif
