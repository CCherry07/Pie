//
//  ConversationRichnessTests.swift
//  PiCodeTests
//
//  Verifies LLM thinking presentation, `codemode` nested-call unpacking and
//  clipped JSON recovery, expanded `pi-rs` tool families, turn metadata & file
//  change aggregation, image/skill/compaction surfaces, and preferences.
//

import AppKit
import CodeEditSourceEditor
import SwiftUI
import WebKit
import XCTest
@testable import Pie

@MainActor
final class ConversationRichnessTests: XCTestCase {
    private func makePreviewController(items: [TranscriptItem] = []) -> PiSessionController {
        let suite = "app.picode.richness.ctrl.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-richness-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "1.0.3",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            installation: installation,
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        )
        controller.configureForPreview(sessionId: "richness-session-1", items: items)
        return controller
    }

    // MARK: - Codemode Parsing & Clipped JSON Recovery

    func testCodemodeClippedJSONArgsRecoveryAndNestedParsing() {
        let details: JSONValue = .object([
            "calls": .array([
                .object([
                    "id": .string("c1"),
                    "name": .string("read"),
                    "status": .string("ok"),
                    "durationMs": .number(4.5),
                    // Clipped JSON string exactly as emitted by `pi-rs` codemode
                    "args": .string("{\"path\":\"src/App.css\",\"offset\":178,\"limit\":112,\"hashl")
                ]),
                .object([
                    "id": .string("c2"),
                    "name": .string("edit"),
                    "status": .string("ok"),
                    "durationMs": .number(12.0),
                    "args": .string("{\"path\":\"src/App.tsx\",\"edits\":[{\"oldText\":\"old"),
                    "diff": .string("@@ -10,2 +10,3 @@\n-old\n+new1\n+new2")
                ]),
                .object([
                    "id": .string("c3"),
                    "name": .string("mcp__playwright__browser_navigate"),
                    "status": .string("ok"),
                    "durationMs": .number(120.0),
                    "args": .string("{\"url\":\"http://127.0.0.1:5173/\"}")
                ]),
                .object([
                    "id": .string("c4"),
                    "name": .string("bash"),
                    "status": .string("error"),
                    "durationMs": .number(85.0),
                    "args": .string("{\"command\":\"npm test\"}"),
                    "error": .string("1 test failed\nCommand exited with code 1")
                ])
            ])
        ])

        let run = CodemodeNestedParser.parse(details: details)
        XCTAssertNotNil(run)
        XCTAssertEqual(run?.calls.count, 4)
        XCTAssertEqual(run?.omitted, 0)

        let readCall = run!.calls[0]
        XCTAssertEqual(readCall.filePath, "src/App.css")
        XCTAssertEqual(readCall.fileDisplayName, "App.css")
        XCTAssertEqual(readCall.fileChange?.kind, .read)

        let editCall = run!.calls[1]
        XCTAssertEqual(editCall.filePath, "src/App.tsx")
        XCTAssertEqual(editCall.fileChange?.kind, .modified)
        XCTAssertEqual(editCall.fileChange?.additions, 2)
        XCTAssertEqual(editCall.fileChange?.deletions, 1)

        let mcpCall = run!.calls[2]
        XCTAssertEqual(mcpCall.targetSummary, "http://127.0.0.1:5173/")
        XCTAssertEqual(QuietFamily.stepLabel(forToolName: mcpCall.name), "playwright · browser_navigate")

        let bashCall = run!.calls[3]
        XCTAssertEqual(bashCall.status, .error)
        XCTAssertEqual(bashCall.commandText, "npm test")
        XCTAssertEqual(bashCall.error, "1 test failed")

        // Also verify `details.audits` + `omitted` schema
        let auditDetails: JSONValue = .object([
            "omitted": .number(2),
            "audits": .array([
                // Routine native.load should be filtered out
                .object([
                    "ref": .string("native.load"),
                    "tool": .string("load"),
                    "success": .bool(true)
                ]),
                .object([
                    "tool": .string("hashline_edit"),
                    "success": .bool(true),
                    "startedAt": .number(1000),
                    "endedAt": .number(1042),
                    "args": .object(["path": .string("src/Button.tsx")]),
                    "result": .object([
                        "details": .object([
                            "diff": .string("@@ -1,1 +1,2 @@\n-a\n+b\n+c")
                        ])
                    ])
                ])
            ])
        ])

        let auditRun = CodemodeNestedParser.parse(details: auditDetails)
        XCTAssertEqual(auditRun?.calls.count, 1)
        XCTAssertEqual(auditRun?.omitted, 2)
        XCTAssertEqual(auditRun?.totalCount, 3)
        XCTAssertEqual(auditRun?.calls.first?.durationMs, 42)
        XCTAssertEqual(auditRun?.calls.first?.fileChange?.additions, 2)
        XCTAssertEqual(auditRun?.calls.first?.fileChange?.deletions, 1)
    }

    func testCodemodeStreamingScriptSummaryInferenceAvoidsRawJSCodePrefix() {
        let code = """
        const base="/Users/bytedance/.pi/agent/rules/pi-tools.md";
        const r = await Promise.allSettled([
            tools.read({ path: "brainstorming/SKILL.md" }),
            tools.read({ path: "src/App.css", offset: 178, limit: 112 })
        ]);
        """
        let item = TranscriptItem(
            id: "tool-cm-streaming",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-streaming",
            toolName: "codemode",
            toolArguments: .object(["code": .string(code)]),
            toolStatus: .running
        )

        let summary = item.foldedSummary
        XCTAssertFalse(summary.hasPrefix("code:"), "Folded summary must not dump raw 'code: const base=...'")
        XCTAssertTrue(summary.contains("pi-tools.md") || summary.contains("SKILL.md"), "Expected referenced filenames in summary: \(summary)")
    }

    // MARK: - Expanded Tool Families

    func testQuietFamilyRecognizesAllPiRsTools() {
        XCTAssertEqual(QuietFamily.of(toolName: "codemode"), .script)
        XCTAssertEqual(QuietFamily.of(toolName: "fabric_exec"), .script)
        XCTAssertEqual(QuietFamily.of(toolName: "hashline_edit"), .edit)
        XCTAssertEqual(QuietFamily.of(toolName: "grep"), .search)
        XCTAssertEqual(QuietFamily.of(toolName: "find"), .search)
        XCTAssertEqual(QuietFamily.of(toolName: "ls"), .search)
        XCTAssertEqual(QuietFamily.of(toolName: "web_search"), .web)
        XCTAssertEqual(QuietFamily.of(toolName: "web_extract"), .web)
        XCTAssertEqual(QuietFamily.of(toolName: "todo"), .todo)
        XCTAssertEqual(QuietFamily.of(toolName: "mcp__github__search_code"), .mcp)
        XCTAssertEqual(QuietFamily.of(toolName: "spawn_agent"), .subagent)

        // Unknown custom tool keeps its real name instead of generic "Action"
        XCTAssertEqual(QuietFamily.stepLabel(forToolName: "custom_profiler"), "custom_profiler")
    }

    // MARK: - Thinking Visibility & Process Grouping

    func testThinkingAndCodemodeGroupingUnpacksNestedFamiliesAndStats() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(2.0)
        let t2 = t0.addingTimeInterval(6.5)
        let t3 = t0.addingTimeInterval(9.0)

        let user = TranscriptItem(id: "u1", kind: .user, text: "Update edit and delete icons", timestamp: t0)
        let thinking1 = TranscriptItem(
            id: "th1",
            kind: .thinking,
            text: "## Plan\nInspect `src/App.css` and update the two action icons.",
            timestamp: t0
        )
        let codemode = TranscriptItem(
            id: "tool-cm1",
            kind: .toolCall,
            text: "codemode",
            timestamp: t1,
            toolCallId: "cm1",
            toolName: "codemode",
            toolArguments: .object(["code": .string("await tools.read({path:'src/App.css'})")]),
            toolStatus: .success,
            toolStartedAt: t1,
            toolEndedAt: t2,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("n1"),
                        "name": .string("read"),
                        "status": .string("ok"),
                        "args": .string("{\"path\":\"src/App.css\"}")
                    ]),
                    .object([
                        "id": .string("n2"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "args": .string("{\"path\":\"src/App.tsx\"}"),
                        "diff": .string("@@ -1,2 +1,4 @@\n-old1\n-old2\n+new1\n+new2\n+new3\n+new4")
                    ])
                ])
            ])
        )
        let thinking2 = TranscriptItem(
            id: "th2",
            kind: .thinking,
            text: "Looks clean, summarizing the changes now.",
            timestamp: t2
        )
        let assistant = TranscriptItem(
            id: "a1",
            kind: .assistant,
            text: "Updated the two buttons.",
            timestamp: t3,
            modelName: "claude-sonnet-4",
            usage: PiUsage(json: .object(["input": .number(1000), "output": .number(250), "totalTokens": .number(1250), "cost": .number(0.012)])),
            forkEntryId: "entry-u1"
        )

        let rows = TranscriptRows.group([user, thinking1, codemode, thinking2, assistant], isWorking: false)
        XCTAssertEqual(rows.count, 3)

        let processRow = rows[1]
        XCTAssertFalse(processRow.isThinkingOnly)
        XCTAssertEqual(processRow.steps(includingThinking: true).map(\.id), ["th1", "tool-cm1", "th2"])
        XCTAssertEqual(processRow.steps(includingThinking: false).map(\.id), ["tool-cm1"])

        // Unpacked families reflect read + edit instead of opaque script/action
        let subtitle = processRow.activitySubtitle(includingThinking: true)
        XCTAssertNotNil(subtitle)
        XCTAssertNotNil(processRow.aggregatedDiffStats)
        XCTAssertEqual(processRow.aggregatedDiffStats?.additions, 4)
        XCTAssertEqual(processRow.aggregatedDiffStats?.deletions, 2)

        // Thinking preview strips markdown syntax
        XCTAssertEqual(thinking1.thinkingPreview(limit: 80), "Plan Inspect src/App.css and update the two action icons.")

        // Turn response metadata captures model, usage, duration, and modified files from codemode
        let turns = ConversationTurnBuilder.buildTurns(from: [user, thinking1, codemode, thinking2, assistant], isWorking: false)
        let summary = turns.first?.summary
        XCTAssertNotNil(summary)
        XCTAssertEqual(summary?.modelName, "claude-sonnet-4")
        XCTAssertEqual(summary?.usage?.totalTokens, 1250)
        XCTAssertEqual(summary?.modifiedFiles.count, 1)
        XCTAssertEqual(summary?.modifiedFiles.first?.path, "src/App.tsx")
        XCTAssertEqual(summary?.modifiedFiles.first?.additions, 4)
        XCTAssertEqual(summary?.modifiedFiles.first?.deletions, 2)
    }

    func testStandaloneThinkingOnlyTurnIsPreservedAndNamedCorrectly() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let t1 = t0.addingTimeInterval(3.2)
        let user = TranscriptItem(id: "u1", kind: .user, text: "Explain actors in Swift", timestamp: t0)
        let thought = TranscriptItem(id: "th1", kind: .thinking, text: "Let me structure this clearly.", timestamp: t0)
        let answer = TranscriptItem(id: "a1", kind: .assistant, text: "Actors protect mutable state.", timestamp: t1)

        let rows = TranscriptRows.group([user, thought, answer], isWorking: false)
        XCTAssertEqual(rows.count, 3)
        XCTAssertTrue(rows[1].isThinkingOnly)
        XCTAssertNotNil(rows[1].workedFor)
        XCTAssertEqual(rows[1].thinkingItems.count, 1)
    }

    // MARK: - TranscriptBuilder Pipeline

    func testTranscriptBuilderPreservesDetailsImagesSkillsAndCompactionTokens() {
        let tinyPNG = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
        let messages: [PiMessage] = [
            PiMessage(raw: .object([
                "role": .string("user"),
                "content": .array([
                    .object(["type": .string("text"), "text": .string("/skill:brainstorming Update the buttons")]),
                    .object(["type": .string("image"), "mimeType": .string("image/png"), "data": .string(tinyPNG)])
                ])
            ])),
            PiMessage(raw: .object([
                "role": .string("assistant"),
                "model": .string("claude-sonnet-4"),
                "content": .array([
                    .object(["type": .string("thinking"), "thinking": .string("Checking button styles")]),
                    .object([
                        "type": .string("toolCall"),
                        "id": .string("tc-1"),
                        "name": .string("hashline_edit"),
                        "arguments": .object(["path": .string("src/App.tsx")])
                    ])
                ])
            ])),
            PiMessage(raw: .object([
                "role": .string("toolResult"),
                "toolCallId": .string("tc-1"),
                "toolName": .string("hashline_edit"),
                "content": .array([
                    .object(["type": .string("text"), "text": .string("Edited src/App.tsx")]),
                    .object(["type": .string("image"), "mimeType": .string("image/png"), "data": .string(tinyPNG)])
                ]),
                "details": .object([
                    "diff": .string("@@ -1,1 +1,2 @@\n-old\n+new\n+extra")
                ])
            ])),
            PiMessage(raw: .object([
                "role": .string("compactionSummary"),
                "summary": .string("Earlier discussion summarized."),
                "tokensBefore": .number(48_200)
            ])),
            PiMessage(raw: .object([
                "role": .string("assistant"),
                "content": .array([
                    .object(["type": .string("text"), "text": .string("Done!")]),
                    .object(["type": .string("image"), "mimeType": .string("image/png"), "data": .string(tinyPNG)])
                ])
            ]))
        ]

        let items = TranscriptBuilder.items(messages: messages, userEntryIds: ["entry-1"])
        let userItem = items.first { $0.kind == .user }
        XCTAssertEqual(userItem?.images.count, 1)
        XCTAssertEqual(userItem?.skillInvocation?.name, "brainstorming")
        XCTAssertEqual(userItem?.skillInvocation?.userText, "Update the buttons")

        let toolItem = items.first { $0.kind == .toolCall }
        XCTAssertNotNil(toolItem?.toolDetails)
        XCTAssertEqual(toolItem?.images.count, 1)
        XCTAssertEqual(toolItem?.fileChanges.first?.additions, 2)
        XCTAssertEqual(toolItem?.fileChanges.first?.deletions, 1)

        // Inspector classifies hashline_edit with details.diff as `.diff`
        if case .diff(let renderedDiff) = InspectorArtifactRendering.content(for: toolItem!) {
            XCTAssertTrue(renderedDiff.contains("+extra"))
        } else {
            XCTFail("Expected hashline_edit with details.diff to render as .diff in Inspector")
        }

        let compaction = items.first { $0.kind == .compaction }
        XCTAssertEqual(compaction?.summaryTokensBefore, 48_200)

        let assistant = items.last { $0.kind == .assistant }
        XCTAssertEqual(assistant?.images.count, 1)
    }

    // MARK: - Preferences

    func testConversationPreferencesPersistAndResetToDefaults() {
        let suite = "app.picode.richness.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let store = PreferencesStore(defaults: defaults)
        XCTAssertEqual(store.thinkingDisplayMode, .summary)
        XCTAssertTrue(store.showTurnMetadata)

        store.thinkingDisplayMode = .expanded
        store.showTurnMetadata = false
        store.persistAppearanceSettings()

        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.thinkingDisplayMode, .expanded)
        XCTAssertFalse(reloaded.showTurnMetadata)

        reloaded.resetAppearanceDefaults()
        XCTAssertEqual(reloaded.thinkingDisplayMode, .summary)
        XCTAssertTrue(reloaded.showTurnMetadata)
    }

    // MARK: - SwiftUI Surface Mounting

    func testRichConversationViewsMountAndLayoutCleanly() {
        let controller = makePreviewController()

        let thoughtItem = TranscriptItem(
            id: "th-ui-1",
            kind: .thinking,
            text: "First inspect `src/App.css`, then update the icon buttons.",
            isStreaming: true
        )
        let codemodeItem = TranscriptItem(
            id: "tool-cm-ui",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-ui",
            toolName: "codemode",
            toolArguments: .object(["code": .string("await tools.read({path:'src/App.css'})")]),
            toolOutput: "ok",
            toolStatus: .success,
            toolDurationMs: 42,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("n1"),
                        "name": .string("read"),
                        "status": .string("ok"),
                        "durationMs": .number(12),
                        "args": .string("{\"path\":\"src/App.css\"}")
                    ])
                ])
            ])
        )
        let compactionItem = TranscriptItem(
            id: "cmp-ui-1",
            kind: .compaction,
            text: "Summary of earlier turns.",
            summaryKind: .compaction,
            summaryTokensBefore: 32_500
        )

        let views: [AnyView] = [
            AnyView(InspectorToolArtifactView(item: codemodeItem, wrapsText: true))
        ]

        // Also verify TranscriptWebPayloadBuilder projects thinking, codemode, and compaction cleanly.
        controller.transcript.setDirectItems([thoughtItem, codemodeItem, compactionItem], isStreaming: false)
        let webRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertFalse(webRows.isEmpty)
        XCTAssertTrue(webRows.contains(where: { $0.kind == "notice" && $0.notice?.title?.contains("32.5k tokens") == true }))

        for view in views {
            let host = NSHostingView(rootView: view.frame(width: 560))
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 0)
        }
    }

    func testTurnReviewTabDeduplicatesPathsAndOpensMultiFileReview() async {
        let suite = "app.picode.richness.review.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-review-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let state = AppState(
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json")),
            catalog: SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        )
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "1.0.3",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let sessionRef = SessionRef(
            id: "review-session-1",
            sessionId: "review-session-1",
            filePath: nil,
            name: "Review Test",
            cwd: tempDir.path,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: "Edit files"
        )
        await state.open(session: sessionRef)

        state.openTurnReview(
            paths: [
                tempDir.appendingPathComponent("src/App.tsx").path,
                tempDir.appendingPathComponent("src/App.css").path,
                tempDir.appendingPathComponent("src/App.tsx").path
            ],
            prompt: "编辑删除的按钮，有点丑"
        )

        guard case .turnReview(let openedPaths, let openedPrompt)? = state.activeInspectorWorkspace.activeTab else {
            return XCTFail("Expected active tab to be .turnReview, got \(String(describing: state.activeInspectorWorkspace.activeTab))")
        }
        XCTAssertEqual(openedPaths, ["src/App.tsx", "src/App.css"])
        XCTAssertEqual(openedPrompt, "编辑删除的按钮，有点丑")
        XCTAssertTrue(state.isInspectorVisible)

        // Mount TurnDiffReviewView to verify layout cleanly
        if let controller = state.activeController {
            let reviewHost = NSHostingView(
                rootView: TurnDiffReviewView(
                    paths: openedPaths,
                    turnPrompt: openedPrompt,
                    controller: controller,
                    state: state,
                    wrapsText: .constant(true)
                )
                .frame(width: 560, height: 480)
            )
            reviewHost.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(reviewHost.fittingSize.height, 0)
        }
    }

    func testTurnDiffReviewContextGapExpansionAndTopPreviewLines() {
        let fileLines = (1...50).map { "let value\($0) = \($0)" }
        let diff = """
        diff --git a/Sample.swift b/Sample.swift
        --- a/Sample.swift
        +++ b/Sample.swift
        @@ -38,3 +38,3 @@
         let value38 = 38
        -let value39 = 39
        +let value39 = 390
         let value40 = 40
        """
        let parsed = InspectorArtifactRendering.parseDiff(diff)
        let hunks = DiffHunkExtractor.extractHunks(from: diff)
        let wordHighlights = DiffWordHighlighter.highlights(for: parsed)
        let entry = TurnDiffReviewView.FileDiffEntry(
            path: "Sources/Sample.swift",
            source: .workingTree,
            status: .modified,
            diffText: diff,
            lines: parsed,
            hunks: hunks,
            wordHighlights: wordHighlights,
            fileLines: fileLines,
            additions: 1,
            deletions: 1
        )

        var ranges = TurnDiffReviewView.FileDiffEntry.initialExpandedRanges(hunks: hunks, fileLines: fileLines)
        let initialItems = entry.displayItems(expanded: ranges)

        // Top 3 lines preview + expandable gap (4...37 = 34 lines) + 4 diff lines + trailing gap (41...50 = 10 lines), no raw @@ hunk headers
        let hunkLines = initialItems.filter {
            if case .line(let line) = $0 { return line.kind == .hunk }
            return false
        }
        XCTAssertTrue(hunkLines.isEmpty, "Raw @@ headers should be suppressed when file context lines are available")

        let gaps = initialItems.compactMap { item -> DiffContextGap? in
            guard case .expandGap(let gap) = item else { return nil }
            return gap
        }
        XCTAssertEqual(gaps.count, 2)
        XCTAssertEqual(gaps[0].newStartLine, 4)
        XCTAssertEqual(gaps[0].newEndLine, 37)
        XCTAssertEqual(gaps[0].hiddenCount, 34)

        // Expanding all on the remaining leading gap should leave zero leading gap
        ranges.expandDown(gapID: gaps[0].id, by: gaps[0].hiddenCount)
        let expandedItems = entry.displayItems(expanded: ranges)
        let remainingGaps = expandedItems.compactMap { item -> DiffContextGap? in
            guard case .expandGap(let gap) = item else { return nil }
            return gap
        }
        XCTAssertEqual(remainingGaps.count, 1, "Leading gap should be completely expanded")
        XCTAssertEqual(remainingGaps[0].newStartLine, 41)

        // Verify syntax-highlighted InlineUnifiedDiffRows renders full multi-line height with gaps
        for wraps in [true, false] {
            let host = NSHostingView(
                rootView: InlineUnifiedDiffRows(
                    displayItems: initialItems,
                    language: entry.language,
                    wordHighlights: entry.wordHighlights,
                    wrapsText: wraps
                )
                .frame(width: 540)
            )
            host.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(host.fittingSize.height, 140, "Inline diff with context gaps collapsed for wrapsText=\(wraps)")
        }
    }

    func testTurnMetadataCapturesCleanUserPrompt() {
        let user = TranscriptItem(
            id: "u1",
            kind: .user,
            text: "<skill name=\"brainstorming\">internal instructions</skill>\n编辑删除的按钮，有点丑"
        )
        let assistant = TranscriptItem(
            id: "a1",
            kind: .assistant,
            text: "已修改。"
        )
        let turns = ConversationTurnBuilder.buildTurns(from: [user, assistant], isWorking: false)
        XCTAssertEqual(turns.first?.summary?.turnPrompt, "编辑删除的按钮，有点丑")
    }

    func testCodemodeWriteSessionDiffExtractsFullContentFromScriptBinding() {
        let script = """
        const check = `<!doctype html>
        <html lang="zh-CN">
        <body>
          <button aria-label="Edit">Edit</button>
          <button aria-label="Delete">Delete</button>
        </body>
        </html>`;
        text(await tools.write({path:"public/__pi_todo_actions_smoke.html",content:check}));
        """
        let item = TranscriptItem(
            id: "tool-cm-write",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-write",
            toolName: "codemode",
            toolArguments: .object(["code": .string(script)]),
            toolStatus: .success,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("n1"),
                        "name": .string("write"),
                        "status": .string("ok"),
                        "args": .string("{\"path\":\"public/__pi_todo_actions_smoke.html\",\"content\":\"<!doctype html>...")
                    ])
                ])
            ])
        )

        // File change carries accurate line count from the full script binding
        XCTAssertEqual(item.fileChanges.count, 1)
        XCTAssertEqual(item.fileChanges.first?.kind, .created)
        XCTAssertEqual(item.fileChanges.first?.additions, 7)

        // SessionWriteDiffBuilder reconstructs the full unified diff for the newly created file
        let sessionDiff = SessionWriteDiffBuilder.combinedDiff(
            for: "public/__pi_todo_actions_smoke.html",
            in: [item]
        )
        XCTAssertTrue(sessionDiff.contains("@@ -0,0 +1,7 @@"), "Expected full 7-line added hunk: \(sessionDiff)")
        XCTAssertTrue(sessionDiff.contains("+  <button aria-label=\"Delete\">Delete</button>"))
    }

    func testInlineUnifiedDiffRowsRenderFullMultiLineHeightWithoutOneLineCollapse() {
        let rawLines = (1...30).map { "+let line\($0) = \"value_\($0)\"" }.joined(separator: "\n")
        let diff = "@@ -0,0 +1,30 @@\n" + rawLines
        let parsed = InspectorArtifactRendering.parseDiff(diff)
        XCTAssertEqual(parsed.count, 31)

        for wraps in [true, false] {
            let host = NSHostingView(
                rootView: InlineUnifiedDiffRows(lines: parsed, wrapsText: wraps)
                    .frame(width: 520)
            )
            host.layoutSubtreeIfNeeded()
            // 31 rows * minHeight 19pt must be well over 500pt (never collapsed to 1 line ~20pt)
            XCTAssertGreaterThan(host.fittingSize.height, 500, "Diff rows collapsed when wrapsText=\(wraps)")
        }
    }

    func testAllEditorThemesUseRGBColorsSupportingBrightnessComponent() {
        for scheme in [ColorScheme.light, ColorScheme.dark] {
            for palette in PreferencesStore.SyntaxPalette.allCases {
                let theme = EditorTheme.piCode(for: scheme, palette: palette)
                // CodeEditSourceEditor's MinimapView reads `background.brightnessComponent`,
                // which throws NSInvalidArgumentException on grayscale NSColors.
                let colors: [NSColor] = [
                    theme.background,
                    theme.insertionPoint,
                    theme.lineHighlight,
                    theme.selection,
                    theme.text.color,
                    theme.invisibles.color,
                    theme.keywords.color,
                    theme.comments.color
                ]
                for color in colors {
                    let brightness = color.brightnessComponent
                    XCTAssertTrue(brightness.isFinite, "Expected RGB color for \(scheme) / \(palette)")
                }
            }
        }
    }

    func testSessionStepHeaderParsingAndMergedSessionHunkDisplayModel() {
        let parsedCodemode = DiffSessionStepHeader.parse("diff --session #2 (codemode · edit) src/index.css")
        XCTAssertEqual(parsedCodemode?.stepBadge, "#2")
        XCTAssertEqual(parsedCodemode?.toolLabel, "codemode · edit")
        XCTAssertEqual(parsedCodemode?.path, "src/index.css")

        let parsedDirect = DiffSessionStepHeader.parse("diff --session #1 (write) README.md")
        XCTAssertEqual(parsedDirect?.stepBadge, "#1")
        XCTAssertEqual(parsedDirect?.toolLabel, "write")
        XCTAssertEqual(parsedDirect?.path, "README.md")

        XCTAssertNil(DiffSessionStepHeader.parse("diff --git a/foo.swift b/foo.swift"))

        let sessionDiff = """
        diff --session #1 (codemode · write) src/index.css
        @@ -0,0 +1,2 @@
        +:root {
        +  color: #20382d;

        diff --session #2 (codemode · edit) src/index.css
        @@ -1,2 +1,2 @@
        -  color: #20382d;
        +  color: var(--ink);
        """
        let lines = InspectorArtifactRendering.parseDiff(sessionDiff)
        let hunks = DiffHunkExtractor.extractHunks(from: sessionDiff)
        let entry = TurnDiffReviewView.FileDiffEntry(
            path: "src/index.css",
            source: .sessionWrite,
            status: .modified,
            diffText: sessionDiff,
            lines: lines,
            hunks: hunks,
            wordHighlights: DiffWordHighlighter.highlights(for: lines),
            fileLines: nil,
            additions: 3,
            deletions: 1
        )
        let model = entry.displayModel(expanded: DiffExpandedRanges())
        XCTAssertEqual(model.attachedSessionHunks.count, 2)
        // Redundant standalone @@ hunk lines should be absorbed into the #1 / #2 session step bars.
        let remainingHunkLines = model.items.filter {
            if case .line(let line) = $0 { return line.kind == .hunk }
            return false
        }
        XCTAssertTrue(remainingHunkLines.isEmpty)
    }

    func testSplitDiffLayoutPersistsThroughPreferencesStoreWithoutRevertingToUnified() {
        let suite = "app.picode.richness.split.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite) ?? .standard
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertEqual(prefs.diffLayoutMode, DiffLayoutMode.unified.rawValue)

        // Switching to split through PreferencesStore updates both in-memory state and UserDefaults.
        prefs.diffLayoutMode = DiffLayoutMode.split.rawValue
        prefs.persist()
        XCTAssertEqual(defaults.string(forKey: "inspectorDiffLayoutMode"), DiffLayoutMode.split.rawValue)

        // Subsequent unrelated preference persists must not clobber split back to unified.
        prefs.showTerminal.toggle()
        prefs.persist()
        XCTAssertEqual(prefs.diffLayoutMode, DiffLayoutMode.split.rawValue)
        XCTAssertEqual(defaults.string(forKey: "inspectorDiffLayoutMode"), DiffLayoutMode.split.rawValue)
        XCTAssertLessThanOrEqual(AppState.minSplitDiffRenderWidth, 420)
    }

    func testFastSyntaxHighlighterAndPrecomputedTurnDiffRenderModel() {
        let swiftLanguage = SyntaxLanguage(path: "App.swift")
        let swiftLine = "@MainActor func render(_ count: Int = 42) -> String { return \"ok \\\"yes\\\"\" } // note"
        let tokens = SyntaxHighlighter.tokens(in: swiftLine, language: swiftLanguage)
        XCTAssertTrue(tokens.contains(where: { $0.kind == .attribute }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .keyword }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .function }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .type }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .number }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .string }))
        XCTAssertTrue(tokens.contains(where: { $0.kind == .comment }))

        let diff = """
        diff --git a/App.swift b/App.swift
        --- a/App.swift
        +++ b/App.swift
        @@ -1,2 +1,2 @@
        -let value = 1
        +let value = 2
         print(value)
        """
        let lines = InspectorArtifactRendering.parseDiff(diff)
        let hunks = DiffHunkExtractor.extractHunks(from: diff)
        let entry = TurnDiffReviewView.FileDiffEntry(
            path: "App.swift",
            source: .workingTree,
            status: .modified,
            diffText: diff,
            lines: lines,
            hunks: hunks,
            wordHighlights: DiffWordHighlighter.highlights(for: lines),
            fileLines: ["let value = 2", "print(value)"],
            additions: 1,
            deletions: 1
        )
        let model = TurnDiffReviewView.RenderedFileDiffModel.build(for: entry, expanded: DiffExpandedRanges())
        XCTAssertFalse(model.items.isEmpty)
        XCTAssertFalse(model.splitRows.isEmpty)
        XCTAssertEqual(model.hunkTargets.count, 1)
        if let targetLineID = model.hunkTargets.first?.lineID {
            XCTAssertNotNil(model.splitRowIDByLineID[targetLineID])
        }

        // Verify cached base AttributedString and search overlay return valid styled text.
        if let added = lines.first(where: { $0.kind == .addition }) {
            let base = DiffCodeLineRenderer.attributedText(
                line: added,
                language: swiftLanguage,
                wordRanges: entry.wordHighlights[added.id] ?? [],
                searchMatches: [],
                activeSearchMatch: nil
            )
            let highlighted = DiffCodeLineRenderer.attributedText(
                line: added,
                language: swiftLanguage,
                wordRanges: entry.wordHighlights[added.id] ?? [],
                searchMatches: [DiffSearchMatch(lineID: added.id, range: DiffUTF16Range(location: 4, length: 5))],
                activeSearchMatch: DiffSearchMatch(lineID: added.id, range: DiffUTF16Range(location: 4, length: 5))
            )
            XCTAssertEqual(String(base.characters), added.text)
            XCTAssertEqual(String(highlighted.characters), added.text)
        }
    }

    func testToolScopedDiffIsolatesStandaloneAndCodemodeFileMutations() {
        let writeItem = TranscriptItem(
            id: "tool-write-1",
            kind: .toolCall,
            text: "write",
            toolCallId: "write-1",
            toolName: "write",
            toolArguments: .object([
                "path": .string("src/index.css"),
                "content": .string("body {\n  color: #111;\n  background: #fff;\n}\n")
            ]),
            toolStatus: .success
        )

        let editItem = TranscriptItem(
            id: "tool-edit-2",
            kind: .toolCall,
            text: "edit",
            toolCallId: "edit-2",
            toolName: "edit",
            toolArguments: .object([
                "path": .string("src/index.css"),
                "oldText": .string("background: #fff;"),
                "newText": .string("background: #f5f5ee;")
            ]),
            toolStatus: .success,
            toolDetails: .object([
                "diff": .string("@@ -1,4 +1,4 @@\n body {\n   color: #111;\n-  background: #fff;\n+  background: #f5f5ee;\n }")
            ])
        )

        let writeDiff = SessionWriteDiffBuilder.toolDiff(for: writeItem)
        XCTAssertEqual(writeDiff?.actionKind, .created)
        XCTAssertEqual(writeDiff?.filePath, "src/index.css")
        XCTAssertEqual(writeDiff?.isCodemodeNested, false)
        XCTAssertEqual(writeDiff?.toolOriginLabel, "write")
        XCTAssertTrue(writeDiff?.diffText?.contains("@@ -0,0 +1,4 @@") == true)
        XCTAssertTrue(writeDiff?.diffText?.contains("+  background: #fff;") == true)
        XCTAssertFalse(writeDiff?.diffText?.contains("#f5f5ee") == true, "Standalone write diff must not include later edit")

        let editDiff = SessionWriteDiffBuilder.toolDiff(for: editItem)
        XCTAssertEqual(editDiff?.actionKind, .edited)
        XCTAssertEqual(editDiff?.filePath, "src/index.css")
        XCTAssertEqual(editDiff?.toolOriginLabel, "edit")
        XCTAssertTrue(editDiff?.diffText?.contains("-  background: #fff;") == true)
        XCTAssertTrue(editDiff?.diffText?.contains("+  background: #f5f5ee;") == true)
        XCTAssertFalse(editDiff?.diffText?.contains("diff --session") == true, "Tool-scoped diff must not include merged session headers")

        // Nested codemode calls touching the exact same file must stay strictly isolated per nested call.
        let script = """
        const css = `:root {\\n  --bg: #fff;\\n}`;
        await tools.write({ path: "src/theme.css", content: css });
        """
        let codemodeItem = TranscriptItem(
            id: "tool-cm-multi",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-multi",
            toolName: "codemode",
            toolArguments: .object(["code": .string(script)]),
            toolStatus: .success,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("n-write"),
                        "name": .string("write"),
                        "status": .string("ok"),
                        "args": .string("{\"path\":\"src/theme.css\",\"content\":\":root {...")
                    ]),
                    .object([
                        "id": .string("n-edit-1"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("src/theme.css")]),
                        "diff": .string("@@ -1,3 +1,3 @@\n :root {\n-  --bg: #fff;\n+  --bg: #f5f4fc;\n }")
                    ]),
                    .object([
                        "id": .string("n-edit-2"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("src/theme.css")]),
                        "diff": .string("@@ -1,3 +1,3 @@\n :root {\n-  --bg: #f5f4fc;\n+  --bg: #f4f4f4;\n }")
                    ]),
                    .object([
                        "id": .string("n-read"),
                        "name": .string("read"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("src/theme.css")])
                    ])
                ])
            ])
        )

        let nestedWrite = SessionWriteDiffBuilder.toolDiff(for: codemodeItem, nestedCallId: "n-write")
        XCTAssertEqual(nestedWrite?.actionKind, .created)
        XCTAssertEqual(nestedWrite?.isCodemodeNested, true)
        XCTAssertEqual(nestedWrite?.toolOriginLabel, "codemode · write")
        XCTAssertTrue(nestedWrite?.diffText?.contains("+  --bg: #fff;") == true)
        XCTAssertFalse(nestedWrite?.diffText?.contains("#f5f4fc") == true)

        let nestedEdit1 = SessionWriteDiffBuilder.toolDiff(for: codemodeItem, nestedCallId: "n-edit-1")
        XCTAssertEqual(nestedEdit1?.actionKind, .edited)
        XCTAssertEqual(nestedEdit1?.toolOriginLabel, "codemode · edit")
        XCTAssertTrue(nestedEdit1?.diffText?.contains("+  --bg: #f5f4fc;") == true)
        XCTAssertFalse(nestedEdit1?.diffText?.contains("#f4f4f4") == true)

        let nestedEdit2 = SessionWriteDiffBuilder.toolDiff(for: codemodeItem, nestedCallId: "n-edit-2")
        XCTAssertEqual(nestedEdit2?.actionKind, .edited)
        XCTAssertTrue(nestedEdit2?.diffText?.contains("-  --bg: #f5f4fc;") == true)
        XCTAssertTrue(nestedEdit2?.diffText?.contains("+  --bg: #f4f4f4;") == true)
        XCTAssertFalse(nestedEdit2?.diffText?.contains("#fff") == true)

        XCTAssertNil(SessionWriteDiffBuilder.toolDiff(for: codemodeItem, nestedCallId: "n-read"))
    }

    func testOpeningFileEditAndCreateToolsCreatesIndependentInspectorTabs() {
        let suiteName = "app.picode.tooldifftests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-tooldiff-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "0.42.0",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let projectPath = CanonicalPath.of(tempDir.appendingPathComponent("repo").path)
        try? FileManager.default.createDirectory(atPath: projectPath, withIntermediateDirectories: true)

        let sessionRef = SessionRef(
            id: "tooldiff-sess-1",
            sessionId: "tooldiff-sess-1",
            filePath: nil,
            name: "Tool Diff Session",
            cwd: projectPath,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: "Edit CSS",
            isPinned: false,
            harnessID: .pi
        )
        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "repo",
            sessions: [sessionRef],
            isPinned: false,
            trustState: .trusted,
            workingDirectory: projectPath,
            addedAt: Date()
        )
        let controller = PiSessionController(
            projectPath: projectPath,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )

        let writeItem = TranscriptItem(
            id: "write-1",
            kind: .toolCall,
            text: "write",
            toolCallId: "write-1",
            toolName: "write",
            toolArguments: .object(["path": .string("src/index.css"), "content": .string("a\n")]),
            toolStatus: .success
        )
        let editItem = TranscriptItem(
            id: "edit-2",
            kind: .toolCall,
            text: "edit",
            toolCallId: "edit-2",
            toolName: "edit",
            toolArguments: .object(["path": .string("src/index.css"), "oldText": .string("a"), "newText": .string("b")]),
            toolStatus: .success
        )
        let bashItem = TranscriptItem(
            id: "bash-3",
            kind: .toolCall,
            text: "bash",
            toolCallId: "bash-3",
            toolName: "bash",
            toolArguments: .object(["command": .string("ls")]),
            toolOutput: "src",
            toolStatus: .success
        )
        let codemodeItem = TranscriptItem(
            id: "cm-4",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-4",
            toolName: "codemode",
            toolStatus: .success,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("nested-edit-1"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("src/index.css")]),
                        "diff": .string("@@ -1,1 +1,1 @@\n-b\n+c")
                    ]),
                    .object([
                        "id": .string("nested-edit-2"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("src/index.css")]),
                        "diff": .string("@@ -1,1 +1,1 @@\n-c\n+d")
                    ])
                ])
            ])
        )
        controller.configureForPreview(
            sessionName: "Tool Diff Session",
            sessionId: "tooldiff-sess-1",
            connection: .connected,
            items: [writeItem, editItem, bashItem, codemodeItem]
        )

        let mainKey = sessionRef.controllerKey
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: mainKey,
            controllers: [mainKey: controller]
        )

        // Standalone write -> independent .toolDiff tab
        state.openInInspector(toolId: "write-1")
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .toolDiff(itemId: "write-1", nestedCallId: nil))

        // Standalone edit on the SAME file -> second independent .toolDiff tab
        state.openInInspector(toolId: "edit-2")
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .toolDiff(itemId: "edit-2", nestedCallId: nil))

        // Two nested codemode edits on the SAME file -> third and fourth independent .toolDiff tabs
        state.openToolDiff(itemId: "cm-4", nestedCallId: "nested-edit-1")
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .toolDiff(itemId: "cm-4", nestedCallId: "nested-edit-1"))
        state.openToolDiff(itemId: "cm-4", nestedCallId: "nested-edit-2")
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .toolDiff(itemId: "cm-4", nestedCallId: "nested-edit-2"))

        // Full-file diff stays separate and does not overwrite any .toolDiff tab
        state.openInChanges(path: "src/index.css")
        // Non-write tool (bash) unfolds inline in the conversation and must NOT open a .tool Inspector tab
        state.openInInspector(toolId: "bash-3")
        XCTAssertNotEqual(state.activeInspectorWorkspace.activeTab, .tool(itemId: "bash-3"))

        let openTabs = state.activeInspectorWorkspace.openTabs
        XCTAssertEqual(openTabs.count, 5, "Only tool diffs and full-file diff should open as Inspector tabs (no .tool tabs)")
        XCTAssertTrue(openTabs.contains(.toolDiff(itemId: "write-1", nestedCallId: nil)))
        XCTAssertTrue(openTabs.contains(.toolDiff(itemId: "edit-2", nestedCallId: nil)))
        XCTAssertTrue(openTabs.contains(.toolDiff(itemId: "cm-4", nestedCallId: "nested-edit-1")))
        XCTAssertTrue(openTabs.contains(.toolDiff(itemId: "cm-4", nestedCallId: "nested-edit-2")))
        XCTAssertFalse(openTabs.contains(.tool(itemId: "bash-3")))
    }

    func testTurnDiffFlattenedRowsMatchScrollAnchorsAndActiveSearchHighlightDiffers() {
        let diffA = """
        diff --git a/Sources/A.swift b/Sources/A.swift
        --- a/Sources/A.swift
        +++ b/Sources/A.swift
        @@ -1,3 +1,3 @@
         let first = "needle"
        -let oldVal = 1
        +let newVal = "needle"
        """
        let diffB = """
        diff --git a/Sources/B.swift b/Sources/B.swift
        --- a/Sources/B.swift
        +++ b/Sources/B.swift
        @@ -1,2 +1,2 @@
        -let alpha = "old"
        +let beta = "needle"
        """

        func makeEntry(path: String, diff: String) -> TurnDiffReviewView.FileDiffEntry {
            let lines = InspectorArtifactRendering.parseDiff(diff)
            let hunks = DiffHunkExtractor.extractHunks(from: diff)
            return TurnDiffReviewView.FileDiffEntry(
                path: path,
                source: .workingTree,
                status: .modified,
                diffText: diff,
                lines: lines,
                hunks: hunks,
                wordHighlights: DiffWordHighlighter.highlights(for: lines),
                fileLines: nil,
                additions: 1,
                deletions: 1
            )
        }

        let entryA = makeEntry(path: "Sources/A.swift", diff: diffA)
        let entryB = makeEntry(path: "Sources/B.swift", diff: diffB)
        let modelA = TurnDiffReviewView.RenderedFileDiffModel.build(for: entryA, expanded: DiffExpandedRanges())
        let modelB = TurnDiffReviewView.RenderedFileDiffModel.build(for: entryB, expanded: DiffExpandedRanges())

        let flattened = TurnDiffReviewView.buildFlattenedRows(
            entries: [entryA, entryB],
            modelsByPath: [entryA.path: modelA, entryB.path: modelB],
            expandedPaths: [entryA.path, entryB.path]
        )

        // Every search match across both files must map directly to a top-level FlattenedRow.id
        // in both unified and split modes so LazyVStack ScrollViewReader.scrollTo always succeeds.
        let matchesB = DiffSearchMatcher.matches(query: "needle", in: modelB.items)
        XCTAssertEqual(matchesB.count, 1)
        let targetLineID = matchesB[0].lineID
        let expectedUnifiedID = TurnDiffReviewView.unifiedRowAnchorID(path: entryB.path, lineID: targetLineID)
        XCTAssertTrue(
            flattened.unified.contains(where: { $0.id == expectedUnifiedID }),
            "Unified flattened rows must directly expose target anchor \(expectedUnifiedID)"
        )
        let splitRowID = try? XCTUnwrap(modelB.splitRowIDByLineID[targetLineID])
        if let splitRowID {
            let expectedSplitID = TurnDiffReviewView.splitRowAnchorID(path: entryB.path, rowID: splitRowID)
            XCTAssertTrue(
                flattened.split.contains(where: { $0.id == expectedSplitID }),
                "Split flattened rows must directly expose target anchor \(expectedSplitID)"
            )
        }

        // Active search match gets high-contrast white foreground + active fill, distinct from inactive matches.
        if let line = entryB.lines.first(where: { $0.id == targetLineID }) {
            let inactiveAttr = DiffCodeLineRenderer.attributedText(
                line: line,
                language: SyntaxLanguage(path: entryB.path),
                wordRanges: [],
                searchMatches: matchesB,
                activeSearchMatch: nil
            )
            let activeAttr = DiffCodeLineRenderer.attributedText(
                line: line,
                language: SyntaxLanguage(path: entryB.path),
                wordRanges: [],
                searchMatches: matchesB,
                activeSearchMatch: matchesB[0]
            )
            XCTAssertNotEqual(inactiveAttr, activeAttr, "Active focused match must render distinctly from inactive matches")
        }

        // ⌘G / ⌘⇧G shortcuts activate only when Find is open inside the diff view.
        XCTAssertEqual(
            DiffFindShortcutMatcher.action(charactersIgnoringModifiers: "f", modifierFlags: .command, isInsideDiffView: true, isFindVisible: false),
            .toggleFind
        )
        XCTAssertNil(
            DiffFindShortcutMatcher.action(charactersIgnoringModifiers: "g", modifierFlags: .command, isInsideDiffView: true, isFindVisible: false)
        )
        XCTAssertEqual(
            DiffFindShortcutMatcher.action(charactersIgnoringModifiers: "g", modifierFlags: .command, isInsideDiffView: true, isFindVisible: true),
            .nextMatch
        )
        XCTAssertEqual(
            DiffFindShortcutMatcher.action(charactersIgnoringModifiers: "g", modifierFlags: [.command, .shift], isInsideDiffView: true, isFindVisible: true),
            .previousMatch
        )
    }

    func testSharedDiffInteractiveSelectionScopingAndCommentComposerMounting() {
        let tracker = DiffRowFrameTracker()
        tracker.setUnified(lineID: 1, scopeID: "Sources/A.swift", yRange: 0...20)
        tracker.setUnified(lineID: 2, scopeID: "Sources/A.swift", yRange: 20...40)
        tracker.setUnified(lineID: 1, scopeID: "Sources/B.swift", yRange: 100...120)
        tracker.setUnified(lineID: 2, scopeID: "Sources/B.swift", yRange: 120...140)

        // Dragging past file A's bottom clamps to file A's last line rather than jumping to file B.
        XCTAssertEqual(tracker.lineID(atY: 115, scopeID: "Sources/A.swift", forcedSide: nil), 2)
        XCTAssertEqual(tracker.lineID(atY: 115, scopeID: "Sources/B.swift", forcedSide: nil), 1)

        // Scoped reset clears only file A's cached frames.
        tracker.reset(scopeID: "Sources/A.swift")
        XCTAssertNil(tracker.lineID(atY: 10, scopeID: "Sources/A.swift", forcedSide: nil))
        XCTAssertEqual(tracker.lineID(atY: 130, scopeID: "Sources/B.swift", forcedSide: nil), 2)

        // Multi-line character selection handles both forward and reverse drags accurately.
        let lines = [
            GitDiffLine(id: 10, kind: .addition, text: "<svg viewBox=\"0 0 32 32\">", oldLine: nil, newLine: 1),
            GitDiffLine(id: 11, kind: .addition, text: "  <rect width=\"32\" height=\"32\"/>", oldLine: nil, newLine: 2),
            GitDiffLine(id: 12, kind: .addition, text: "</svg>", oldLine: nil, newLine: 3),
        ]
        let reversed = DiffSelectionController.resolveCodeDragEnd(
            ordered: lines,
            startLineID: 12,
            endLineID: 10,
            startOffset: 6,
            endOffset: 5,
            forcedSide: nil
        )
        XCTAssertNotNil(reversed)
        XCTAssertEqual(reversed?.anchor.lineNumber, 1)
        XCTAssertEqual(reversed?.anchor.endLineNumber, 3)
        XCTAssertEqual(reversed?.anchor.firstLineID, 10)
        XCTAssertEqual(reversed?.anchor.lastLineID, 12)
        XCTAssertEqual(
            reversed?.anchor.codeSnippet,
            "viewBox=\"0 0 32 32\">\n  <rect width=\"32\" height=\"32\"/>\n</svg>"
        )

        // Snapshot isolates active selection to its owning scope path.
        let snapshotA = DiffSelectionController.resolvedSnapshot(
            scopeID: "Sources/A.swift",
            splitSide: nil,
            dragSelection: nil,
            activeComposerScopeID: "Sources/A.swift",
            activeComposerAnchor: reversed?.anchor,
            hoveredCommentScopeID: nil,
            hoveredComment: nil,
            orderedLines: lines,
            visibleLines: lines
        )
        let snapshotB = DiffSelectionController.resolvedSnapshot(
            scopeID: "Sources/B.swift",
            splitSide: nil,
            dragSelection: nil,
            activeComposerScopeID: "Sources/A.swift",
            activeComposerAnchor: reversed?.anchor,
            hoveredCommentScopeID: nil,
            hoveredComment: nil,
            orderedLines: lines,
            visibleLines: lines
        )
        XCTAssertEqual(snapshotA.charRange(for: lines[0]), DiffUTF16Range(location: 5, length: 20))
        XCTAssertEqual(snapshotB, .empty)

        // Exact lastLineID disambiguates duplicate line numbers across multi-step session diffs.
        let duplicateLine3 = GitDiffLine(id: 99, kind: .addition, text: "</svg>", oldLine: nil, newLine: 3)
        if let anchor = reversed?.anchor {
            XCTAssertTrue(DiffCommentAttachment.composerMatchesLine(anchor, line: lines[2], forcedSide: nil))
            XCTAssertFalse(DiffCommentAttachment.composerMatchesLine(anchor, line: duplicateLine3, forcedSide: nil))
        }

        // Mount redesigned DiffCommentComposer & DiffCommentCard to verify clean layout.
        var draft = ""
        let composerHost = NSHostingView(
            rootView: DiffCommentComposer(
                side: .new,
                lineNumber: 1,
                endLineNumber: 3,
                codeSnippet: reversed?.anchor.codeSnippet,
                text: Binding(get: { draft }, set: { draft = $0 }),
                onCopySnippet: {},
                onAskSidecar: {},
                onSubmit: {},
                onCancel: {}
            )
            .frame(width: 520)
        )
        composerHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(composerHost.fittingSize.height, 60)

        let card = DiffReviewComment(
            filePath: "Sources/A.swift",
            source: .workingTree,
            side: .new,
            lineNumber: 1,
            endLineNumber: 3,
            linePreview: "<svg>",
            codeSnippet: reversed?.anchor.codeSnippet,
            body: "Check fill color contrast"
        )
        let cardHost = NSHostingView(
            rootView: DiffCommentCard(
                comment: card,
                onEdit: {},
                onDelete: {}
            )
            .frame(width: 520)
        )
        cardHost.layoutSubtreeIfNeeded()
        XCTAssertGreaterThan(cardHost.fittingSize.height, 40)
    }

    func testProcessFocusNarratorGeneratesDynamicLiveAndSettledHeadlines() {
        // 1. Streaming thinking extracts the latest semantic bold/markdown heading dynamically
        let streamingText = """
        ## Plan
        First look at settings.

        **Inspecting SettingsView layout**
        Found the segmented control.

        **Diagnosing SettingsGlassSegmentedControl Liquid Glass contrast bug**
        Checking z-order of the active thumb.
        """
        XCTAssertEqual(
            ThinkingHeadlineExtractor.latestFocus(in: streamingText),
            "Diagnosing SettingsGlassSegmentedControl Liquid Glass contrast bug"
        )
        // Settled thinking ignores generic "Plan" and promotes the first substantive heading
        let settledThought = TranscriptItem(id: "th-settled", kind: .thinking, text: streamingText, timestamp: Date())
        XCTAssertEqual(
            ThinkingHeadlineExtractor.settledFocus(in: [settledThought]),
            "Inspecting SettingsView layout"
        )

        // 2. Live streaming thought group narrates the live focus heading + active timer
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let liveThought = TranscriptItem(
            id: "th-live",
            kind: .thinking,
            text: streamingText,
            isStreaming: true,
            timestamp: t0
        )
        let liveThoughtSummary = ProcessFocusNarrator.summarize(
            row: .group([liveThought], isLiveTurn: true),
            includingThinking: true
        )
        XCTAssertEqual(liveThoughtSummary.title, "Diagnosing SettingsGlassSegmentedControl Liquid Glass contrast bug")
        XCTAssertTrue(liveThoughtSummary.isActive)
        XCTAssertEqual(liveThoughtSummary.liveStartDate, t0)

        // 3. Live running tool narrates the concrete active tool + target (including nested codemode calls)
        let runningEdit = TranscriptItem(
            id: "cm-running",
            kind: .toolCall,
            text: "codemode",
            timestamp: t0,
            toolCallId: "cm-run",
            toolName: "codemode",
            toolStatus: .running,
            toolStartedAt: t0,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("c1"),
                        "name": .string("read"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("Sources/App.swift")])
                    ]),
                    .object([
                        "id": .string("c2"),
                        "name": .string("edit"),
                        "status": .string("running"),
                        "args": .object(["path": .string("Sources/SettingsView.swift")])
                    ])
                ])
            ])
        )
        let liveToolSummary = ProcessFocusNarrator.summarize(
            row: .group([runningEdit], isLiveTurn: true),
            includingThinking: true
        )
        XCTAssertTrue(liveToolSummary.isActive)
        XCTAssertTrue(liveToolSummary.title.contains("SettingsView.swift"), "Live tool headline must name active target: \(liveToolSummary.title)")

        // 4. Settled 6-family multi-tool group NEVER dumps a 6-category bare verb list
        let t1 = t0.addingTimeInterval(42)
        let readStep = TranscriptItem(id: "s1", kind: .toolCall, text: "read", timestamp: t0, toolCallId: "s1", toolName: "read", toolArguments: .object(["path": .string("src/App.tsx")]), toolStatus: .success, toolStartedAt: t0, toolEndedAt: t0.addingTimeInterval(2))
        let bashStep = TranscriptItem(id: "s2", kind: .toolCall, text: "bash", timestamp: t0.addingTimeInterval(2), toolCallId: "s2", toolName: "bash", toolArguments: .object(["command": .string("npm test")]), toolStatus: .success, toolStartedAt: t0.addingTimeInterval(2), toolEndedAt: t0.addingTimeInterval(10))
        let editStep = TranscriptItem(id: "s3", kind: .toolCall, text: "edit", timestamp: t0.addingTimeInterval(10), toolCallId: "s3", toolName: "edit", toolArguments: .object(["path": .string("src/storage.ts"), "oldText": .string("a"), "newText": .string("b")]), toolStatus: .success, toolStartedAt: t0.addingTimeInterval(10), toolEndedAt: t0.addingTimeInterval(15))
        let searchStep = TranscriptItem(id: "s4", kind: .toolCall, text: "grep", timestamp: t0.addingTimeInterval(15), toolCallId: "s4", toolName: "grep", toolArguments: .object(["pattern": .string("saveAll")]), toolStatus: .success, toolStartedAt: t0.addingTimeInterval(15), toolEndedAt: t0.addingTimeInterval(20))
        let subStep = TranscriptItem(id: "s5", kind: .toolCall, text: "spawn_agent", timestamp: t0.addingTimeInterval(20), toolCallId: "s5", toolName: "spawn_agent", toolArguments: .object(["agent": .string("reviewer")]), toolStatus: .success, toolStartedAt: t0.addingTimeInterval(20), toolEndedAt: t1)
        let webStep = TranscriptItem(id: "s6", kind: .toolCall, text: "webfetch", timestamp: t1, toolCallId: "s6", toolName: "webfetch", toolArguments: .object(["url": .string("https://example.com")]), toolStatus: .success, toolStartedAt: t1, toolEndedAt: t1)

        let settledRow = TranscriptRow.group([readStep, bashStep, editStep, searchStep, subStep, webStep], isLiveTurn: false)
        let settledSummary = ProcessFocusNarrator.summarize(row: settledRow, includingThinking: true)
        XCTAssertFalse(settledSummary.isActive)
        XCTAssertTrue(settledSummary.title.contains("storage.ts"), "Mixed group with edits should lead with concrete edited file: \(settledSummary.title)")
        XCTAssertNotNil(settledSummary.subtitle)
        XCTAssertEqual(ProcessFocusNarrator.compactDuration(settledSummary.settledDuration ?? 0), "42s")

        // When thinking carries a semantic focus heading, promote it as the primary headline
        let thoughtStep = TranscriptItem(id: "s0", kind: .thinking, text: "**Reproducing multi-tab save race condition**\nChecking browser storage writes.", timestamp: t0)
        let withThoughtRow = TranscriptRow.group([thoughtStep, readStep, bashStep, editStep, searchStep, subStep, webStep], isLiveTurn: false)
        let withThoughtSummary = ProcessFocusNarrator.summarize(row: withThoughtRow, includingThinking: true)
        XCTAssertEqual(withThoughtSummary.title, "Reproducing multi-tab save race condition")
        XCTAssertNotNil(withThoughtSummary.subtitle)
        XCTAssertEqual(ProcessFocusNarrator.compactDuration(withThoughtSummary.settledDuration ?? 0), "42s")

        // Compact duration formats whole seconds cleanly
        XCTAssertEqual(ProcessFocusNarrator.compactDuration(8.4), "8s")
        XCTAssertEqual(ProcessFocusNarrator.compactDuration(60), "1m")
        XCTAssertEqual(ProcessFocusNarrator.compactDuration(387), "6m 27s")
    }

    func testEarlierCompletedGroupSettlesOnceSubsequentProseOrGroupAppearsInLiveTurn() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let user = TranscriptItem(id: "u1", kind: .user, text: "调整一下标题吧", timestamp: t0)
        let doneCodemode = TranscriptItem(
            id: "cm-done",
            kind: .toolCall,
            text: "codemode",
            timestamp: t0.addingTimeInterval(1),
            toolCallId: "cm-done",
            toolName: "codemode",
            toolStatus: .success,
            toolStartedAt: t0.addingTimeInterval(1),
            toolEndedAt: t0.addingTimeInterval(1.2),
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("c1"),
                        "name": .string("read"),
                        "status": .string("ok"),
                        "args": .object(["path": .string("src/App.tsx")])
                    ]),
                    .object([
                        "id": .string("c2"),
                        "name": .string("bash"),
                        "status": .string("ok"),
                        "args": .object(["command": .string("git status --short")])
                    ])
                ])
            ])
        )
        let midProse = TranscriptItem(
            id: "a1",
            kind: .assistant,
            text: "主标题保留「我的待办」，缩小字号和留白。",
            timestamp: t0.addingTimeInterval(2)
        )
        let runningCodemode = TranscriptItem(
            id: "cm-live",
            kind: .toolCall,
            text: "codemode",
            timestamp: t0.addingTimeInterval(3),
            toolCallId: "cm-live",
            toolName: "codemode",
            toolArguments: .object(["code": .string("bash('Runtime.evaluate')")]),
            toolStatus: .running,
            toolStartedAt: t0.addingTimeInterval(3),
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("c3"),
                        "name": .string("bash"),
                        "status": .string("ok"),
                        "args": .object(["command": .string("echo finished")])
                    ])
                ])
            ])
        )

        let turns = ConversationTurnBuilder.buildTurns(
            from: [user, doneCodemode, midProse, runningCodemode],
            isWorking: true
        )
        XCTAssertEqual(turns.count, 1)
        let turn = turns[0]
        XCTAssertEqual(turn.segments.count, 3)

        // Segment 0 (earlier group before prose) MUST be settled, NOT live/running!
        guard case .activityGroup(let earlierRow) = turn.segments[0] else {
            return XCTFail("Expected first segment to be activityGroup")
        }
        XCTAssertFalse(earlierRow.isLiveTurn, "Completed group followed by assistant prose must not stay live")
        let earlierSummary = ProcessFocusNarrator.summarize(row: earlierRow, includingThinking: true)
        XCTAssertFalse(earlierSummary.isActive)
        XCTAssertNil(earlierSummary.liveStartDate)
        XCTAssertFalse(earlierSummary.title.contains("git status"), "Settled group must not show running command phrase: \(earlierSummary.title)")

        // Segment 2 (trailing running group) MUST stay live, and must NOT narrate its already-ok nested call as running.
        guard case .activityGroup(let trailingRow) = turn.segments[2] else {
            return XCTFail("Expected third segment to be activityGroup")
        }
        XCTAssertTrue(trailingRow.isLiveTurn)
        let trailingSummary = ProcessFocusNarrator.summarize(row: trailingRow, includingThinking: true)
        XCTAssertTrue(trailingSummary.isActive)
        XCTAssertFalse(trailingSummary.title.contains("echo finished"), "Completed nested call must not be narrated as running: \(trailingSummary.title)")

        // Even when a trailing group is live between tool completion and the next model event,
        // it must NOT claim a finished command is still running.
        let waitingTrailingRow = TranscriptRow.group([doneCodemode], isLiveTurn: true)
        let waitingSummary = ProcessFocusNarrator.summarize(row: waitingTrailingRow, includingThinking: true)
        XCTAssertTrue(waitingSummary.isActive)
        XCTAssertFalse(waitingSummary.title.contains("git status"), "Waiting trailing group must not claim finished command is running: \(waitingSummary.title)")
    }

    func testTurnBuilderAndTranscriptStoreFreezeCompletedTurnsDuringStreaming() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let usage1 = PiUsage(json: .object([
            "input": .number(1200),
            "output": .number(300),
            "cacheRead": .number(100),
            "totalTokens": .number(1600),
            "cost": .number(0.012)
        ]))
        let user1 = TranscriptItem(id: "u1", kind: .user, text: "Refactor conversation pipeline", timestamp: t0)
        let edit1 = TranscriptItem(
            id: "e1",
            kind: .toolCall,
            text: "edit",
            timestamp: t0.addingTimeInterval(1),
            toolCallId: "e1",
            toolName: "edit",
            toolArguments: .object(["path": .string("Sources/App.swift"), "oldText": .string("a"), "newText": .string("b")]),
            toolStatus: .success,
            toolStartedAt: t0.addingTimeInterval(1),
            toolEndedAt: t0.addingTimeInterval(4)
        )
        let assistant1 = TranscriptItem(
            id: "m1-assistant-0",
            kind: .assistant,
            text: "Turn 1 complete.",
            timestamp: t0.addingTimeInterval(5),
            modelName: "claude-sonnet",
            usage: usage1
        )
        let user2 = TranscriptItem(id: "u2", kind: .user, text: "Now add tests", timestamp: t0.addingTimeInterval(10))
        let liveThinking = TranscriptItem(
            id: "th2",
            kind: .thinking,
            text: "**Writing unit tests**",
            isStreaming: true,
            timestamp: t0.addingTimeInterval(11)
        )
        let liveProseV1 = TranscriptItem(
            id: "m2-assistant-0",
            kind: .assistant,
            text: "Adding tests…",
            isStreaming: true,
            timestamp: t0.addingTimeInterval(12)
        )

        let store = TranscriptStore()
        store.updateBaseItems(
            [user1, edit1, assistant1, user2],
            optimisticUserItems: [],
            liveItems: [liveThinking, liveProseV1],
            isStreaming: true
        )

        XCTAssertEqual(store.turns.count, 2)
        let firstTurn = store.turns[0]
        XCTAssertEqual(firstTurn.id, "u1")
        XCTAssertFalse(firstTurn.isLive)
        XCTAssertFalse(firstTurn.isLastTurn)
        XCTAssertEqual(firstTurn.summary?.responseText, "Turn 1 complete.")
        XCTAssertEqual(firstTurn.summary?.turnPrompt, "Refactor conversation pipeline")
        XCTAssertEqual(firstTurn.summary?.modelName, "claude-sonnet")
        XCTAssertEqual(firstTurn.summary?.usage?.totalTokens, 1600)
        XCTAssertEqual(firstTurn.summary?.modifiedFiles.map(\.path), ["Sources/App.swift"])

        let secondTurnV1 = store.turns[1]
        XCTAssertEqual(secondTurnV1.id, "u2")
        XCTAssertTrue(secondTurnV1.isLive)
        XCTAssertTrue(secondTurnV1.isLastTurn)
        XCTAssertEqual(secondTurnV1.summary?.responseText, "Adding tests…")

        // Streaming delta on turn 2 preserves completed turn 1 identically via frozen prefix cache.
        var liveProseV2 = liveProseV1
        liveProseV2.text = "Adding tests… all cases covered."
        store.recompose(
            optimisticUserItems: [],
            liveItems: [liveThinking, liveProseV2],
            isStreaming: true
        )

        XCTAssertEqual(store.turns.count, 2)
        XCTAssertEqual(store.turns[0], firstTurn, "Completed historical turn must remain unchanged across live deltas")
        XCTAssertEqual(store.turns[1].summary?.responseText, "Adding tests… all cases covered.")
        XCTAssertTrue(store.turns[1].isLastTurn)
        XCTAssertTrue(store.renderEntries.contains(where: {
            if case .turnFooter(_, let response, let isLast, _) = $0 {
                return response.endsTurn && isLast
            }
            return false
        }))

        // Thinking indicator truth table via ConversationTurnBuilder
        let awaitingTurns = ConversationTurnBuilder.buildTurns(
            from: [TranscriptItem(id: "u-wait", kind: .user, text: "Ping", isStreaming: true)],
            isWorking: true
        )
        XCTAssertTrue(ConversationTurnBuilder.showsThinkingIndicator(
            turns: awaitingTurns, hidingThinking: false, hasPendingWork: true, hasStatusBlocker: false
        ))
        XCTAssertFalse(ConversationTurnBuilder.showsThinkingIndicator(
            turns: awaitingTurns, hidingThinking: false, hasPendingWork: true, hasStatusBlocker: true
        ))

        let streamingThoughtOnly = ConversationTurnBuilder.buildTurns(
            from: [user2, liveThinking],
            isWorking: true
        )
        XCTAssertFalse(ConversationTurnBuilder.showsThinkingIndicator(
            turns: streamingThoughtOnly, hidingThinking: false, hasPendingWork: true, hasStatusBlocker: false
        ))
        XCTAssertTrue(ConversationTurnBuilder.showsThinkingIndicator(
            turns: streamingThoughtOnly, hidingThinking: true, hasPendingWork: true, hasStatusBlocker: false
        ))

        XCTAssertFalse(ConversationTurnBuilder.showsThinkingIndicator(
            turns: store.turns, hidingThinking: false, hasPendingWork: true, hasStatusBlocker: false
        ), "Active streaming assistant prose should not show a duplicate Thinking indicator")
    }

    func testMarkdownBlockSplitterFreezesCompletedBlocksAndPreservesFencesListsAndLinkRefs() {
        // 1. Streaming freezes settled blocks and mutates only streamingTail
        let prefix = """
        ## Summary

        First settled paragraph.

        ```swift
        let a = 1

        let b = 2
        ```
        """
        let splitV1 = MarkdownBlockSplitter.split(prefix + "\n\nStreaming tail part 1", isStreaming: true)
        let splitV2 = MarkdownBlockSplitter.split(prefix + "\n\nStreaming tail part 1 + part 2", isStreaming: true)

        XCTAssertEqual(splitV1.settled.count, 3)
        XCTAssertEqual(splitV1.settled, splitV2.settled, "Settled blocks must stay identical while tail streams")
        XCTAssertEqual(splitV1.streamingTail?.text, "Streaming tail part 1")
        XCTAssertEqual(splitV2.streamingTail?.text, "Streaming tail part 1 + part 2")
        XCTAssertEqual(splitV1.streamingTail?.id, splitV2.streamingTail?.id)

        // 2. Unclosed streaming fence with internal blank lines stays in one streamingTail block
        let unclosedFence = "```swift\nfunc foo() {\n\n    return\n"
        let fenceSplit = MarkdownBlockSplitter.split(unclosedFence, isStreaming: true)
        XCTAssertTrue(fenceSplit.settled.isEmpty)
        XCTAssertEqual(fenceSplit.streamingTail?.text, unclosedFence)

        // 3. Loose Markdown list stays intact until a non-list paragraph follows
        let looseList = """
        - Item one

        - Item two

        Trailing paragraph.
        """
        let listBlocks = MarkdownBlockSplitter.topLevelBlocks(in: looseList)
        XCTAssertEqual(listBlocks.count, 2)
        XCTAssertTrue(listBlocks[0].contains("- Item one") && listBlocks[0].contains("- Item two"))
        XCTAssertEqual(listBlocks[1], "Trailing paragraph.")

        // 4. Reference-style links fall back to a single intact block
        let refDoc = "Read the [guide][g].\n\nAnother paragraph.\n\n[g]: https://example.com"
        let refSplit = MarkdownBlockSplitter.split(refDoc, isStreaming: true)
        XCTAssertTrue(refSplit.settled.isEmpty)
        XCTAssertEqual(refSplit.streamingTail?.text, refDoc)

        // 5. Long completed reply chunks cleanly along block boundaries
        let longParagraph = String(repeating: "Word ", count: 120)
        let longDoc = (1...8).map { "### Section \($0)\n\n\(longParagraph)" }.joined(separator: "\n\n")
        XCTAssertGreaterThan(longDoc.count, MarkdownBlockSplitter.settledChunkThreshold)
        let settledSplit = MarkdownBlockSplitter.split(longDoc, isStreaming: false)
        XCTAssertGreaterThan(settledSplit.settled.count, 1)
        XCTAssertNil(settledSplit.streamingTail)

        // 6. Cached preprocessing is deterministic
        let sample = "Check `Sources/App.swift:42` for details."
        XCTAssertEqual(
            MarkdownBlockSplitter.cachedPreprocess(sample),
            MarkdownBlockSplitter.cachedPreprocess(sample)
        )
    }

    func testTranscriptActionRouterEquatableByIdentityAndTurnViewMountsCleanly() {
        let sameID = TranscriptRouterIdentity.tag("session-1")
        let otherID = TranscriptRouterIdentity.tag("session-2")
        let routerA = TranscriptActionRouter(identity: sameID, openFileHandler: { _, _ in })
        let routerB = TranscriptActionRouter(identity: sameID, openFileHandler: { _, _ in })
        let routerC = TranscriptActionRouter(identity: otherID, openFileHandler: { _, _ in })
        XCTAssertEqual(routerA, routerB)
        XCTAssertNotEqual(routerA, routerC)

        // Verify ConversationTurnBuilder + TranscriptWebTheme syntax palette sync
        let suiteName = "app.picode.turnviewtests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-turnview-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.syntaxPalette = .tokyoNight
        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "0.42.0",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: prefs,
            drafts: DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json")),
            harness: .descriptor(for: .pi)
        )
        let items = [
            TranscriptItem(id: "u1", kind: .user, text: "Hello"),
            TranscriptItem(id: "a1", kind: .assistant, text: "## Hi\n\nParagraph 1.\n\nParagraph 2.", isStreaming: true)
        ]
        let turns = ConversationTurnBuilder.buildTurns(from: items, isWorking: true)
        XCTAssertEqual(turns.count, 1)

        let webTheme = TranscriptWebPayloadBuilder.buildTheme(
            isDark: true,
            horizontalPadding: 22,
            bottomInset: 96,
            reduceMotion: false,
            preferences: prefs,
            controller: controller
        )
        XCTAssertEqual(webTheme.syntax.kw, "#bb9af7")
        XCTAssertEqual(webTheme.syntax.str, "#9ece6a")

        let mdHost = NSHostingView(
            rootView: FileRenderPreviewView(
                filePath: "/tmp/notes.md",
                kind: .markdown,
                text: items[1].text,
                isCompact: false,
                onSwitchToRaw: {}
            )
        )
        mdHost.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        mdHost.layoutSubtreeIfNeeded()
        XCTAssertEqual(mdHost.bounds.width, 640)
        XCTAssertEqual(mdHost.bounds.height, 480)
    }

    func testTranscriptStoreSegmentEntriesIsolateEarlierSegmentsInSameActiveTurn() {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let u1 = TranscriptItem(id: "u1", kind: .user, text: "Turn 1", timestamp: t0)
        let a1 = TranscriptItem(id: "a1", kind: .assistant, text: "Done 1", timestamp: t0.addingTimeInterval(1))
        let u2 = TranscriptItem(id: "u2", kind: .user, text: "Turn 2", timestamp: t0.addingTimeInterval(5))
        let tool1 = TranscriptItem(
            id: "t1",
            kind: .toolCall,
            text: "read",
            timestamp: t0.addingTimeInterval(6),
            toolCallId: "t1",
            toolName: "read",
            toolArguments: .object(["path": .string("Sources/A.swift")]),
            toolStatus: .success,
            toolStartedAt: t0.addingTimeInterval(6),
            toolEndedAt: t0.addingTimeInterval(7)
        )
        let midProse = TranscriptItem(id: "a2-0", kind: .assistant, text: "Read A.swift, checking B.", timestamp: t0.addingTimeInterval(8))
        let liveTailV1 = TranscriptItem(id: "a2-1", kind: .assistant, text: "Streaming reply", isStreaming: true, timestamp: t0.addingTimeInterval(9))

        let store = TranscriptStore()
        store.updateBaseItems(
            [u1, a1, u2, tool1, midProse],
            optimisticUserItems: [],
            liveItems: [liveTailV1],
            isStreaming: true
        )

        let entriesV1 = store.renderEntries
        let revV1 = store.projectionRevision
        XCTAssertGreaterThanOrEqual(entriesV1.count, 6)

        var liveTailV2 = liveTailV1
        liveTailV2.text = "Streaming reply with more tokens appended."
        store.recompose(
            optimisticUserItems: [],
            liveItems: [liveTailV2],
            isStreaming: true
        )

        let entriesV2 = store.renderEntries
        XCTAssertGreaterThan(store.projectionRevision, revV1)
        XCTAssertEqual(entriesV1.count, entriesV2.count)

        // Every entry EXCEPT the single streaming prose entry (and the turn footer summarizing it)
        // stays byte-for-byte equal — including earlier segments inside the SAME active turn!
        let changedIDs = zip(entriesV1, entriesV2).compactMap { lhs, rhs -> String? in
            lhs == rhs ? nil : rhs.id
        }
        XCTAssertTrue(changedIDs.contains("a2-1"))
        XCTAssertFalse(changedIDs.contains("u1"))
        XCTAssertFalse(changedIDs.contains("a1"))
        XCTAssertFalse(changedIDs.contains("u2"))
        XCTAssertFalse(changedIDs.contains("a2-0"))
        XCTAssertFalse(changedIDs.contains(where: { $0.contains("t1") }))
    }

    func testTranscriptWebDiffEngineAndGPUWKWebViewMountCleanly() throws {
        // 1. Verify HTML template uses root document scrolling (no WebKit content-visibility jitter) & bridge API offline
        XCTAssertFalse(TranscriptWebTemplate.html.contains("content-visibility: auto"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("window.__pie"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("pieBridge"))

        // 2. Verify O(1) incremental diff protocol (noop, single-row streaming delta, prepend, append)
        func makeProseRow(_ id: String, _ text: String, streaming: Bool = false) -> TranscriptWebRow {
            TranscriptWebRow(
                id: id,
                kind: "assistantProse",
                scrollTargets: [id],
                bottomGap: 20,
                assistantProse: WebAssistantProsePayload(
                    itemId: id,
                    blocks: [WebMarkdownBlock(id: 0, markdown: text, isStreaming: streaming)],
                    isStreaming: streaming,
                    images: []
                )
            )
        }

        let r1 = makeProseRow("r1", "First message")
        let r2v1 = makeProseRow("r2", "Streaming v1", streaming: true)
        let r2v2 = makeProseRow("r2", "Streaming v1 + v2", streaming: true)
        let r0 = makeProseRow("r0", "Earlier history")
        let r3 = makeProseRow("r3", "New tail row")

        XCTAssertNil(TranscriptWebDiffEngine.diff(old: [r1, r2v1], new: [r1, r2v1]))

        // Single-row streaming delta touches ONLY index 1
        let streamPatch = try XCTUnwrap(TranscriptWebDiffEngine.diff(old: [r1, r2v1], new: [r1, r2v2]))
        XCTAssertEqual(streamPatch.op, "delta")
        XCTAssertEqual(streamPatch.removeMidCount, 0)
        XCTAssertEqual(streamPatch.insertMidRows?.count, 0)
        XCTAssertEqual(streamPatch.updatedRows?.count, 1)
        XCTAssertEqual(streamPatch.updatedRows?.first?.index, 1)
        XCTAssertEqual(streamPatch.updatedRows?.first?.row, r2v2)

        // Prepend earlier history at top
        let prependPatch = try XCTUnwrap(TranscriptWebDiffEngine.diff(old: [r1, r2v2], new: [r0, r1, r2v2]))
        XCTAssertEqual(prependPatch.op, "prepend")
        XCTAssertEqual(prependPatch.removeLeadingCount, 0)
        XCTAssertEqual(prependPatch.rows, [r0])

        // Append new row at bottom
        let appendPatch = try XCTUnwrap(TranscriptWebDiffEngine.diff(old: [r1, r2v2], new: [r1, r2v2, r3]))
        XCTAssertEqual(appendPatch.op, "delta")
        XCTAssertEqual(appendPatch.commonPrefix, 2)
        XCTAssertEqual(appendPatch.removeMidCount, 0)
        XCTAssertEqual(appendPatch.insertMidRows, [r3])

        // 3. Verify PayloadBuilder + JSON encoding + WKWebView mount inside ConversationView
        let suiteName = "app.picode.webview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-webview-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "0.42.0",
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: false,
            installation: installation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controller.configureForPreview(
            sessionName: "WebView Canvas Test",
            sessionId: "wv-1",
            connection: .connected,
            items: [
                TranscriptItem(id: "u1", kind: .user, text: "First prompt"),
                TranscriptItem(
                    id: "e1",
                    kind: .toolCall,
                    text: "edit",
                    toolCallId: "e1",
                    toolName: "edit",
                    toolArguments: .object(["path": .string("Sources/App.swift"), "oldText": .string("a"), "newText": .string("b")]),
                    toolStatus: .success
                ),
                TranscriptItem(id: "a1", kind: .assistant, text: "## Heading\n\nFirst reply with `inline` code.")
            ]
        )

        let builtRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertEqual(builtRows.map(\.kind), ["userPrompt", "activityGroup", "assistantProse", "turnFooter"])
        XCTAssertNil(builtRows[1].activityGroup?.singleAction, "Regular tool calls unfold inline instead of navigating via singleAction")
        XCTAssertEqual(builtRows[1].activityGroup?.steps.first?.opensToolDiff, true)
        XCTAssertEqual(builtRows[1].activityGroup?.steps.first?.toolDetail?.kind, "diff")
        let encoded = try JSONEncoder().encode(builtRows)
        XCTAssertGreaterThan(encoded.count, 100)

        let host = NSHostingView(
            rootView: ConversationView(
                state: state,
                controller: controller,
                bottomInset: 96,
                role: .main
            )
        )
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 540)
        host.layoutSubtreeIfNeeded()

        func findWebView(in view: NSView) -> WKWebView? {
            if let wv = view as? WKWebView { return wv }
            for sub in view.subviews {
                if let found = findWebView(in: sub) { return found }
            }
            return nil
        }

        let webView = findWebView(in: host)
        XCTAssertNotNil(webView, "ConversationView must host a GPU-composited WKWebView")
    }

    func testHybridToolIconsAndMaterialFileIconAssetPipeline() {
        let suiteName = "picode-hybrid-icons-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent(suiteName, isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
        }

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let controller = PiSessionController(
            projectPath: tempDir.path,
            sessionFile: nil,
            isSidecar: false,
            installation: HarnessInstallation(
                harnessID: .pi,
                executableURL: URL(fileURLWithPath: "/usr/bin/true"),
                version: "1.0.0",
                origin: "test"
            ),
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        controller.configureForPreview(
            sessionName: "Hybrid Icons Test",
            sessionId: "hi-1",
            connection: .connected,
            items: [
                TranscriptItem(id: "u1", kind: .user, text: "Check files"),
                TranscriptItem(
                    id: "r1",
                    kind: .toolCall,
                    text: "read",
                    toolCallId: "r1",
                    toolName: "read",
                    toolArguments: .object(["path": .string("Dockerfile")]),
                    toolStatus: .success
                ),
                TranscriptItem(
                    id: "e1",
                    kind: .toolCall,
                    text: "edit",
                    toolCallId: "e1",
                    toolName: "edit",
                    toolArguments: .object(["path": .string("Sources/App.swift"), "oldText": .string("a"), "newText": .string("b")]),
                    toolStatus: .success
                ),
                TranscriptItem(id: "a1", kind: .assistant, text: "Done.")
            ]
        )

        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil
        )
        let group = rows.compactMap(\.activityGroup).first
        XCTAssertEqual(group?.steps.count, 2)
        XCTAssertEqual(group?.steps[0].fileIcon, "docker")
        XCTAssertEqual(group?.steps[1].fileIcon, "swift")

        let footer = rows.compactMap(\.turnFooter).first
        XCTAssertEqual(footer?.modifiedFiles.first?.fileIcon, "swift")

        // Verify Retina PNG rasterization from bundled Material FileIcons + traversal sanitization
        let swiftPNG = TranscriptFileIconAssetStore.shared.pngData(forStem: "swift")
        XCTAssertNotNil(swiftPNG)
        XCTAssertGreaterThan(swiftPNG?.count ?? 0, 100)
        XCTAssertEqual(Array((swiftPNG ?? Data()).prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        XCTAssertEqual(TranscriptFileIconAssetStore.sanitizeStem("../../etc/passwd"), FileIconResolver.fallbackIcon)
        let fallbackPNG = TranscriptFileIconAssetStore.shared.pngData(forStem: "nonexistent-stem-xyz")
        XCTAssertNotNil(fallbackPNG)
        XCTAssertEqual(Array((fallbackPNG ?? Data()).prefix(4)), [0x89, 0x50, 0x4E, 0x47])

        // Verify Hybrid Duotone template hooks
        XCTAssertTrue(TranscriptWebTemplate.html.contains("tool-badge"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("tool-glyph"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("pie-asset://file-icon/"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("TOOL_TONES"))

        // Verify full-width clickable files-head and smooth tool collapse fade-in hooks
        XCTAssertTrue(TranscriptWebTemplate.html.contains(#"<div class="files-head" data-action="toggle-files""#))
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".files-head:hover:not(:has(.files-review-btn:hover))"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("function animateCollapseToggle"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".pie-collapse"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("pie-stagger"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("pie-row-enter"))
    }

    func testCodemodeRichPresentationParsingPayloadAndTemplateHooks() throws {
        // 1. Clipped JSON numeric recovery (offset/limit) distinguishes paginated reads of the same file
        let details: JSONValue = .object([
            "calls": .array([
                .object([
                    "id": .string("c1"),
                    "name": .string("read"),
                    "status": .string("ok"),
                    "durationMs": .number(4.0),
                    "args": .string("{\"path\":\"src/components/App.tsx\",\"offset\":1,\"limit\":120,\"hashl")
                ]),
                .object([
                    "id": .string("c2"),
                    "name": .string("read"),
                    "status": .string("ok"),
                    "durationMs": .number(3.0),
                    "args": .string("{\"path\":\"src/components/App.tsx\",\"offset\":121,\"limit\":120,\"hashl")
                ]),
                .object([
                    "id": .string("c3"),
                    "name": .string("edit"),
                    "status": .string("ok"),
                    "durationMs": .number(15.0),
                    "args": .object([
                        "path": .string("src/hooks/todos.ts"),
                        "edits": .array([
                            .object(["oldText": .string("a"), "newText": .string("b")]),
                            .object(["oldText": .string("c"), "newText": .string("d")])
                        ])
                    ]),
                    "diff": .string("@@ -1,2 +1,3 @@\n-old\n+new1\n+new2")
                ]),
                .object([
                    "id": .string("c4"),
                    "name": .string("bash"),
                    "status": .string("error"),
                    "durationMs": .number(85.0),
                    "args": .string("{\"command\":\"npm test\"}"),
                    "error": .string("Assertion failed\nCommand exited with code 1")
                ]),
                .object([
                    "id": .string("c5"),
                    "name": .string("models.classify"),
                    "status": .string("ok"),
                    "durationMs": .number(140.0),
                    "cost": .number(0.0012),
                    "args": .string("{\"model\":\"fast\"}")
                ])
            ])
        ])

        let run = try XCTUnwrap(CodemodeNestedParser.parse(details: details))
        XCTAssertEqual(run.calls.count, 5)
        XCTAssertEqual(run.calls[0].lineRangeBadge, "L1–120")
        XCTAssertEqual(run.calls[0].startLine, 1)
        XCTAssertEqual(run.calls[0].directoryHint, "src/components/")
        XCTAssertEqual(run.calls[1].lineRangeBadge, "L121–240")
        XCTAssertEqual(run.calls[1].startLine, 121)
        XCTAssertEqual(run.calls[2].editBlockCount, 2)
        XCTAssertEqual(run.calls[2].directoryHint, "src/hooks/")
        XCTAssertEqual(run.calls[3].isCommandTool, true)
        XCTAssertEqual(run.calls[4].cost, 0.0012)

        // 2. CodemodeOutputParser strips pi-rs envelope, extracts console + error + spill path
        let rawOut = """
        Script failed
        Wall time 0.4 seconds
        Output:
        Found 3 files
        <console_output>
        [debug] scanning src/
        </console_output>
        Script error:
        ReferenceError: foo is not defined

        [Full output: /tmp/pi-codemode-out.txt (read with offset/limit)]
        """
        let parsed = try XCTUnwrap(CodemodeOutputParser.parse(rawOutput: rawOut))
        XCTAssertEqual(parsed.wallTimeSeconds, 0.4)
        XCTAssertEqual(parsed.body, "Found 3 files")
        XCTAssertEqual(parsed.consoleOutput, "[debug] scanning src/")
        XCTAssertEqual(parsed.scriptError, "ReferenceError: foo is not defined")
        XCTAssertEqual(parsed.fullOutputPath, "/tmp/pi-codemode-out.txt")
        XCTAssertTrue(parsed.hasVisibleContent)

        // Empty body after boilerplate envelope reports hasVisibleContent == false
        let emptyEnvelope = "Script completed\nWall time 0.2 seconds\nOutput:\n"
        let parsedEmpty = try XCTUnwrap(CodemodeOutputParser.parse(rawOutput: emptyEnvelope))
        XCTAssertFalse(parsedEmpty.hasVisibleContent)
        XCTAssertEqual(parsedEmpty.wallTimeSeconds, 0.2)

        // 3. TranscriptWebPayloadBuilder projects rich codemode payload + pure-JS codemode (0 nested calls)
        let richItem = TranscriptItem(
            id: "cm-rich",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-rich",
            toolName: "codemode",
            toolArguments: .object(["code": .string("const a = await tools.read({ path: 'src/components/App.tsx', offset: 1, limit: 120 });\nconsole.log(a);")]),
            toolOutput: rawOut,
            toolStatus: .failure,
            toolDetails: details
        )
        let pureJSItem = TranscriptItem(
            id: "cm-pure",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-pure",
            toolName: "codemode",
            toolArguments: .object(["code": .string("const sum = [1, 2, 3].reduce((a, b) => a + b, 0);\nreturn sum;")]),
            toolOutput: "Script completed\nWall time 0.1 seconds\nOutput:\n6",
            toolStatus: .success,
            toolDetails: .object(["calls": .array([])])
        )

        let controller = makePreviewController(items: [
            TranscriptItem(id: "u1", kind: .user, text: "Inspect files"),
            richItem,
            TranscriptItem(id: "a1", kind: .assistant, text: "Checked."),
            TranscriptItem(id: "u2", kind: .user, text: "Compute sum"),
            pureJSItem,
            TranscriptItem(id: "a2", kind: .assistant, text: "Sum is 6.")
        ])
        let webRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let groups = webRows.compactMap(\.activityGroup)
        XCTAssertEqual(groups.count, 2)

        let richStep = try XCTUnwrap(groups[0].steps.first)
        XCTAssertEqual(richStep.kind, "codemode")
        XCTAssertEqual(richStep.durationText, "400ms")
        XCTAssertEqual(richStep.diffPaths, ["src/hooks/todos.ts"])
        XCTAssertEqual(richStep.nestedCalls.count, 5)
        XCTAssertEqual(richStep.nestedCalls[0].metaBadge, "L1–120")
        XCTAssertEqual(richStep.nestedCalls[0].directoryHint, "src/components/")
        XCTAssertEqual(richStep.nestedCalls[0].filePath, "src/components/App.tsx")
        XCTAssertEqual(richStep.nestedCalls[0].startLine, 1)
        XCTAssertEqual(richStep.nestedCalls[0].durationText, "4ms")
        XCTAssertEqual(richStep.nestedCalls[1].metaBadge, "L121–240")
        XCTAssertEqual(richStep.nestedCalls[1].startLine, 121)
        XCTAssertEqual(richStep.nestedCalls[2].opensToolDiff, true)
        XCTAssertTrue(richStep.nestedCalls[2].diffPreview?.contains("+new1") == true)
        XCTAssertEqual(richStep.nestedCalls[3].isCommand, true)
        XCTAssertEqual(richStep.nestedCalls[3].error, "Assertion failed")
        XCTAssertEqual(richStep.nestedCalls[4].costText, "$0.0012")

        // Multi-file codemode edit without raw `call.diff` reconstructs nested `diffPreview` & aggregates `diffPaths`
        let multiEditItem = TranscriptItem(
            id: "cm-multi-edit",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-multi-edit",
            toolName: "codemode",
            toolArguments: .object(["code": .string("await Promise.all([tools.edit({path:'src/index.css'}), tools.edit({path:'src/App.css'})]);")]),
            toolStatus: .success,
            toolDetails: .object([
                "calls": .array([
                    .object([
                        "id": .string("e1"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "durationMs": .number(5.0),
                        "args": .object([
                            "path": .string("src/index.css"),
                            "oldText": .string("color: red;"),
                            "newText": .string("color: blue;")
                        ])
                    ]),
                    .object([
                        "id": .string("e2"),
                        "name": .string("edit"),
                        "status": .string("ok"),
                        "durationMs": .number(5.0),
                        "args": .object([
                            "path": .string("src/App.css"),
                            "oldText": .string("gap: 4px;"),
                            "newText": .string("gap: 8px;")
                        ])
                    ])
                ])
            ])
        )
        let multiController = makePreviewController(items: [
            TranscriptItem(id: "u-me", kind: .user, text: "Adjust CSS"),
            multiEditItem,
            TranscriptItem(id: "a-me", kind: .assistant, text: "Updated CSS.")
        ])
        let multiStep = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildRows(
                controller: multiController,
                thinkingDisplayMode: .summary,
                showTurnMetadata: true,
                rowSpacing: 16,
                thinkingIndicatorStartedAt: nil
            ).compactMap(\.activityGroup).first?.steps.first
        )
        XCTAssertEqual(multiStep.diffPaths, ["src/index.css", "src/App.css"])
        XCTAssertEqual(multiStep.nestedCalls.count, 2)
        XCTAssertTrue(multiStep.nestedCalls[0].diffPreview?.contains("-color: red;") == true)
        XCTAssertTrue(multiStep.nestedCalls[0].diffPreview?.contains("+color: blue;") == true)
        XCTAssertTrue(multiStep.nestedCalls[1].diffPreview?.contains("+gap: 8px;") == true)

        let cmPayload = try XCTUnwrap(richStep.codemode)
        XCTAssertEqual(cmPayload.codeLineCount, 2)
        XCTAssertEqual(cmPayload.totalCalls, 5)
        XCTAssertEqual(cmPayload.failedCalls, 1)
        XCTAssertEqual(cmPayload.output, "Found 3 files")
        XCTAssertEqual(cmPayload.consoleOutput, "[debug] scanning src/")
        XCTAssertEqual(cmPayload.scriptError, "ReferenceError: foo is not defined")

        // Pure-JS codemode (0 nested calls) still unfolds inline rather than opening a tab
        XCTAssertNil(groups[1].singleAction)
        let pureStep = try XCTUnwrap(groups[1].steps.first)
        XCTAssertEqual(pureStep.kind, "codemode")
        XCTAssertEqual(pureStep.codemode?.output, "6")
        XCTAssertEqual(pureStep.codemode?.codeLineCount, 2)

        // 4. Verify standalone tools project unified inline toolDetail payloads (terminal / code / diff / generic)
        let standaloneController = makePreviewController(items: [
            TranscriptItem(id: "u3", kind: .user, text: "Run checks"),
            TranscriptItem(
                id: "t-bash",
                kind: .toolCall,
                text: "bash",
                toolCallId: "t-bash",
                toolName: "bash",
                toolArguments: .object(["command": .string("npm test")]),
                toolOutput: "\u{001B}[32mPASS\u{001B}[0m 12 tests",
                toolStatus: .success,
                toolDurationMs: 420
            ),
            TranscriptItem(
                id: "t-read",
                kind: .toolCall,
                text: "read",
                toolCallId: "t-read",
                toolName: "read",
                toolArguments: .object(["path": .string("src/App.tsx"), "offset": .number(10), "limit": .number(20)]),
                toolOutput: "export function App() { return null; }",
                toolStatus: .success,
                toolDurationMs: 5
            ),
            TranscriptItem(
                id: "t-grep",
                kind: .toolCall,
                text: "grep",
                toolCallId: "t-grep",
                toolName: "grep",
                toolArguments: .object(["pattern": .string("useTodos"), "path": .string("src")]),
                toolOutput: "src/App.tsx:12: const todos = useTodos();",
                toolStatus: .success,
                toolDurationMs: 8
            ),
            TranscriptItem(id: "a3", kind: .assistant, text: "All good.")
        ])
        let standaloneRows = TranscriptWebPayloadBuilder.buildRows(
            controller: standaloneController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let standaloneSteps = try XCTUnwrap(standaloneRows.compactMap(\.activityGroup).first?.steps)
        XCTAssertEqual(standaloneSteps.count, 3)
        XCTAssertEqual(standaloneSteps[0].toolDetail?.kind, "terminal")
        XCTAssertEqual(standaloneSteps[0].toolDetail?.command, "npm test")
        XCTAssertEqual(standaloneSteps[0].toolDetail?.output, "PASS 12 tests")
        XCTAssertEqual(standaloneSteps[0].isCommand, true)
        XCTAssertEqual(standaloneSteps[1].toolDetail?.kind, "code")
        XCTAssertEqual(standaloneSteps[1].toolDetail?.language, "tsx")
        XCTAssertEqual(standaloneSteps[1].toolDetail?.startLine, 10)
        XCTAssertEqual(standaloneSteps[1].directoryHint, "src/")
        XCTAssertEqual(standaloneSteps[1].metaBadge, "L10–29")
        XCTAssertEqual(standaloneSteps[2].toolDetail?.kind, "generic")
        XCTAssertEqual(standaloneSteps[2].toolDetail?.output, "src/App.tsx:12: const todos = useTodos();")

        // 5. Verify unified minimalist inline collapsible hooks and absence of Inspector tool-tab opens
        for hook in [
            "step-rail",
            "tool-well",
            "cm-sub-btn",
            "step-meta",
            "nested-error",
            "toggle-cm-script",
            "toggle-cm-output",
            "toggle-cm-all-calls",
            "toggle-nested-detail",
            "copy-tool-detail",
            "copy-nested-detail",
            "copy-cm-script",
            "copy-cm-output",
            "resolveStepDiffAction",
            "resolveGroupDiffAction",
            "open-step-review",
            "groupHasDirectThinkingDetail",
            "startBottomAnchor",
            "grid-template-columns: minmax(0, 1fr);",
            ".pie-collapse.open:not(.is-animating) > .pie-collapse-inner"
        ] {
            XCTAssertTrue(TranscriptWebTemplate.html.contains(hook), "Missing unified collapsible template hook: \(hook)")
        }
        XCTAssertFalse(TranscriptWebTemplate.html.contains("data-action=\"open-tool\""), "Transcript must not open tool details in an Inspector tab")
        XCTAssertFalse(TranscriptWebTemplate.html.contains("post('openTool'"), "Transcript must not post openTool to open a tab")
    }

    @MainActor
    func testBackgroundTaskSettledRendersAsCompactCollapsibleNotice() throws {
        // 1. Structured custom_message built via TranscriptBuilder preserves `details`.
        let structuredMsg = PiMessage(raw: .object([
            "role": .string("custom"),
            "customType": .string("background_task_settled"),
            "display": .bool(true),
            "content": .string("Background bash task bg-4 completed (exit code 0) after 39s.\nCommand: python3 find_form_impacts.py\nLog file: /tmp/pi-bash-4.log\nOther background tasks still running (1): bg-5."),
            "details": .object([
                "taskId": .string("bg-4"),
                "kind": .string("shell"),
                "subkind": .string("bash"),
                "command": .string("python3 find_form_impacts.py --full"),
                "status": .string("completed"),
                "exitCode": .number(0),
                "elapsedMs": .number(39_000),
                "outputPath": .string("/tmp/pi-bash-4.log"),
                "previewTail": .string("\u{001B}[32mOK\u{001B}[0m 42 impacts"),
                "remainingRunning": .array([.string("bg-5")])
            ])
        ]))
        let built = TranscriptBuilder.items(messages: [structuredMsg])
        XCTAssertEqual(built.count, 1)
        XCTAssertEqual(built[0].badge, "background_task_settled")
        XCTAssertNotNil(built[0].toolDetails)

        // 2. Fallback parsing without `details` (legacy logs) also succeeds cleanly.
        let legacyItem = TranscriptItem(
            id: "legacy-bg-5",
            kind: .system,
            text: "Background bash task bg-5 failed (exit code 2) after 16s.\nCommand: python3 verify.py\nLog file: /tmp/pi-bash-5.log\nOther background tasks still running (2): bg-6, bg-7.\n\nRecent output (tail):\nAssertionError: boom",
            badge: "background_task_settled"
        )
        let controller = makePreviewController(items: [
            TranscriptItem(id: "u1", kind: .user, text: "Check impacts"),
            built[0],
            legacyItem,
            TranscriptItem(id: "a1", kind: .assistant, text: "Reviewed.")
        ])
        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let bgNotices = rows.compactMap(\.notice).filter { $0.noticeKind == "backgroundTask" }
        XCTAssertEqual(bgNotices.count, 2)

        let first = try XCTUnwrap(bgNotices[0].backgroundTask)
        XCTAssertEqual(first.taskId, "bg-4")
        XCTAssertEqual(first.kind, "shell")
        XCTAssertEqual(first.status, "completed")
        XCTAssertEqual(first.command, "python3 find_form_impacts.py --full")
        XCTAssertEqual(first.outputPath, "/tmp/pi-bash-4.log")
        XCTAssertEqual(first.previewTail, "OK 42 impacts")
        XCTAssertEqual(first.remainingRunning, ["bg-5"])

        let second = try XCTUnwrap(bgNotices[1].backgroundTask)
        XCTAssertEqual(second.taskId, "bg-5")
        XCTAssertEqual(second.status, "failed")
        XCTAssertTrue(second.statusLabel.contains("2"))
        XCTAssertEqual(second.command, "python3 verify.py")
        XCTAssertEqual(second.elapsedText, "16s")
        XCTAssertEqual(second.outputPath, "/tmp/pi-bash-5.log")
        XCTAssertEqual(second.previewTail, "AssertionError: boom")
        XCTAssertEqual(second.remainingRunning, ["bg-6", "bg-7"])

        // 3. WebView template wires compact backgroundTask collapsible rendering.
        XCTAssertTrue(TranscriptWebTemplate.html.contains("n.noticeKind === 'backgroundTask'"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("bg-task-notice"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("renderBackgroundTaskBodyHtml"))
    }

    @MainActor
    func testCodemodeStepsDefaultCollapsedAndSingleStepDirectUnfold() async throws {
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let codemodeDetails: JSONValue = .object([
            "calls": .array([
                .object([
                    "id": .string("n-read"),
                    "name": .string("read"),
                    "status": .string("ok"),
                    "args": .object(["path": .string("src/App.swift")]),
                    "durationMs": .number(12)
                ]),
                .object([
                    "id": .string("n-bash"),
                    "name": .string("bash"),
                    "status": .string("ok"),
                    "args": .object(["command": .string("swift test")]),
                    "output": .string("All tests passed"),
                    "durationMs": .number(320)
                ])
            ])
        ])
        let codemodeItem1 = TranscriptItem(
            id: "cm-multi",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-multi",
            toolName: "codemode",
            toolArguments: .object(["code": .string("const f = await tools.read({ path: 'src/App.swift' });\nreturn await tools.bash({ command: 'swift test' });")]),
            toolOutput: "All tests passed",
            toolStatus: .success,
            toolDurationMs: 340,
            toolDetails: codemodeDetails
        )
        let codemodeItem2 = TranscriptItem(
            id: "cm-single",
            kind: .toolCall,
            text: "codemode",
            toolCallId: "cm-single",
            toolName: "codemode",
            toolArguments: .object(["code": .string("return await tools.read({ path: 'src/App.swift' });")]),
            toolOutput: "ok",
            toolStatus: .success,
            toolDurationMs: 120,
            toolDetails: codemodeDetails
        )

        let controller = makePreviewController(items: [
            TranscriptItem(id: "u1", kind: .user, text: "Check multi-step group"),
            TranscriptItem(id: "th1", kind: .thinking, text: "Inspecting App.swift and running tests."),
            codemodeItem1,
            TranscriptItem(id: "a1", kind: .assistant, text: "Done 1."),
            TranscriptItem(id: "u2", kind: .user, text: "Check single-step codemode group"),
            codemodeItem2,
            TranscriptItem(id: "a2", kind: .assistant, text: "Done 2.")
        ])

        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .expanded,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let activityRows = rows.filter { $0.kind == "activityGroup" }
        XCTAssertEqual(activityRows.count, 2)
        XCTAssertEqual(activityRows[0].activityGroup?.defaultExpanded, true)
        XCTAssertEqual(activityRows[1].activityGroup?.defaultExpanded, false)

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        defer { window.contentView = nil }

        let loader = FinishDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        let patch = TranscriptWebPatch(op: "full", rows: activityRows, pinToBottom: false, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!
        let script = """
        (() => {
          window.__pie.applyTheme({
            dark: false,
            fontSize: 14,
            codeFontSize: 13,
            reduceMotion: true,
            thinkingDisplayMode: 'expanded'
          });
          window.__pie.applyPatch(\(patchJSON));

          const cmStepRow = document.querySelector('.step-row[data-step-row="cm-multi"]');
          const cmStepBtn = cmStepRow?.querySelector(':scope > .step-btn');
          const cmStepCollapse = cmStepRow?.querySelector(':scope > .pie-collapse[data-collapse-kind="step-body"]');
          const initialStepExpanded = cmStepBtn?.getAttribute('aria-expanded');
          const initialStepOpenClass = !!cmStepCollapse?.classList.contains('open');
          const initialNestedCount = cmStepRow?.querySelectorAll('.nested-item').length ?? -1;

          // Clicking the codemode step row expands it on first click and shows nested calls (with Script/Output collapsed).
          cmStepBtn?.click();
          const afterClickExpanded = cmStepBtn?.getAttribute('aria-expanded');
          const afterClickOpenClass = !!cmStepCollapse?.classList.contains('open');
          const afterClickNestedCount = cmStepRow?.querySelectorAll('.nested-item').length ?? -1;
          const scriptBtnExpanded = cmStepRow?.querySelector('[data-action="toggle-cm-script"]')?.getAttribute('aria-expanded');
          const outputBtnExpanded = cmStepRow?.querySelector('[data-action="toggle-cm-output"]')?.getAttribute('aria-expanded');

          // Clicking again collapses it back.
          cmStepBtn?.click();
          const afterSecondClickExpanded = cmStepBtn?.getAttribute('aria-expanded');
          const afterSecondClickOpenClass = !!cmStepCollapse?.classList.contains('open');

          // Single-step codemode group starts collapsed; one click unfolds nested calls directly without a nested step-row.
          const singleRow = document.querySelectorAll('.pie-row')[1];
          const singleHeader = singleRow?.querySelector('.group-header');
          const singleInitialExpanded = singleHeader?.getAttribute('aria-expanded');
          const singleSubtitleIsCode = !!singleHeader?.querySelector('.group-subtitle.code');
          singleHeader?.click();
          const singleAfterClickExpanded = singleHeader?.getAttribute('aria-expanded');
          const singleInnerStepRows = singleRow?.querySelectorAll('.step-row').length ?? -1;
          const singleNestedCount = singleRow?.querySelectorAll('.nested-item').length ?? -1;

          return {
            initialStepExpanded,
            initialStepOpenClass,
            initialNestedCount,
            afterClickExpanded,
            afterClickOpenClass,
            afterClickNestedCount,
            scriptBtnExpanded,
            outputBtnExpanded,
            afterSecondClickExpanded,
            afterSecondClickOpenClass,
            singleInitialExpanded,
            singleSubtitleIsCode,
            singleAfterClickExpanded,
            singleInnerStepRows,
            singleNestedCount
          };
        })()
        """
        let rawResult = try await webView.evaluateJavaScript(script)
        let result = try XCTUnwrap(rawResult as? [String: Any])
        XCTAssertEqual(result["initialStepExpanded"] as? String, "false")
        XCTAssertEqual(result["initialStepOpenClass"] as? Bool, false)
        XCTAssertEqual(result["initialNestedCount"] as? Int, 0)
        XCTAssertEqual(result["afterClickExpanded"] as? String, "true")
        XCTAssertEqual(result["afterClickOpenClass"] as? Bool, true)
        XCTAssertEqual(result["afterClickNestedCount"] as? Int, 2)
        XCTAssertEqual(result["scriptBtnExpanded"] as? String, "false")
        XCTAssertEqual(result["outputBtnExpanded"] as? String, "false")
        XCTAssertEqual(result["afterSecondClickExpanded"] as? String, "false")
        XCTAssertEqual(result["afterSecondClickOpenClass"] as? Bool, false)

        XCTAssertEqual(result["singleInitialExpanded"] as? String, "false")
        XCTAssertEqual(result["singleSubtitleIsCode"] as? Bool, false)
        XCTAssertEqual(result["singleAfterClickExpanded"] as? String, "true")
        XCTAssertEqual(result["singleInnerStepRows"] as? Int, 0)
        XCTAssertEqual(result["singleNestedCount"] as? Int, 2)
    }
}
