//
//  TranscriptWebView.swift
//  PiCode
//
//  GPU-composited `WKWebView` transcript surface + bidirectional native bridge.
//
//  Scrolling runs on WebKit's dedicated GPU compositor thread (locked 120Hz
//  ProMotion) while Swift pushes O(1) incremental JSON patches via
//  `withObservationTracking` — never invalidating `ConversationView.body` on
//  streaming token deltas.
//

import AppKit
import Observation
import SwiftUI
import WebKit

// MARK: - Lightweight Observable Status Bridge to Native Chrome

@Observable
@MainActor
final class TranscriptCanvasStatus {
    var isOpeningSession = true
    var showsLoadingIndicator = false
    var isPinnedToBottom = true
    @ObservationIgnored var jumpToLatestHandler: (() -> Void)?

    func jumpToLatest() {
        jumpToLatestHandler?()
    }
}

// MARK: - NSViewRepresentable Container

struct TranscriptWebView: NSViewRepresentable {
    var state: AppState
    var controller: PiSessionController
    var status: TranscriptCanvasStatus
    var bottomInset: CGFloat
    var role: SessionPresentationRole
    var router: TranscriptActionRouter

    @Environment(\.conversationHorizontalPadding) private var horizontalPadding
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.locale) private var locale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeCoordinator() -> Coordinator {
        Coordinator(
            state: state,
            controller: controller,
            status: status,
            bottomInset: bottomInset,
            role: role,
            router: router,
            horizontalPadding: horizontalPadding,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion,
            localeIdentifier: locale.identifier
        )
    }

    func makeNSView(context: Context) -> WKWebView {
        context.coordinator.makeWebView()
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {
        context.coordinator.updateFromSwiftUI(
            state: state,
            controller: controller,
            status: status,
            bottomInset: bottomInset,
            role: role,
            router: router,
            horizontalPadding: horizontalPadding,
            isDark: colorScheme == .dark,
            reduceMotion: reduceMotion,
            localeIdentifier: locale.identifier
        )
    }

    static func dismantleNSView(_ nsView: WKWebView, coordinator: Coordinator) {
        coordinator.teardown()
    }

    // MARK: - Coordinator

    @MainActor
    final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private static let bridgeName = "pieBridge"

        private var state: AppState
        private var controller: PiSessionController
        private var status: TranscriptCanvasStatus
        private var bottomInset: CGFloat
        private var role: SessionPresentationRole
        private var router: TranscriptActionRouter
        private var horizontalPadding: CGFloat
        private var isDark: Bool
        private var reduceMotion: Bool
        private var localeIdentifier: String

        private var webView: TranscriptWKWebView?
        private var pooledEntry: TranscriptWebViewPool.PooledEntry?
        private var isWebReady = false
        private var isTornDown = false
        private var inFlightPatch = false
        private var hasPendingSync = false
        private var pendingForceFull = false

        private var lastSentTheme: TranscriptWebTheme?
        private var lastSentRows: [TranscriptWebRow] = []
        private let rowCache = TranscriptWebRowCache()
        private var pendingFullReset = true
        private var pendingPinToBottom: Bool? = true
        private var thinkingIndicatorStartedAt: Date?

        private var isPrepending = false
        private var lastObservedSessionFile: String?
        private var lastObservedOpenRevision: Int = -1
        private var lastObservedScrollRevision: Int = -1
        private var lastObservedTurnStartedAt: Date?

        private var observationToken = UUID()
        private var syncScheduled = false
        private var openingFallbackTask: Task<Void, Never>?
        private var loadingSpinnerTask: Task<Void, Never>?
        private var prependCooldownTask: Task<Void, Never>?

        private let encoder: JSONEncoder = {
            let enc = JSONEncoder()
            return enc
        }()

        init(
            state: AppState,
            controller: PiSessionController,
            status: TranscriptCanvasStatus,
            bottomInset: CGFloat,
            role: SessionPresentationRole,
            router: TranscriptActionRouter,
            horizontalPadding: CGFloat,
            isDark: Bool,
            reduceMotion: Bool,
            localeIdentifier: String
        ) {
            self.state = state
            self.controller = controller
            self.status = status
            self.bottomInset = bottomInset
            self.role = role
            self.router = router
            self.horizontalPadding = horizontalPadding
            self.isDark = isDark
            self.reduceMotion = reduceMotion
            self.localeIdentifier = localeIdentifier
            self.lastObservedSessionFile = controller.sessionFile
            self.lastObservedOpenRevision = state.sessionOpenRevision
            self.lastObservedScrollRevision = state.transcriptScrollRevision
            self.lastObservedTurnStartedAt = controller.currentTurnStartedAt
            super.init()

            status.jumpToLatestHandler = { [weak self] in
                self?.jumpToLatest(animated: true)
            }
        }

        // MARK: - Lifecycle

        func makeWebView() -> WKWebView {
            let entry = TranscriptWebViewPool.shared.acquire(bridgeName: Self.bridgeName, delegate: self)
            let wv = entry.webView
            wv.navigationDelegate = self
            wv.uiDelegate = self
            self.pooledEntry = entry
            self.webView = wv
            self.isWebReady = entry.isReady

            startObservationLoop()
            beginOpeningSession()
            return wv
        }

        func updateFromSwiftUI(
            state: AppState,
            controller: PiSessionController,
            status: TranscriptCanvasStatus,
            bottomInset: CGFloat,
            role: SessionPresentationRole,
            router: TranscriptActionRouter,
            horizontalPadding: CGFloat,
            isDark: Bool,
            reduceMotion: Bool,
            localeIdentifier: String
        ) {
            let controllerChanged = self.controller !== controller
            let stateChanged = self.state !== state
            let localeChanged = self.localeIdentifier != localeIdentifier
            let themeInputsChanged = abs(self.bottomInset - bottomInset) > 0.5
                || abs(self.horizontalPadding - horizontalPadding) > 0.5
                || self.isDark != isDark
                || self.reduceMotion != reduceMotion
                || localeChanged
            let bottomOnlyChanged = !controllerChanged && !stateChanged && !localeChanged
                && abs(self.bottomInset - bottomInset) > 0.5
                && abs(self.horizontalPadding - horizontalPadding) <= 0.5
                && self.isDark == isDark
                && self.reduceMotion == reduceMotion

            self.state = state
            self.controller = controller
            self.status = status
            self.bottomInset = bottomInset
            self.role = role
            self.router = router
            self.horizontalPadding = horizontalPadding
            self.isDark = isDark
            self.reduceMotion = reduceMotion
            self.localeIdentifier = localeIdentifier

            status.jumpToLatestHandler = { [weak self] in
                self?.jumpToLatest(animated: true)
            }

            if controllerChanged || stateChanged {
                lastObservedSessionFile = controller.sessionFile
                lastObservedOpenRevision = state.sessionOpenRevision
                lastObservedScrollRevision = state.transcriptScrollRevision
                lastObservedTurnStartedAt = controller.currentTurnStartedAt
                startObservationLoop()
                beginOpeningSession()
                return
            }

            if bottomOnlyChanged, isWebReady {
                lastSentTheme?.bottomInset = Double(bottomInset)
                evaluate("window.__pie.setBottomInset(\(Double(bottomInset)));")
                return
            }

            if localeChanged {
                rowCache.clear()
                if isWebReady {
                    pushThemeIfNeeded(force: true)
                    syncRows(forceFull: true)
                }
                return
            }

            // Observation loop owns row syncing; `updateFromSwiftUI` only forwards
            // theme/environment changes so arbitrary SwiftUI body passes never
            // double-sync rows or rebuild localized theme strings on streaming ticks.
            if themeInputsChanged, isWebReady {
                pushThemeIfNeeded()
            }
        }

        func teardown() {
            isTornDown = true
            observationToken = UUID()
            syncScheduled = false
            openingFallbackTask?.cancel()
            openingFallbackTask = nil
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            prependCooldownTask?.cancel()
            prependCooldownTask = nil
            inFlightPatch = false
            hasPendingSync = false
            pendingForceFull = false
            if let entry = pooledEntry {
                entry.isReady = isWebReady
                TranscriptWebViewPool.shared.recycle(entry)
                pooledEntry = nil
            } else if let wv = webView {
                wv.configuration.userContentController.removeScriptMessageHandler(forName: Self.bridgeName)
                wv.navigationDelegate = nil
                wv.uiDelegate = nil
            }
            webView = nil
        }

        // MARK: - Observation Loop (Zero ConversationView.body Churn)

        private func startObservationLoop() {
            let token = UUID()
            observationToken = token
            // Reset any in-flight scheduled sync from the previous session/token so
            // switching sessions mid-stream can never wedge `syncScheduled` at `true`.
            syncScheduled = false
            observeNextTick(token: token)
        }

        private func observeNextTick(token: UUID) {
            guard !isTornDown, observationToken == token else { return }
            withObservationTracking {
                _ = controller.transcript.projectionRevision
                _ = controller.transcript.isLoadingTranscriptHistory
                _ = controller.runtime.isBusy
                _ = controller.hasPendingWork
                _ = controller.isCompacting
                _ = controller.retryDescription
                _ = controller.summarizationNote
                _ = controller.sessionFile
                _ = controller.currentTurnStartedAt
                _ = state.preferences.thinkingDisplayMode
                _ = state.preferences.showTurnMetadata
                _ = state.preferences.transcriptDensity
                _ = state.preferences.appearanceRevision
                _ = state.preferences.language
                _ = state.sessionOpenRevision
                _ = state.sessionOpenCompletedRevision
                _ = state.transcriptScrollRevision
            } onChange: { [weak self] in
                Task { @MainActor [weak self] in
                    guard let self, !self.isTornDown, self.observationToken == token else { return }
                    self.scheduleObservedSync(token: token)
                }
            }
        }

        private func scheduleObservedSync(token: UUID) {
            guard !syncScheduled else { return }
            syncScheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.isTornDown, self.observationToken == token else { return }
                self.syncScheduled = false
                self.handleObservedChanges()
                self.observeNextTick(token: token)
            }
        }

        private func handleObservedChanges() {
            let currentSessionFile = controller.sessionFile
            let openRevChanged = role == .main && state.sessionOpenRevision != lastObservedOpenRevision
            if currentSessionFile != lastObservedSessionFile {
                lastObservedSessionFile = currentSessionFile
                lastObservedOpenRevision = state.sessionOpenRevision
                beginOpeningSession()
                return
            }
            if openRevChanged {
                lastObservedOpenRevision = state.sessionOpenRevision
                // If we already have items loaded for this same session, keep it visible
                // and let the background RPC refresh merge cleanly instead of flashing
                // a full loading curtain!
                if controller.items.isEmpty {
                    beginOpeningSession()
                    return
                }
            }

            if controller.currentTurnStartedAt != lastObservedTurnStartedAt {
                lastObservedTurnStartedAt = controller.currentTurnStartedAt
                if controller.currentTurnStartedAt != nil {
                    pendingPinToBottom = true
                }
            }

            guard isWebReady else { return }

            let currentLocaleID = AppLocalization.effectiveLocale.identifier
            if localeIdentifier != currentLocaleID {
                localeIdentifier = currentLocaleID
                rowCache.clear()
                pushThemeIfNeeded(force: true)
                syncRows(forceFull: true)
            } else {
                pushThemeIfNeeded()
                syncRows(forceFull: false)
            }

            if role == .main, state.transcriptScrollRevision != lastObservedScrollRevision {
                lastObservedScrollRevision = state.transcriptScrollRevision
                if let targetID = state.transcriptScrollTargetMessageID, !targetID.isEmpty {
                    scrollToMessage(targetID: targetID)
                }
            }
        }

        // MARK: - Opening Lifecycle & Payload Sync

        private var isWaitingForOpen: Bool {
            role == .main
                && state.sessionOpeningKey == state.selectedSessionKey
                && state.sessionOpenRevision != state.sessionOpenCompletedRevision
        }

        /// Reveal as soon as we have rendered items (e.g. from fast local JSONL
        /// history or an already-open controller) without blocking on slow RPC
        /// subprocess startup / `refreshAll()`.
        private var canRevealTranscript: Bool {
            !controller.items.isEmpty || (!isWaitingForOpen && !controller.isLoadingTranscriptHistory)
        }

        private func revealTranscriptIfReady() {
            guard canRevealTranscript else { return }
            openingFallbackTask?.cancel()
            openingFallbackTask = nil
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            if status.showsLoadingIndicator {
                status.showsLoadingIndicator = false
            }
            if status.isOpeningSession {
                status.isOpeningSession = false
            }
        }

        private func beginOpeningSession() {
            openingFallbackTask?.cancel()
            openingFallbackTask = nil
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            prependCooldownTask?.cancel()
            isPrepending = false
            rowCache.clear()
            lastSentRows = []
            pendingFullReset = true
            pendingPinToBottom = true
            thinkingIndicatorStartedAt = nil

            if status.isPinnedToBottom != true {
                status.isPinnedToBottom = true
            }
            if status.showsLoadingIndicator {
                status.showsLoadingIndicator = false
            }

            // Already-loaded session or empty new chat on a warm WebView:
            // - Empty chat reveals immediately (SessionView shows landing hero).
            // - Populated chat holds the clean background curtain (~8ms) without
            //   flashing a spinner until `applyPatch` settles, avoiding any blank DOM pop.
            if isWebReady && canRevealTranscript {
                if controller.items.isEmpty {
                    pushThemeIfNeeded(force: true)
                    syncRows(forceFull: true)
                    revealTranscriptIfReady()
                    return
                }
                if !status.isOpeningSession {
                    status.isOpeningSession = true
                }
                openingFallbackTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 160_000_000)
                    guard let self, !self.isTornDown else { return }
                    self.revealTranscriptIfReady()
                }
                pushThemeIfNeeded(force: true)
                syncRows(forceFull: true)
                return
            }

            if !status.isOpeningSession {
                status.isOpeningSession = true
            }

            // Delay the loading spinner briefly so fast transitions (<180ms) never flash
            // a spinner mid-morph while genuine cold boots / large loads still give feedback.
            loadingSpinnerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 180_000_000)
                guard let self, !self.isTornDown else { return }
                if self.status.isOpeningSession && !self.status.showsLoadingIndicator {
                    self.status.showsLoadingIndicator = true
                }
            }

            // Safety valve so the loading overlay can never stall.
            openingFallbackTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !self.isTornDown else { return }
                self.revealTranscriptIfReady()
            }

            if isWebReady {
                pushThemeIfNeeded(force: true)
                syncRows(forceFull: true)
            }
        }

        private func pushThemeIfNeeded(force: Bool = false) {
            guard isWebReady else { return }
            let theme = TranscriptWebPayloadBuilder.buildTheme(
                isDark: isDark,
                horizontalPadding: horizontalPadding,
                bottomInset: bottomInset,
                reduceMotion: reduceMotion,
                preferences: state.preferences,
                controller: controller
            )
            guard force || theme != lastSentTheme else { return }
            lastSentTheme = theme
            guard let json = encodeJSJSON(theme) else { return }
            evaluate("window.__pie.applyTheme(\(json));")
        }

        private func syncRows(forceFull: Bool) {
            guard isWebReady else { return }
            if inFlightPatch {
                hasPendingSync = true
                if forceFull { pendingForceFull = true }
                return
            }
            let sp = PiPerfSignpost.begin("webview.syncRows")
            defer { PiPerfSignpost.end("webview.syncRows", sp) }

            let hasStatusBlocker = controller.isCompacting
                || controller.retryDescription != nil
                || controller.summarizationNote != nil
            let showsThinking = ConversationTurnBuilder.showsThinkingIndicator(
                turns: controller.turns,
                hidingThinking: state.preferences.thinkingDisplayMode == .hidden,
                hasPendingWork: controller.hasPendingWork,
                hasStatusBlocker: hasStatusBlocker
            )
            if showsThinking {
                if thinkingIndicatorStartedAt == nil {
                    thinkingIndicatorStartedAt = Date()
                }
            } else {
                thinkingIndicatorStartedAt = nil
            }

            let nextRows = TranscriptWebPayloadBuilder.buildRows(
                controller: controller,
                thinkingDisplayMode: state.preferences.thinkingDisplayMode,
                showTurnMetadata: state.preferences.showTurnMetadata,
                rowSpacing: state.preferences.transcriptDensity.rowSpacing,
                thinkingIndicatorStartedAt: thinkingIndicatorStartedAt,
                showsThinking: showsThinking,
                rowCache: rowCache
            )

            let shouldFull = forceFull || pendingFullReset
            let pinFlag = pendingPinToBottom
            let resetExpansion = pendingFullReset
            pendingFullReset = false
            pendingPinToBottom = nil

            guard let patch = TranscriptWebDiffEngine.diff(
                old: lastSentRows,
                new: nextRows,
                forceFull: shouldFull,
                pinToBottom: pinFlag,
                resetExpansion: resetExpansion,
                hasEarlierTranscript: controller.hasEarlierTranscript
            ) else {
                revealTranscriptIfReady()
                return
            }

            lastSentRows = nextRows
            guard let data = try? encoder.encode(patch),
                  let rawJSON = String(data: data, encoding: .utf8) else { return }

            inFlightPatch = true
            webView?.callAsyncJavaScript(
                "window.__pie.applyPatch(JSON.parse(raw));",
                arguments: ["raw": rawJSON],
                in: nil,
                in: .page
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self, !self.isTornDown else { return }
                    self.inFlightPatch = false
                    if self.status.isOpeningSession {
                        self.revealTranscriptIfReady()
                    }
                    if self.hasPendingSync {
                        let nextForce = self.pendingForceFull
                        self.hasPendingSync = false
                        self.pendingForceFull = false
                        self.syncRows(forceFull: nextForce)
                    }
                }
            }
        }

        private func jumpToLatest(animated: Bool) {
            if !status.isPinnedToBottom { status.isPinnedToBottom = true }
            guard isWebReady else { return }
            evaluate("window.__pie.jumpToLatest(\(animated ? "true" : "false"));")
        }

        private func scrollToMessage(targetID: String) {
            guard isWebReady, let json = encodeJSJSON(targetID) else { return }
            evaluate("window.__pie.scrollToMessage(\(json));")
        }

        // MARK: - Web → Swift Message Handling

        func handleWebMessage(_ body: Any) {
            guard !isTornDown, let dict = body as? [String: Any],
                  let type = dict["type"] as? String else { return }

            switch type {
            case "ready":
                isWebReady = true
                pooledEntry?.isReady = true
                pushThemeIfNeeded(force: true)
                syncRows(forceFull: true)
                DispatchQueue.main.async {
                    TranscriptWebViewPool.shared.prewarmIfNeeded()
                }

            case "settled":
                revealTranscriptIfReady()

            case "pinnedChanged":
                if let pinned = dict["isPinned"] as? Bool, status.isPinnedToBottom != pinned {
                    status.isPinnedToBottom = pinned
                }

            case "requestEarlierHistory":
                requestEarlierHistoryIfNeeded()

            case "openFile":
                if let path = dict["path"] as? String {
                    let line = (dict["line"] as? NSNumber)?.intValue
                    router.openFile(path, line: line)
                }

            case "openWebURL":
                if let urlStr = dict["url"] as? String, let url = URL(string: urlStr) {
                    router.openWebURL(url)
                }

            case "openChange":
                if let path = dict["path"] as? String {
                    router.openChange(path)
                }

            case "openTurnReview":
                let paths = (dict["paths"] as? [String]) ?? []
                let prompt = dict["prompt"] as? String
                if !paths.isEmpty {
                    router.openTurnReview(paths: paths, prompt: prompt)
                }

            case "openTool":
                if let itemId = dict["itemId"] as? String {
                    router.openTool(itemId)
                }

            case "openToolDiff":
                if let itemId = dict["itemId"] as? String {
                    let nested = dict["nestedCallId"] as? String
                    router.openToolDiff(itemId, nestedCallId: nested)
                }

            case "openSubagent":
                if let agentId = dict["agentId"] as? String {
                    router.openSubagent(agentId)
                }

            case "copyText":
                if let text = dict["text"] as? String {
                    WorkspaceLauncher.copyToPasteboard(text)
                }

            case "branchFromResponse":
                if let entryId = dict["entryId"] as? String {
                    Task { [controller] in
                        await controller.branch(afterUserEntryId: entryId)
                    }
                }

            case "forkEditMessage":
                guard let entryId = dict["entryId"] as? String,
                      let text = dict["text"] as? String,
                      let requestId = (dict["requestId"] as? NSNumber)?.intValue else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let sent = await self.controller.fork(fromEntryId: entryId, prefill: false, editedText: text)
                    let errMsg = sent ? nil : (self.controller.lastError ?? L10n.string("The edit was not sent. Your text has been kept."))
                    let errJSON = errMsg.flatMap { self.encodeJSJSON($0) } ?? "null"
                    self.evaluate("window.__pie.resolveEdit(\(requestId), \(sent ? "true" : "false"), \(errJSON));")
                }

            case "annotate":
                handleAnnotateMessage(dict)

            default:
                break
            }
        }

        private func requestEarlierHistoryIfNeeded() {
            guard !status.isOpeningSession, !isPrepending, controller.hasEarlierTranscript else { return }
            isPrepending = true
            controller.loadEarlierTranscript()
            syncRows(forceFull: false)
            prependCooldownTask?.cancel()
            prependCooldownTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 140_000_000)
                guard let self, !self.isTornDown else { return }
                self.isPrepending = false
            }
        }

        private func handleAnnotateMessage(_ dict: [String: Any]) {
            guard let text = dict["text"] as? String, !text.isEmpty else { return }
            let messageID = (dict["messageId"] as? String) ?? ""
            let roleStr = (dict["role"] as? String) ?? "assistant"
            let targetStr = dict["target"] as? String

            let target: AnnotationRouteTarget?
            if targetStr == "sidecar" { target = .sidecar }
            else if targetStr == "main" { target = .main }
            else { target = nil }

            if controller.isSidecar, target == .main {
                state.sendSidecarConclusionToMain(text)
                return
            }
            if controller.isReadOnlySubagent, let agentID = controller.readOnlySubagentID, target == .main {
                state.sendSubagentReportToMain(text, from: agentID)
                return
            }

            let screenRect = convertWebViewportRectToScreen(dict["rect"] as? [String: Any])
            let windowNumber = webView?.window?.windowNumber ?? NSApp.keyWindow?.windowNumber ?? 0
            let origin: SidecarTriggerOrigin = controller.isReadOnlySubagent ? .inspectorTab : .mainSession
            let roleEnum: AnnotationTranscriptRole
            switch roleStr {
            case "user": roleEnum = .user
            case "system": roleEnum = .system
            default: roleEnum = .assistant
            }

            let snapshot = TextSelectionSnapshot(
                source: .transcript(messageID: messageID, role: roleEnum, label: nil),
                selectedText: text,
                screenRect: screenRect,
                windowNumber: windowNumber,
                origin: origin
            )
            if let target {
                Task { [state] in
                    await state.sendSelection(snapshot, note: nil, to: target)
                }
            } else {
                state.presentQuickAnnotation(for: snapshot)
            }
        }

        private func convertWebViewportRectToScreen(_ rectDict: [String: Any]?) -> CGRect {
            guard let rectDict,
                  let wv = webView,
                  let window = wv.window,
                  let x = (rectDict["x"] as? NSNumber)?.doubleValue,
                  let y = (rectDict["y"] as? NSNumber)?.doubleValue,
                  let w = (rectDict["width"] as? NSNumber)?.doubleValue,
                  let h = (rectDict["height"] as? NSNumber)?.doubleValue else {
                return .zero
            }
            let localY: CGFloat = wv.isFlipped ? CGFloat(y) : (wv.bounds.height - CGFloat(y) - CGFloat(h))
            let localRect = CGRect(x: CGFloat(x), y: localY, width: CGFloat(w), height: CGFloat(h))
            let winRect = wv.convert(localRect, to: nil)
            return window.convertToScreen(winRect)
        }

        // MARK: - WKNavigationDelegate

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void
        ) {
            if navigationAction.navigationType == .other {
                decisionHandler(.allow)
                return
            }
            if let url = navigationAction.request.url {
                if url.scheme == "picode" {
                    let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
                    if let path = comps?.queryItems?.first(where: { $0.name == "path" })?.value {
                        let line = comps?.queryItems?.first(where: { $0.name == "line" })?.value.flatMap(Int.init)
                        router.openFile(path, line: line)
                    }
                } else if url.scheme == "http" || url.scheme == "https" {
                    router.openWebURL(url)
                }
            }
            decisionHandler(.cancel)
        }

        // MARK: - JS Bridge Helpers

        private func encodeJSJSON<T: Encodable>(_ value: T) -> String? {
            guard let data = try? encoder.encode(value),
                  var str = String(data: data, encoding: .utf8) else { return nil }
            // Escape JS line/paragraph separators for 100% eval safety.
            if str.contains("\u{2028}") {
                str = str.replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            }
            if str.contains("\u{2029}") {
                str = str.replacingOccurrences(of: "\u{2029}", with: "\\u2029")
            }
            return str
        }

        private func evaluate(_ script: String) {
            webView?.evaluateJavaScript(script, completionHandler: nil)
        }
    }
}

// MARK: - Warm WKWebView Pool (Eliminates ~400ms Cold Boot on Sidecar / Subagent / Inspector Switches)

@MainActor
final class TranscriptWebViewPool {
    static let shared = TranscriptWebViewPool()

    final class PooledEntry {
        let webView: TranscriptWKWebView
        let messageProxy: MutableScriptMessageProxy
        var isReady: Bool

        init(webView: TranscriptWKWebView, messageProxy: MutableScriptMessageProxy, isReady: Bool) {
            self.webView = webView
            self.messageProxy = messageProxy
            self.isReady = isReady
        }
    }

    final class MutableScriptMessageProxy: NSObject, WKScriptMessageHandler {
        weak var delegate: TranscriptWebView.Coordinator?
        var onIdleReady: (() -> Void)?

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            if let delegate {
                delegate.handleWebMessage(message.body)
            } else if let dict = message.body as? [String: Any],
                      dict["type"] as? String == "ready" {
                onIdleReady?()
            }
        }
    }

    private var idle: [PooledEntry] = []
    private let maxIdleCount = 3
    private static let defaultBridgeName = "pieBridge"
    private static let isRunningUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    /// Pre-warms a spare `WKWebView` in the background so morphing Sidecar between
    /// floating panel, right-Inspector tab, and popped-out window never cold-boots
    /// WebKit mid-animation.
    func prewarmIfNeeded(targetIdleCount: Int = 1) {
        guard !Self.isRunningUnitTests else { return }
        let cappedTarget = min(max(0, targetIdleCount), maxIdleCount)
        while idle.count < cappedTarget {
            let entry = makeFreshEntry(bridgeName: Self.defaultBridgeName, delegate: nil)
            entry.messageProxy.onIdleReady = { [weak entry] in
                entry?.isReady = true
            }
            idle.append(entry)
        }
    }

    func acquire(bridgeName: String, delegate: TranscriptWebView.Coordinator) -> PooledEntry {
        if let readyIndex = idle.lastIndex(where: { $0.isReady }) {
            let entry = idle.remove(at: readyIndex)
            entry.messageProxy.onIdleReady = nil
            entry.messageProxy.delegate = delegate
            return entry
        }
        if let entry = idle.popLast() {
            entry.messageProxy.onIdleReady = nil
            entry.messageProxy.delegate = delegate
            return entry
        }
        return makeFreshEntry(bridgeName: bridgeName, delegate: delegate)
    }

    private func makeFreshEntry(
        bridgeName: String,
        delegate: TranscriptWebView.Coordinator?
    ) -> PooledEntry {
        let config = WKWebViewConfiguration()
        let userContent = WKUserContentController()
        let proxy = MutableScriptMessageProxy()
        proxy.delegate = delegate
        userContent.add(proxy, name: bridgeName)
        config.userContentController = userContent
        config.setURLSchemeHandler(TranscriptAssetSchemeHandler(), forURLScheme: "pie-asset")
        config.suppressesIncrementalRendering = false
        #if DEBUG
        config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        #endif

        let wv = TranscriptWKWebView(frame: .zero, configuration: config)
        wv.setValue(false, forKey: "drawsBackground")
        wv.allowsBackForwardNavigationGestures = false
        wv.allowsMagnification = false
        wv.loadHTMLString(
            TranscriptWebTemplate.html,
            baseURL: URL(string: "pie-asset://transcript/")
        )
        return PooledEntry(webView: wv, messageProxy: proxy, isReady: false)
    }

    func recycle(_ entry: PooledEntry) {
        entry.messageProxy.delegate = nil
        entry.messageProxy.onIdleReady = { [weak entry] in
            entry?.isReady = true
        }
        entry.webView.navigationDelegate = nil
        entry.webView.uiDelegate = nil
        entry.webView.removeFromSuperview()

        guard entry.isReady, idle.count < maxIdleCount else {
            entry.messageProxy.onIdleReady = nil
            entry.webView.stopLoading()
            entry.webView.configuration.userContentController.removeAllScriptMessageHandlers()
            return
        }

        // Clear DOM so recycled WebViews hold zero prior session memory.
        entry.webView.evaluateJavaScript(
            "window.__pie && window.__pie.applyPatch({op:'full',rows:[],resetExpansion:true,pinToBottom:false});",
            completionHandler: nil
        )
        idle.append(entry)
    }
}

// MARK: - Custom WKWebView Subclass

final class TranscriptWKWebView: WKWebView {
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        // Strip browser-only Reload / Inspect items from the right-click menu in Release
        // so the transcript feels 100% native macOS.
        let blocked: Set<String> = [
            "WKMenuItemIdentifierReload",
            "WKMenuItemIdentifierGoBack",
            "WKMenuItemIdentifierGoForward",
            "WKMenuItemIdentifierOpenLinkInNewWindow",
            "WKMenuItemIdentifierDownloadLinkedFile"
        ]
        for item in menu.items.reversed() {
            if let id = item.identifier?.rawValue, blocked.contains(id) {
                menu.removeItem(item)
            }
        }
        super.willOpenMenu(menu, with: event)
    }
}

// MARK: - Zero-Copy Local Image & Material File-Icon Asset Scheme Handler

/// Caches Retina `@3x` (48×48px) PNGs rasterized once from Pie's bundled
/// Material Icon Theme vector SVGs (`Assets.xcassets/FileIcons/*`) so the
/// conversation WebView displays identical crisp file icons to the native Inspector.
@MainActor
final class TranscriptFileIconAssetStore {
    static let shared = TranscriptFileIconAssetStore()

    private var cache: [String: Data] = [:]

    func pngData(forStem rawStem: String) -> Data? {
        let stem = Self.sanitizeStem(rawStem)
        if let cached = cache[stem] {
            return cached
        }
        let image = NSImage(named: "FileIcons/\(stem)")
            ?? NSImage(named: "FileIcons/\(FileIconResolver.fallbackIcon)")
        guard let image, let png = Self.rasterizePNG(image, pixelSize: 48) else {
            return nil
        }
        cache[stem] = png
        return png
    }

    static func sanitizeStem(_ raw: String) -> String {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !cleaned.isEmpty,
              cleaned.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else {
            return FileIconResolver.fallbackIcon
        }
        return cleaned
    }

    private static func rasterizePNG(_ image: NSImage, pixelSize: Int) -> Data? {
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelSize,
            pixelsHigh: pixelSize,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            return nil
        }
        rep.size = NSSize(width: pixelSize, height: pixelSize)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        guard let ctx = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.current = ctx
        ctx.imageInterpolation = .high

        let srcSize = image.size
        let drawRect: NSRect
        if srcSize.width > 0 && srcSize.height > 0 {
            let scale = min(CGFloat(pixelSize) / srcSize.width, CGFloat(pixelSize) / srcSize.height)
            let w = srcSize.width * scale
            let h = srcSize.height * scale
            drawRect = NSRect(
                x: (CGFloat(pixelSize) - w) * 0.5,
                y: (CGFloat(pixelSize) - h) * 0.5,
                width: w,
                height: h
            )
        } else {
            drawRect = NSRect(x: 0, y: 0, width: pixelSize, height: pixelSize)
        }

        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        ctx.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}

private final class TranscriptAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let rawPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        let key = rawPath.removingPercentEncoding ?? rawPath

        switch url.host {
        case "img":
            guard let asset = TranscriptImageAssetStore.shared.asset(for: key) else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response = URLResponse(
                url: url,
                mimeType: asset.mimeType,
                expectedContentLength: asset.data.count,
                textEncodingName: nil
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(asset.data)
            urlSchemeTask.didFinish()

        case "file-icon":
            let png = MainActor.assumeIsolated {
                TranscriptFileIconAssetStore.shared.pngData(forStem: key)
            }
            guard let png else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response = URLResponse(
                url: url,
                mimeType: "image/png",
                expectedContentLength: png.count,
                textEncodingName: nil
            )
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didReceive(png)
            urlSchemeTask.didFinish()

        default:
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
        }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        // Synchronous in-memory response already completed.
    }
}
