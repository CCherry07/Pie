//
//  BrowserCoordinator.swift
//  PiCode
//
//  Coordinates embedded browser tabs (`BrowserSessionManager`), the single-instance
//  popped-out `BrowserWindowScene`, web URL link-routing policy, and browser-to-agent
//  context delivery (diagnostics, screenshots, element picker, and selection actions).
//

import AppKit
import Foundation
import Observation
import SwiftUI

@Observable
@MainActor
final class BrowserCoordinator {
    @ObservationIgnored weak var app: AppState?
    let sessions: BrowserSessionManager

    /// Tab ID currently popped out into the standalone `BrowserWindowScene`, or `nil` when docked.
    var poppedOutTabID: UUID?

    init(sessions: BrowserSessionManager) {
        self.sessions = sessions
    }

    func installCallbacks() {
        guard let app else { return }
        sessions.onTabRequestedOpenInInspector = { [weak self] tab in
            guard let self, let app = self.app else { return }
            if self.poppedOutTabID != nil {
                withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                    app.inspector.openRawTab(.browser(id: tab.id), in: tab.sessionKey, animated: false)
                    self.poppedOutTabID = tab.id
                }
                app.sceneRouter.openBrowserWindow()
            } else if tab.sessionKey == app.currentWorkspaceKey {
                app.inspector.requestBrowserRoom()
                withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                    app.inspector.openRawTab(.browser(id: tab.id), in: tab.sessionKey, animated: false)
                    app.inspector.isNotificationsVisible = false
                    app.inspector.isVisible = true
                }
            } else {
                app.inspector.openRawTab(.browser(id: tab.id), in: tab.sessionKey)
            }
        }
        sessions.onAgentRequestedBrowserVisible = { [weak self] tabID, sessionKey in
            guard let self, let app = self.app else { return }
            if self.poppedOutTabID == tabID {
                app.inspector.openRawTab(.browser(id: tabID), in: sessionKey)
                app.sceneRouter.openBrowserWindow()
            } else if sessionKey == app.currentWorkspaceKey {
                app.inspector.requestBrowserRoom()
                withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                    app.inspector.openRawTab(.browser(id: tabID), in: sessionKey, animated: false)
                    app.inspector.isNotificationsVisible = false
                    app.inspector.isVisible = true
                }
            } else {
                app.inspector.openRawTab(.browser(id: tabID), in: sessionKey)
            }
        }
        sessions.onTabClosedByPage = { [weak self] tabID, sessionKey in
            guard let self, let app = self.app else { return }
            let shouldCloseWindow: Bool = withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                app.inspector.closeRawTab(.browser(id: tabID), in: sessionKey, animated: false)
                if self.poppedOutTabID == tabID {
                    if let fallback = self.sessions.tabs(forSessionKey: sessionKey).last {
                        self.poppedOutTabID = fallback.id
                        return false
                    } else {
                        self.poppedOutTabID = nil
                        return true
                    }
                }
                return false
            }
            if shouldCloseWindow {
                app.sceneRouter.closeBrowserWindow()
            }
        }
        sessions.onContextMenuAction = { [weak self] tabID, action in
            self?.handleContextMenuAction(tabID: tabID, action: action)
        }
        app.terminalSessions.onOpenWebURL = { [weak self] url in
            self?.openWebURL(url)
        }
        app.terminalSessions.shouldDetectLocalURLs = { [weak self] in
            self?.app?.preferences.detectTerminalDevServerURLs ?? false
        }
        app.terminalSessions.onDetectedLocalURLs = { [weak self] sessionKey, urls in
            guard let self, let app = self.app, app.preferences.detectTerminalDevServerURLs else { return }
            let targetKey = app.inspector.owningWorkspaceKey(forTerminalSessionKey: sessionKey) ?? sessionKey
            self.sessions.recordDetectedDevURLs(urls, forSessionKey: targetKey)
        }
    }

    @discardableResult
    func openTab(
        url: URL? = nil,
        profileMode: BrowserProfileMode? = nil,
        activateInInspector: Bool = true
    ) -> ManagedBrowserTab? {
        guard let app, let key = app.currentWorkspaceKey else { return nil }
        let projectPath = app.activeController?.projectPath ?? app.selectedProjectPath ?? NSHomeDirectory()
        let resolvedProfile = profileMode ?? app.preferences.browserDefaultProfileMode

        if activateInInspector {
            app.inspector.requestBrowserRoom()
        }
        let tab = withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
            let created = sessions.createTab(
                forSessionKey: key,
                projectPath: projectPath,
                initialURL: url,
                profileMode: resolvedProfile
            )
            app.inspector.openRawTab(.browser(id: created.id), in: key, animated: false)
            if activateInInspector {
                app.inspector.isNotificationsVisible = false
                app.inspector.isVisible = true
            }
            return created
        }
        return tab
    }

    /// Toggles or reveals the embedded browser for the active session (`⌥⌘B`).
    func toggle() {
        guard let app, let key = app.currentWorkspaceKey else { return }
        if let poppedID = poppedOutTabID, sessions.tab(id: poppedID) != nil {
            if app.sceneRouter.isBrowserWindowVisible {
                dockBackTab()
            } else {
                app.sceneRouter.openBrowserWindow()
            }
            return
        }
        if app.inspector.isBrowserTabActive {
            app.inspector.setVisible(false)
            return
        }
        if let existing = sessions.tabs(forSessionKey: key).last {
            app.inspector.openTab(.browser(id: existing.id), line: nil)
        } else {
            _ = openTab()
        }
    }

    /// Pops out `tabID` into the single-instance standalone `BrowserWindowScene`
    /// without reloading or recreating its underlying `PiWebView`.
    func popOutTab(_ tabID: UUID) {
        guard let app, sessions.tab(id: tabID) != nil else { return }
        withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
            poppedOutTabID = tabID
        }
        app.sceneRouter.openBrowserWindow()
    }

    /// Returns the popped-out browser tab back into the main window Inspector with zero reload.
    func dockBackTab() {
        guard let app else { return }
        let returningID = poppedOutTabID
        app.sceneRouter.closeBrowserWindow()
        if let returningID, sessions.tab(id: returningID) != nil {
            app.inspector.requestBrowserRoom()
            withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                poppedOutTabID = nil
                app.inspector.openTab(.browser(id: returningID), line: nil, animated: false)
            }
            app.sceneRouter.showMainWindow()
        } else {
            withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                poppedOutTabID = nil
            }
        }
    }

    /// Invoked when the user closes the standalone Browser window via its red traffic light.
    /// Docks the tab back cleanly without tearing down the live `WKWebView`.
    func handleWindowDidClose() {
        guard poppedOutTabID != nil else { return }
        withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
            poppedOutTabID = nil
        }
    }

    func setAlwaysOnTop(_ enabled: Bool) {
        guard let app else { return }
        app.preferences.browserAlwaysOnTop = enabled
        app.preferences.persist()
    }

    func handleClosedInspectorTab(_ tabID: UUID, in sessionKey: String) {
        guard let app else { return }
        let shouldCloseWindow: Bool = withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
            var closeWindow = false
            if poppedOutTabID == tabID {
                let remaining = sessions.tabs(forSessionKey: sessionKey).filter { $0.id != tabID }
                if let nextTab = remaining.last {
                    poppedOutTabID = nextTab.id
                } else {
                    poppedOutTabID = nil
                    closeWindow = true
                }
            }
            sessions.closeTab(id: tabID)
            return closeWindow
        }
        if shouldCloseWindow {
            app.sceneRouter.closeBrowserWindow()
        }
    }

    func closeTabs(forSessionKey key: String) {
        guard let app else { return }
        if let poppedID = poppedOutTabID, sessions.tab(id: poppedID)?.sessionKey == key {
            poppedOutTabID = nil
            app.sceneRouter.closeBrowserWindow()
        }
        sessions.closeTabs(forSessionKey: key)
    }

    /// Routes an http(s) link clicked in conversation Markdown or Terminal according
    /// to `preferences.browserLinkRoutingPolicy` (or forces built-in when explicitly requested).
    func openWebURL(_ url: URL, forceBuiltIn: Bool = false) {
        guard let app else { return }
        guard BrowserURLNormalizer.isAllowedScheme(url.scheme),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            return
        }
        guard forceBuiltIn || app.preferences.browserLinkRoutingPolicy.shouldOpenInBuiltInBrowser(url) else {
            WorkspaceLauncher.openWebURL(url.absoluteString)
            return
        }
        guard let key = app.currentWorkspaceKey else {
            WorkspaceLauncher.openWebURL(url.absoluteString)
            return
        }

        let sessionTabs = sessions.tabs(forSessionKey: key)
        if let matching = sessionTabs.first(where: { $0.currentURL?.absoluteString == url.absoluteString }) {
            focusTab(matching)
            return
        }
        if let blank = sessionTabs.first(where: { $0.currentURL == nil }) {
            blank.load(url)
            focusTab(blank)
            return
        }
        if let created = openTab(url: url, activateInInspector: poppedOutTabID == nil) {
            if poppedOutTabID != nil {
                withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                    poppedOutTabID = created.id
                }
                app.sceneRouter.openBrowserWindow()
            }
        }
    }

    private func focusTab(_ tab: ManagedBrowserTab) {
        guard let app else { return }
        if poppedOutTabID != nil {
            withAnimation(InspectorCoordinator.tabTransitionAnimation()) {
                poppedOutTabID = tab.id
            }
            app.sceneRouter.openBrowserWindow()
        } else {
            app.inspector.openTab(.browser(id: tab.id), line: nil)
        }
    }

    func sendDiagnostics(
        tabID: UUID,
        markdown: String,
        to target: AnnotationRouteTarget
    ) async {
        guard let app else { return }
        let trimmed = markdown.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let context = PromptContext.browserContext(
            markdown: trimmed,
            sourceLabel: sidecarTitle(for: tabID)
        ) else { return }
        switch target {
        case .main:
            guard let mainController = app.activeController else { return }
            app.insertContextIntoMainComposer(
                context,
                in: mainController,
                toastMessage: L10n.string("Inserted browser context into main composer"),
                duration: 4.5,
                revealMainWindow: false
            )
        case .sidecar:
            let title = sidecarTitle(for: tabID)
            guard let sidecar = await app.sidecar.startNewThread(
                title: title,
                origin: .inspectorTab,
                anchorTabID: InspectorTab.browser(id: tabID).id,
                focusComposer: true
            ) else { return }
            let undo = sidecar.appendComposerContext(context)
            app.sidecar.bumpComposerFocus()
            app.showToast(
                L10n.string("Inserted browser context into Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undo()
            }
        }
    }

    func copyScreenshotToPasteboard(tabID: UUID) async {
        guard let app else { return }
        do {
            let pngData = try await sessions.captureSnapshotPNG(tabID: tabID, clipRect: nil)
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setData(pngData, forType: .png)
            app.showToast(L10n.string("Copied screenshot PNG"))
        } catch {
            app.present(error: error.localizedDescription)
        }
    }

    func sendScreenshot(
        tabID: UUID,
        clipRect: CGRect?,
        promptBlock: String?,
        to target: AnnotationRouteTarget
    ) async {
        guard let app else { return }
        do {
            let pngData = try await sessions.captureSnapshotPNG(tabID: tabID, clipRect: clipRect)
            let base64 = await Task.detached(priority: .userInitiated) {
                pngData.base64EncodedString()
            }.value
            let attachment = Attachment(
                kind: .image,
                fileName: "browser-screenshot-\(Int(Date().timeIntervalSince1970)).png",
                mimeType: "image/png",
                byteSize: pngData.count,
                path: nil,
                imageData: base64,
                textContent: nil,
                error: nil
            )
            await attachPayload(
                tabID: tabID,
                attachment: attachment,
                promptBlock: promptBlock,
                to: target
            )
        } catch {
            app.present(error: error.localizedDescription)
        }
    }

    func sendPickedElement(
        _ element: BrowserPickedElement,
        tabID: UUID,
        includeScreenshot: Bool,
        to target: AnnotationRouteTarget
    ) async {
        let markdown = BrowserContextFormatter.formatElement(element)
        if includeScreenshot {
            await sendScreenshot(
                tabID: tabID,
                clipRect: element.boundingRect.width > 4 && element.boundingRect.height > 4 ? element.boundingRect : nil,
                promptBlock: markdown,
                to: target
            )
        } else {
            await sendDiagnostics(tabID: tabID, markdown: markdown, to: target)
        }
    }

    func addElementToAnnotations(_ element: BrowserPickedElement, tabID: UUID) {
        guard let app, let controller = app.activeController else { return }
        let source = AnnotationSource.browser(
            tabID: tabID,
            url: element.pageURL,
            title: element.pageTitle.isEmpty ? nil : element.pageTitle,
            selector: element.selector
        )
        let quote = BrowserContextFormatter.formatElement(element)
        let summary = element.frameworkHint ?? element.compactLabel
        controller.addAnnotation(
            source: source,
            linePreview: summary,
            quote: quote,
            body: summary
        )
        app.showToast(L10n.string("Added browser element to annotations"))
    }

    private func sidecarTitle(for tabID: UUID) -> String {
        if let tab = sessions.tab(id: tabID) {
            let trimmed = tab.displayTabTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return trimmed.oneLinePreview(limit: 24)
            }
            if let url = tab.currentURL, let host = url.host, !host.isEmpty {
                return LocalDevURLDetector.compactLabel(for: url)
            }
        }
        return L10n.string("Browser")
    }

    private func attachPayload(
        tabID: UUID,
        attachment: Attachment?,
        promptBlock: String?,
        to target: AnnotationRouteTarget
    ) async {
        guard let app else { return }
        let targetController: PiSessionController?
        switch target {
        case .main:
            targetController = app.activeController
        case .sidecar:
            let title = sidecarTitle(for: tabID)
            targetController = await app.sidecar.startNewThread(
                title: title,
                origin: .inspectorTab,
                anchorTabID: InspectorTab.browser(id: tabID).id,
                focusComposer: true
            )
        }
        guard let targetController else { return }

        var undoAttachment: (() -> Void)?
        if let attachment {
            undoAttachment = targetController.injectComposerAttachment(attachment)
        }
        var undoContext: (() -> Void)?
        if let promptBlock,
           let context = PromptContext.browserContext(
               markdown: promptBlock,
               sourceLabel: sidecarTitle(for: tabID)
           ) {
            undoContext = targetController.appendComposerContext(context)
        }

        switch target {
        case .main:
            app.run(.focusComposer)
            app.showToast(
                L10n.string("Attached browser capture to main composer"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undoAttachment?()
                undoContext?()
            }
        case .sidecar:
            app.sidecar.bumpComposerFocus()
            app.showToast(
                L10n.string("Attached browser capture to Sidecar"),
                actionTitle: L10n.string("Undo"),
                duration: 4.5
            ) {
                undoAttachment?()
                undoContext?()
            }
        }
    }

    private func handleContextMenuAction(tabID: UUID, action: PiWebViewContextMenuAction) {
        guard let app, let tab = sessions.tab(id: tabID) else { return }
        switch action {
        case .annotateSelection, .askSidecar, .quoteInMain:
            Task { @MainActor [weak self] in
                guard let self, let app = self.app,
                      let captured = await tab.captureCurrentSelection() else { return }
                let source = AnnotationSource.browser(
                    tabID: tab.id,
                    url: tab.currentURL?.absoluteString ?? tab.addressText,
                    title: tab.displayTabTitle,
                    selector: nil
                )
                let snapshot = TextSelectionSnapshot(
                    source: source,
                    selectedText: captured.text,
                    screenRect: captured.screenRect,
                    windowNumber: tab.webView.window?.windowNumber ?? 0
                )
                switch action {
                case .annotateSelection:
                    app.sidecar.presentQuickAnnotation(for: snapshot)
                case .askSidecar:
                    await app.sidecar.sendSelection(snapshot, note: nil, to: .sidecar)
                case .quoteInMain:
                    await app.sidecar.sendSelection(snapshot, note: nil, to: .main)
                default:
                    break
                }
            }
        case .toggleElementPicker:
            tab.setElementPickerActive(!tab.isElementPickerActive)
        case .sendScreenshotToMain:
            Task { await sendScreenshot(tabID: tabID, clipRect: nil, promptBlock: nil, to: .main) }
        case .sendScreenshotToSidecar:
            Task { await sendScreenshot(tabID: tabID, clipRect: nil, promptBlock: nil, to: .sidecar) }
        case .copyPageURL:
            if let url = tab.currentURL?.absoluteString {
                app.copyToPasteboard(url)
            }
        case .openInExternalBrowser:
            if let url = tab.currentURL?.absoluteString {
                WorkspaceLauncher.openWebURL(url)
            }
        }
    }
}
