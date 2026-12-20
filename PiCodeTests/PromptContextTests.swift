//
//  PromptContextTests.swift
//  PiCodeTests
//
//  Unit and layout tests for carried prompt contexts across Composer pills,
//  floating hover preview geometry, lossless `<pie-context>` wire serialization,
//  backward-compatible legacy Markdown parsing, DraftStore persistence, and
//  TranscriptWebPayload user-bubble projection.
//

import AppKit
import SwiftUI
import WebKit
import XCTest
@testable import Pie

@MainActor
final class PromptContextTests: XCTestCase {

    // MARK: - Lossless Round-Trip Serialization & Escaping

    func testCodecRoundTripsMultipleContextsAndEscapesSpecialContent() throws {
        let linked = try XCTUnwrap(PromptContext.sidecarLinked(from: SidecarContextSummaryInput(
            projectName: "Pie",
            gitBranch: "main",
            activeFilePath: "PiCode/Features/Composer/ComposerView.swift",
            recentTurns: [
                SidecarTurnDigest(role: .user, text: "terryso/SwiftWork 这个呢？"),
                SidecarTurnDigest(role: .assistant, text: "SwiftWork is a native macOS Swift app.")
            ]
        )))
        XCTAssertEqual(linked.kind, .sidecarLinked)
        XCTAssertEqual(linked.preview, "terryso/SwiftWork 这个呢？")

        let quoteSnap = TextSelectionSnapshot(
            source: .transcript(messageID: "m-1", role: .assistant, label: nil),
            selectedText: "滑动卡顿根因：鼠标悬停经过每一行时，.onHover 会反向触发 ComposerView 整树重绘。注意 </pie-context> 标签本身也应安全转义。",
            screenRect: .zero,
            windowNumber: 0
        )
        let quote = try XCTUnwrap(PromptContext.quote(from: quoteSnap))
        XCTAssertEqual(quote.kind, .quote)
        XCTAssertNil(quote.sourceLabel, "Plain transcript quotes omit sourceLabel so pill shows pure quote snippet")

        let userText = "rust 写代码 和 swift 写 哪一个好一点呢?"
        let wire = PromptContextCodec.compose(userText: userText, contexts: [linked, quote])
        XCTAssertTrue(wire.contains("<pie-context"))
        XCTAssertTrue(wire.hasSuffix(userText))

        let parsed = PromptContextCodec.parse(wire)
        XCTAssertNil(parsed.skill)
        XCTAssertEqual(parsed.userText, userText)
        XCTAssertEqual(parsed.contexts.count, 2)
        XCTAssertEqual(parsed.contexts[0].kind, .sidecarLinked)
        XCTAssertEqual(parsed.contexts[0].preview, "terryso/SwiftWork 这个呢？")
        XCTAssertEqual(parsed.contexts[1].kind, .quote)
        XCTAssertNil(parsed.contexts[1].sourceLabel)
        XCTAssertTrue(parsed.contexts[1].content.contains("</pie-context>"))
        XCTAssertTrue(parsed.contexts[1].readableBody.contains("滑动卡顿根因"))
        XCTAssertFalse(parsed.contexts[1].readableBody.hasPrefix("Regarding assistant reply:"))
        XCTAssertNotNil(parsed.rawContextPrefix)
    }

    func testCodecPreservesLeadingSkillAndSlashCommandSemantics() throws {
        let quote = try XCTUnwrap(PromptContext.quote(from: TextSelectionSnapshot(
            source: .file(filePath: "PiCode/App/AppState.swift", startLine: 42, endLine: 48),
            selectedText: "func openSidecar()",
            screenRect: .zero,
            windowNumber: 0
        )))

        // /skill: invocation stays at byte 0 so pi-rs expands the skill cleanly
        let skillWire = PromptContextCodec.compose(
            userText: "/skill:review Check edge cases",
            contexts: [quote]
        )
        XCTAssertTrue(skillWire.hasPrefix("/skill:review\n\n<pie-context "))
        let parsedSlashSkill = PromptContextCodec.parse(skillWire)
        XCTAssertEqual(parsedSlashSkill.skill?.name, "review")
        XCTAssertEqual(parsedSlashSkill.contexts.count, 1)
        XCTAssertEqual(parsedSlashSkill.contexts[0].sourceLabel, "AppState.swift:L42–48")
        XCTAssertEqual(parsedSlashSkill.userText, "Check edge cases")

        // Expanded <skill name="...">...</skill> envelope followed by <pie-context> parses cleanly too
        let expandedWire = "<skill name=\"review\">Review instructions</skill>\n\n" +
            PromptContextCodec.serializeTag(quote) + "\n\nCheck edge cases"
        let parsedExpanded = PromptContextCodec.parse(expandedWire)
        XCTAssertEqual(parsedExpanded.skill?.name, "review")
        XCTAssertEqual(parsedExpanded.contexts.count, 1)
        XCTAssertEqual(parsedExpanded.userText, "Check edge cases")

        // Bare non-skill slash commands are detected so Sidecar does not prepend linked summary
        XCTAssertTrue(PromptContextCodec.isBareNonSkillSlashCommand("/compact"))
        XCTAssertTrue(PromptContextCodec.isBareNonSkillSlashCommand("/model gpt-5"))
        XCTAssertFalse(PromptContextCodec.isBareNonSkillSlashCommand("/skill:review check this"))
        XCTAssertFalse(PromptContextCodec.isBareNonSkillSlashCommand("Normal message"))
    }

    // MARK: - Legacy Markdown Backward Compatibility

    func testLegacySidecarLinkedAndQuoteFormatsParseCleanly() {
        let legacyCombined = """
        [Linked main session context — read-only summary]
        Project: Pie (branch: main)
        Recent main conversation:
        - User: terryso/SwiftWork 这个呢？
        - Assistant: SwiftWork is a native macOS app.

        ---

        Regarding assistant reply:
        > 滑动卡顿根因：鼠标悬停经过每一行时，.onHover 会反向触发 ComposerView 整树重绘。

        rust 写代码 和 swift 写 哪一个好一点呢?
        """

        let parsed = PromptContextCodec.parse(legacyCombined)
        XCTAssertEqual(parsed.contexts.count, 2)
        XCTAssertEqual(parsed.contexts[0].kind, .sidecarLinked)
        XCTAssertEqual(parsed.contexts[0].preview, "terryso/SwiftWork 这个呢？")
        XCTAssertEqual(parsed.contexts[1].kind, .quote)
        XCTAssertNil(parsed.contexts[1].sourceLabel)
        XCTAssertTrue(parsed.contexts[1].preview.contains("滑动卡顿根因"))
        XCTAssertEqual(parsed.userText, "rust 写代码 和 swift 写 哪一个好一点呢?")

        // Legacy fenced code quote
        let legacyCodeQuote = """
        Regarding `PiCode/App/AppState.swift:L12–15`:
        ```swift
        func openSidecar() {}
        ```

        Why is this async?
        """
        let parsedCode = PromptContextCodec.parse(legacyCodeQuote)
        XCTAssertEqual(parsedCode.contexts.count, 1)
        XCTAssertEqual(parsedCode.contexts[0].kind, .quote)
        XCTAssertEqual(parsedCode.contexts[0].sourceLabel, "AppState.swift:L12–15")
        XCTAssertEqual(parsedCode.userText, "Why is this async?")

        // Legacy review comments batch
        let legacyComments = """
        Review comments:

        ### `Sources/App.swift` (Working Tree)
        - **Line 10 (new)**: `let x = 1`
          Rename to descriptive constant
        """
        let parsedComments = PromptContextCodec.parse(legacyComments)
        XCTAssertEqual(parsedComments.contexts.count, 1)
        XCTAssertEqual(parsedComments.contexts[0].kind, .annotations)
        XCTAssertTrue(parsedComments.isContextOnly)
    }

    // MARK: - Clean Session & Turn Summaries

    func testCleanPromptSummaryHidesRawContextTags() throws {
        let quote = try XCTUnwrap(PromptContext.quote(from: TextSelectionSnapshot(
            source: .transcript(messageID: "m-2", role: .assistant, label: nil),
            selectedText: "Some long context paragraph",
            screenRect: .zero,
            windowNumber: 0
        )))
        let wire = PromptContextCodec.compose(userText: "Explain why this happens", contexts: [quote])
        XCTAssertEqual(PromptContextCodec.cleanPromptSummary(from: wire, limit: 48), "Explain why this happens")

        let ref = SessionRef(
            id: "s1",
            sessionId: "s1",
            filePath: nil,
            name: nil,
            cwd: "/tmp/repo",
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: wire
        )
        XCTAssertEqual(ref.displayName, "Explain why this happens")
        XCTAssertFalse(ref.displayName.contains("<pie-context"))

        // Context-only prompt falls back to context preview cleanly
        let contextOnlyWire = PromptContextCodec.compose(userText: "", contexts: [quote])
        XCTAssertEqual(
            PromptContextCodec.cleanPromptSummary(from: contextOnlyWire, limit: 48),
            "Some long context paragraph"
        )
    }

    // MARK: - TranscriptWebPayload Projection

    func testTranscriptWebPayloadBuildsUserPromptContextChips() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-ctx-payload-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let suite = "app.picode.ctx.payload.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: true,
            installation: HarnessInstallation(
                harnessID: .pi,
                executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
                version: "1.0.3",
                origin: "test"
            ),
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        )

        let linked = try XCTUnwrap(PromptContext.sidecarLinked(from: SidecarContextSummaryInput(
            projectName: "Pie",
            gitBranch: "main",
            activeFilePath: nil,
            recentTurns: [SidecarTurnDigest(role: .user, text: "terryso/SwiftWork 这个呢？")]
        )))
        let wire = PromptContextCodec.compose(
            userText: "rust 写代码 和 swift 写 哪一个好一点呢?",
            contexts: [linked]
        )
        let userItem = TranscriptItem(
            id: "u-ctx-1",
            kind: .user,
            text: wire,
            timestamp: Date(),
            forkEntryId: "entry-u1"
        )
        controller.configureForPreview(sessionId: "sidecar-ctx-1", items: [userItem])

        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let userRow = try XCTUnwrap(rows.first { $0.kind == "userPrompt" }?.userPrompt)
        XCTAssertEqual(userRow.text, "rust 写代码 和 swift 写 哪一个好一点呢?")
        XCTAssertEqual(userRow.contexts.count, 1)
        XCTAssertEqual(userRow.contexts[0].kind, "sidecarLinked")
        XCTAssertEqual(userRow.contexts[0].icon, "branch-up")
        XCTAssertEqual(userRow.contexts[0].quotedText, "terryso/SwiftWork 这个呢？")
        XCTAssertTrue(userRow.contexts[0].wrapInQuotes)
        XCTAssertNotNil(userRow.rawContextPrefix)
    }

    // MARK: - DraftStore Persistence & Backward Compatibility

    func testDraftStorePersistsContextsAndDecodesLegacyDraftsJSON() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-draft-ctx-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let draftURL = tempDir.appendingPathComponent("drafts.json")

        // 1. Legacy JSON without `contexts` key decodes cleanly
        let legacyJSON = """
        {
          "new:/tmp/demo": {
            "text": "Existing draft text",
            "updatedAt": "2026-12-20T10:00:00Z",
            "attachmentNames": ["note.txt"]
          }
        }
        """
        try legacyJSON.write(to: draftURL, atomically: true, encoding: .utf8)
        let legacyStore = DraftStore(fileURL: draftURL)
        XCTAssertEqual(legacyStore.text(for: "new:/tmp/demo"), "Existing draft text")
        XCTAssertTrue(legacyStore.contexts(for: "new:/tmp/demo").isEmpty)

        // 2. Contexts persist and reload cleanly
        let quote = try XCTUnwrap(PromptContext.quote(from: TextSelectionSnapshot(
            source: .transcript(messageID: "m-3", role: .assistant, label: nil),
            selectedText: "Keep hover preview crisp",
            screenRect: .zero,
            windowNumber: 0
        )))
        legacyStore.setContexts([quote], for: "new:/tmp/demo")
        legacyStore.saveNow()

        // Wait briefly for utility queue atomic write to flush
        let expectation = XCTestExpectation(description: "DraftStore persisted contexts")
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.15) {
            expectation.fulfill()
        }
        wait(for: [expectation], timeout: 2.0)

        let reloaded = DraftStore(fileURL: draftURL)
        XCTAssertEqual(reloaded.text(for: "new:/tmp/demo"), "Existing draft text")
        XCTAssertEqual(reloaded.contexts(for: "new:/tmp/demo"), [quote])
    }

    // MARK: - Floating Hover Preview Geometry & Narrow Composer Fit

    func testHoverPreviewPanelFramePositionsAboveClampsHorizontallyAndFlipsNearTop() {
        let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
        let cardSize = CGSize(width: 360, height: 120)
        let inset = ComposerContextPreviewPanelController.shadowInset
        let gap = ComposerContextPreviewPanelController.anchorGap

        // Normal bottom composer anchor -> card sits cleanly above the pill
        let bottomAnchor = NSRect(x: 420, y: 120, width: 320, height: 28)
        let above = ComposerContextPreviewPanelController.panelFrame(
            relativeTo: bottomAnchor,
            visibleScreenFrame: screen,
            cardSize: cardSize
        )
        XCTAssertEqual(above.minX + inset, bottomAnchor.minX, accuracy: 0.5)
        XCTAssertEqual(above.minY + inset, bottomAnchor.maxY + gap, accuracy: 0.5)

        // Near top edge -> flips cleanly below anchor
        let topAnchor = NSRect(x: 420, y: 840, width: 320, height: 28)
        let below = ComposerContextPreviewPanelController.panelFrame(
            relativeTo: topAnchor,
            visibleScreenFrame: screen,
            cardSize: cardSize
        )
        XCTAssertEqual(below.maxY - inset, topAnchor.minY - gap, accuracy: 0.5)

        // Near right edge -> clamps inside visible screen width
        let rightAnchor = NSRect(x: 1300, y: 120, width: 200, height: 28)
        let clamped = ComposerContextPreviewPanelController.panelFrame(
            relativeTo: rightAnchor,
            visibleScreenFrame: screen,
            cardSize: cardSize
        )
        XCTAssertLessThanOrEqual(clamped.maxX - inset, screen.maxX - 7.5)
    }

    func testComposerWithLongCarriedContextPillsFitsInsideNarrowSidecarPanel() throws {
        let suite = "app.picode.ctx.layout.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-ctx-layout-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)

        let sidecar = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: true,
            sidecarThreadID: UUID(),
            installation: HarnessInstallation(
                harnessID: .pi,
                executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
                version: "1.0.3",
                origin: "test"
            ),
            preferences: preferences,
            drafts: drafts
        )
        sidecar.configureForPreview(sessionName: "Sidecar", sessionId: "ctx-layout-1", connection: .connected)
        sidecar.pendingSidecarContext = PromptContext.sidecarLinked(from: SidecarContextSummaryInput(
            projectName: "Pie",
            gitBranch: "main",
            activeFilePath: nil,
            recentTurns: [SidecarTurnDigest(role: .user, text: "terryso/SwiftWork 这个呢？超长标题测试是否会撑破窄面板布局")]
        ))
        if let quote = PromptContext.quote(from: TextSelectionSnapshot(
            source: .transcript(messageID: "m-1", role: .assistant, label: nil),
            selectedText: "滑动卡顿根因：鼠标悬停经过每一行时，.onHover 会反向触发 ComposerView 整树重绘、重建 NSHostingView、同步离屏测量全量 100+ 行高度。",
            screenRect: .zero,
            windowNumber: 0
        )) {
            _ = sidecar.appendComposerContext(quote)
        }

        for targetWidth in [CGFloat(360), CGFloat(430)] {
            let padding = ConversationLayout.responsiveHorizontalPadding(forPaneWidth: targetWidth, isSidecar: true)
            let tier = ComposerLayoutTier.resolve(availableWidth: targetWidth - padding * 2, isSidecar: true)
            let host = NSHostingView(
                rootView: ComposerView(
                    state: state,
                    controller: sidecar,
                    focusTick: 0,
                    role: .sidecar
                )
                .padding(.horizontal, padding)
                .environment(\.composerLayoutTier, tier)
                .frame(width: targetWidth)
            )
            host.frame = NSRect(x: 0, y: 0, width: targetWidth, height: 220)
            host.layoutSubtreeIfNeeded()
            XCTAssertLessThanOrEqual(
                host.fittingSize.width,
                targetWidth + 1.0,
                "Composer with long carried context pills must stay strictly within \(Int(targetWidth))pt"
            )
        }
    }

    // MARK: - Live WKWebView User Bubble Rendering & Show/Hide Toggle

    func testTranscriptWebViewRendersUserContextPillsAndTogglesDetailInline() async throws {
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 420))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 420),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        defer { window.contentView = nil }

        let loader = WebViewFinishDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }

        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        let row = TranscriptWebRow(
            id: "u-live-1",
            kind: "userPrompt",
            scrollTargets: ["u-live-1"],
            bottomGap: 16,
            userPrompt: WebUserPromptPayload(
                itemId: "u-live-1",
                text: "rust 写代码 和 swift 写 哪一个好一点呢?",
                rawText: "Project: Pie\n- User: terryso/SwiftWork 这个呢？",
                rawContextPrefix: "<pie-context kind=\"sidecarLinked\">...</pie-context>",
                previewText: nil,
                skillName: nil,
                contexts: [
                    WebPromptContextChip(
                        id: "ctx-0",
                        kind: "sidecarLinked",
                        icon: "branch-up",
                        prefixText: "Started from",
                        quotedText: "terryso/SwiftWork 这个呢？",
                        wrapInQuotes: true,
                        detailMarkdown: "Project: Pie (branch: main)\n\nRecent main conversation:\n- User: terryso/SwiftWork 这个呢？"
                    ),
                    WebPromptContextChip(
                        id: "ctx-1",
                        kind: "quote",
                        icon: "quote-open",
                        prefixText: nil,
                        quotedText: "滑动卡顿根因：鼠标悬停经过每一行时，.onHover 会反向触发 ComposerView 整树重绘。",
                        wrapInQuotes: false,
                        detailMarkdown: "滑动卡顿根因：鼠标悬停经过每一行时，.onHover 会反向触发 ComposerView 整树重绘。"
                    )
                ],
                timestampText: "23:10",
                forkEntryId: "entry-1",
                images: []
            )
        )
        let patch = TranscriptWebPatch(op: "full", rows: [row], pinToBottom: true, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!

        let applyScript = """
        (() => {
          window.__pie.applyPatch(\(patchJSON));
          const pills = Array.from(document.querySelectorAll('.user-ctx-pill'));
          const body = document.querySelector('.user-text-body')?.textContent || '';
          return JSON.stringify({
            pillCount: pills.length,
            firstText: pills[0]?.textContent || '',
            secondText: pills[1]?.textContent || '',
            firstExpanded: pills[0]?.getAttribute('aria-expanded'),
            body
          });
        })();
        """
        let beforeEval = try await webView.evaluateJavaScript(applyScript)
        let beforeRaw = try XCTUnwrap(beforeEval as? String)
        let before = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(beforeRaw.utf8)) as? [String: Any])
        XCTAssertEqual(before["pillCount"] as? Int, 2)
        XCTAssertTrue((before["firstText"] as? String)?.contains("Started from") == true)
        XCTAssertTrue((before["firstText"] as? String)?.contains("terryso/SwiftWork 这个呢？") == true)
        XCTAssertTrue((before["firstText"] as? String)?.contains("Show") == true)
        XCTAssertTrue((before["secondText"] as? String)?.contains("滑动卡顿根因") == true)
        XCTAssertEqual(before["firstExpanded"] as? String, "false")
        XCTAssertEqual(before["body"] as? String, "rust 写代码 和 swift 写 哪一个好一点呢?")

        // Click the first context pill -> expands detail inline and flips toggle label
        let clickOpenScript = """
        (() => {
          const pill = document.querySelector('.user-ctx-pill');
          pill.click();
          const detail = document.querySelector('.user-ctx-detail')?.textContent || '';
          const toggleText = pill.querySelector('.user-ctx-toggle')?.textContent || '';
          const collapseOpen = !!pill.closest('.user-ctx-item')?.querySelector('.pie-collapse.open');
          return JSON.stringify({
            expanded: pill.getAttribute('aria-expanded'),
            toggleText,
            collapseOpen,
            detail
          });
        })();
        """
        let afterOpenEval = try await webView.evaluateJavaScript(clickOpenScript)
        let afterOpenRaw = try XCTUnwrap(afterOpenEval as? String)
        let afterOpen = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(afterOpenRaw.utf8)) as? [String: Any])
        XCTAssertEqual(afterOpen["expanded"] as? String, "true")
        XCTAssertEqual(afterOpen["toggleText"] as? String, "Show less")
        XCTAssertEqual(afterOpen["collapseOpen"] as? Bool, true)
        XCTAssertTrue((afterOpen["detail"] as? String)?.contains("Project: Pie (branch: main)") == true)

        // Click again -> collapses back cleanly
        let clickCloseScript = """
        (() => {
          const pill = document.querySelector('.user-ctx-pill');
          pill.click();
          const toggleText = pill.querySelector('.user-ctx-toggle')?.textContent || '';
          const collapseOpen = !!pill.closest('.user-ctx-item')?.querySelector('.pie-collapse.open');
          return JSON.stringify({
            expanded: pill.getAttribute('aria-expanded'),
            toggleText,
            collapseOpen
          });
        })();
        """
        let afterCloseEval = try await webView.evaluateJavaScript(clickCloseScript)
        let afterCloseRaw = try XCTUnwrap(afterCloseEval as? String)
        let afterClose = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(afterCloseRaw.utf8)) as? [String: Any])
        XCTAssertEqual(afterClose["expanded"] as? String, "false")
        XCTAssertEqual(afterClose["toggleText"] as? String, "Show")
        XCTAssertEqual(afterClose["collapseOpen"] as? Bool, false)
    }
}

private final class WebViewFinishDelegate: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?()
    }
}
