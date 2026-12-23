//
//  PiCodeApp.swift
//  PiCode
//
//  A native macOS client for Pi Coding Agent.
//
//  PiCode is not a fork of Pi and does not reimplement its agent loop. It hosts
//  the user's own `pi` binary over Pi's documented RPC mode and renders the
//  result with native AppKit/SwiftUI surfaces.
//

import AppKit
import SwiftUI
import UserNotifications

@MainActor
final class PiCodeAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    weak var state: AppState?
    /// Cleanup hook invoked during app termination (e.g. Task 9 terminal sessions).
    var onWillTerminate: (() -> Void)?
    private var pendingNotificationControllerKey: String?

    func attach(state: AppState) {
        self.state = state
        if let key = pendingNotificationControllerKey {
            pendingNotificationControllerKey = nil
            state.handleNotificationSelection(controllerKey: key)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        state?.preferences.syncApplicationAppearance()
        guard SystemNotificationService.isNotificationCenterAvailable else { return }
        SystemNotificationService.registerCategoriesIfAvailable()
        UNUserNotificationCenter.current().delegate = self
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .sound, .list])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let userInfo = response.notification.request.content.userInfo
        let controllerKey = userInfo[SystemNotificationService.controllerKeyUserInfoKey] as? String
        let requestID = userInfo[SystemNotificationService.requestIDUserInfoKey] as? String
        let actionID = response.actionIdentifier

        if let controllerKey, let requestID,
           actionID == SystemNotificationService.allowOnceActionID || actionID == SystemNotificationService.rejectActionID {
            let allow = (actionID == SystemNotificationService.allowOnceActionID)
            Task { @MainActor [weak self] in
                guard let self, let state = self.state else { return }
                state.handleNotificationPermissionAction(
                    controllerKey: controllerKey,
                    requestID: requestID,
                    allow: allow
                )
            }
            completionHandler()
            return
        }

        if let controllerKey {
            Task { @MainActor [weak self] in
                guard let self else { return }
                if let state = self.state {
                    state.sceneRouter.showMainWindow()
                    state.handleNotificationSelection(controllerKey: controllerKey)
                } else {
                    NSApp.activate()
                    if let window = NSApp.windows.first(where: { $0.canBecomeMain }) {
                        if window.isMiniaturized { window.deminiaturize(nil) }
                        window.makeKeyAndOrderFront(nil)
                    }
                    self.pendingNotificationControllerKey = controllerKey
                }
            }
        }
        completionHandler()
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let state else { return .terminateNow }
        let dirtyBuffers = state.sharedDocuments.allDirtyBuffers()
        guard !dirtyBuffers.isEmpty else { return .terminateNow }

        let message: String
        let detail: String
        if dirtyBuffers.count == 1 {
            let name = (dirtyBuffers[0].canonicalPath as NSString).lastPathComponent
            message = L10n.string("Unsaved changes")
            detail = L10n.string("“\(name)” has unsaved changes. Save before quitting?")
        } else {
            message = L10n.string("You have \(dirtyBuffers.count) unsaved files")
            let summary = DirtyBufferGuard.fileListSummary(for: dirtyBuffers)
            detail = L10n.string("Save changes to \(summary) before quitting?")
        }
        let mayTerminate = DirtyBufferGuard.confirmAndResolve(
            buffers: dirtyBuffers,
            in: state.sharedDocuments,
            message: message,
            informativeText: detail,
            onError: { [weak state] error in state?.present(error: error) }
        )
        return mayTerminate ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        onWillTerminate?()
        state?.speechDictation.stop()
        state?.flushPersistence()
        state?.terminalSessions.stopAll()
        state?.browserSessions.stopAll()
        state?.stopAllSessions()
    }
}

@main
struct PiCodeApp: App {
    @NSApplicationDelegateAdaptor(PiCodeAppDelegate.self) private var appDelegate
    @State private var state: AppState?
    private let shortcutsManager = GlobalShortcutsManager()

    private static let isRunningUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    init() {
        LocalMacRuntimeBootstrap.ensureRegistered()
        if Self.isRunningUnitTests {
            _state = State(initialValue: nil)
            return
        }
        let appState = AppState()
        _state = State(initialValue: appState)
        appDelegate.attach(state: appState)
        shortcutsManager.install(state: appState)
        #if DEBUG
        DebugSnapshot.scheduleIfRequested()
        DebugScrollBench.scheduleIfRequested()
        #endif
    }

    var body: some Scene {
        let _ = state?.preferences.effectiveLocale
        let _ = state?.preferences.appearanceRevision
        Window("Pie", id: MainWindowScene.id) {
            if let state {
                let _ = state.preferences.appearanceRevision
                RootView(state: state)
                    .frame(minWidth: 900, minHeight: 560)
                    .tint(AppTheme.accent)
                    .preferredColorScheme(state.preferences.resolvedColorScheme)
                    .environment(\.locale, state.preferences.effectiveLocale)
                    .environment(\.piReduceTransparencyOverride, state.preferences.reduceTransparencyOverride)
                    .environment(\.piAppearanceRevision, state.preferences.appearanceRevision)
                    .environment(\.speechDictationController, state.speechDictation)
                    .environment(\.speechDictationPreferOnDevice, state.preferences.speechDictationPreferOnDevice)
                    .environment(\.speechDictationLocale, state.preferences.speechDictationLocale)
                    .environment(\.speechDictationErrorReporter, { message in
                        state.showToast(message, duration: 3.5)
                    })
            } else {
                EmptyView()
            }
        }
        .windowToolbarStyle(.unified)
        .commands {
            if let state {
                PiCodeCommands(state: state)
            }
        }

        Window(L10n.string("Settings"), id: SettingsWindowScene.id) {
            if let state {
                let _ = state.preferences.appearanceRevision
                SettingsView(state: state)
                    .frame(minWidth: 660, idealWidth: 940, minHeight: 520, idealHeight: 680)
                    .tint(AppTheme.accent)
                    .preferredColorScheme(state.preferences.resolvedColorScheme)
                    .environment(\.locale, state.preferences.effectiveLocale)
                    .environment(\.piReduceTransparencyOverride, state.preferences.reduceTransparencyOverride)
                    .environment(\.piAppearanceRevision, state.preferences.appearanceRevision)
            } else {
                EmptyView()
            }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)

        Window(L10n.string("Sidecar"), id: SidecarWindowScene.id) {
            if let state {
                let _ = state.preferences.appearanceRevision
                SidecarWindowView(state: state)
                    .frame(minWidth: 380, idealWidth: 460, minHeight: 420, idealHeight: 620)
                    .tint(AppTheme.accent)
                    .preferredColorScheme(state.preferences.resolvedColorScheme)
                    .environment(\.locale, state.preferences.effectiveLocale)
                    .environment(\.piReduceTransparencyOverride, state.preferences.reduceTransparencyOverride)
                    .environment(\.piAppearanceRevision, state.preferences.appearanceRevision)
                    .environment(\.speechDictationController, state.speechDictation)
                    .environment(\.speechDictationPreferOnDevice, state.preferences.speechDictationPreferOnDevice)
                    .environment(\.speechDictationLocale, state.preferences.speechDictationLocale)
                    .environment(\.speechDictationErrorReporter, { message in
                        state.showToast(message, duration: 3.5)
                    })
            } else {
                EmptyView()
            }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)

        Window(L10n.string("Browser"), id: BrowserWindowScene.id) {
            if let state {
                let _ = state.preferences.appearanceRevision
                BrowserWindowView(state: state)
                    .frame(minWidth: 420, idealWidth: 1080, minHeight: 420, idealHeight: 760)
                    .tint(AppTheme.accent)
                    .preferredColorScheme(state.preferences.resolvedColorScheme)
                    .environment(\.locale, state.preferences.effectiveLocale)
                    .environment(\.piReduceTransparencyOverride, state.preferences.reduceTransparencyOverride)
                    .environment(\.piAppearanceRevision, state.preferences.appearanceRevision)
            } else {
                EmptyView()
            }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)

        MenuBarExtra(
            isInserted: Binding(
                get: { state?.preferences.showMenuBarExtra ?? false },
                set: { newValue in
                    guard let state else { return }
                    state.preferences.showMenuBarExtra = newValue
                    state.preferences.persist()
                }
            )
        ) {
            if let state {
                let _ = state.preferences.appearanceRevision
                MenuBarPopoverView(state: state)
                    .tint(AppTheme.accent)
                    .preferredColorScheme(state.preferences.resolvedColorScheme)
                    .environment(\.locale, state.preferences.effectiveLocale)
                    .environment(\.piReduceTransparencyOverride, state.preferences.reduceTransparencyOverride)
                    .environment(\.piAppearanceRevision, state.preferences.appearanceRevision)
            } else {
                EmptyView()
            }
        } label: {
            if let state {
                MenuBarStatusLabel(state: state)
            } else {
                Image(systemName: "terminal")
            }
        }
        .menuBarExtraStyle(.window)
    }
}

/// Menu bar commands. Every entry routes through the same `PaletteCommand` list
/// the command palette uses, so the two can never drift apart.
struct PiCodeCommands: Commands {
    let state: AppState

    var body: some Commands {
        let _ = state.preferences.language
        CommandGroup(replacing: .newItem) {
            Button(PaletteCommand.newSession.title) { state.run(.newSession) }
                .keyboardShortcut("n", modifiers: .command)
            Button(PaletteCommand.createProject.title) { state.run(.createProject) }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            Button(PaletteCommand.addProject.title) { state.run(.addProject) }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Divider()
            Button(PaletteCommand.openInTerminal.title) { state.run(.openInTerminal) }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(state.activeController == nil)
        }

        CommandGroup(replacing: .appSettings) {
            Button(PaletteCommand.openSettings.title) { state.run(.openSettings) }
                .keyboardShortcut(",", modifiers: .command)
        }

        CommandMenu(L10n.string("Session")) {
            Button(PaletteCommand.jumpToNextAttentionSession.title) { state.run(.jumpToNextAttentionSession) }
                .keyboardShortcut("j", modifiers: [.command, .option])
            Button(PaletteCommand.findInConversation.title) { state.run(.findInConversation) }
                .disabled(state.activeController == nil)
            Divider()
            Button(PaletteCommand.renameSession.title) { state.run(.renameSession) }
                .keyboardShortcut("r", modifiers: [.command, .shift])
                .disabled(state.activeController == nil)
            Button(PaletteCommand.cloneSession.title) { state.run(.cloneSession) }
                .disabled(state.activeController == nil)
            Button(PaletteCommand.forkLatest.title) { state.run(.forkLatest) }
                .disabled(state.activeController == nil)
            Divider()
            Button(PaletteCommand.compactContext.title) { state.run(.compactContext) }
                .keyboardShortcut("k", modifiers: .command)
                .disabled(state.activeController == nil)
            Button(PaletteCommand.compactWithInstructions.title) { state.run(.compactWithInstructions) }
                .disabled(state.activeController == nil)
            Divider()
            Button(PaletteCommand.exportSession.title) { state.run(.exportSession) }
                .keyboardShortcut("e", modifiers: [.command, .shift])
                .disabled(state.activeController == nil)
            Button(PaletteCommand.copyTranscript.title) { state.run(.copyTranscript) }
                .disabled(state.activeController == nil)
            Button(PaletteCommand.copyLastResponse.title) { state.run(.copyLastResponse) }
                .disabled(state.activeController == nil)
            Divider()
            Button(PaletteCommand.deleteSession.title) { state.run(.deleteSession) }
                .disabled(state.activeController == nil)
        }

        CommandMenu(L10n.string("Agent")) {
            Button(PaletteCommand.focusComposer.title) { state.run(.focusComposer) }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(state.activeController == nil)
            Button(PaletteCommand.toggleDictation.title) { state.run(.toggleDictation) }
                .keyboardShortcut("d", modifiers: [.command, .shift])
            Button(PaletteCommand.runProjectScript.title) { state.run(.runProjectScript) }
                .disabled(state.selectedProjectPath == nil && state.activeController == nil)
            Button(PaletteCommand.askSidecar.title) { state.run(.askSidecar) }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(state.activeController == nil)
            Button(PaletteCommand.interrupt.title) { state.run(.interrupt) }
                .disabled(state.activeController == nil)
            Button(PaletteCommand.pauseRun.title) { state.run(.pauseRun) }
                .keyboardShortcut("p", modifiers: [.command, .option])
                .disabled(state.activeController?.runtime.isBusy != true || state.activeController?.supportsSuspend != true)
            Button(PaletteCommand.resumeRun.title) { state.run(.resumeRun) }
                .disabled(
                    state.activeController == nil
                        || state.activeController?.runtime.isBusy == true
                        || (state.activeController?.isSuspended != true
                            && state.activeController?.pendingRecovery == nil
                            && state.activeController?.canContinueStopped != true)
                )
            Button(PaletteCommand.abortRun.title) { state.run(.abortRun) }
                .keyboardShortcut(".", modifiers: .command)
                .disabled(state.activeController == nil)
            Divider()
            Button(PaletteCommand.cycleModel.title) { state.run(.cycleModel) }
                .disabled(state.activeController == nil)
            Button(PaletteCommand.cycleThinkingLevel.title) { state.run(.cycleThinkingLevel) }
                .disabled(state.activeController == nil)
            Button(PaletteCommand.cyclePermissionMode.title) { state.run(.cyclePermissionMode) }
                .keyboardShortcut("a", modifiers: [.command, .shift])
                .disabled(state.activeController?.supportsPermissions != true)
            Divider()
            Button(PaletteCommand.refreshSessions.title) { state.run(.refreshSessions) }
                .keyboardShortcut("r", modifiers: .command)
        }

        CommandGroup(after: .sidebar) {
            Button(PaletteCommand.toggleInspector.title) { state.run(.toggleInspector) }
                .keyboardShortcut("i", modifiers: [.command, .option])
            Button(PaletteCommand.toggleSidecar.title) { state.run(.toggleSidecar) }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(state.activeController == nil)
            Button(PaletteCommand.toggleBrowser.title) { state.run(.toggleBrowser) }
                .keyboardShortcut("b", modifiers: [.command, .option])
                .disabled(state.activeController == nil)
            Button(PaletteCommand.toggleSidebar.title) { state.run(.toggleSidebar) }
                .keyboardShortcut("s", modifiers: [.control, .command])
            Button(PaletteCommand.toggleTerminal.title) { state.run(.toggleTerminal) }
                .keyboardShortcut("`", modifiers: .control)
        }
    }
}
