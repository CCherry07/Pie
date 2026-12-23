//
//  FileRenderModelsTests.swift
//  PiCodeTests
//
//  Unit tests for dual-mode file rendering classification, JSON/JSONL tree
//  parsing & filtering, RFC 4180 CSV/TSV parsing, and sandboxed SVG/HTML
//  preview document generation.
//

import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Pie

final class FileRenderModelsTests: XCTestCase {
    @MainActor
    func testMissingFileInspectorDoesNotInflateWindowHeight() async {
        let state = PreviewFixtures.makeAppState(language: .simplifiedChinese, isInspectorVisible: true)
        state.openInInspector(path: "/Users/bytedance/Documents/pi-rs-community/AGENTS.md", line: nil)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
            backing: .buffered,
            defer: false
        )
        let hosting = NSHostingView(rootView: RootView(state: state).frame(minWidth: 900, minHeight: 560))
        window.contentView = hosting
        window.makeKeyAndOrderFront(nil)

        for _ in 0..<5 {
            try? await Task.sleep(for: .milliseconds(80))
        }

        let splitFrame = hosting.subviews.first?.frame ?? .zero
        XCTAssertLessThanOrEqual(
            hosting.fittingSize.height,
            800,
            "Opening a nonexistent file must not inflate RootView minimum fitting height (\(hosting.fittingSize.height))"
        )
        XCTAssertLessThanOrEqual(
            splitFrame.height,
            801,
            "SystemSplitView height must stay within the window bounds (\(splitFrame))"
        )
        XCTAssertGreaterThanOrEqual(
            splitFrame.origin.y,
            -1,
            "SystemSplitView origin must not be pushed above the top of the window (\(splitFrame))"
        )

        window.orderOut(nil)
    }

    // MARK: - FileRenderKind Detection

    func testFileRenderKindDetectsSupportedExtensionsAndDefaultsToPreview() {
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/README.md"), .markdown)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/docs/guide.MARKDOWN"), .markdown)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/page.mdx"), .markdown)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/logo.svg"), .svg)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/index.html"), .html)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/legacy.HTM"), .html)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/package.json"), .json)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/map.geojson"), .json)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/events.jsonl"), .jsonl)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/stream.ndjson"), .jsonl)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/metrics.csv"), .csv)
        XCTAssertEqual(FileRenderKind.detect(forPath: "/repo/table.tsv"), .tsv)

        // Regular code & raster images are not dual-mode text renderers
        XCTAssertNil(FileRenderKind.detect(forPath: "/repo/App.swift"))
        XCTAssertNil(FileRenderKind.detect(forPath: "/repo/main.rs"))
        XCTAssertNil(FileRenderKind.detect(forPath: "/repo/icon.png"))

        for kind in FileRenderKind.allCases {
            XCTAssertEqual(kind.defaultMode, .preview)
        }
    }

    // MARK: - JSON / JSONL Parser

    func testJSONParserDistinguishesBooleansNumbersNullsAndNestedContainers() throws {
        let json = """
        {
          "name": "pie",
          "enabled": true,
          "disabled": false,
          "count": 42,
          "zero": 0,
          "empty": null,
          "tags": ["swift", "rust"]
        }
        """

        let payload = try FileJSONParser.parse(json).get()
        XCTAssertFalse(payload.truncated)
        guard case .object(let children) = payload.root.value else {
            return XCTFail("Expected root object")
        }

        let byKey = Dictionary(uniqueKeysWithValues: children.compactMap { node in
            node.key.map { ($0, node.value) }
        })
        XCTAssertEqual(byKey["name"], .string("pie"))
        XCTAssertEqual(byKey["enabled"], .bool(true))
        XCTAssertEqual(byKey["disabled"], .bool(false))
        XCTAssertEqual(byKey["count"], .number("42"))
        XCTAssertEqual(byKey["zero"], .number("0"))
        XCTAssertEqual(byKey["empty"], .null)
        if case .array(let tags)? = byKey["tags"] {
            XCTAssertEqual(tags.map(\.value), [.string("swift"), .string("rust")])
        } else {
            XCTFail("Expected tags array")
        }
    }

    func testJSONParserHandlesJSONLinesAndReportsInvalidLine() throws {
        let jsonl = """
        {"id": 1, "ok": true}
        {"id": 2, "ok": false}
        """
        let payload = try FileJSONParser.parse(jsonl, isJSONLines: true).get()
        guard case .array(let items) = payload.root.value else {
            return XCTFail("Expected JSONL root array")
        }
        XCTAssertEqual(items.count, 2)

        let badJSONL = "{\"id\": 1}\n{not valid json}"
        switch FileJSONParser.parse(badJSONL, isJSONLines: true) {
        case .success:
            XCTFail("Expected JSONL parse failure")
        case .failure(let error):
            XCTAssertTrue(error.message.contains("Line 2"))
        }
    }

    func testJSONFilterAndFlattenExpandMatches() throws {
        let json = """
        {
          "alpha": { "nested": "hello" },
          "beta": { "other": "world" }
        }
        """
        let payload = try FileJSONParser.parse(json).get()
        let filtered = try XCTUnwrap(FileJSONParser.filter(payload.root, query: "hello"))
        let rows = FileJSONParser.flatten(root: filtered, expandedIDs: [], forceExpandAll: true)
        XCTAssertEqual(rows.map(\.node.id), ["$", "$.alpha", "$.alpha.nested"])
    }

    // MARK: - CSV / TSV Parser

    func testCSVParserHandlesQuotesEscapesEmbeddedNewlinesBOMAndRaggedRows() {
        let csv = "\u{FEFF}name,note,score\r\n\"Alice, A.\",\"Line 1\nLine \"\"2\"\"\",98\r\nBob,Simple\r\n"
        let table = FileCSVParser.parse(csv, delimiter: ",")

        XCTAssertEqual(table.headers, ["name", "note", "score"])
        XCTAssertEqual(table.totalRowCount, 2)
        XCTAssertFalse(table.isTruncated)
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[0], ["Alice, A.", "Line 1\nLine \"2\"", "98"])
        XCTAssertEqual(table.rows[1], ["Bob", "Simple", ""])
    }

    func testTSVParserAndRowTruncation() {
        let tsv = "k\tv\na\t1\nb\t2\nc\t3\n"
        let table = FileCSVParser.parse(tsv, delimiter: "\t", maxRows: 2)
        XCTAssertEqual(table.headers, ["k", "v"])
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.totalRowCount, 3)
        XCTAssertTrue(table.isTruncated)
    }

    // MARK: - Sandboxed SVG & HTML Document Builder

    func testSandboxedHTMLAndSVGStripScriptTagsAndIncludeStrictCSP() {
        let svg = "<svg><script>alert(1)</script><circle r=\"10\"/></svg>"
        let wrappedSVG = FileHTMLPreviewDocument.svgDocument(svgMarkup: svg, backdrop: .checker)
        XCTAssertTrue(wrappedSVG.contains("Content-Security-Policy"))
        XCTAssertTrue(wrappedSVG.contains("default-src 'none'"))
        XCTAssertFalse(wrappedSVG.contains("alert(1)"))
        XCTAssertTrue(wrappedSVG.contains("<circle r=\"10\"/>"))

        let html = "<html><head><title>Demo</title></head><body><h1>Hi</h1><script type=\"text/javascript\">evil()</script></body></html>"
        let wrappedHTML = FileHTMLPreviewDocument.staticHTMLDocument(rawHTML: html)
        XCTAssertTrue(wrappedHTML.contains("Content-Security-Policy"))
        XCTAssertFalse(wrappedHTML.contains("evil()"))
        XCTAssertTrue(wrappedHTML.contains("<h1>Hi</h1>"))
    }

    func testMarkdownDocumentUsesNonceCSPSharedSyntaxPaletteAndSafePayloadEscaping() {
        let md = """
        # Architecture

        See Sources/App.swift:42 and </script><script>alert(1)</script>

        ```swift
        let ok = true
        ```
        """
        let doc = FileHTMLPreviewDocument.markdownDocument(
            markdown: md,
            options: .init(
                isDark: true,
                preset: .tokyoNight,
                baseFontSize: 15,
                codeFontFamily: "JetBrains Mono",
                isCompact: false
            )
        )
        XCTAssertTrue(doc.contains("Content-Security-Policy"))
        XCTAssertTrue(doc.contains("default-src 'none'"))
        XCTAssertTrue(doc.contains("script-src 'nonce-"))
        // Tokyo Night dark keyword, string, canvas, and Markdown hexes from pi-rs ThemePalette
        XCTAssertTrue(doc.contains("--syn-kw: #bb9af7"))
        XCTAssertTrue(doc.contains("--syn-str: #9ece6a"))
        XCTAssertTrue(doc.contains("--bg: #1a1b26"))
        XCTAssertTrue(doc.contains("--md-heading: #7aa2f7"))
        XCTAssertTrue(doc.contains("--md-link: #7dcfff"))
        XCTAssertTrue(doc.contains("--md-code-fg: #73daca"))
        XCTAssertTrue(doc.contains("--selection-bg:"))
        XCTAssertTrue(doc.contains("--accent-fg:"))
        // Raw closing script tags must be escaped inside the JSON payload
        XCTAssertFalse(doc.contains("</script><script>alert(1)</script>"))
        XCTAssertTrue(doc.contains("<\\/script>"))
        // File paths are preprocessed into clickable picode://file links (JSON escapes `/` as `\/`)
        XCTAssertTrue(doc.contains(#"picode:\/\/file?path=Sources\/App.swift&line=42"#))
    }

    // MARK: - Preview Annotation Source Locators

    func testJSONLineIndexerAndParserAssignAccurateSourceLinesForNestedJSONAndJSONL() throws {
        let json = """
        {
          "alpha": {
            "nested": "hello",
            "list": [
              10,
              20
            ]
          },
          "beta": true
        }
        """
        let payload = try FileJSONParser.parse(json).get()
        XCTAssertEqual(payload.root.sourceStartLine, 1)
        XCTAssertEqual(payload.root.sourceEndLine, 10)

        let alpha = try XCTUnwrap(payload.root.children.first(where: { $0.key == "alpha" }))
        XCTAssertEqual(alpha.sourceStartLine, 2)
        XCTAssertEqual(alpha.sourceEndLine, 8)

        let nested = try XCTUnwrap(alpha.children.first(where: { $0.key == "nested" }))
        XCTAssertEqual(nested.sourceStartLine, 3)
        XCTAssertEqual(nested.sourceEndLine, 3)
        XCTAssertTrue(nested.annotationSnippetText.contains("$.alpha.nested"))
        XCTAssertTrue(nested.annotationSnippetText.contains(#""nested": "hello""#))

        let list = try XCTUnwrap(alpha.children.first(where: { $0.key == "list" }))
        XCTAssertEqual(list.sourceStartLine, 4)
        XCTAssertEqual(list.sourceEndLine, 7)
        XCTAssertEqual(list.children[0].sourceStartLine, 5)
        XCTAssertEqual(list.children[1].sourceStartLine, 6)

        let beta = try XCTUnwrap(payload.root.children.first(where: { $0.key == "beta" }))
        XCTAssertEqual(beta.sourceStartLine, 9)
        XCTAssertEqual(beta.sourceEndLine, 9)

        // JSONL with blank line between records
        let jsonl = "{\"id\": 1}\n\n{\"id\": 2}\n"
        let jsonlPayload = try FileJSONParser.parse(jsonl, isJSONLines: true).get()
        XCTAssertEqual(jsonlPayload.root.children.count, 2)
        XCTAssertEqual(jsonlPayload.root.children[0].sourceStartLine, 1)
        XCTAssertEqual(jsonlPayload.root.children[1].sourceStartLine, 3)
    }

    func testCSVParserTracksExactSourceLineRangesAcrossMultilineQuotedCells() {
        let csv = "\u{FEFF}name,note,score\r\n\"Alice, A.\",\"Line 1\nLine \"\"2\"\"\",98\r\nBob,Simple,90\r\n"
        let table = FileCSVParser.parse(csv, delimiter: ",")
        XCTAssertEqual(table.headerLineRange, 1...1)
        XCTAssertEqual(table.lineRange(forDataRowIndex: 1), 2...3)
        XCTAssertEqual(table.lineRange(forDataRowIndex: 2), 4...4)
    }

    func testFilePreviewSourceLocatorMatchesMarkdownHTMLAndDisambiguatesWithHeading() {
        let markdown = """
        # Overview

        Intro line with **bold text** and `inlineCode` plus [a link](https://example.com).

        ## Alpha

        Shared status note.

        ## Beta

        Shared status note.
        Second line under beta.
        """

        // Inline Markdown markers stripped when rendered
        XCTAssertEqual(
            FilePreviewSourceLocator.locateLineRange(
                for: "Intro line with bold text and inlineCode plus a link.",
                in: markdown
            ),
            3...3
        )

        // Heading hint disambiguates repeated text under ## Beta vs ## Alpha
        XCTAssertEqual(
            FilePreviewSourceLocator.locateLineRange(
                for: "Shared status note.",
                in: markdown,
                headingHint: "Beta"
            ),
            11...11
        )
        XCTAssertEqual(
            FilePreviewSourceLocator.locateLineRange(
                for: "Shared status note.",
                in: markdown,
                headingHint: "Alpha"
            ),
            7...7
        )

        // Multi-line selection spans exact lines
        XCTAssertEqual(
            FilePreviewSourceLocator.locateLineRange(
                for: "Shared status note.\nSecond line under beta.",
                in: markdown,
                headingHint: "Beta"
            ),
            11...12
        )

        // HTML markup stripped cleanly
        let html = """
        <!doctype html>
        <html>
        <body>
          <h1>Release Notes</h1>
          <p>Added <strong>annotation</strong> support.</p>
        </body>
        </html>
        """
        XCTAssertEqual(
            FilePreviewSourceLocator.locateLineRange(
                for: "Added annotation support.",
                in: html,
                headingHint: "Release Notes"
            ),
            5...5
        )

        // UTF-16 range to line range helper
        let code = "line1\nline2\nline3" as NSString
        XCTAssertEqual(
            FilePreviewSourceLocator.lineRange(forUTF16Range: NSRange(location: 6, length: 11), in: code),
            2...3
        )
    }

    func testAnnotationSurfaceTagFileSupportsDynamicLineRange() {
        let tag = AnnotationSurfaceTag.file(filePath: "docs/README.md")
        XCTAssertEqual(
            tag.makeSource(lineRange: 14...18),
            .file(filePath: "docs/README.md", startLine: 14, endLine: 18)
        )
        XCTAssertEqual(
            tag.makeSource(),
            .file(filePath: "docs/README.md", startLine: 1, endLine: 1)
        )
    }

    @MainActor
    func testSandboxedStaticWebViewBlocksPageScriptsWhileIsolatedWorldCapturesSelection() async throws {
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
            func webView(
                _ webView: WKWebView,
                decidePolicyFor navigationAction: WKNavigationAction,
                preferences: WKWebpagePreferences,
                decisionHandler: @escaping @MainActor (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
            ) {
                preferences.allowsContentJavaScript = false
                decisionHandler(.allow, preferences)
            }
        }

        final class MessageCapture: NSObject, WKScriptMessageHandler {
            var lastBody: Any?
            func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
                lastBody = message.body
            }
        }

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.allowsContentJavaScript = false
        let messageCapture = MessageCapture()
        config.userContentController.addUserScript(FilePreviewWebSelectionBridge.makeObserverUserScript())
        config.userContentController.add(
            messageCapture,
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld,
            name: FilePreviewWebSelectionBridge.handlerName
        )

        let webView = PreviewAnnotatableWKWebView(frame: NSRect(x: 0, y: 0, width: 480, height: 320), configuration: config)
        let delegate = FinishDelegate()
        webView.navigationDelegate = delegate

        let rawHTML = """
        <html><body>
        <h1>Heading One</h1>
        <p id="target">Static HTML preview selectable passage</p>
        <script>document.getElementById('target').textContent = 'PWNED';</script>
        </body></html>
        """
        let safeDoc = FileHTMLPreviewDocument.staticHTMLDocument(rawHTML: rawHTML)

        await withCheckedContinuation { continuation in
            var resumed = false
            delegate.onFinish = {
                guard !resumed else { return }
                resumed = true
                continuation.resume()
            }
            webView.loadHTMLString(safeDoc, baseURL: nil)
        }

        // Select the paragraph inside the isolated content world and read it back
        let result = try await webView.callAsyncJavaScript(
            """
            const p = document.getElementById('target');
            const range = document.createRange();
            range.selectNodeContents(p);
            const sel = window.getSelection();
            sel.removeAllRanges();
            sel.addRange(range);
            return window.__pieReadFilePreviewSelection ? window.__pieReadFilePreviewSelection() : null;
            """,
            arguments: [:],
            in: nil,
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld
        )

        let parsed = FilePreviewWebSelectionBridge.parseSelectionPayload(result as Any)
        XCTAssertEqual(parsed?.text, "Static HTML preview selectable passage")
        XCTAssertEqual(parsed?.heading, "Heading One")

        // Verify page-world script never modified the DOM
        XCTAssertNotEqual(parsed?.text, "PWNED")

        config.userContentController.removeScriptMessageHandler(
            forName: FilePreviewWebSelectionBridge.handlerName,
            contentWorld: FilePreviewWebSelectionBridge.isolatedWorld
        )
        webView.navigationDelegate = nil
    }

    @MainActor
    func testPreviewAnnotatableWKWebViewBuildsContextMenuForSelectionAndSnapshot() {
        let webView = PreviewAnnotatableWKWebView(frame: NSRect(x: 0, y: 0, width: 320, height: 240))
        webView.onContextMenuAction = { _ in }

        let dummyEvent = NSEvent.mouseEvent(
            with: .rightMouseDown,
            location: NSPoint(x: 10, y: 10),
            modifierFlags: [],
            timestamp: 0,
            windowNumber: 0,
            context: nil,
            eventNumber: 0,
            clickCount: 1,
            pressure: 1
        )!

        // Case 1: Selection present, no rendered snapshot (e.g., Markdown)
        webView.cachedHasSelection = true
        webView.supportsRenderedSnapshot = false
        let mdMenu = NSMenu()
        webView.willOpenMenu(mdMenu, with: dummyEvent)
        let mdTags = mdMenu.items.compactMap { FilePreviewWebMenuAction(rawValue: $0.tag) }
        XCTAssertEqual(mdTags, [.annotateSelection, .askSidecar, .quoteInMain])

        // Case 2: No selection, rendered snapshot supported (e.g., SVG / HTML)
        webView.cachedHasSelection = false
        webView.supportsRenderedSnapshot = true
        let svgMenu = NSMenu()
        webView.willOpenMenu(svgMenu, with: dummyEvent)
        let svgTags = svgMenu.items.compactMap { FilePreviewWebMenuAction(rawValue: $0.tag) }
        XCTAssertEqual(svgTags, [.annotateFile, .askSidecar, .quoteInMain, .sendSnapshotToSidecar, .sendSnapshotToMain])
    }
}
