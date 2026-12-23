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
    var findMatchCount = 0
    var findCurrentIndex = 0
    @ObservationIgnored var jumpToLatestHandler: (() -> Void)?
    @ObservationIgnored var findQueryHandler: ((String) -> Void)?
    @ObservationIgnored var findNavigateHandler: ((Int) -> Void)?
    @ObservationIgnored var clearFindHandler: (() -> Void)?

    func jumpToLatest() {
        jumpToLatestHandler?()
    }

    func updateFindQuery(_ query: String) {
        findQueryHandler?(query)
    }

    func navigateFind(delta: Int) {
        findNavigateHandler?(delta)
    }

    func clearFind() {
        findMatchCount = 0
        findCurrentIndex = 0
        clearFindHandler?()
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

    func makeNSView(context: Context) -> NSView {
        context.coordinator.makeHostView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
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

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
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

        private var hostView: TranscriptWebHostView?
        private var webView: TranscriptWKWebView?
        private var pooledEntry: TranscriptWebViewPool.PooledEntry?
        private var isWebReady = false
        private var isTornDown = false
        private var inFlightPatch = false
        private var hasPendingSync = false
        private var pendingForceFull = false
        private var patchGeneration: UInt64 = 0
        private var encodeTask: Task<Void, Never>?
        private var hydrateTasks: [String: Task<Void, Never>] = [:]

        private var lastSentTheme: TranscriptWebTheme?
        private var lastSentRows: [TranscriptWebRow] = []
        private var committedRows: [TranscriptWebRow] = []
        private var hydratedGroupIDs: Set<String> = []
        private var hydratedStepIDs: Set<String> = []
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

        private var activeRowCache: TranscriptWebRowCache {
            controller.webRowCache
        }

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
            status.findQueryHandler = { [weak self] query in
                self?.findText(query)
            }
            status.findNavigateHandler = { [weak self] delta in
                self?.findNext(delta: delta)
            }
            status.clearFindHandler = { [weak self] in
                self?.clearFind()
            }
        }

        // MARK: - Lifecycle

        func makeHostView() -> NSView {
            let host = TranscriptWebHostView(frame: .zero)
            self.hostView = host
            attachWebViewForCurrentController(isInitialMount: true)
            return host
        }

        private func cancelHydrateTasks() {
            for task in hydrateTasks.values {
                task.cancel()
            }
            hydrateTasks.removeAll(keepingCapacity: true)
        }

        private func parkCurrentWebViewIfEligible(for previousController: PiSessionController) {
            encodeTask?.cancel()
            encodeTask = nil
            cancelHydrateTasks()
            patchGeneration &+= 1
            inFlightPatch = false
            hasPendingSync = false
            pendingForceFull = false

            guard let entry = pooledEntry else { return }
            entry.isReady = isWebReady
            pooledEntry = nil
            webView = nil

            let shouldPark = role == .main
                && entry.isReady
                && !committedRows.isEmpty
                && previousController.connection != .disconnected(reason: L10n.string("Stopped"))

            if shouldPark {
                TranscriptWebViewPool.shared.parkSession(
                    TranscriptWebViewPool.CachedSessionEntry(
                        entry: entry,
                        controller: previousController,
                        controllerID: ObjectIdentifier(previousController),
                        lastAccess: CFAbsoluteTimeGetCurrent(),
                        lastSentTheme: lastSentTheme,
                        committedRows: committedRows,
                        hydratedGroupIDs: hydratedGroupIDs,
                        hydratedStepIDs: hydratedStepIDs,
                        isPinnedToBottom: status.isPinnedToBottom,
                        sessionFile: lastObservedSessionFile,
                        localeIdentifier: localeIdentifier
                    )
                )
            } else {
                TranscriptWebViewPool.shared.recycle(entry)
            }
        }

        private func attachWebViewForCurrentController(isInitialMount: Bool) {
            let switchSP = PiPerfSignpost.begin("session.switchWebView")
            defer { PiPerfSignpost.end("session.switchWebView", switchSP) }

            openingFallbackTask?.cancel()
            openingFallbackTask = nil
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            prependCooldownTask?.cancel()
            prependCooldownTask = nil
            encodeTask?.cancel()
            encodeTask = nil
            cancelHydrateTasks()
            patchGeneration &+= 1
            inFlightPatch = false
            hasPendingSync = false
            pendingForceFull = false
            isPrepending = false

            if role == .main,
               let cached = TranscriptWebViewPool.shared.checkoutSession(for: controller, delegate: self) {
                let wv = cached.entry.webView
                wv.navigationDelegate = self
                wv.uiDelegate = self
                self.pooledEntry = cached.entry
                self.webView = wv
                self.isWebReady = cached.entry.isReady
                hostView?.mount(wv)

                let sameSessionFile = cached.sessionFile == controller.sessionFile
                if sameSessionFile && cached.entry.isReady && !cached.committedRows.isEmpty {
                    self.activeRowCache.ensureImagesRegistered()
                    self.lastSentTheme = cached.lastSentTheme
                    self.committedRows = cached.committedRows
                    self.lastSentRows = cached.committedRows
                    self.hydratedGroupIDs = cached.hydratedGroupIDs
                    self.hydratedStepIDs = cached.hydratedStepIDs
                    self.pendingFullReset = false
                    self.pendingPinToBottom = nil
                    self.thinkingIndicatorStartedAt = nil
                    self.lastObservedSessionFile = controller.sessionFile
                    self.lastObservedOpenRevision = state.sessionOpenRevision
                    self.lastObservedScrollRevision = state.transcriptScrollRevision
                    self.lastObservedTurnStartedAt = controller.currentTurnStartedAt

                    if status.isPinnedToBottom != cached.isPinnedToBottom {
                        status.isPinnedToBottom = cached.isPinnedToBottom
                    }
                    if status.showsLoadingIndicator {
                        status.showsLoadingIndicator = false
                    }
                    if status.isOpeningSession {
                        status.isOpeningSession = false
                    }

                    startObservationLoop()
                    let localeChanged = cached.localeIdentifier != localeIdentifier
                    DispatchQueue.main.async { [weak self, weak expectedController = controller] in
                        guard let self, !self.isTornDown, self.controller === expectedController else { return }
                        if localeChanged {
                            self.activeRowCache.clear()
                            self.pushThemeIfNeeded(force: true)
                            self.syncRows(forceFull: true)
                        } else {
                            self.pushThemeIfNeeded(force: false)
                            self.syncRows(forceFull: false)
                        }
                    }
                    return
                }
                // Parked entry was invalidated (e.g., forked/switched sessionFile); reuse its warm WebView cleanly.
                self.lastSentTheme = cached.lastSentTheme
                self.committedRows = []
                self.lastSentRows = []
                self.hydratedGroupIDs = []
                self.hydratedStepIDs = []
                startObservationLoop()
                beginOpeningSession(deferSyncToNextTick: !isInitialMount)
                return
            }

            let entry = TranscriptWebViewPool.shared.acquire(bridgeName: Self.bridgeName, delegate: self)
            let wv = entry.webView
            wv.navigationDelegate = self
            wv.uiDelegate = self
            self.pooledEntry = entry
            self.webView = wv
            self.isWebReady = entry.isReady
            self.lastSentTheme = nil
            self.committedRows = []
            self.lastSentRows = []
            self.hydratedGroupIDs = []
            self.hydratedStepIDs = []
            hostView?.mount(wv)

            startObservationLoop()
            beginOpeningSession(deferSyncToNextTick: !isInitialMount)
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
            let previousController = self.controller
            let controllerChanged = previousController !== controller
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
            status.findQueryHandler = { [weak self] query in
                self?.findText(query)
            }
            status.findNavigateHandler = { [weak self] delta in
                self?.findNext(delta: delta)
            }
            status.clearFindHandler = { [weak self] in
                self?.clearFind()
            }

            if controllerChanged || stateChanged {
                lastObservedSessionFile = controller.sessionFile
                lastObservedOpenRevision = state.sessionOpenRevision
                lastObservedScrollRevision = state.transcriptScrollRevision
                lastObservedTurnStartedAt = controller.currentTurnStartedAt
                if controllerChanged && role == .main {
                    parkCurrentWebViewIfEligible(for: previousController)
                    attachWebViewForCurrentController(isInitialMount: false)
                } else {
                    startObservationLoop()
                    beginOpeningSession(deferSyncToNextTick: true)
                }
                return
            }

            if bottomOnlyChanged, isWebReady {
                lastSentTheme?.bottomInset = Double(bottomInset)
                evaluate("window.__pie.setBottomInset(\(Double(bottomInset)));")
                return
            }

            if localeChanged {
                activeRowCache.clear()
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
            encodeTask?.cancel()
            encodeTask = nil
            cancelHydrateTasks()
            patchGeneration &+= 1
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
            hostView = nil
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
                _ = controller.checkpoints
                _ = controller.userBranchNavigationByEntryId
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
                activeRowCache.clear()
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

        private func beginOpeningSession(deferSyncToNextTick: Bool = false) {
            openingFallbackTask?.cancel()
            openingFallbackTask = nil
            loadingSpinnerTask?.cancel()
            loadingSpinnerTask = nil
            prependCooldownTask?.cancel()
            encodeTask?.cancel()
            encodeTask = nil
            cancelHydrateTasks()
            patchGeneration &+= 1
            inFlightPatch = false
            hasPendingSync = false
            pendingForceFull = false
            isPrepending = false
            // Keep per-controller `activeRowCache` intact across switches so revisiting
            // a session reuses cached rows without re-running Markdown/diff builders.
            lastSentRows = []
            committedRows = []
            hydratedGroupIDs = []
            hydratedStepIDs = []
            pendingFullReset = true
            pendingPinToBottom = true
            thinkingIndicatorStartedAt = nil

            if status.isPinnedToBottom != true {
                status.isPinnedToBottom = true
            }
            if status.showsLoadingIndicator {
                status.showsLoadingIndicator = false
            }

            let dispatchInitialSync: (@escaping @MainActor () -> Void) -> Void = { work in
                if deferSyncToNextTick {
                    let expectedGen = self.patchGeneration
                    DispatchQueue.main.async { [weak self] in
                        guard let self, !self.isTornDown, self.patchGeneration == expectedGen else { return }
                        work()
                    }
                } else {
                    work()
                }
            }

            // Already-loaded session or empty new chat on a warm WebView:
            // - Empty chat reveals immediately (SessionView shows landing hero).
            // - Populated chat holds the clean background curtain (~8ms) without
            //   flashing a spinner until `applyPatch` settles, avoiding any blank DOM pop.
            if isWebReady && canRevealTranscript {
                if controller.items.isEmpty {
                    dispatchInitialSync {
                        self.pushThemeIfNeeded()
                        self.syncRows(forceFull: true)
                        self.revealTranscriptIfReady()
                    }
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
                dispatchInitialSync {
                    self.pushThemeIfNeeded()
                    self.syncRows(forceFull: true)
                }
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
                dispatchInitialSync {
                    self.pushThemeIfNeeded()
                    self.syncRows(forceFull: true)
                }
            }
        }

        private func pushThemeIfNeeded(force: Bool = false) {
            if let webView {
                let targetAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
                if webView.appearance?.name != targetAppearance?.name {
                    webView.appearance = targetAppearance
                }
            }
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

            let buildSP = PiPerfSignpost.begin("webview.buildRows")
            let nextRows = TranscriptWebPayloadBuilder.buildRows(
                controller: controller,
                thinkingDisplayMode: state.preferences.thinkingDisplayMode,
                showTurnMetadata: state.preferences.showTurnMetadata,
                rowSpacing: state.preferences.transcriptDensity.rowSpacing,
                thinkingIndicatorStartedAt: thinkingIndicatorStartedAt,
                showsThinking: showsThinking,
                rowCache: activeRowCache,
                deferCollapsedDetails: true,
                hydratedGroupIDs: hydratedGroupIDs,
                hydratedStepIDs: hydratedStepIDs
            )
            PiPerfSignpost.end("webview.buildRows", buildSP)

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
                PiPerfSignpost.end("webview.syncRows", sp)
                revealTranscriptIfReady()
                return
            }

            lastSentRows = nextRows
            let generation = patchGeneration
            let shouldEncodeOffMain = (patch.op == "full" && (patch.rows?.count ?? 0) > 8)
                || (patch.op == "prepend" && (patch.rows?.count ?? 0) > 8)
                || ((patch.updatedRows?.count ?? 0) + (patch.insertMidRows?.count ?? 0) > 6)

            inFlightPatch = true
            PiPerfSignpost.end("webview.syncRows", sp)

            if shouldEncodeOffMain {
                encodeTask?.cancel()
                encodeTask = Task { @MainActor [weak self] in
                    let rawJSON: String? = await Task.detached(priority: .userInitiated) {
                        let encodeSP = PiPerfSignpost.begin("webview.encodePatch")
                        defer { PiPerfSignpost.end("webview.encodePatch", encodeSP) }
                        guard let data = try? JSONEncoder().encode(patch) else { return nil }
                        return String(data: data, encoding: .utf8)
                    }.value
                    guard let self, !self.isTornDown, self.patchGeneration == generation else { return }
                    self.encodeTask = nil
                    guard let rawJSON else {
                        self.inFlightPatch = false
                        return
                    }
                    self.dispatchEncodedPatch(rawJSON, rows: nextRows, generation: generation)
                }
            } else {
                let encodeSP = PiPerfSignpost.begin("webview.encodePatch")
                let data = try? encoder.encode(patch)
                let rawJSON = data.flatMap { String(data: $0, encoding: .utf8) }
                PiPerfSignpost.end("webview.encodePatch", encodeSP)
                guard let rawJSON else {
                    inFlightPatch = false
                    return
                }
                dispatchEncodedPatch(rawJSON, rows: nextRows, generation: generation)
            }
        }

        private func dispatchEncodedPatch(_ rawJSON: String, rows: [TranscriptWebRow], generation: UInt64) {
            guard !isTornDown, patchGeneration == generation else { return }
            let applySP = PiPerfSignpost.begin("webview.applyPatch")
            webView?.callAsyncJavaScript(
                "window.__pie.applyPatch(JSON.parse(raw));",
                arguments: ["raw": rawJSON],
                in: nil,
                in: .page
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    PiPerfSignpost.end("webview.applyPatch", applySP)
                    guard let self, !self.isTornDown, self.patchGeneration == generation else { return }
                    self.committedRows = rows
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

        private func findText(_ query: String) {
            guard isWebReady, let json = encodeJSJSON(query) else {
                status.findMatchCount = 0
                status.findCurrentIndex = 0
                return
            }
            evaluate("window.__pie.findText(\(json));")
        }

        private func findNext(delta: Int) {
            guard isWebReady else { return }
            evaluate("window.__pie.findNext(\(delta < 0 ? -1 : 1));")
        }

        private func clearFind() {
            guard isWebReady else { return }
            evaluate("window.__pie.clearFind();")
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
                    TranscriptWebViewPool.shared.prewarmIfNeeded(targetIdleCount: 2)
                }

            case "settled":
                revealTranscriptIfReady()

            case "hydrateGroup":
                if let groupId = dict["groupId"] as? String {
                    let rowId = (dict["rowId"] as? String) ?? groupId
                    hydrateActivityGroup(groupId: groupId, rowId: rowId, autoExpand: true)
                }

            case "prefetchGroup":
                if let groupId = dict["groupId"] as? String {
                    let rowId = (dict["rowId"] as? String) ?? groupId
                    hydrateActivityGroup(groupId: groupId, rowId: rowId, autoExpand: false)
                }

            case "hydrateStep":
                if let groupId = dict["groupId"] as? String,
                   let stepId = dict["stepId"] as? String {
                    let rowId = (dict["rowId"] as? String) ?? groupId
                    hydrateActivityStep(groupId: groupId, rowId: rowId, stepId: stepId, autoExpand: true)
                }

            case "prefetchStep":
                if let groupId = dict["groupId"] as? String,
                   let stepId = dict["stepId"] as? String {
                    let rowId = (dict["rowId"] as? String) ?? groupId
                    hydrateActivityStep(groupId: groupId, rowId: rowId, stepId: stepId, autoExpand: false)
                }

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

            case "restoreCheckpoint":
                if let checkpointId = dict["checkpointId"] as? String {
                    router.restoreCheckpoint(checkpointId)
                }

            case "openVisualPreview":
                if let slotId = dict["slotId"] as? String,
                   let code = dict["code"] as? String,
                   !code.isEmpty {
                    let language = (dict["language"] as? String) ?? "html"
                    let artifact = VisualReplyArtifact(id: slotId, language: language, code: code)
                    router.openVisualPreview(artifact)
                }

            case "saveVisualPreview":
                if let slotId = dict["slotId"] as? String,
                   let code = dict["code"] as? String,
                   !code.isEmpty {
                    let language = (dict["language"] as? String) ?? "html"
                    let artifact = VisualReplyArtifact(id: slotId, language: language, code: code)
                    router.saveVisualPreview(artifact)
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
                    let sent = await self.controller.editUserMessageInSession(entryId: entryId, newText: text)
                    let errMsg = sent ? nil : (self.controller.lastError ?? L10n.string("The edit was not sent. Your text has been kept."))
                    let errJSON = errMsg.flatMap { self.encodeJSJSON($0) } ?? "null"
                    self.evaluate("window.__pie.resolveEdit(\(requestId), \(sent ? "true" : "false"), \(errJSON));")
                }

            case "resendUserMessage":
                guard let entryId = dict["entryId"] as? String, !entryId.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.controller.resendUserMessageInSession(entryId: entryId)
                }

            case "switchUserBranch":
                guard let leafId = dict["leafId"] as? String, !leafId.isEmpty else { return }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    _ = await self.controller.navigateInSessionBranch(toLeafEntryId: leafId)
                }

            case "annotate":
                handleAnnotateMessage(dict)

            case "findResults":
                let total = (dict["total"] as? NSNumber)?.intValue ?? 0
                let current = (dict["currentIndex"] as? NSNumber)?.intValue ?? 0
                status.findMatchCount = total
                status.findCurrentIndex = current

            default:
                break
            }
        }

        private func hydrateActivityGroup(groupId: String, rowId: String, autoExpand: Bool) {
            guard isWebReady, !isTornDown else { return }
            let taskKey = "group::\(groupId)"
            if !autoExpand, hydrateTasks[taskKey] != nil {
                return
            }
            hydratedGroupIDs.insert(groupId)
            guard let hydrated = TranscriptWebPayloadBuilder.buildHydratedActivityGroup(
                groupID: groupId,
                controller: controller,
                thinkingDisplayMode: state.preferences.thinkingDisplayMode,
                rowCache: activeRowCache,
                deferStepDetails: true,
                hydratedStepIDs: hydratedStepIDs
            ) else {
                return
            }

            if let idx = lastSentRows.firstIndex(where: { $0.id == rowId || $0.activityGroup?.groupId == groupId }) {
                lastSentRows[idx].activityGroup = hydrated
            }
            if let idx = committedRows.firstIndex(where: { $0.id == rowId || $0.activityGroup?.groupId == groupId }) {
                committedRows[idx].activityGroup = hydrated
            }

            let generation = patchGeneration
            hydrateTasks[taskKey]?.cancel()
            hydrateTasks[taskKey] = Task { @MainActor [weak self] in
                let rawJSON: String? = await Task.detached(priority: .userInitiated) {
                    guard let data = try? JSONEncoder().encode(hydrated) else { return nil }
                    return String(data: data, encoding: .utf8)
                }.value
                guard let self, !self.isTornDown, self.patchGeneration == generation else { return }
                self.hydrateTasks.removeValue(forKey: taskKey)
                guard let rawJSON else { return }
                self.webView?.callAsyncJavaScript(
                    "window.__pie.hydrateGroup(rowId, JSON.parse(raw), autoExpand);",
                    arguments: ["rowId": rowId, "raw": rawJSON, "autoExpand": autoExpand],
                    in: nil,
                    in: .page
                ) { _ in }
            }
        }

        private func hydrateActivityStep(groupId: String, rowId: String, stepId: String, autoExpand: Bool) {
            guard isWebReady, !isTornDown else { return }
            let taskKey = "step::\(groupId)::\(stepId)"
            if !autoExpand, hydrateTasks[taskKey] != nil {
                return
            }
            hydratedStepIDs.insert(stepId)
            guard let hydratedStep = TranscriptWebPayloadBuilder.buildHydratedActivityStep(
                groupID: groupId,
                stepID: stepId,
                controller: controller,
                thinkingDisplayMode: state.preferences.thinkingDisplayMode,
                rowCache: activeRowCache,
                deferNestedStepDetails: true,
                hydratedStepIDs: hydratedStepIDs
            ) else {
                return
            }

            func replaceStep(_ step: WebActivityStep, in group: inout WebActivityGroupPayload) {
                for i in group.steps.indices {
                    if group.steps[i].id == step.id {
                        group.steps[i] = step
                        return
                    }
                    if var subs = group.steps[i].subSteps,
                       let subIdx = subs.firstIndex(where: { $0.id == step.id }) {
                        subs[subIdx] = step
                        group.steps[i].subSteps = subs
                        return
                    }
                }
            }
            if let idx = lastSentRows.firstIndex(where: { $0.id == rowId || $0.activityGroup?.groupId == groupId }),
               lastSentRows[idx].activityGroup != nil {
                replaceStep(hydratedStep, in: &lastSentRows[idx].activityGroup!)
            }
            if let idx = committedRows.firstIndex(where: { $0.id == rowId || $0.activityGroup?.groupId == groupId }),
               committedRows[idx].activityGroup != nil {
                replaceStep(hydratedStep, in: &committedRows[idx].activityGroup!)
            }

            let generation = patchGeneration
            hydrateTasks[taskKey]?.cancel()
            hydrateTasks[taskKey] = Task { @MainActor [weak self] in
                let rawJSON: String? = await Task.detached(priority: .userInitiated) {
                    guard let data = try? JSONEncoder().encode(hydratedStep) else { return nil }
                    return String(data: data, encoding: .utf8)
                }.value
                guard let self, !self.isTornDown, self.patchGeneration == generation else { return }
                self.hydrateTasks.removeValue(forKey: taskKey)
                guard let rawJSON else { return }
                self.webView?.callAsyncJavaScript(
                    "window.__pie.hydrateStep(rowId, groupId, JSON.parse(raw), autoExpand);",
                    arguments: ["rowId": rowId, "groupId": groupId, "raw": rawJSON, "autoExpand": autoExpand],
                    in: nil,
                    in: .page
                ) { _ in }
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
            let isMainFrame = navigationAction.targetFrame?.isMainFrame ?? true
            if !isMainFrame {
                // Defense-in-depth for Stage 8B sandboxed Visual Reply iframes:
                // only permit local Blob / about:blank subframe loads; open user-clicked
                // http(s) links externally and cancel everything else.
                if let url = navigationAction.request.url {
                    let scheme = url.scheme?.lowercased() ?? ""
                    if navigationAction.navigationType == .other,
                       scheme == "blob" || scheme == "about" {
                        decisionHandler(.allow)
                        return
                    }
                    if navigationAction.navigationType == .linkActivated,
                       scheme == "http" || scheme == "https" {
                        router.openWebURL(url)
                    }
                }
                decisionHandler(.cancel)
                return
            }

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

// MARK: - Container Host View (Enables O(1) Warm Per-Session WKWebView Swapping)

@MainActor
final class TranscriptWebHostView: NSView {
    private weak var activeWebView: TranscriptWKWebView?

    func mount(_ webView: TranscriptWKWebView) {
        if activeWebView === webView, webView.superview === self {
            webView.frame = bounds
            return
        }
        for child in subviews where child !== webView {
            child.removeFromSuperview()
        }
        webView.removeFromSuperview()
        webView.translatesAutoresizingMaskIntoConstraints = true
        webView.autoresizingMask = [.width, .height]
        webView.frame = bounds
        addSubview(webView)
        activeWebView = webView
    }

    override func layout() {
        super.layout()
        if let activeWebView, activeWebView.frame != bounds {
            activeWebView.frame = bounds
        }
    }
}

// MARK: - Warm WKWebView Pool & Live Per-Session LRU Cache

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

    final class CachedSessionEntry {
        let entry: PooledEntry
        weak var controller: PiSessionController?
        let controllerID: ObjectIdentifier
        var lastAccess: CFAbsoluteTime
        var lastSentTheme: TranscriptWebTheme?
        var committedRows: [TranscriptWebRow]
        var hydratedGroupIDs: Set<String>
        var hydratedStepIDs: Set<String>
        var isPinnedToBottom: Bool
        var sessionFile: String?
        var localeIdentifier: String

        init(
            entry: PooledEntry,
            controller: PiSessionController,
            controllerID: ObjectIdentifier,
            lastAccess: CFAbsoluteTime,
            lastSentTheme: TranscriptWebTheme?,
            committedRows: [TranscriptWebRow],
            hydratedGroupIDs: Set<String>,
            hydratedStepIDs: Set<String> = [],
            isPinnedToBottom: Bool,
            sessionFile: String?,
            localeIdentifier: String
        ) {
            self.entry = entry
            self.controller = controller
            self.controllerID = controllerID
            self.lastAccess = lastAccess
            self.lastSentTheme = lastSentTheme
            self.committedRows = committedRows
            self.hydratedGroupIDs = hydratedGroupIDs
            self.hydratedStepIDs = hydratedStepIDs
            self.isPinnedToBottom = isPinnedToBottom
            self.sessionFile = sessionFile
            self.localeIdentifier = localeIdentifier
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
    private var cachedByController: [ObjectIdentifier: CachedSessionEntry] = [:]
    private let maxIdleCount = 3
    private let maxCachedSessions = 4
    private static let defaultBridgeName = "pieBridge"
    private static let isRunningUnitTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil

    var cachedSessionCount: Int {
        pruneDeadSessions()
        return cachedByController.count
    }

    /// Parks a populated main-session `WKWebView` with its live DOM & scroll state
    /// intact so switching back to this session is an O(1) subview swap.
    func parkSession(_ cached: CachedSessionEntry) {
        pruneDeadSessions()
        cached.entry.messageProxy.delegate = nil
        cached.entry.messageProxy.onIdleReady = { [weak entry = cached.entry] in
            entry?.isReady = true
        }
        cached.entry.webView.navigationDelegate = nil
        cached.entry.webView.uiDelegate = nil
        cached.entry.webView.removeFromSuperview()

        if let replaced = cachedByController.updateValue(cached, forKey: cached.controllerID),
           replaced.entry !== cached.entry {
            recycle(replaced.entry)
        }

        while cachedByController.count > maxCachedSessions {
            guard let oldest = cachedByController.values.min(by: { $0.lastAccess < $1.lastAccess }) else { break }
            cachedByController.removeValue(forKey: oldest.controllerID)
            recycle(oldest.entry)
        }
    }

    /// Checks out a previously parked `WKWebView` for `controller`, verifying exact
    /// weak object identity so recycled `ObjectIdentifier`s can never collide.
    func checkoutSession(
        for controller: PiSessionController,
        delegate: TranscriptWebView.Coordinator
    ) -> CachedSessionEntry? {
        pruneDeadSessions()
        let id = ObjectIdentifier(controller)
        guard let cached = cachedByController.removeValue(forKey: id) else { return nil }
        guard cached.controller === controller else {
            recycle(cached.entry)
            return nil
        }
        cached.lastAccess = CFAbsoluteTimeGetCurrent()
        cached.entry.messageProxy.onIdleReady = nil
        cached.entry.messageProxy.delegate = delegate
        return cached
    }

    /// Evicts and recycles any parked `WKWebView` belonging to a stopped or pruned session.
    func evictSession(controllerID: ObjectIdentifier) {
        if let cached = cachedByController.removeValue(forKey: controllerID) {
            recycle(cached.entry)
        }
        pruneDeadSessions()
    }

    /// Marks a parked session's DOM dirty (e.g., after fork/newSession/switchSession)
    /// so its next checkout performs a clean full sync while reusing the warm WebView.
    func invalidateSessionDOM(controllerID: ObjectIdentifier) {
        guard let cached = cachedByController[controllerID] else { return }
        cached.committedRows = []
        cached.hydratedGroupIDs = []
        cached.sessionFile = nil
    }

    private func pruneDeadSessions() {
        let deadIDs = cachedByController.compactMap { id, entry in
            entry.controller == nil ? id : nil
        }
        for id in deadIDs {
            if let dead = cachedByController.removeValue(forKey: id) {
                recycle(dead.entry)
            }
        }
    }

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

    func pngData(forStem rawStem: String, isDark: Bool = false) -> Data? {
        let stem = Self.sanitizeStem(rawStem)
        let cacheKey = "\(isDark ? "dark" : "light"):\(stem)"
        if let cached = cache[cacheKey] {
            return cached
        }
        let image = NSImage(named: "FileIcons/\(stem)")
            ?? NSImage(named: "FileIcons/\(FileIconResolver.fallbackIcon)")
        guard let image, let png = Self.rasterizePNG(image, pixelSize: 48, isDark: isDark) else {
            return nil
        }
        cache[cacheKey] = png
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

    private static func rasterizePNG(_ image: NSImage, pixelSize: Int, isDark: Bool) -> Data? {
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

        let targetAppearance = NSAppearance(named: isDark ? .darkAqua : .aqua)
        if let targetAppearance {
            targetAppearance.performAsCurrentDrawingAppearance {
                image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            }
        } else {
            image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        ctx.flushGraphics()
        return rep.representation(using: .png, properties: [:])
    }
}

final class TranscriptAssetSchemeHandler: NSObject, WKURLSchemeHandler {
    private let imageStore: TranscriptImageAssetStore

    init(imageStore: TranscriptImageAssetStore = .shared) {
        self.imageStore = imageStore
        super.init()
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.unsupportedURL))
            return
        }
        let rawPath = url.path.hasPrefix("/") ? String(url.path.dropFirst()) : url.path
        let key = rawPath.removingPercentEncoding ?? rawPath

        switch url.host {
        case "img":
            guard let asset = imageStore.asset(for: key) else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response: URLResponse = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": asset.mimeType,
                    "Content-Length": String(asset.data.count),
                    "Cache-Control": "no-store"
                ]
            ) ?? URLResponse(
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
                let parts = key.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
                if parts.count == 2, (parts[0] == "dark" || parts[0] == "light") {
                    return TranscriptFileIconAssetStore.shared.pngData(
                        forStem: String(parts[1]),
                        isDark: parts[0] == "dark"
                    )
                }
                let fallbackDark = webView.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
                return TranscriptFileIconAssetStore.shared.pngData(forStem: key, isDark: fallbackDark)
            }
            guard let png else {
                urlSchemeTask.didFailWithError(URLError(.fileDoesNotExist))
                return
            }
            let response: URLResponse = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: [
                    "Content-Type": "image/png",
                    "Content-Length": String(png.count),
                    "Cache-Control": "public, max-age=86400"
                ]
            ) ?? URLResponse(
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
