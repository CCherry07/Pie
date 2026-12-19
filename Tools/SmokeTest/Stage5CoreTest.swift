//
//  Stage5CoreTest.swift
//  PiCode smoke test — not part of the app target.
//
//  Verifies zero-dependency Stage 5 core browser models, URL normalization,
//  link routing policy, project-isolated UUIDv5 profile derivation, viewport
//  zoom calculation, terminal dev-server URL sniffing, JS bridge message
//  parsing & formatting, InspectorTab/ReviewAnnotation browser extensions, and
//  PreferencesStore browser defaults/persistence.
//

import CoreGraphics
import Foundation

@MainActor private var failures = 0
@MainActor private var checks = 0

@MainActor
private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !condition() {
        failures += 1
        fputs("FAIL: \(message)\n", stderr)
    }
}

@MainActor
private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String) {
    checks += 1
    if actual != expected {
        failures += 1
        fputs("FAIL: \(message)\n  expected: \(expected)\n  actual:   \(actual)\n", stderr)
    }
}

@MainActor
private func testURLNormalizationAndClassification() {
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput(":5173")?.absoluteString,
        "http://localhost:5173",
        "shorthand port normalizes to http://localhost"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput(":3000/dashboard?tab=1")?.absoluteString,
        "http://localhost:3000/dashboard?tab=1",
        "shorthand port with path and query preserves suffix"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput("localhost:8080")?.absoluteString,
        "http://localhost:8080",
        "bare localhost:port uses http"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput("127.0.0.1:4000/api")?.absoluteString,
        "http://127.0.0.1:4000/api",
        "bare 127.0.0.1:port uses http"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput("[::1]:3000")?.absoluteString,
        "http://[::1]:3000",
        "bare IPv6 loopback uses http"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput("app.local:5173")?.absoluteString,
        "http://app.local:5173",
        "bare .local host uses http"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput("developer.apple.com/documentation")?.absoluteString,
        "https://developer.apple.com/documentation",
        "bare external domain defaults to https"
    )
    expectEqual(
        BrowserURLNormalizer.normalizeUserInput("about:blank")?.absoluteString,
        "about:blank",
        "about:blank is allowed"
    )

    // Dangerous schemes & invalid input must be rejected.
    expect(BrowserURLNormalizer.normalizeUserInput("javascript:alert(1)") == nil, "rejects javascript: scheme")
    expect(BrowserURLNormalizer.normalizeUserInput("file:///etc/passwd") == nil, "rejects file: scheme")
    expect(BrowserURLNormalizer.normalizeUserInput("data:text/html,<h1>x</h1>") == nil, "rejects data: scheme")
    expect(BrowserURLNormalizer.normalizeUserInput("   ") == nil, "rejects blank input")
    expect(BrowserURLNormalizer.normalizeUserInput("hello world") == nil, "rejects whitespace non-URL")

    // Local dev vs external classification.
    expect(BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "http://localhost:5173")!), "localhost is local dev")
    expect(BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "http://sub.localhost:3000")!), "*.localhost is local dev")
    expect(BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "http://127.0.0.1:8080")!), "127.0.0.1 is local dev")
    expect(BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "http://[::1]:4000")!), "::1 is local dev")
    expect(BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "http://my-mac.local:3000")!), "*.local is local dev")
    expect(!BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "https://github.com")!), "github.com is external")
    expect(!BrowserURLNormalizer.isLocalDevelopmentURL(URL(string: "https://localhost.evil.com")!), "localhost.evil.com is external")

    // Strict loopback host check for TLS certificate override boundary.
    expect(BrowserURLNormalizer.isLoopbackHost("localhost"), "localhost is loopback")
    expect(BrowserURLNormalizer.isLoopbackHost("LOCALHOST"), "LOCALHOST is loopback (case-insensitive)")
    expect(BrowserURLNormalizer.isLoopbackHost("127.0.0.1"), "127.0.0.1 is loopback")
    expect(BrowserURLNormalizer.isLoopbackHost("::1"), "::1 is loopback")
    expect(!BrowserURLNormalizer.isLoopbackHost("192.168.1.10"), "LAN IP is NOT loopback")
    expect(!BrowserURLNormalizer.isLoopbackHost("my-mac.local"), ".local is NOT loopback")
    expect(!BrowserURLNormalizer.isLoopbackHost("localhost.evil.com"), "spoofed domain is NOT loopback")
    expect(!BrowserURLNormalizer.isLoopbackHost(nil), "nil host is NOT loopback")
}

@MainActor
private func testLinkRoutingPolicy() {
    let localURL = URL(string: "http://localhost:5173/home")!
    let externalURL = URL(string: "https://developer.apple.com")!
    let mailtoURL = URL(string: "mailto:test@example.com")!

    expect(BrowserLinkRoutingPolicy.localDevOnly.shouldOpenInBuiltInBrowser(localURL), "localDevOnly opens localhost in panel")
    expect(!BrowserLinkRoutingPolicy.localDevOnly.shouldOpenInBuiltInBrowser(externalURL), "localDevOnly sends external to system browser")
    expect(!BrowserLinkRoutingPolicy.localDevOnly.shouldOpenInBuiltInBrowser(mailtoURL), "localDevOnly rejects non-http(s)")

    expect(BrowserLinkRoutingPolicy.allInPanel.shouldOpenInBuiltInBrowser(localURL), "allInPanel opens localhost")
    expect(BrowserLinkRoutingPolicy.allInPanel.shouldOpenInBuiltInBrowser(externalURL), "allInPanel opens external https")
    expect(!BrowserLinkRoutingPolicy.allInPanel.shouldOpenInBuiltInBrowser(mailtoURL), "allInPanel rejects mailto")

    expect(!BrowserLinkRoutingPolicy.alwaysExternal.shouldOpenInBuiltInBrowser(localURL), "alwaysExternal skips localhost")
    expect(!BrowserLinkRoutingPolicy.alwaysExternal.shouldOpenInBuiltInBrowser(externalURL), "alwaysExternal skips external")
}

@MainActor
private func testProfileUUIDAndViewportZoom() {
    let id1 = BrowserProfileMode.projectStoreIdentifier(for: "/tmp/pie-project-a")
    let id2 = BrowserProfileMode.projectStoreIdentifier(for: "/tmp/pie-project-a/")
    let id3 = BrowserProfileMode.projectStoreIdentifier(for: "/tmp/pie-project-b")

    expectEqual(id1, id2, "projectStoreIdentifier normalizes trailing slash identically")
    expect(id1 != id3, "distinct projects derive distinct store identifiers")

    // Verify RFC 4122 UUIDv5 version & variant bits.
    let bytes = withUnsafeBytes(of: id1.uuid) { Array($0) }
    expectEqual(bytes[6] & 0xF0, 0x50, "UUIDv5 version nibble is 5")
    expectEqual(bytes[8] & 0xC0, 0x80, "UUIDv5 variant bits match RFC 4122")

    // Viewport preset zoom calculations.
    expectEqual(BrowserViewportPreset.responsive.logicalWidth, nil, "responsive has no fixed logical width")
    expectEqual(BrowserViewportPreset.responsive.recommendedZoom(forAvailableWidth: 500), 1.0, "responsive zoom is 1.0")
    expectEqual(BrowserViewportPreset.desktop1280.recommendedZoom(forAvailableWidth: 1400), 1.0, "desktop1280 does not upscale past 1.0")
    let narrowDesktopZoom = BrowserViewportPreset.desktop1280.recommendedZoom(forAvailableWidth: 640)
    expect(abs(narrowDesktopZoom - 0.5) < 0.001, "desktop1280 scales proportionally at 640pt")
    let tinyZoom = BrowserViewportPreset.desktop1280.recommendedZoom(forAvailableWidth: 100)
    expectEqual(tinyZoom, 0.35, "desktop1280 clamps minimum zoom to 0.35")
}

@MainActor
private func testLocalDevURLDetector() {
    let viteOutput = "\u{001B}[32m➜\u{001B}[0m  Local:   \u{001B}[36mhttp://localhost:5173/\u{001B}[0m\n"
        + "\u{001B}[32m➜\u{001B}[0m  Network: \u{001B}[2muse --host to expose\u{001B}[0m"
    let stripped = LocalDevURLDetector.stripANSIEscapes(viteOutput)
    expect(!stripped.contains("\u{001B}"), "stripANSIEscapes removes escape sequences")

    let extracted = LocalDevURLDetector.extractURLs(from: viteOutput)
    expectEqual(extracted.map(\.absoluteString), ["http://localhost:5173/"], "extracts Vite ANSI-colored localhost URL")

    let mixed = """
    Server started on http://0.0.0.0:8000/api, docs at http://127.0.0.1:3000/docs).
    External link https://example.com:8080/ignore should be ignored.
    Also ready on https://localhost:8443/app.
    """
    let mixedURLs = LocalDevURLDetector.extractURLs(from: mixed)
    expectEqual(
        mixedURLs.map(\.absoluteString),
        ["http://localhost:8000/api", "http://127.0.0.1:3000/docs", "https://localhost:8443/app"],
        "normalizes 0.0.0.0 -> localhost, trims punctuation, ignores external hosts"
    )

    // Deduplication and limit capping.
    let existing = (1...6).compactMap { URL(string: "http://localhost:\(3000 + $0)") }
    let merged = LocalDevURLDetector.merge(
        [URL(string: "http://localhost:3003/newpath")!, URL(string: "http://localhost:9000")!],
        into: existing,
        limit: 6
    )
    expectEqual(merged.count, 6, "merge caps detected URLs to limit")
    expectEqual(merged[0].absoluteString, "http://localhost:9000", "newest URL promoted to front")
    expectEqual(merged[1].absoluteString, "http://localhost:3003/newpath", "updated path for same origin replaces older entry")
}

@MainActor
private func testBridgeParserAndContextFormatting() {
    let hugeMessage = String(repeating: "A", count: 5_000)
    let consolePayload: [String: Any] = [
        "kind": "console",
        "level": "error",
        "message": hugeMessage,
        "stack": "TypeError: x is undefined\n  at App.tsx:42:9",
        "sourceURL": "http://localhost:5173/src/App.tsx",
        "lineNumber": 42
    ]
    if case .console(let entry) = BrowserBridgeMessageParser.parse(consolePayload) {
        expectEqual(entry.level, .error, "parses console error level")
        expect(entry.message.count <= 4_000, "clips oversized console message")
        expectEqual(entry.lineNumber, 42, "parses console line number")
    } else {
        expect(false, "expected console bridge event")
    }

    let networkPayload: [String: Any] = [
        "kind": "network",
        "transport": "fetch",
        "method": "POST",
        "url": "http://localhost:5173/api/checkout",
        "status": 500,
        "durationMs": 143,
        "errorText": "Internal Server Error"
    ]
    if case .network(let entry) = BrowserBridgeMessageParser.parse(networkPayload) {
        expectEqual(entry.kind, .fetch, "parses fetch transport")
        expectEqual(entry.status, 500, "parses HTTP status")
        expect(entry.isFailure, "500 status marked as failure")
        let md = BrowserContextFormatter.formatNetworkEntries([entry])
        expect(md.contains("POST") && md.contains("500") && md.contains("/api/checkout"), "formats network failure markdown")
    } else {
        expect(false, "expected network bridge event")
    }

    let hugeHTML = "<div>" + String(repeating: "x", count: 2_000) + "</div>"
    let elementPayload: [String: Any] = [
        "kind": "elementPicked",
        "pageURL": "http://localhost:5173/checkout",
        "pageTitle": "Checkout",
        "selector": "button[data-testid=\"pay-now\"]",
        "tagName": "button",
        "idAttribute": "pay-btn",
        "classNames": ["btn", "btn-primary"],
        "textPreview": "Pay Now",
        "outerHTMLSnippet": hugeHTML,
        "rect": ["x": 120.0, "y": 240.0, "width": 160.0, "height": 44.0],
        "computedStyles": ["display": "inline-flex", "backgroundColor": "rgb(0, 122, 255)"],
        "frameworkHint": "React <PayButton> (src/components/PayButton.tsx:28)"
    ]
    if case .elementPicked(let element) = BrowserBridgeMessageParser.parse(elementPayload) {
        expect(element.outerHTMLSnippet.count <= 1_500, "clips oversized outerHTML")
        expectEqual(element.boundingRect, CGRect(x: 120, y: 240, width: 160, height: 44), "parses element rect")
        let md = BrowserContextFormatter.formatElement(element)
        expect(md.contains("button[data-testid=\"pay-now\"]"), "element markdown includes selector")
        expect(md.contains("React <PayButton>"), "element markdown includes framework hint")
        expect(md.contains("```html"), "element markdown includes fenced html")
    } else {
        expect(false, "expected elementPicked bridge event")
    }

    expect(BrowserBridgeMessageParser.parse("invalid") == nil, "rejects non-dictionary payload")
    expect(BrowserBridgeMessageParser.parse(["kind": "unknown"]) == nil, "rejects unknown bridge kind")
}

@MainActor
private func testInspectorTabAndReviewAnnotationBrowserExtensions() {
    let tabA = InspectorTab.browser(id: UUID())
    let tabB = InspectorTab.browser(id: UUID())
    expect(!tabA.isPinned, "browser tab is dynamic (not pinned)")
    expect(tabA.id.hasPrefix("browser:"), "browser tab id prefix")

    var workspace = InspectorWorkspace()
    workspace.open(tabA)
    workspace.open(tabB)
    expectEqual(workspace.activeTab, tabB, "activeTab becomes newest browser tab")
    expectEqual(workspace.dynamicTabs, [tabA, tabB], "dynamicTabs tracks open browser tabs")
    workspace.close(tabB)
    expectEqual(workspace.activeTab, tabA, "closing active browser tab falls back to left neighbor")
    workspace.close(tabA)
    expectEqual(workspace.activeTab, .changes, "closing last browser tab falls back to pinned tab")

    let browserTabID = UUID()
    let source = AnnotationSource.browser(
        tabID: browserTabID,
        url: "http://localhost:5173/settings",
        title: "Settings Page",
        selector: "form.profile-form"
    )
    expectEqual(source.compactBadgeText, "localhost:5173", "browser annotation badge prefers host:port")
    expectEqual(source.displayTitle, "Settings Page", "browser annotation title uses page title")

    let annotation = ReviewAnnotation(
        source: source,
        quote: "Save button overlaps footer on narrow screens",
        body: "Fix flex wrapping in profile form"
    )
    let formatted = ReviewAnnotationFormatter.format([annotation])
    expect(formatted.contains("http://localhost:5173/settings"), "formatted annotation contains URL")
    expect(formatted.contains("form.profile-form"), "formatted annotation contains selector")
    expect(formatted.contains("Fix flex wrapping"), "formatted annotation contains body")

    let snapshot = TextSelectionSnapshot(
        source: source,
        selectedText: "Email notifications",
        screenRect: .zero,
        windowNumber: 1
    )
    let direct = ReviewAnnotationFormatter.formatDirectQuote(snapshot, note: "Make this toggle bold")
    expect(direct.contains("Regarding `http://localhost:5173/settings`"), "direct quote references browser URL")
    expect(direct.contains("Make this toggle bold"), "direct quote appends user note")
}

@MainActor
private func testPreferencesStoreStage5DefaultsAndPersistence() {
    let suiteName = "Stage5CoreTest-\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suiteName) else {
        expect(false, "could not create isolated UserDefaults suite")
        return
    }
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let store = PreferencesStore(defaults: defaults)
    expectEqual(store.browserLinkRoutingPolicy, .localDevOnly, "default browserLinkRoutingPolicy is localDevOnly")
    expectEqual(store.browserDefaultProfileMode, .projectIsolated, "default browserDefaultProfileMode is projectIsolated")
    expectEqual(store.browserAlwaysOnTop, false, "default browserAlwaysOnTop is false")
    expectEqual(store.detectTerminalDevServerURLs, true, "default detectTerminalDevServerURLs is true")

    store.browserLinkRoutingPolicy = .allInPanel
    store.browserDefaultProfileMode = .ephemeral
    store.browserAlwaysOnTop = true
    store.detectTerminalDevServerURLs = false
    store.persist()

    let reloaded = PreferencesStore(defaults: defaults)
    expectEqual(reloaded.browserLinkRoutingPolicy, .allInPanel, "persists browserLinkRoutingPolicy")
    expectEqual(reloaded.browserDefaultProfileMode, .ephemeral, "persists browserDefaultProfileMode")
    expectEqual(reloaded.browserAlwaysOnTop, true, "persists browserAlwaysOnTop")
    expectEqual(reloaded.detectTerminalDevServerURLs, false, "persists detectTerminalDevServerURLs")
}

@main
struct Stage5CoreTestMain {
    @MainActor
    static func main() {
        testURLNormalizationAndClassification()
        testLinkRoutingPolicy()
        testProfileUUIDAndViewportZoom()
        testLocalDevURLDetector()
        testBridgeParserAndContextFormatting()
        testInspectorTabAndReviewAnnotationBrowserExtensions()
        testPreferencesStoreStage5DefaultsAndPersistence()

        print("Stage5CoreTest: \(checks - failures)/\(checks) checks passed")
        if failures > 0 {
            exit(1)
        }
    }
}
