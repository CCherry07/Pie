//
//  BrowserSessionManager.swift
//  PiCode
//
//  Independent keep-alive manager for per-session embedded browser tabs backed
//  by `PiWebView` (`WKWebView`). Mirrors `TerminalSessionManager`'s lifecycle:
//    - Tabs outlive SwiftUI view dismissal, Inspector tab switches, session
//      switches, and Inspector <-> Pop-out Window transitions without reloading.
//    - Ephemeral sessions persist cleanly via `migrate(from:to:)`.
//    - Explicit tab close, session delete, or app quit (`stopAll()`) cleanly
//      detaches script handlers and releases WebContent processes.
//

import AppKit
import Foundation
import ImageIO
import Observation
import UniformTypeIdentifiers
import WebKit

// MARK: - Phase 3 forward seam

/// Forward-looking automation seam for Phase 3 (Agent-driven browser control via
/// local Streamable HTTP MCP Server), allowing future tools to operate the exact
/// same live `ManagedBrowserTab` instances and visual state machine.
@MainActor
protocol BrowserAutomationHost: AnyObject {
    func ensureActiveTab(forSessionKey key: String, projectPath: String, profileMode: BrowserProfileMode) -> ManagedBrowserTab
    func navigate(tabID: UUID, url: URL) throws
    func captureSnapshotPNG(tabID: UUID, clipRect: CGRect?) async throws -> Data
    func diagnosticsSummary(tabID: UUID, maxEntries: Int) -> (console: [BrowserConsoleEntry], network: [BrowserNetworkEntry])
}

enum BrowserAutomationError: LocalizedError {
    case tabNotFound(UUID)
    case disallowedScheme(String)
    case snapshotEncodingFailed

    var errorDescription: String? {
        switch self {
        case .tabNotFound:
            return L10n.string("Browser tab is no longer open.")
        case .disallowedScheme(let scheme):
            return L10n.string("Blocked unsupported URL scheme: \(scheme)")
        case .snapshotEncodingFailed:
            return L10n.string("Could not encode browser screenshot as PNG.")
        }
    }
}

// MARK: - Managed browser tab

@Observable
@MainActor
final class ManagedBrowserTab: Identifiable {
    let id: UUID
    private(set) var sessionKey: String
    let projectPath: String
    let profileMode: BrowserProfileMode
    let webView: PiWebView

    // Navigation & presentation state
    private(set) var currentURL: URL?
    var addressText: String = ""
    private(set) var title: String = ""
    private(set) var isLoading: Bool = false
    private(set) var estimatedProgress: Double = 0
    private(set) var canGoBack: Bool = false
    private(set) var canGoForward: Bool = false
    private(set) var hasOnlySecureContent: Bool = false
    private(set) var lastLoadError: String?

    // View & tool controls
    var pageZoom: CGFloat = 1.0
    var viewportPreset: BrowserViewportPreset = .responsive
    var isDiagnosticsDrawerVisible: Bool = false {
        didSet {
            if isDiagnosticsDrawerVisible && !webView.isInspectable {
                webView.isInspectable = true
            }
        }
    }
    var diagnosticsDrawerHeight: CGFloat = 190
    private(set) var isElementPickerActive: Bool = false
    var lastPickedElement: BrowserPickedElement?

    // Find in page
    var isFindBarVisible: Bool = false
    var findQuery: String = ""
    private(set) var findMatchFound: Bool?

    // Phase 3 agent automation control state
    private(set) var isAgentControlling: Bool = false
    private(set) var agentControlAction: String? = nil
    private(set) var isAgentControlPaused: Bool = false
    @ObservationIgnored private var agentControlIdleTask: Task<Void, Never>?

    // Diagnostics ring buffers
    private(set) var consoleLogs: [BrowserConsoleEntry] = []
    private(set) var networkEntries: [BrowserNetworkEntry] = []
    static let maxConsoleEntries = 500
    static let maxNetworkEntries = 300

    /// Maintained incrementally on append/evict/clear so tab bars and toolbars
    /// observing `errorCount` do not re-render on non-error console/network spam.
    private(set) var errorCount: Int = 0
    /// Monotonic counter bumped whenever `consoleLogs` or `networkEntries` changes,
    /// allowing `BrowserDiagnosticsDrawer` to refresh its cached filter list cleanly.
    private(set) var diagnosticsRevision: Int = 0

    var displayTabTitle: String {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let url = currentURL {
            return LocalDevURLDetector.compactLabel(for: url)
        }
        return L10n.string("Browser")
    }

    var isLocalDevPage: Bool {
        guard let currentURL else { return false }
        return BrowserURLNormalizer.isLocalDevelopmentURL(currentURL)
    }

    // Callbacks wired by BrowserSessionManager / AppState
    @ObservationIgnored var onRequestNewTab: ((URL) -> Void)?
    @ObservationIgnored var onRequestPopupTab: ((WKWebViewConfiguration, WKNavigationAction) -> ManagedBrowserTab?)?
    @ObservationIgnored var onTabDidCloseByPage: ((UUID) -> Void)?
    @ObservationIgnored var onCommittedURL: ((URL) -> Void)?
    @ObservationIgnored var onContextMenuAction: ((UUID, PiWebViewContextMenuAction) -> Void)?

    // Internal lifecycle state
    @ObservationIgnored private var coordinator: TabWebViewCoordinator?
    @ObservationIgnored private var observations: [NSKeyValueObservation] = []
    @ObservationIgnored private var trustedLoopbackHosts: Set<String> = []
    @ObservationIgnored private var isTornDown = false
    /// When a background browser tab is hibernated to reclaim WebContent RAM,
    /// its URL and title are preserved here and reloaded transparently on re-focus.
    @ObservationIgnored private(set) var isHibernated = false
    @ObservationIgnored private var hibernatedURL: URL?
    @ObservationIgnored private var hibernatedTitle: String?

    init(
        id: UUID = UUID(),
        sessionKey: String,
        projectPath: String,
        profileMode: BrowserProfileMode,
        initialURL: URL? = nil,
        existingConfiguration: WKWebViewConfiguration? = nil
    ) {
        self.id = id
        self.sessionKey = sessionKey
        self.projectPath = projectPath
        self.profileMode = profileMode

        let config: WKWebViewConfiguration
        if let existingConfiguration {
            // Popup `WKWebViewConfiguration` shares its opener's `WKUserContentController`.
            // Assign an isolated controller before constructing the popup WKWebView so
            // script message handler registration cannot throw `NSInvalidArgumentException`
            // and closing the popup cannot strip handlers from its opener tab.
            config = existingConfiguration
            config.userContentController = WKUserContentController()
        } else {
            config = Self.makeConfiguration(
                projectPath: projectPath,
                profileMode: profileMode
            )
        }

        let view = PiWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
        self.webView = view

        let coordinator = TabWebViewCoordinator(tab: self)
        self.coordinator = coordinator

        let weakHandler = WeakScriptMessageHandler(coordinator)
        let contentController = view.configuration.userContentController
        contentController.addUserScript(BrowserScripts.telemetryUserScript)
        contentController.add(weakHandler, contentWorld: BrowserScripts.telemetryWorld, name: BrowserScripts.telemetryHandlerName)
        contentController.add(weakHandler, contentWorld: BrowserScripts.inspectorWorld, name: BrowserScripts.inspectorHandlerName)

        view.navigationDelegate = coordinator
        view.uiDelegate = coordinator
        view.onContextMenuAction = { [weak self] action in
            guard let self else { return }
            self.onContextMenuAction?(self.id, action)
        }

        installKVOObservations()

        if let initialURL {
            load(initialURL)
        }
    }

    private static func makeConfiguration(
        projectPath: String,
        profileMode: BrowserProfileMode
    ) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        switch profileMode {
        case .projectIsolated:
            let identifier = BrowserProfileMode.projectStoreIdentifier(for: projectPath)
            config.websiteDataStore = WKWebsiteDataStore(forIdentifier: identifier)
        case .ephemeral:
            config.websiteDataStore = .nonPersistent()
        }
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.upgradeKnownHostsToHTTPS = false
        config.preferences.isElementFullscreenEnabled = true
        return config
    }

    private nonisolated static func dispatchOnMain(_ body: @escaping @MainActor @Sendable () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            Task { @MainActor in body() }
        }
    }

    private func installKVOObservations() {
        observations = [
            webView.observe(\.url, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown, !self.isHibernated else { return }
                    if self.currentURL != view.url {
                        self.currentURL = view.url
                    }
                    if let url = view.url, url.absoluteString != "about:blank", self.addressText != url.absoluteString {
                        self.addressText = url.absoluteString
                    }
                }
            },
            webView.observe(\.title, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown, !self.isHibernated else { return }
                    let next = view.title ?? ""
                    if self.title != next { self.title = next }
                }
            },
            webView.observe(\.isLoading, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if self.isLoading != view.isLoading { self.isLoading = view.isLoading }
                }
            },
            webView.observe(\.estimatedProgress, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if self.estimatedProgress != view.estimatedProgress {
                        self.estimatedProgress = view.estimatedProgress
                    }
                }
            },
            webView.observe(\.canGoBack, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if self.canGoBack != view.canGoBack { self.canGoBack = view.canGoBack }
                }
            },
            webView.observe(\.canGoForward, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if self.canGoForward != view.canGoForward { self.canGoForward = view.canGoForward }
                }
            },
            webView.observe(\.hasOnlySecureContent, options: [.new]) { [weak self] view, _ in
                Self.dispatchOnMain { [weak self] in
                    guard let self, !self.isTornDown else { return }
                    if self.hasOnlySecureContent != view.hasOnlySecureContent {
                        self.hasOnlySecureContent = view.hasOnlySecureContent
                    }
                }
            }
        ]
    }

    func updateSessionKey(_ newKey: String) {
        sessionKey = newKey
    }

    // MARK: - Navigation & controls

    func load(_ url: URL) {
        guard BrowserURLNormalizer.isAllowedScheme(url.scheme) else { return }
        isHibernated = false
        hibernatedURL = nil
        hibernatedTitle = nil
        lastLoadError = nil
        currentURL = url
        addressText = url.absoluteString == "about:blank" ? "" : url.absoluteString
        webView.load(URLRequest(url: url))
    }

    func pauseMediaIfPlaying() {
        guard !isTornDown else { return }
        webView.pauseAllMediaPlayback()
    }

    /// Releases heavy WebContent page memory for an off-screen background tab
    /// while preserving its URL and title for seamless reload when revisited.
    func hibernate() {
        guard !isTornDown, !isHibernated else { return }
        let savedURL = currentURL ?? webView.url
        guard let savedURL, savedURL.absoluteString != "about:blank" else { return }
        hibernatedURL = savedURL
        hibernatedTitle = title
        isHibernated = true
        webView.pauseAllMediaPlayback()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    /// Restores a previously hibernated tab back to its saved URL.
    func wakeIfHibernated() {
        guard !isTornDown, isHibernated else { return }
        let targetURL = hibernatedURL ?? currentURL
        isHibernated = false
        hibernatedURL = nil
        hibernatedTitle = nil
        if let targetURL, targetURL.absoluteString != "about:blank" {
            webView.load(URLRequest(url: targetURL))
        }
    }

    @discardableResult
    func loadUserInput(_ raw: String) -> Bool {
        guard let url = BrowserURLNormalizer.normalizeUserInput(raw) else { return false }
        load(url)
        return true
    }

    func reload(fromOrigin: Bool = false) {
        lastLoadError = nil
        if fromOrigin {
            webView.reloadFromOrigin()
        } else if webView.url != nil {
            webView.reload()
        } else if let currentURL {
            load(currentURL)
        }
    }

    func stopLoading() {
        webView.stopLoading()
    }

    func goBack() {
        if webView.canGoBack {
            lastLoadError = nil
            webView.goBack()
        }
    }

    func goForward() {
        if webView.canGoForward {
            lastLoadError = nil
            webView.goForward()
        }
    }

    func setPageZoom(_ zoom: CGFloat) {
        let clamped = min(max(zoom, 0.5), 2.0)
        pageZoom = clamped
        webView.pageZoom = clamped
    }

    func adjustZoom(by delta: CGFloat) {
        setPageZoom(((pageZoom + delta) * 10).rounded() / 10)
    }

    func resetZoom() {
        setPageZoom(1.0)
    }

    func setViewportPreset(_ preset: BrowserViewportPreset) {
        viewportPreset = preset
        if preset == .responsive {
            webView.pageZoom = pageZoom
        }
    }

    func setElementPickerActive(_ active: Bool) {
        guard isElementPickerActive != active else { return }
        isElementPickerActive = active
        webView.isElementPickerActive = active
        let script = active ? BrowserScripts.elementPickerStartJS : BrowserScripts.elementPickerStopJS
        Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            _ = try? await self.webView.evaluateJavaScript(script, in: nil, contentWorld: BrowserScripts.inspectorWorld)
        }
    }

    // MARK: - Find in page

    func find(_ query: String, backwards: Bool = false) {
        findQuery = query
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            findMatchFound = nil
            return
        }
        let config = WKFindConfiguration()
        config.backwards = backwards
        config.caseSensitive = false
        config.wraps = true
        Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            if let result = try? await self.webView.find(trimmed, configuration: config) {
                self.findMatchFound = result.matchFound
            }
        }
    }

    func clearFind() {
        isFindBarVisible = false
        findQuery = ""
        findMatchFound = nil
    }

    // MARK: - Snapshots, selection & site storage

    func captureSnapshotPNG(clipRect: CGRect? = nil) async throws -> Data {
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        if let clipRect, clipRect.width > 4, clipRect.height > 4 {
            // Clamp clipped region to the visible webView bounds.
            let padded = clipRect.insetBy(dx: -8, dy: -8).intersection(webView.bounds)
            if !padded.isEmpty, padded.width > 4, padded.height > 4 {
                config.rect = padded
                config.snapshotWidth = NSNumber(value: min(1440.0, Double(padded.width)))
            }
        } else {
            config.snapshotWidth = NSNumber(value: min(1440.0, max(640.0, Double(webView.bounds.width))))
        }

        let image = try await webView.takeSnapshot(configuration: config)
        var rect = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw BrowserAutomationError.snapshotEncodingFailed
        }
        // Encode CGImage directly to PNG off `@MainActor` via ImageIO (avoids
        // 30 MB intermediate TIFF serialization + main-thread PNG compression stall).
        let png = await Task.detached(priority: .userInitiated) { () -> Data? in
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output as CFMutableData,
                UTType.png.identifier as CFString,
                1,
                nil
            ) else {
                return nil
            }
            CGImageDestinationAddImage(destination, cgImage, nil)
            guard CGImageDestinationFinalize(destination) else {
                return nil
            }
            return output as Data
        }.value
        guard let png else {
            throw BrowserAutomationError.snapshotEncodingFailed
        }
        return png
    }

    func captureCurrentSelection() async -> (text: String, screenRect: CGRect)? {
        guard !isTornDown else { return nil }
        guard let raw = try? await webView.callAsyncJavaScript(
            BrowserScripts.currentSelectionSnapshotJS,
            arguments: [:],
            in: nil,
            contentWorld: .page
        ) as? [String: Any],
              let text = raw["text"] as? String,
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        let x = (raw["x"] as? Double) ?? 0
        let y = (raw["y"] as? Double) ?? 0
        let w = (raw["width"] as? Double) ?? 0
        let h = (raw["height"] as? Double) ?? 0

        let adjustedY = webView.isFlipped ? y : max(0, webView.bounds.height - y - h)
        let viewRect = CGRect(x: x, y: max(0, adjustedY), width: max(1, w), height: max(1, h))
        let screenRect: CGRect
        if let window = webView.window {
            let inWindow = webView.convert(viewRect, to: nil)
            screenRect = window.convertToScreen(inWindow)
        } else {
            screenRect = .zero
        }
        return (text, screenRect)
    }

    func clearSiteData() async {
        let store = webView.configuration.websiteDataStore
        let types = WKWebsiteDataStore.allWebsiteDataTypes()
        await store.removeData(ofTypes: types, modifiedSince: .distantPast)
        reload(fromOrigin: true)
    }

    func clearDiagnostics() {
        consoleLogs.removeAll()
        networkEntries.removeAll()
        if errorCount != 0 { errorCount = 0 }
        diagnosticsRevision &+= 1
    }

    // MARK: - Phase 3 agent automation controls

    func beginAgentAction(_ action: String) {
        agentControlIdleTask?.cancel()
        agentControlIdleTask = nil
        isAgentControlling = true
        agentControlAction = action
    }

    func endAgentAction() {
        agentControlAction = nil
        agentControlIdleTask?.cancel()
        agentControlIdleTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            if self.agentControlAction == nil {
                self.isAgentControlling = false
            }
        }
    }

    func pauseAgentControl() {
        agentControlIdleTask?.cancel()
        agentControlIdleTask = nil
        isAgentControlPaused = true
        isAgentControlling = false
        agentControlAction = nil
    }

    func takeOverFromAgent() {
        pauseAgentControl()
    }

    func resumeAgentControl() {
        isAgentControlPaused = false
    }

    func waitForNavigationSettle(timeoutSeconds: TimeInterval = 8.0) async {
        let deadline = Date().addingTimeInterval(max(0.5, timeoutSeconds))
        // Allow initial WKNavigation start callback to fire before polling `isLoading`.
        try? await Task.sleep(for: .milliseconds(250))
        while isLoading && Date() < deadline && !Task.isCancelled && !isTornDown {
            try? await Task.sleep(for: .milliseconds(120))
        }
        // Small post-load render settle so SPAs mount initial DOM before snapshot.
        try? await Task.sleep(for: .milliseconds(180))
    }

    func captureAccessibilitySnapshot(maxElements: Int = 120) async throws -> String {
        guard !isTornDown else {
            throw BrowserAutomationError.tabNotFound(id)
        }
        let raw = try await webView.callAsyncJavaScript(
            BrowserScripts.accessibilitySnapshotJS,
            arguments: ["maxElements": maxElements],
            in: nil,
            contentWorld: BrowserScripts.automationWorld
        ) as? [String: Any]
        guard let raw else {
            throw BrowserAutomationError.snapshotEncodingFailed
        }

        let url = (raw["url"] as? String) ?? currentURL?.absoluteString ?? "about:blank"
        let title = (raw["title"] as? String) ?? self.title
        let vw = (raw["viewportWidth"] as? Int) ?? Int(webView.bounds.width)
        let vh = (raw["viewportHeight"] as? Int) ?? Int(webView.bounds.height)
        let headings = (raw["headings"] as? [String]) ?? []
        let elements = (raw["elements"] as? [[String: Any]]) ?? []
        let textPreview = (raw["textPreview"] as? String) ?? ""

        var lines: [String] = []
        lines.append("URL: \(url)")
        lines.append("Title: \(title.isEmpty ? "(untitled)" : title)")
        lines.append("Viewport: \(vw)x\(vh)")

        if !headings.isEmpty {
            lines.append("")
            lines.append("Headings / Landmarks:")
            for heading in headings {
                lines.append("  - \(heading)")
            }
        }

        lines.append("")
        lines.append("Interactive Elements (\(elements.count)):")
        if elements.isEmpty {
            lines.append("  (none visible)")
        } else {
            for item in elements {
                let ref = (item["ref"] as? String) ?? ""
                let role = (item["role"] as? String) ?? "element"
                let name = (item["name"] as? String) ?? ""
                let value = (item["value"] as? String) ?? ""
                let href = (item["href"] as? String) ?? ""
                let disabled = (item["disabled"] as? Bool) ?? false

                var desc = "  \(ref) [\(role)]"
                if !name.isEmpty { desc += " \"\(name)\"" }
                if !value.isEmpty { desc += " value=\"\(value)\"" }
                if !href.isEmpty { desc += " href=\"\(href)\"" }
                if disabled { desc += " (disabled)" }
                lines.append(desc)
            }
        }

        if !textPreview.isEmpty {
            lines.append("")
            lines.append("Visible Text:")
            lines.append(textPreview)
        }
        return lines.joined(separator: "\n")
    }

    func performAgentClick(ref: String?, selector: String?) async throws -> String {
        guard !isTornDown else {
            throw BrowserAutomationError.tabNotFound(id)
        }
        let raw = try await webView.callAsyncJavaScript(
            BrowserScripts.clickElementJS,
            arguments: [
                "ref": ref ?? "",
                "selector": selector ?? ""
            ],
            in: nil,
            contentWorld: BrowserScripts.automationWorld
        ) as? [String: Any]
        guard let raw else {
            throw BrowserAutomationError.snapshotEncodingFailed
        }
        if (raw["ok"] as? Bool) != true {
            let reason = (raw["error"] as? String) ?? "Unknown click error"
            throw NSError(domain: "PiCode.BrowserAutomation", code: 2, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        let tag = (raw["tag"] as? String) ?? "element"
        let label = (raw["label"] as? String) ?? ""
        let targetDesc = label.isEmpty ? "<\(tag)>" : "<\(tag)> \"\(label)\""
        return "Clicked \(targetDesc). Current URL: \(currentURL?.absoluteString ?? (raw["url"] as? String) ?? "")"
    }

    func performAgentType(
        ref: String?,
        selector: String?,
        text: String,
        clear: Bool,
        submit: Bool
    ) async throws -> String {
        guard !isTornDown else {
            throw BrowserAutomationError.tabNotFound(id)
        }
        let raw = try await webView.callAsyncJavaScript(
            BrowserScripts.typeElementJS,
            arguments: [
                "ref": ref ?? "",
                "selector": selector ?? "",
                "text": text,
                "clear": clear,
                "submit": submit
            ],
            in: nil,
            contentWorld: BrowserScripts.automationWorld
        ) as? [String: Any]
        guard let raw else {
            throw BrowserAutomationError.snapshotEncodingFailed
        }
        if (raw["ok"] as? Bool) != true {
            let reason = (raw["error"] as? String) ?? "Unknown typing error"
            throw NSError(domain: "PiCode.BrowserAutomation", code: 3, userInfo: [NSLocalizedDescriptionKey: reason])
        }
        let tag = (raw["tag"] as? String) ?? "input"
        let label = (raw["label"] as? String) ?? ""
        let len = (raw["valueLength"] as? Int) ?? text.count
        let targetDesc = label.isEmpty ? "<\(tag)>" : "<\(tag)> \"\(label)\""
        let submitNote = submit ? " and submitted" : ""
        return "Entered \(len) character(s) into \(targetDesc)\(submitNote)."
    }

    // MARK: - Internal bridge & delegate receivers

    fileprivate func handleBridgeEvents(_ events: [BrowserBridgeEvent]) {
        guard !isTornDown else { return }
        var errorDelta = 0
        var diagnosticsChanged = false
        for event in events {
            switch event {
            case .console(let entry):
                consoleLogs.append(entry)
                if entry.level == .error { errorDelta += 1 }
                if consoleLogs.count > Self.maxConsoleEntries {
                    let overflow = consoleLogs.count - Self.maxConsoleEntries
                    for evicted in consoleLogs.prefix(overflow) where evicted.level == .error {
                        errorDelta -= 1
                    }
                    consoleLogs.removeFirst(overflow)
                }
                diagnosticsChanged = true
            case .network(let entry):
                networkEntries.append(entry)
                if entry.isFailure { errorDelta += 1 }
                if networkEntries.count > Self.maxNetworkEntries {
                    let overflow = networkEntries.count - Self.maxNetworkEntries
                    for evicted in networkEntries.prefix(overflow) where evicted.isFailure {
                        errorDelta -= 1
                    }
                    networkEntries.removeFirst(overflow)
                }
                diagnosticsChanged = true
            case .elementPicked(let element):
                isElementPickerActive = false
                webView.isElementPickerActive = false
                lastPickedElement = element
                if let token = element.pickToken {
                    resolveFrameworkHint(token: token, for: element)
                }
            case .pickerCancelled:
                isElementPickerActive = false
                webView.isElementPickerActive = false
            case .selectionChanged(let hasSelection):
                webView.cachedHasSelection = hasSelection
            }
        }
        if errorDelta != 0 {
            errorCount = max(0, errorCount + errorDelta)
        }
        if diagnosticsChanged {
            diagnosticsRevision &+= 1
        }
    }

    private func resolveFrameworkHint(token: String, for element: BrowserPickedElement) {
        Task { @MainActor [weak self] in
            guard let self, !self.isTornDown else { return }
            let result = try? await self.webView.callAsyncJavaScript(
                BrowserScripts.frameworkHintLookupJS,
                arguments: ["token": token],
                in: nil,
                contentWorld: .page
            ) as? String
            guard let hint = result?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !hint.isEmpty,
                  var current = self.lastPickedElement,
                  current.pickToken == token else {
                return
            }
            current.frameworkHint = hint
            self.lastPickedElement = current
        }
    }

    fileprivate func handleDidCommitNavigation(url: URL?) {
        lastLoadError = nil
        if isElementPickerActive {
            isElementPickerActive = false
            webView.isElementPickerActive = false
        }
        lastPickedElement = nil
        webView.cachedHasSelection = false
        if let url, url.absoluteString != "about:blank" {
            onCommittedURL?(url)
        }
    }

    fileprivate func handleNavigationFailure(_ error: Error) {
        let nsError = error as NSError
        // Ignore expected cancellations (rapid redirects or user stop) and WebKit plugin-handled loads.
        if nsError.domain == NSURLErrorDomain && nsError.code == NSURLErrorCancelled {
            return
        }
        if nsError.domain == "WebKitErrorDomain" && nsError.code == 102 {
            return
        }
        lastLoadError = error.localizedDescription
    }

    fileprivate func evaluateAuthenticationChallenge(
        _ challenge: URLAuthenticationChallenge
    ) -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust else {
            return (.performDefaultHandling, nil)
        }
        // Strictly restrict self-signed TLS override to loopback hosts only.
        guard BrowserURLNormalizer.isLoopbackHost(space.host) else {
            return (.performDefaultHandling, nil)
        }

        let hostKey = "\(space.host.lowercased()):\(space.port)"
        if trustedLoopbackHosts.contains(hostKey) {
            return (.useCredential, URLCredential(trust: trust))
        }

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string("Trust local development certificate?")
        alert.informativeText = L10n.string(
            "“\(space.host):\(space.port)” presented a self-signed HTTPS certificate. Trust it for this browser tab session?"
        )
        alert.addButton(withTitle: L10n.string("Trust for Session"))
        alert.addButton(withTitle: L10n.string("Cancel"))

        if alert.runModal() == .alertFirstButtonReturn {
            trustedLoopbackHosts.insert(hostKey)
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.cancelAuthenticationChallenge, nil)
    }

    // MARK: - Teardown

    func tearDown() {
        guard !isTornDown else { return }
        isTornDown = true

        for observation in observations {
            observation.invalidate()
        }
        observations.removeAll()

        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.onContextMenuAction = nil
        webView.configuration.userContentController.removeAllScriptMessageHandlers()
        webView.configuration.userContentController.removeAllUserScripts()
        webView.removeFromSuperview()

        coordinator = nil
        trustedLoopbackHosts.removeAll()
        onRequestNewTab = nil
        onRequestPopupTab = nil
        onTabDidCloseByPage = nil
        onCommittedURL = nil
        onContextMenuAction = nil
    }
}

// MARK: - WebKit delegate coordinator

@MainActor
private final class TabWebViewCoordinator: NSObject, WKNavigationDelegate, WKUIDelegate, WKScriptMessageHandler {
    weak var tab: ManagedBrowserTab?

    init(tab: ManagedBrowserTab) {
        self.tab = tab
    }

    // MARK: WKScriptMessageHandler

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let tab else { return }
        let events = BrowserBridgeMessageParser.parseBatch(message.body)
        if !events.isEmpty {
            tab.handleBridgeEvents(events)
        }
    }

    // MARK: WKNavigationDelegate

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        preferences.allowsContentJavaScript = true
        preferences.preferredHTTPSNavigationPolicy = .keepAsRequested

        guard let url = navigationAction.request.url,
              BrowserURLNormalizer.isAllowedScheme(url.scheme) else {
            decisionHandler(.cancel, preferences)
            return
        }

        // Command-click or middle-click opens link in a sibling browser tab.
        let isCommandClick = navigationAction.modifierFlags.contains(.command)
        let isMiddleClick = navigationAction.buttonNumber == 2
        if navigationAction.navigationType == .linkActivated && (isCommandClick || isMiddleClick) {
            tab?.onRequestNewTab?(url)
            decisionHandler(.cancel, preferences)
            return
        }

        decisionHandler(.allow, preferences)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        tab?.handleDidCommitNavigation(url: webView.url)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: any Error) {
        tab?.handleNavigationFailure(error)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: any Error) {
        tab?.handleNavigationFailure(error)
    }

    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let tab else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        let (disposition, credential) = tab.evaluateAuthenticationChallenge(challenge)
        completionHandler(disposition, credential)
    }

    // MARK: WKUIDelegate

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let tab else { return nil }
        if let url = navigationAction.request.url, !BrowserURLNormalizer.isAllowedScheme(url.scheme) {
            return nil
        }
        // Create a managed sibling tab using the provided configuration so
        // `window.open` / OAuth popups preserve `window.opener` and cookies.
        return tab.onRequestPopupTab?(configuration, navigationAction)?.webView
    }

    func webViewDidClose(_ webView: WKWebView) {
        guard let tab else { return }
        tab.onTabDidCloseByPage?(tab.id)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor () -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? L10n.string("Browser")
        alert.informativeText = message
        alert.addButton(withTitle: L10n.string("OK"))
        alert.runModal()
        completionHandler()
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (Bool) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? L10n.string("Browser")
        alert.informativeText = message
        alert.addButton(withTitle: L10n.string("OK"))
        alert.addButton(withTitle: L10n.string("Cancel"))
        completionHandler(alert.runModal() == .alertFirstButtonReturn)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor (String?) -> Void
    ) {
        let alert = NSAlert()
        alert.messageText = frame.request.url?.host ?? L10n.string("Browser")
        alert.informativeText = prompt
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = defaultText ?? ""
        alert.accessoryView = field
        alert.addButton(withTitle: L10n.string("OK"))
        alert.addButton(withTitle: L10n.string("Cancel"))
        if alert.runModal() == .alertFirstButtonReturn {
            completionHandler(field.stringValue)
        } else {
            completionHandler(nil)
        }
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor ([URL]?) -> Void
    ) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = parameters.allowsDirectories
        panel.allowsMultipleSelection = parameters.allowsMultipleSelection
        if panel.runModal() == .OK {
            completionHandler(panel.urls)
        } else {
            completionHandler(nil)
        }
    }
}

// MARK: - Browser session manager

@Observable
@MainActor
final class BrowserSessionManager: BrowserAutomationHost {
    private var tabsByID: [UUID: ManagedBrowserTab] = [:]
    private var tabOrder: [UUID] = []
    @ObservationIgnored private var lastAccessByID: [UUID: Date] = [:]
    private var detectedDevURLsBySession: [String: [URL]] = [:]
    private var recentURLsByProject: [String: [String]] = [:]

    @ObservationIgnored private let historyFileURL: URL
    @ObservationIgnored private var saveHistoryTask: Task<Void, Never>?

    /// Wired by `AppState` so popup tabs and context-menu actions route cleanly.
    @ObservationIgnored var onTabRequestedOpenInInspector: ((ManagedBrowserTab) -> Void)?
    @ObservationIgnored var onAgentRequestedBrowserVisible: ((UUID, String) -> Void)?
    @ObservationIgnored var onTabClosedByPage: ((UUID, String) -> Void)?
    @ObservationIgnored var onContextMenuAction: ((UUID, PiWebViewContextMenuAction) -> Void)?

    init(historyFileURL: URL? = nil) {
        self.historyFileURL = historyFileURL ?? Self.defaultHistoryURL()
        loadHistory()
    }

    static func defaultHistoryURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent("PiCode", isDirectory: true)
            .appendingPathComponent("browser-history.json")
    }

    func tab(id: UUID) -> ManagedBrowserTab? {
        tabsByID[id]
    }

    func tabs(forSessionKey key: String) -> [ManagedBrowserTab] {
        tabOrder.compactMap { id in
            guard let tab = tabsByID[id], tab.sessionKey == key else { return nil }
            return tab
        }
    }

    var allTabIDs: [UUID] {
        tabOrder
    }

    @discardableResult
    func createTab(
        forSessionKey sessionKey: String,
        projectPath: String,
        initialURL: URL? = nil,
        profileMode: BrowserProfileMode = .projectIsolated,
        existingConfiguration: WKWebViewConfiguration? = nil
    ) -> ManagedBrowserTab {
        let tab = ManagedBrowserTab(
            sessionKey: sessionKey,
            projectPath: projectPath,
            profileMode: profileMode,
            initialURL: initialURL,
            existingConfiguration: existingConfiguration
        )
        wireCallbacks(for: tab)
        tabsByID[tab.id] = tab
        tabOrder.append(tab.id)
        lastAccessByID[tab.id] = Date()
        if let initialURL, initialURL.absoluteString != "about:blank" {
            recordRecentURL(initialURL, forProjectPath: projectPath)
        }
        return tab
    }

    func markActive(tabID: UUID) {
        lastAccessByID[tabID] = Date()
        tabsByID[tabID]?.wakeIfHibernated()
    }

    /// Hibernates least-recently-used background browser tabs beyond `maxLiveWebViews`
    /// so opening many pages across sessions does not accumulate gigabytes of WebContent RAM.
    func hibernateBackgroundTabs(keepingTabIDs protected: Set<UUID>, maxLiveWebViews: Int = 4) {
        let liveTabs = tabsByID.values.filter { !$0.isHibernated }
        guard liveTabs.count > maxLiveWebViews else { return }
        let ordered = liveTabs.sorted {
            (lastAccessByID[$0.id] ?? .distantPast) < (lastAccessByID[$1.id] ?? .distantPast)
        }
        var remainingLive = liveTabs.count
        for tab in ordered {
            if remainingLive <= maxLiveWebViews { break }
            if protected.contains(tab.id) { continue }
            tab.hibernate()
            if tab.isHibernated {
                remainingLive -= 1
            }
        }
    }

    private func wireCallbacks(for tab: ManagedBrowserTab) {
        tab.onCommittedURL = { [weak self, weak tab] url in
            guard let self, let tab else { return }
            self.recordRecentURL(url, forProjectPath: tab.projectPath)
        }
        tab.onRequestNewTab = { [weak self, weak tab] url in
            guard let self, let tab else { return }
            let created = self.createTab(
                forSessionKey: tab.sessionKey,
                projectPath: tab.projectPath,
                initialURL: url,
                profileMode: tab.profileMode
            )
            self.onTabRequestedOpenInInspector?(created)
        }
        tab.onRequestPopupTab = { [weak self, weak tab] configuration, navigationAction in
            guard let self, let tab else { return nil }
            let created = self.createTab(
                forSessionKey: tab.sessionKey,
                projectPath: tab.projectPath,
                initialURL: nil,
                profileMode: tab.profileMode,
                existingConfiguration: configuration
            )
            // When target="_blank" has a request URL, WebKit loads it automatically
            // into the returned WKWebView; keep addressText seeded for instant UI feedback.
            if let url = navigationAction.request.url, url.absoluteString != "about:blank" {
                created.addressText = url.absoluteString
            }
            self.onTabRequestedOpenInInspector?(created)
            return created
        }
        tab.onTabDidCloseByPage = { [weak self, weak tab] tabID in
            guard let self, let tab else { return }
            let key = tab.sessionKey
            self.closeTab(id: tabID)
            self.onTabClosedByPage?(tabID, key)
        }
        tab.onContextMenuAction = { [weak self] tabID, action in
            self?.onContextMenuAction?(tabID, action)
        }
    }

    func closeTab(id: UUID) {
        lastAccessByID.removeValue(forKey: id)
        guard let removed = tabsByID.removeValue(forKey: id) else { return }
        tabOrder.removeAll { $0 == id }
        removed.tearDown()
    }

    func closeTabs(forSessionKey key: String) {
        let matchingIDs = tabOrder.filter { tabsByID[$0]?.sessionKey == key }
        for id in matchingIDs {
            closeTab(id: id)
        }
        detectedDevURLsBySession.removeValue(forKey: key)
    }

    /// Re-keys live browser tabs and detected dev-server URLs when an ephemeral
    /// chat persists to disk or branches, preserving running web apps untouched.
    func migrate(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        for id in tabOrder {
            if let tab = tabsByID[id], tab.sessionKey == oldKey {
                tab.updateSessionKey(newKey)
            }
        }
        if let oldDetected = detectedDevURLsBySession.removeValue(forKey: oldKey) {
            let existing = detectedDevURLsBySession[newKey] ?? []
            detectedDevURLsBySession[newKey] = LocalDevURLDetector.merge(oldDetected.reversed(), into: existing)
        }
    }

    func stopAll() {
        flushHistorySynchronously()
        let active = Array(tabsByID.values)
        tabsByID.removeAll()
        tabOrder.removeAll()
        lastAccessByID.removeAll()
        detectedDevURLsBySession.removeAll()
        for tab in active {
            tab.tearDown()
        }
    }

    // MARK: - Dev-server URL sniffing & per-project recent history

    func recordDetectedDevURLs(_ urls: [URL], forSessionKey sessionKey: String) {
        guard !urls.isEmpty else { return }
        let existing = detectedDevURLsBySession[sessionKey] ?? []
        let merged = LocalDevURLDetector.merge(urls, into: existing, limit: 6)
        if merged != existing {
            detectedDevURLsBySession[sessionKey] = merged
        }
    }

    func detectedDevURLs(forSessionKey sessionKey: String) -> [URL] {
        detectedDevURLsBySession[sessionKey] ?? []
    }

    func recentURLs(forProjectPath projectPath: String) -> [URL] {
        let canonical = CanonicalPath.of(projectPath)
        return (recentURLsByProject[canonical] ?? []).compactMap(URL.init(string:))
    }

    func recordRecentURL(_ url: URL, forProjectPath projectPath: String) {
        guard BrowserURLNormalizer.isAllowedScheme(url.scheme),
              url.absoluteString != "about:blank" else { return }
        let canonical = CanonicalPath.of(projectPath)
        var list = recentURLsByProject[canonical] ?? []
        list.removeAll { $0 == url.absoluteString }
        list.insert(url.absoluteString, at: 0)
        if list.count > 8 {
            list = Array(list.prefix(8))
        }
        recentURLsByProject[canonical] = list
        scheduleSaveHistory()
    }

    func surfaceTabForAgent(_ tab: ManagedBrowserTab) {
        markActive(tabID: tab.id)
        onAgentRequestedBrowserVisible?(tab.id, tab.sessionKey)
    }

    // MARK: - BrowserAutomationHost (Phase 3 seam)

    func ensureActiveTab(
        forSessionKey key: String,
        projectPath: String,
        profileMode: BrowserProfileMode
    ) -> ManagedBrowserTab {
        if let existing = tabs(forSessionKey: key).last {
            return existing
        }
        return createTab(forSessionKey: key, projectPath: projectPath, profileMode: profileMode)
    }

    func navigate(tabID: UUID, url: URL) throws {
        guard let tab = tabsByID[tabID] else {
            throw BrowserAutomationError.tabNotFound(tabID)
        }
        guard BrowserURLNormalizer.isAllowedScheme(url.scheme) else {
            throw BrowserAutomationError.disallowedScheme(url.scheme ?? "")
        }
        tab.load(url)
    }

    func captureSnapshotPNG(tabID: UUID, clipRect: CGRect?) async throws -> Data {
        guard let tab = tabsByID[tabID] else {
            throw BrowserAutomationError.tabNotFound(tabID)
        }
        return try await tab.captureSnapshotPNG(clipRect: clipRect)
    }

    func diagnosticsSummary(
        tabID: UUID,
        maxEntries: Int
    ) -> (console: [BrowserConsoleEntry], network: [BrowserNetworkEntry]) {
        guard let tab = tabsByID[tabID] else { return ([], []) }
        return (
            Array(tab.consoleLogs.suffix(maxEntries)),
            Array(tab.networkEntries.suffix(maxEntries))
        )
    }

    // MARK: - Persistence

    private static let historyWriteQueue = DispatchQueue(label: "dev.picode.browser-history.io", qos: .utility)

    private func scheduleSaveHistory() {
        saveHistoryTask?.cancel()
        saveHistoryTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.saveHistoryNow()
        }
    }

    private func saveHistoryNow() {
        let snapshot = recentURLsByProject
        let url = historyFileURL
        Self.historyWriteQueue.async {
            Self.writeHistory(snapshot, to: url)
        }
    }

    /// Synchronously flushes any pending debounced browser history write (used on app termination).
    func flushHistorySynchronously() {
        let hadPending = saveHistoryTask != nil
        saveHistoryTask?.cancel()
        saveHistoryTask = nil
        let snapshot = recentURLsByProject
        let url = historyFileURL
        Self.historyWriteQueue.sync {
            if hadPending {
                Self.writeHistory(snapshot, to: url)
            }
        }
    }

    private nonisolated static func writeHistory(_ snapshot: [String: [String]], to url: URL) {
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder.piCode.encode(snapshot)
            try data.write(to: url, options: .atomic)
        } catch {
            // Best-effort history cache.
        }
    }

    private func loadHistory() {
        guard let data = try? Data(contentsOf: historyFileURL) else { return }
        recentURLsByProject = (try? JSONDecoder.piCode.decode([String: [String]].self, from: data)) ?? [:]
    }
}
