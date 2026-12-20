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
                baseFontSize: 15,
                codeFontFamily: "JetBrains Mono",
                syntaxPaletteID: "tokyoNight",
                isCompact: false
            )
        )
        XCTAssertTrue(doc.contains("Content-Security-Policy"))
        XCTAssertTrue(doc.contains("default-src 'none'"))
        XCTAssertTrue(doc.contains("script-src 'nonce-"))
        // Tokyo Night dark keyword & string hexes from SyntaxPaletteSpec
        XCTAssertTrue(doc.contains("--syn-kw: #bb9af7"))
        XCTAssertTrue(doc.contains("--syn-str: #9ece6a"))
        // Raw closing script tags must be escaped inside the JSON payload
        XCTAssertFalse(doc.contains("</script><script>alert(1)</script>"))
        XCTAssertTrue(doc.contains("<\\/script>"))
        // File paths are preprocessed into clickable picode://file links (JSON escapes `/` as `\/`)
        XCTAssertTrue(doc.contains(#"picode:\/\/file?path=Sources\/App.swift&line=42"#))
    }
}
