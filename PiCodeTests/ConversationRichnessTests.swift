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
            for preset in AppThemePreset.allCases {
                let theme = EditorTheme.piCode(for: scheme, preset: preset)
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
                    XCTAssertTrue(brightness.isFinite, "Expected RGB color for \(scheme) / \(preset)")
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
        prefs.themeConfiguration.preset = .tokyoNight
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

        // Verify hover foreground darkening across turn summary, sub-groups, steps, nested calls, and codemode drawers
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".group-header.is-turn-summary:hover:not(:has(.diff-stat-btn:hover)) .group-chevron {\n  color: var(--fg);\n}"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".sub-group-btn:hover {\n  color: var(--fg);\n}"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".step-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-summary"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".nested-btn:not(.is-error):hover:not(:has(.diff-stat-btn:hover)) .step-dir"))
        XCTAssertTrue(TranscriptWebTemplate.html.contains(".cm-sub-btn:not(.is-error):hover .cm-sub-preview"))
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
            "syncPinnedAfterLayoutChange",
            "overflow-anchor: none;",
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

    func testCompletedTurnWorkFoldsIntoQuietTurnSummaryAndExpandsInWebView() async throws {
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let workerID = "01a298a9-853c-7615-9e3f-353e440083dd"

        let user1 = TranscriptItem(id: "u-release", kind: .user, text: "Release and verify 1.0.5", timestamp: t0)
        let th1 = TranscriptItem(id: "th-1", kind: .thinking, text: "**Evaluating release processes**\nSpawning worker.", timestamp: t0.addingTimeInterval(2))
        var spawn = TranscriptItem(id: "tool-spawn", kind: .toolCall, text: "spawn_agent", timestamp: t0.addingTimeInterval(3))
        spawn.toolCallId = "spawn-1"
        spawn.toolName = "spawn_agent"
        spawn.toolStatus = .success
        spawn.toolStartedAt = t0.addingTimeInterval(3)
        spawn.toolEndedAt = t0.addingTimeInterval(4)
        spawn.toolArguments = .object(["agent": .string("worker"), "task": .string("Watch release CI")])
        spawn.toolDetails = .object(["agentId": .string(workerID), "agent": .string("worker"), "state": .string("running")])

        let midCommentary = TranscriptItem(
            id: "a-mid",
            kind: .assistant,
            text: "Dispatched a worker subagent to monitor the release workflow.",
            timestamp: t0.addingTimeInterval(10)
        )
        let th2 = TranscriptItem(id: "th-2", kind: .thinking, text: "**Clarifying workflow management**\nWaiting for completion.", timestamp: t0.addingTimeInterval(12))
        var waitRunning = TranscriptItem(id: "tool-wait", kind: .toolCall, text: "wait_agent", timestamp: t0.addingTimeInterval(15))
        waitRunning.toolCallId = "wait-1"
        waitRunning.toolName = "wait_agent"
        waitRunning.toolStatus = .running
        waitRunning.toolStartedAt = t0.addingTimeInterval(15)
        waitRunning.toolArguments = .object(["mode": .string("any"), "targets": .array([.string(workerID)]), "timeoutMs": .number(360_000)])

        // 1. While the turn is still live, intermediate commentary and running tool group stay separate and unfolded
        let liveController = makePreviewController(items: [user1, th1, spawn, midCommentary, th2, waitRunning])
        let liveRows = TranscriptWebPayloadBuilder.buildRows(
            controller: liveController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertFalse(liveRows.contains(where: { $0.activityGroup?.headerStyle == "turnSummary" }))
        XCTAssertTrue(liveRows.contains(where: { $0.id == "a-mid" && $0.kind == "assistantProse" }))

        // 2. Once the turn completes with a final assistant reply (7m 2s = 422s), all pre-reply CoT + tools + commentary fold into ONE turnSummary row
        var waitDone = waitRunning
        waitDone.toolStatus = .success
        waitDone.toolEndedAt = t0.addingTimeInterval(420)
        let finalReply = TranscriptItem(
            id: "a-final",
            kind: .assistant,
            text: "Release 1.0.5 succeeded and all artifacts are verified.",
            timestamp: t0.addingTimeInterval(424)
        )

        // Pure thinking turn (12s recovered from prompt -> final reply timestamp)
        let tPure = t0.addingTimeInterval(600)
        let userPure = TranscriptItem(id: "u-pure", kind: .user, text: "Explain the design", timestamp: tPure)
        let thPure = TranscriptItem(id: "th-pure", kind: .thinking, text: "**Analyzing design tradeoffs**\nKeeping it concise.", timestamp: tPure.addingTimeInterval(12))
        let replyPure = TranscriptItem(id: "a-pure", kind: .assistant, text: "Here is the concise explanation.", timestamp: tPure.addingTimeInterval(12))

        let settledController = makePreviewController(items: [
            user1, th1, spawn, midCommentary, th2, waitDone, finalReply,
            userPure, thPure, replyPure
        ])

        let settledRows = TranscriptWebPayloadBuilder.buildRows(
            controller: settledController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let foldedGroups = settledRows.compactMap(\.activityGroup)
        XCTAssertEqual(foldedGroups.count, 2)

        let multiTurnFold = foldedGroups[0]
        XCTAssertEqual(multiTurnFold.groupId, "turn-work-u-release")
        XCTAssertEqual(multiTurnFold.headerStyle, "turnSummary")
        XCTAssertEqual(multiTurnFold.defaultExpanded, false)
        XCTAssertEqual(multiTurnFold.isThinkingOnly, false)
        XCTAssertNil(multiTurnFold.singleAction)
        XCTAssertEqual(
            multiTurnFold.title,
            ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: false, duration: 422, actionCount: 3)
        )
        // Multi-round turn folds each activity cluster into a quiet Codex-style collapsible `subGroup`
        // interleaved with full-contrast `commentary` paragraphs.
        XCTAssertEqual(multiTurnFold.steps.map(\.kind), ["subGroup", "commentary", "subGroup"])
        XCTAssertEqual(multiTurnFold.steps[0].subSteps?.map(\.kind), ["thinking", "tool"])
        XCTAssertEqual(multiTurnFold.steps[2].subSteps?.map(\.kind), ["thinking", "tool"])
        XCTAssertEqual(multiTurnFold.steps[2].subSteps?[1].subagentId, workerID)
        // Intermediate commentary must NOT also remain as a top-level assistantProse row
        XCTAssertFalse(settledRows.contains(where: { $0.id == "a-mid" }))
        XCTAssertTrue(settledRows.contains(where: { $0.id == "a-final" && $0.kind == "assistantProse" }))

        // Verify Codex-style compact sub-group narrative wording for multi-family tool rounds
        let r1 = TranscriptItem(id: "r1", kind: .toolCall, text: "read", toolName: "read", toolArguments: .object(["path": .string("a.ts")]), toolStatus: .success)
        let r2 = TranscriptItem(id: "r2", kind: .toolCall, text: "read", toolName: "read", toolArguments: .object(["path": .string("b.ts")]), toolStatus: .success)
        let r3 = TranscriptItem(id: "r3", kind: .toolCall, text: "read", toolName: "read", toolArguments: .object(["path": .string("c.ts")]), toolStatus: .success)
        let ls1 = TranscriptItem(id: "ls1", kind: .toolCall, text: "ls", toolName: "ls", toolArguments: .object(["path": .string("src")]), toolStatus: .success)
        let b1 = TranscriptItem(id: "b1", kind: .toolCall, text: "bash", toolName: "bash", toolArguments: .object(["command": .string("pnpm test")]), toolStatus: .success)
        let w1 = TranscriptItem(id: "w1", kind: .toolCall, text: "web_search", toolName: "web_search", toolArguments: .object(["query": .string("Vue 3.5.45 Set reactivity")]), toolStatus: .success)
        let roundSummary = ProcessFocusNarrator.compactSubGroupSummary(
            for: .group([r1, r2, r3, ls1, b1, w1], isLiveTurn: false),
            includingThinking: true
        )
        XCTAssertEqual(roundSummary.icon, "note-01")
        XCTAssertFalse(roundSummary.title.isEmpty)
        XCTAssertTrue(roundSummary.title.contains("3"), "Sub-group summary should reflect read count: \(roundSummary.title)")

        let pureTurnFold = foldedGroups[1]
        XCTAssertEqual(pureTurnFold.groupId, "turn-work-u-pure")
        XCTAssertEqual(pureTurnFold.headerStyle, "turnSummary")
        XCTAssertEqual(pureTurnFold.isThinkingOnly, true)
        XCTAssertEqual(
            pureTurnFold.title,
            ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: true, duration: 12, actionCount: 0)
        )
        XCTAssertEqual(pureTurnFold.steps.map(\.kind), ["thinking"])

        // 3. Deferred lazy hydration works on folded turn-work groups
        let deferredRows = TranscriptWebPayloadBuilder.buildRows(
            controller: settledController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil,
            rowCache: settledController.webRowCache,
            deferCollapsedDetails: true
        )
        let deferredFold = try XCTUnwrap(deferredRows.compactMap(\.activityGroup).first)
        XCTAssertEqual(deferredFold.groupId, "turn-work-u-release")
        XCTAssertEqual(deferredFold.headerStyle, "turnSummary")
        XCTAssertEqual(deferredFold.stepsDeferred, true)
        XCTAssertTrue(deferredFold.steps.isEmpty)

        let hydrated = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildHydratedActivityGroup(
                groupID: deferredFold.groupId,
                controller: settledController,
                thinkingDisplayMode: .summary,
                rowCache: settledController.webRowCache
            )
        )
        XCTAssertNil(hydrated.stepsDeferred)
        XCTAssertEqual(hydrated.headerStyle, "turnSummary")
        XCTAssertEqual(hydrated.steps.map(\.kind), ["subGroup", "commentary", "subGroup"])

        // 4. Always-expanded mode preserves expanded groups instead of collapsing to turnSummary
        let expandedRows = TranscriptWebPayloadBuilder.buildRows(
            controller: settledController,
            thinkingDisplayMode: .expanded,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertFalse(expandedRows.contains(where: { $0.activityGroup?.headerStyle == "turnSummary" }))
        XCTAssertTrue(expandedRows.contains(where: { $0.id == "a-mid" && $0.kind == "assistantProse" }))

        // 5. Safeguards: error turns and intermediate visual replies are never swallowed
        let errorController = makePreviewController(items: [
            TranscriptItem(id: "u-err", kind: .user, text: "Try deploy", timestamp: t0),
            th1,
            TranscriptItem(id: "err-1", kind: .error, text: "Network timeout", timestamp: t0.addingTimeInterval(5)),
            TranscriptItem(id: "a-err", kind: .assistant, text: "Aborted.", timestamp: t0.addingTimeInterval(6))
        ])
        let errRows = TranscriptWebPayloadBuilder.buildRows(
            controller: errorController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertFalse(errRows.contains(where: { $0.activityGroup?.headerStyle == "turnSummary" }))

        let visualMid = TranscriptItem(
            id: "a-vis",
            kind: .assistant,
            text: "```html\n<div>Preview</div><div>Chart</div>\n```",
            timestamp: t0.addingTimeInterval(10)
        )
        let visualController = makePreviewController(items: [
            user1, th1, spawn, visualMid, th2, waitDone, finalReply
        ])
        let visualRows = TranscriptWebPayloadBuilder.buildRows(
            controller: visualController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertTrue(visualRows.contains(where: { $0.id == "a-vis" && $0.kind == "assistantProse" }), "Intermediate visual reply must stay surfaced outside the fold")

        // 6. Verify WebView renders Codex-style quiet turn-summary header, flush commentary + quiet collapsible sub-groups, and nested step drill-down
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

        let onlyFoldRows = settledRows.filter { $0.kind == "activityGroup" }
        let patch = TranscriptWebPatch(op: "full", rows: onlyFoldRows, pinToBottom: false, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!
        let script = """
        (() => {
          window.__pie.applyTheme({
            dark: false,
            fontSize: 14,
            codeFontSize: 13,
            reduceMotion: true,
            thinkingDisplayMode: 'summary'
          });
          window.__pie.applyPatch(\(patchJSON));

          const multiRow = document.querySelectorAll('.pie-row')[0];
          const multiHead = multiRow?.querySelector('.group-header.is-turn-summary');
          const multiHasBadge = !!multiHead?.querySelector('.tool-badge');
          const multiInitialExpanded = multiHead?.getAttribute('aria-expanded');

          // Scroll down into a tall document so expanding would shift the header upward if bottom-anchored.
          document.body.style.paddingTop = '600px';
          document.body.style.paddingBottom = '600px';
          const targetScrollY = Math.max(0, multiHead.getBoundingClientRect().top + window.scrollY - 120);
          window.scrollTo(0, targetScrollY);
          const scrollBeforeExpand = window.scrollY;
          const headTopBeforeExpand = multiHead.getBoundingClientRect().top;

          multiHead?.click();
          const scrollAfterExpand = window.scrollY;
          const headTopAfterExpand = multiHead.getBoundingClientRect().top;
          const multiAfterClickExpanded = multiHead?.getAttribute('aria-expanded');
          const isTurnNarrative = !!multiRow?.querySelector('.group-steps.is-turn-narrative');
          const commentaryCount = multiRow?.querySelectorAll('.step-commentary').length ?? -1;
          const subGroupBtns = multiRow?.querySelectorAll('.sub-group-btn') ?? [];
          const subGroupCount = subGroupBtns.length;
          // Sub-groups start collapsed inside the narrative timeline; clicking drills down to nested thinking + subagent steps.
          const nestedSubagentBefore = multiRow?.querySelectorAll('[data-action="open-subagent"]').length ?? -1;
          subGroupBtns[1]?.click();
          const subGroupExpanded = subGroupBtns[1]?.getAttribute('aria-expanded');
          const nestedSubagentAfter = multiRow?.querySelectorAll('[data-action="open-subagent"]').length ?? -1;
          multiHead?.click();
          const scrollAfterCollapse = window.scrollY;
          const headTopAfterCollapse = multiHead.getBoundingClientRect().top;
          const multiReCollapsed = multiHead?.getAttribute('aria-expanded');

          const pureRow = document.querySelectorAll('.pie-row')[1];
          const pureHead = pureRow?.querySelector('.group-header.is-turn-summary');
          pureHead?.click();
          const pureDirectThinking = !!pureRow?.querySelector('.step-rail.is-direct .thinking-body');
          const pureNestedStepRows = pureRow?.querySelectorAll('.step-row').length ?? -1;

          return {
            multiHasBadge,
            multiInitialExpanded,
            multiAfterClickExpanded,
            isTurnNarrative,
            commentaryCount,
            subGroupCount,
            nestedSubagentBefore,
            subGroupExpanded,
            nestedSubagentAfter,
            multiReCollapsed,
            scrollDeltaExpand: Math.abs(scrollAfterExpand - scrollBeforeExpand),
            headTopDeltaExpand: Math.abs(headTopAfterExpand - headTopBeforeExpand),
            scrollDeltaCollapse: Math.abs(scrollAfterCollapse - scrollBeforeExpand),
            headTopDeltaCollapse: Math.abs(headTopAfterCollapse - headTopBeforeExpand),
            pureDirectThinking,
            pureNestedStepRows
          };
        })()
        """
        let rawResult = try await webView.evaluateJavaScript(script)
        let dom = try XCTUnwrap(rawResult as? [String: Any])
        XCTAssertEqual(dom["multiHasBadge"] as? Bool, false)
        XCTAssertEqual(dom["multiInitialExpanded"] as? String, "false")
        XCTAssertEqual(dom["multiAfterClickExpanded"] as? String, "true")
        XCTAssertEqual(dom["isTurnNarrative"] as? Bool, true)
        XCTAssertEqual(dom["commentaryCount"] as? Int, 1)
        XCTAssertEqual(dom["subGroupCount"] as? Int, 2)
        XCTAssertEqual(dom["nestedSubagentBefore"] as? Int, 0)
        XCTAssertEqual(dom["subGroupExpanded"] as? String, "true")
        XCTAssertEqual(dom["nestedSubagentAfter"] as? Int, 1)
        XCTAssertEqual(dom["multiReCollapsed"] as? String, "false")
        XCTAssertLessThan(dom["scrollDeltaExpand"] as? Double ?? 999, 1.0, "Expanding must push downward rather than scrolling the header upward")
        XCTAssertLessThan(dom["headTopDeltaExpand"] as? Double ?? 999, 1.0, "Clicked header must stay stationary under cursor when expanding")
        XCTAssertLessThan(dom["scrollDeltaCollapse"] as? Double ?? 999, 1.0, "Collapsing must pull content below upward while keeping header stationary")
        XCTAssertLessThan(dom["headTopDeltaCollapse"] as? Double ?? 999, 1.0)
        XCTAssertEqual(dom["pureDirectThinking"] as? Bool, true)
        XCTAssertEqual(dom["pureNestedStepRows"] as? Int, 0)
    }

    func testCompletedAssistantReplyNotSwallowedByLaterSubagentWakeUpAndPhaseMetadata() throws {
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let reviewerID = "01b498a9-853c-7615-9e3f-353e440083aa"

        // 1. End-to-end via `PiMessage` + `TranscriptBuilder`:
        //    Cycle 1 runs tools (with commentary + buggy-proxy `stopReason: "stop"` on a tool-calling message)
        //    and completes with a full user-facing review (`stopReason: "stop"`).
        //    Minutes later, background subagent `reviewer` settles (`agent_settled`) and wakes up the agent
        //    for a short follow-up confirmation (`stopReason: "stop"`).
        let messages: [PiMessage] = [
            PiMessage(raw: .object([
                "role": .string("user"),
                "content": .string("Review MR !4425 v8"),
                "timestamp": .number(t0.timeIntervalSince1970 * 1000)
            ])),
            PiMessage(raw: .object([
                "role": .string("assistant"),
                "stopReason": .string("stop"), // deliberately test buggy proxy returning "stop" alongside toolCall
                "timestamp": .number(t0.addingTimeInterval(5).timeIntervalSince1970 * 1000),
                "content": .array([
                    .object(["type": .string("thinking"), "thinking": .string("Spawning reviewer and checking diff.")]),
                    .object(["type": .string("text"), "text": .string("Dispatching reviewer subagent and inspecting changed files.")]),
                    .object([
                        "type": .string("toolCall"),
                        "id": .string("call-spawn-1"),
                        "name": .string("spawn_agent"),
                        "arguments": .object(["agent": .string("reviewer"), "task": .string("Cross-check findings")])
                    ])
                ])
            ])),
            PiMessage(raw: .object([
                "role": .string("toolResult"),
                "toolCallId": .string("call-spawn-1"),
                "toolName": .string("spawn_agent"),
                "timestamp": .number(t0.addingTimeInterval(6).timeIntervalSince1970 * 1000),
                "content": .array([.object(["type": .string("text"), "text": .string("spawned")])]),
                "details": .object(["agentId": .string(reviewerID), "agent": .string("reviewer"), "state": .string("running")])
            ])),
            PiMessage(raw: .object([
                "role": .string("assistant"),
                "stopReason": .string("stop"),
                "timestamp": .number(t0.addingTimeInterval(120).timeIntervalSince1970 * 1000),
                "content": .array([
                    .object(["type": .string("text"), "text": .string("MR !4425 v8 整单已审，发现 3 个 P1，建议修完再合。")])
                ])
            ])),
            PiMessage(raw: .object([
                "role": .string("custom_message"),
                "customType": .string("agent_settled"),
                "display": .bool(true),
                "timestamp": .number(t0.addingTimeInterval(640).timeIntervalSince1970 * 1000),
                "content": .string("Subagent reviewer completed"),
                "details": .object([
                    "agentId": .string(reviewerID),
                    "agent": .string("reviewer"),
                    "report": .object([
                        "outcome": .string("completed"),
                        "summary": .string("Cross-group validation complete.")
                    ])
                ])
            ])),
            PiMessage(raw: .object([
                "role": .string("assistant"),
                "stopReason": .string("stop"),
                "timestamp": .number(t0.addingTimeInterval(646).timeIntervalSince1970 * 1000),
                "content": .array([
                    .object(["type": .string("thinking"), "thinking": .string("Integrating reviewer cross-check.")]),
                    .object(["type": .string("text"), "text": .string("交叉复核确认，3 个 P1 均保留。")])
                ])
            ]))
        ]

        let builtItems = TranscriptBuilder.items(messages: messages)
        // Verify sibling-tool-call flag distinguishes pre-tool commentary from completed final replies.
        let preToolCommentary = try XCTUnwrap(builtItems.first(where: { $0.kind == .assistant && $0.text.contains("Dispatching reviewer") }))
        XCTAssertTrue(preToolCommentary.hasSiblingToolCall)
        let firstReply = try XCTUnwrap(builtItems.first(where: { $0.kind == .assistant && $0.text.contains("MR !4425 v8") }))
        XCTAssertFalse(firstReply.hasSiblingToolCall)
        let secondReply = try XCTUnwrap(builtItems.first(where: { $0.kind == .assistant && $0.text.contains("交叉复核确认") }))
        XCTAssertFalse(secondReply.hasSiblingToolCall)

        let controller = makePreviewController(items: builtItems)
        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )

        // Pre-tool commentary (even with buggy proxy `stopReason: "stop"`) must fold inside Cycle 1's turnSummary.
        XCTAssertFalse(rows.contains(where: { $0.id == preToolCommentary.id }))
        // Both the completed first reply AND the post-subagent follow-up MUST remain surfaced top-level prose!
        let proseIDs = rows.filter { $0.kind == "assistantProse" }.map(\.id)
        XCTAssertEqual(proseIDs, [firstReply.id, secondReply.id])

        // Each cycle gets its own independent `turnSummary` fold right above its reply, with isolated duration.
        let turnSummaryRows = rows.compactMap(\.activityGroup).filter { $0.headerStyle == "turnSummary" }
        XCTAssertEqual(turnSummaryRows.count, 2)
        XCTAssertEqual(turnSummaryRows[0].groupId, "turn-work-msg-0-user")
        XCTAssertEqual(turnSummaryRows[1].groupId, "turn-work-msg-0-user--\(secondReply.id)")
        // Cycle 1 duration (~120s = 2m), Cycle 2 duration (6s) — Cycle 2 must NOT inherit the 10m46s whole-turn span!
        XCTAssertEqual(
            turnSummaryRows[0].title,
            ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: false, duration: 115, actionCount: 2)
        )
        XCTAssertEqual(
            turnSummaryRows[1].title,
            ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: false, duration: 6, actionCount: 1)
        )
        // Verify Cycle 1 contains the pre-tool commentary, and NEVER contains the first final reply.
        XCTAssertTrue(turnSummaryRows[0].steps.contains(where: { $0.id == preToolCommentary.id && $0.kind == "commentary" }))
        XCTAssertFalse(turnSummaryRows[0].steps.contains(where: { $0.id == firstReply.id }))
        XCTAssertFalse(turnSummaryRows[1].steps.contains(where: { $0.id == firstReply.id }))

        // Verify deferred lazy hydration works for BOTH Cycle 0 and Cycle 1 folded slices.
        let deferredRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil,
            rowCache: controller.webRowCache,
            deferCollapsedDetails: true
        )
        let deferredTurnSummaries = deferredRows.compactMap(\.activityGroup).filter { $0.headerStyle == "turnSummary" }
        XCTAssertEqual(deferredTurnSummaries.map(\.groupId), [turnSummaryRows[0].groupId, turnSummaryRows[1].groupId])
        XCTAssertTrue(deferredTurnSummaries.allSatisfy { $0.stepsDeferred == true })
        for summary in deferredTurnSummaries {
            let hydrated = try XCTUnwrap(
                TranscriptWebPayloadBuilder.buildHydratedActivityGroup(
                    groupID: summary.groupId,
                    controller: controller,
                    thinkingDisplayMode: .summary,
                    rowCache: controller.webRowCache
                )
            )
            XCTAssertNil(hydrated.stepsDeferred)
            XCTAssertFalse(hydrated.steps.isEmpty)
        }

        // 2. While Cycle 2 is still live/streaming, Cycle 1 stays stably folded above firstReply
        //    and Cycle 2 stays unfolded below it.
        var streamingFollowUp = secondReply
        streamingFollowUp.isStreaming = true
        let liveSecondCycleItems = Array(builtItems.dropLast()) + [streamingFollowUp]
        let liveSecondCycleController = makePreviewController(items: liveSecondCycleItems)
        let liveRows = TranscriptWebPayloadBuilder.buildRows(
            controller: liveSecondCycleController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        let liveTurnSummaries = liveRows.compactMap(\.activityGroup).filter { $0.headerStyle == "turnSummary" }
        XCTAssertEqual(liveTurnSummaries.map(\.groupId), ["turn-work-msg-0-user"])
        XCTAssertEqual(liveRows.filter { $0.kind == "assistantProse" }.map(\.id), [firstReply.id, secondReply.id])

        // 3. Single non-thinking subagent callback between two replies stays as its compact 1-line row
        //    while firstReply still stays surfaced (even on legacy transcripts with `stopReason == nil`).
        let legacyItems: [TranscriptItem] = [
            TranscriptItem(id: "u-legacy", kind: .user, text: "Review", timestamp: t0),
            TranscriptItem(id: "th-leg-1", kind: .thinking, text: "Checking code", timestamp: t0.addingTimeInterval(2)),
            TranscriptItem(id: "a-leg-1", kind: .assistant, text: "Full review complete.", timestamp: t0.addingTimeInterval(15)),
            TranscriptItem(
                id: "sub-leg-1",
                kind: .subagentEvent,
                text: "Cross-group validation complete.",
                timestamp: t0.addingTimeInterval(80),
                badge: "agent_settled",
                subagentId: reviewerID,
                subagentProfile: "reviewer",
                subagentEventKind: .settled,
                subagentOutcome: "completed"
            ),
            TranscriptItem(id: "a-leg-2", kind: .assistant, text: "Cross-check confirmed.", timestamp: t0.addingTimeInterval(84))
        ]
        let legacyRows = TranscriptWebPayloadBuilder.buildRows(
            controller: makePreviewController(items: legacyItems),
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertEqual(legacyRows.filter { $0.kind == "assistantProse" }.map(\.id), ["a-leg-1", "a-leg-2"])
        let legacyGroups = legacyRows.compactMap(\.activityGroup)
        XCTAssertEqual(legacyGroups.count, 2)
        XCTAssertEqual(legacyGroups[0].headerStyle, "turnSummary")
        XCTAssertNil(legacyGroups[1].headerStyle, "Single non-thinking subagent callback stays a compact 1-line row")

        // 4. OpenAI Responses API `textSignature` phase (`commentary` vs `final_answer`):
        //    `commentary` folds above `final_answer`, while `final_answer` never folds into later cycles.
        let responsesMessages: [PiMessage] = [
            PiMessage(raw: .object([
                "role": .string("user"),
                "content": .string("Summarize build"),
                "timestamp": .number(t0.timeIntervalSince1970 * 1000)
            ])),
            PiMessage(raw: .object([
                "role": .string("assistant"),
                "stopReason": .string("stop"),
                "timestamp": .number(t0.addingTimeInterval(10).timeIntervalSince1970 * 1000),
                "content": .array([
                    .object(["type": .string("thinking"), "thinking": .string("Preparing final summary.")]),
                    .object([
                        "type": .string("text"),
                        "text": .string("Wrapping up the verification notes."),
                        "textSignature": .string("{\"v\":1,\"id\":\"msg_1\",\"phase\":\"commentary\"}")
                    ]),
                    .object([
                        "type": .string("text"),
                        "text": .string("Build passed with 0 errors."),
                        "textSignature": .string("{\"v\":1,\"id\":\"msg_2\",\"phase\":\"final_answer\"}")
                    ])
                ])
            ]))
        ]
        let phaseItems = TranscriptBuilder.items(messages: responsesMessages)
        let commentaryPhaseItem = try XCTUnwrap(phaseItems.first(where: { $0.text.contains("Wrapping up") }))
        let finalPhaseItem = try XCTUnwrap(phaseItems.first(where: { $0.text.contains("Build passed") }))
        XCTAssertEqual(commentaryPhaseItem.messagePhase, .commentary)
        XCTAssertEqual(finalPhaseItem.messagePhase, .finalAnswer)

        let phaseRows = TranscriptWebPayloadBuilder.buildRows(
            controller: makePreviewController(items: phaseItems),
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertEqual(phaseRows.filter { $0.kind == "assistantProse" }.map(\.id), [finalPhaseItem.id])
        let phaseFold = try XCTUnwrap(phaseRows.compactMap(\.activityGroup).first(where: { $0.headerStyle == "turnSummary" }))
        XCTAssertTrue(phaseFold.steps.contains(where: { $0.id == commentaryPhaseItem.id && $0.kind == "commentary" }))
    }

    func testV4DurableRunRecordsAndGetRunsDriveExactFoldBoundariesAndDurations() throws {
        let t0Ms: Double = 1_700_000_000_000
        let reviewerID = "01c598a9-853c-7615-9e3f-353e440083bb"

        // 1. Construct realistic `pi-rs` v4 JSONL with `kind: "record"` (`operation_started`,
        //    `step_attempt`, `tool_started`, `operation_finished`) spanning two runs separated
        //    by an 8-minute idle gap inside a single user prompt turn.
        let lines: [String] = [
            #"{"kind":"header","version":4,"id":"sess-v4-runs","createdAt":1700000000000,"cwd":"/tmp"}"#,
            #"{"kind":"record","lane":"main","id":"run-1","seq":1,"timestamp":1700000000000,"type":"operation_started","sourceLeafId":null,"intent":{"type":"run","originalPrompt":[],"initialMessages":[{"id":"e-user-1","type":"message","message":{"role":"user","content":"Review MR"}}],"systemPromptOverride":null,"resumeData":null}}"#,
            #"{"kind":"entry","lane":"main","id":"e-user-1","seq":2,"parentId":null,"timestamp":1700000000000,"type":"message","message":{"role":"user","content":"Review MR","timestamp":1700000000000}}"#,
            #"{"kind":"record","lane":"main","id":"step-1","seq":3,"timestamp":1700000001000,"type":"step_attempt","runId":"run-1","step":"assistant","attempt":1,"resultEntryId":"e-asst-1"}"#,
            #"{"kind":"entry","lane":"main","id":"e-asst-1","seq":4,"parentId":"e-user-1","timestamp":1700000002000,"type":"message","message":{"role":"assistant","stopReason":"toolUse","timestamp":1700000002000,"content":[{"type":"thinking","thinking":"Inspecting files."},{"type":"text","text":"Starting review.","phase":"commentary"},{"type":"toolCall","id":"call-read-1","name":"read","arguments":{"path":"a.ts"}}]}}"#,
            #"{"kind":"record","lane":"main","id":"tool-start-1","seq":5,"timestamp":1700000003000,"type":"tool_started","runId":"run-1","assistantEntryId":"e-asst-1","toolIndex":0,"toolCallId":"call-read-1","toolName":"read","effectiveArgs":{},"resultEntryId":"e-tool-1","replay":"safe"}"#,
            #"{"kind":"entry","lane":"main","id":"e-tool-1","seq":6,"parentId":"e-asst-1","timestamp":1700000005000,"type":"message","message":{"role":"toolResult","toolCallId":"call-read-1","toolName":"read","isError":false,"timestamp":1700000005000,"content":[{"type":"text","text":"ok"}]}}"#,
            #"{"kind":"record","lane":"main","id":"step-2","seq":7,"timestamp":1700000090000,"type":"step_attempt","runId":"run-1","step":"assistant","attempt":1,"resultEntryId":"e-asst-2"}"#,
            #"{"kind":"entry","lane":"main","id":"e-asst-2","seq":8,"parentId":"e-tool-1","timestamp":1700000094000,"type":"message","message":{"role":"assistant","stopReason":"stop","timestamp":1700000094000,"content":[{"type":"text","text":"MR !4425 reviewed: 3 P1s found.","phase":"final_answer"}]}}"#,
            #"{"kind":"record","lane":"main","id":"fin-1","seq":9,"timestamp":1700000095000,"type":"operation_finished","runId":"run-1","outcome":"completed"}"#,
            // 8-minute idle gap, then background subagent wakes up run-2 (takes exactly 7s)
            #"{"kind":"record","lane":"main","id":"run-2","seq":10,"timestamp":1700000600000,"type":"operation_started","sourceLeafId":"e-asst-2","intent":{"type":"run","originalPrompt":[],"initialMessages":[{"id":"e-sub-1","type":"custom_message","customType":"agent_settled","content":"reviewer done","display":true}]}}"#,
            #"{"kind":"entry","lane":"main","id":"e-sub-1","seq":11,"parentId":"e-asst-2","timestamp":1700000600000,"type":"custom_message","customType":"agent_settled","content":"Subagent reviewer completed","display":true,"details":{"agentId":""# + reviewerID + #"","agent":"reviewer","report":{"outcome":"completed","summary":"Validated 3 P1s."}}}"#,
            #"{"kind":"record","lane":"main","id":"step-3","seq":12,"timestamp":1700000601000,"type":"step_attempt","runId":"run-2","step":"assistant","attempt":1,"resultEntryId":"e-asst-3"}"#,
            #"{"kind":"entry","lane":"main","id":"e-asst-3","seq":13,"parentId":"e-sub-1","timestamp":1700000606000,"type":"message","message":{"role":"assistant","stopReason":"stop","timestamp":1700000606000,"content":[{"type":"thinking","thinking":"Merging cross-check."},{"type":"text","text":"Cross-check confirmed all 3 P1s.","phase":"final_answer"}]}}"#,
            #"{"kind":"record","lane":"main","id":"fin-2","seq":14,"timestamp":1700000607000,"type":"operation_finished","runId":"run-2","outcome":"completed"}"#
        ]
        let jsonlData = Data(lines.joined(separator: "\n").utf8)
        let decoded = PiSessionJSONLDecoder.decodeEntriesAndRuns(from: jsonlData)
        XCTAssertEqual(decoded.format, .v4)
        XCTAssertEqual(decoded.runs.count, 2)
        XCTAssertEqual(decoded.runs[0].runId, "run-1")
        XCTAssertEqual(decoded.runs[0].outcome, .completed)
        XCTAssertEqual(decoded.runs[0].duration ?? -1, 95.0, accuracy: 0.01)
        XCTAssertEqual(decoded.runs[1].runId, "run-2")
        XCTAssertEqual(decoded.runs[1].duration ?? -1, 7.0, accuracy: 0.01)

        let entries = decoded.entries.map(PiSessionEntry.init(json:))
        let indexed = PiSessionController.indexRuns(decoded.runs)
        let activeBranch = TranscriptBuilder.activeBranchEntries(entries: entries, leafId: entries.last?.id)
        let projected = TranscriptHistory.messagesWithEntryIDs(activeBranch: activeBranch, context: [])
        let builtItems = TranscriptBuilder.items(
            messages: projected.messages,
            messageEntryIds: projected.entryIds,
            entryRunID: indexed.entryRunID,
            toolStartTimes: indexed.toolStartTimes
        )

        let readTool = try XCTUnwrap(builtItems.first(where: { $0.toolCallId == "call-read-1" }))
        XCTAssertEqual(readTool.runId, "run-1")
        XCTAssertEqual(readTool.toolStartedAt, Date(timeIntervalSince1970: (t0Ms + 3_000) / 1000.0))

        let firstFinal = try XCTUnwrap(builtItems.first(where: { $0.text.contains("MR !4425 reviewed") }))
        let secondFinal = try XCTUnwrap(builtItems.first(where: { $0.text.contains("Cross-check confirmed") }))
        XCTAssertEqual(firstFinal.runId, "run-1")
        XCTAssertEqual(firstFinal.messagePhase, .finalAnswer)
        XCTAssertEqual(secondFinal.runId, "run-2")
        XCTAssertEqual(secondFinal.messagePhase, .finalAnswer)

        let controller = makePreviewController(items: builtItems)
        controller.mergeSessionRuns(decoded.runs)
        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )

        // Both final replies stay unfolded and each gets its own exact durable run duration (95s and 7s).
        XCTAssertEqual(rows.filter { $0.kind == "assistantProse" }.map(\.id), [firstFinal.id, secondFinal.id])
        let folds = rows.compactMap(\.activityGroup).filter { $0.headerStyle == "turnSummary" }
        XCTAssertEqual(folds.count, 2)
        XCTAssertEqual(folds[0].title, ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: false, duration: 95, actionCount: 2))
        XCTAssertEqual(folds[1].title, ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: false, duration: 7, actionCount: 1))

        // 2. Durable `runId` prevents cross-run swallowing even when `stopReason` and `phase` are both nil.
        let t0 = Date(timeIntervalSince1970: t0Ms / 1000.0)
        let bareRunItems: [TranscriptItem] = [
            TranscriptItem(id: "u-bare", kind: .user, text: "Go", timestamp: t0, runId: "run-a"),
            TranscriptItem(id: "th-a", kind: .thinking, text: "Thinking A", timestamp: t0.addingTimeInterval(1), runId: "run-a"),
            TranscriptItem(id: "asst-a", kind: .assistant, text: "First run answer", timestamp: t0.addingTimeInterval(10), runId: "run-a"),
            TranscriptItem(id: "th-b", kind: .thinking, text: "Thinking B", timestamp: t0.addingTimeInterval(300), runId: "run-b"),
            TranscriptItem(id: "asst-b", kind: .assistant, text: "Second run answer", timestamp: t0.addingTimeInterval(305), runId: "run-b")
        ]
        let bareController = makePreviewController(items: bareRunItems)
        bareController.mergeSessionRuns([
            PiSessionRun(runId: "run-a", startedAt: t0, finishedAt: t0.addingTimeInterval(12), outcome: .completed),
            PiSessionRun(runId: "run-b", startedAt: t0.addingTimeInterval(300), finishedAt: t0.addingTimeInterval(306), outcome: .completed)
        ])
        let bareRows = TranscriptWebPayloadBuilder.buildRows(
            controller: bareController,
            thinkingDisplayMode: .summary,
            showTurnMetadata: false,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil
        )
        XCTAssertEqual(bareRows.filter { $0.kind == "assistantProse" }.map(\.id), ["asst-a", "asst-b"])
        let bareFolds = bareRows.compactMap(\.activityGroup).filter { $0.headerStyle == "turnSummary" }
        XCTAssertEqual(bareFolds.count, 2)
        XCTAssertEqual(bareFolds[0].title, ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: true, duration: 12, actionCount: 0))
        XCTAssertEqual(bareFolds[1].title, ProcessFocusNarrator.turnFoldSummaryTitle(isThinkingOnly: true, duration: 6, actionCount: 0))

        // 3. Verify `get_runs` RPC command + `PiSessionRun(json:)` + `PiEvent(json:)` `runId` decoding.
        let getRunsCmd = RPCCommand.getRuns(since: "run-1").json(id: "req-runs")
        XCTAssertEqual(getRunsCmd.string("type"), "get_runs")
        XCTAssertEqual(getRunsCmd.string("since"), "run-1")
        let decodedRun = try XCTUnwrap(PiSessionRun(json: .object([
            "runId": .string("run-9"),
            "lane": .string("main"),
            "kind": .string("run"),
            "startedAt": .number(1_700_000_000_000),
            "finishedAt": .number(1_700_000_042_000),
            "outcome": .string("completed"),
            "entryIds": .array([.string("e-1"), .string("e-2")]),
            "toolStartTimes": .object(["call-1": .number(1_700_000_005_000)])
        ])))
        XCTAssertEqual(decodedRun.duration ?? -1, 42.0, accuracy: 0.01)
        XCTAssertEqual(decodedRun.entryIds, ["e-1", "e-2"])
        XCTAssertEqual(decodedRun.toolStartTimes["call-1"], Date(timeIntervalSince1970: 1_700_000_005))

        let startEvent = PiEvent(json: .object(["type": .string("agent_start"), "runId": .string("run-9")]))
        XCTAssertEqual(startEvent, .agentStart(runId: "run-9"))
        let settledEvent = PiEvent(json: .object(["type": .string("agent_settled"), "aborted": .bool(false), "runId": .string("run-9")]))
        XCTAssertEqual(settledEvent, .agentSettled(runId: "run-9"))
    }

    func testInSessionNavigateTreeResendEditAndBranchSwitcher() async throws {
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        // 1. Verify `navigate_tree` RPC wire payload matches pi-rs camelCase protocol
        let rpcJSON = RPCCommand.navigateTree(entryId: "entry-parent-1", summarize: false).json(id: "req-42")
        XCTAssertEqual(rpcJSON.string("id"), "req-42")
        XCTAssertEqual(rpcJSON.string("type"), "navigate_tree")
        XCTAssertEqual(rpcJSON.string("entryId"), "entry-parent-1")
        XCTAssertEqual(rpcJSON.bool("summarize"), false)

        func makeEntry(id: String, parentId: String?, type: String, role: String? = nil, text: String = "") -> PiSessionEntry {
            var dict: [String: JSONValue] = [
                "id": .string(id),
                "type": .string(type)
            ]
            if let parentId {
                dict["parentId"] = .string(parentId)
            }
            if let role {
                dict["message"] = .object([
                    "role": .string(role),
                    "content": .array([
                        .object(["type": .string("text"), "text": .string(text)])
                    ])
                ])
            }
            return PiSessionEntry(json: .object(dict))
        }

        // 2. Verify branchAnchorParentId handles Turn 1 preamble (with or without system entry) and config changes
        let preambleOnlyEntries: [PiSessionEntry] = [
            makeEntry(id: "m0", parentId: nil, type: "model_change"),
            makeEntry(id: "t0", parentId: "m0", type: "thinking_level_change"),
            makeEntry(id: "u1", parentId: "t0", type: "message", role: "user", text: "First prompt")
        ]
        XCTAssertEqual(
            PiSessionController.branchAnchorParentId(forEntryId: "u1", entries: preambleOnlyEntries),
            "m0",
            "First user turn without system entry must still resolve a non-nil root preamble anchor"
        )

        // 3. Multi-branch DAG:
        // m0 -> sys0 -> u1 -> a1
        //   ├─ Branch 1: u2a -> a2a -> u3a -> a3a
        //   ├─ Branch 2: t2b (thinking_level_change) -> u2b -> a2b
        //   └─ Orphan config-only node: t2_orphan (no user message yet; must not count as a branch)
        let entries: [PiSessionEntry] = [
            makeEntry(id: "m0", parentId: nil, type: "model_change"),
            makeEntry(id: "sys0", parentId: "m0", type: "message", role: "system", text: ""),
            makeEntry(id: "u1", parentId: "sys0", type: "message", role: "user", text: "Hello"),
            makeEntry(id: "a1", parentId: "u1", type: "message", role: "assistant", text: "Hi"),
            makeEntry(id: "u2a", parentId: "a1", type: "message", role: "user", text: "Try approach A"),
            makeEntry(id: "a2a", parentId: "u2a", type: "message", role: "assistant", text: "Result A"),
            makeEntry(id: "u3a", parentId: "a2a", type: "message", role: "user", text: "Follow up A"),
            makeEntry(id: "a3a", parentId: "u3a", type: "message", role: "assistant", text: "Done A"),
            makeEntry(id: "t2b", parentId: "a1", type: "thinking_level_change"),
            makeEntry(id: "u2b", parentId: "t2b", type: "message", role: "user", text: "Try approach B"),
            makeEntry(id: "a2b", parentId: "u2b", type: "message", role: "assistant", text: "Result B"),
            makeEntry(id: "t2_orphan", parentId: "a1", type: "thinking_level_change")
        ]

        XCTAssertEqual(PiSessionController.branchAnchorParentId(forEntryId: "u1", entries: entries), "sys0")
        XCTAssertEqual(PiSessionController.branchAnchorParentId(forEntryId: "u2a", entries: entries), "a1")
        XCTAssertEqual(PiSessionController.branchAnchorParentId(forEntryId: "u2b", entries: entries), "a1")

        let navOnBranch1 = PiSessionController.computeUserBranchNavigation(entries: entries, leafId: "a3a")
        XCTAssertNil(navOnBranch1["u1"], "Unbranched turn must not show a 1/1 switcher")
        XCTAssertEqual(
            navOnBranch1["u2a"],
            UserBranchNavigation(currentIndex: 1, totalCount: 2, previousLeafId: nil, nextLeafId: "a2b")
        )

        let navOnBranch2 = PiSessionController.computeUserBranchNavigation(entries: entries, leafId: "a2b")
        XCTAssertNil(navOnBranch2["u1"])
        XCTAssertEqual(
            navOnBranch2["u2b"],
            UserBranchNavigation(currentIndex: 2, totalCount: 2, previousLeafId: "a3a", nextLeafId: nil),
            "Switching back to Branch 1 must target its deepest leaf a3a"
        )

        // 4. Verify WebView renders `< 2/2 >` branch switcher, one-click resend button, and edit-and-resend button
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 320))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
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

        let row = TranscriptWebRow(
            id: "u-row-2",
            kind: "userPrompt",
            scrollTargets: ["u-row-2", "u2b"],
            bottomGap: 16,
            userPrompt: WebUserPromptPayload(
                itemId: "u-row-2",
                text: "Try approach B",
                rawText: nil,
                rawContextPrefix: nil,
                previewText: nil,
                skillName: nil,
                contexts: [],
                timestampText: "00:32",
                forkEntryId: "u2b",
                checkpointId: nil,
                branchNav: navOnBranch2["u2b"],
                images: []
            )
        )
        let patch = TranscriptWebPatch(op: "full", rows: [row], pinToBottom: false, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!

        let script = """
        (() => {
          window.__pie.applyTheme({
            dark: false,
            fontSize: 14,
            codeFontSize: 13,
            reduceMotion: true,
            isReadOnly: false
          });
          window.__pie.applyPatch(\(patchJSON));
          const rowEl = document.querySelector('.pie-row');
          const countText = rowEl?.querySelector('.branch-nav-count')?.textContent ?? '';
          const navBtns = rowEl?.querySelectorAll('.branch-nav-btn') ?? [];
          const prevLeaf = navBtns[0]?.getAttribute('data-leaf-id') ?? '';
          const prevDisabled = navBtns[0]?.disabled ?? true;
          const nextDisabled = navBtns[1]?.disabled ?? false;
          const hasResend = !!rowEl?.querySelector('[data-action="resend-user"][data-entry-id="u2b"]');
          const hasEdit = !!rowEl?.querySelector('[data-action="edit-user"][data-entry-id="u2b"]');
          return { countText, prevLeaf, prevDisabled, nextDisabled, hasResend, hasEdit };
        })()
        """
        let rawResult = try await webView.evaluateJavaScript(script)
        let dom = try XCTUnwrap(rawResult as? [String: Any])
        XCTAssertEqual(dom["countText"] as? String, "2/2")
        XCTAssertEqual(dom["prevLeaf"] as? String, "a3a")
        XCTAssertEqual(dom["prevDisabled"] as? Bool, false)
        XCTAssertEqual(dom["nextDisabled"] as? Bool, true)
        XCTAssertEqual(dom["hasResend"] as? Bool, true)
        XCTAssertEqual(dom["hasEdit"] as? Bool, true)
    }

    func testTranscriptImageAssetStoreLRUReRegistrationAndWebViewRendering() async throws {
        // 1×1 solid blue PNG generated via AppKit so test payload is guaranteed valid.
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: 16,
            pixelsHigh: 12,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            XCTFail("Could not allocate bitmap")
            return
        }
        rep.setColor(.systemBlue, atX: 0, y: 0)
        let pngData = try XCTUnwrap(rep.representation(using: .png, properties: [:]))
        let base64 = pngData.base64EncodedString()

        // 1. Deterministic LRU store: respects entry count budget, preserves MRU, decodes data-URI prefixes.
        let isolatedStore = TranscriptImageAssetStore(maxTotalBytes: 64 * 1024, maxEntryCount: 2)
        _ = isolatedStore.register(id: "img-a", mimeType: "IMAGE/PNG", base64Data: base64)
        _ = isolatedStore.register(id: "img-b", mimeType: "image/png", base64Data: "data:image/png;base64,\(base64)")
        // Touch img-a so img-b becomes LRU.
        let decodedA = try XCTUnwrap(isolatedStore.asset(for: "img-a"))
        XCTAssertEqual(decodedA.mimeType, "image/png")
        XCTAssertEqual(decodedA.data, pngData)
        // Registering img-c evicts img-b (LRU) while keeping img-a and img-c.
        _ = isolatedStore.register(id: "img-c", mimeType: "image/png", base64Data: base64)
        XCTAssertTrue(isolatedStore.contains(id: "img-a"))
        XCTAssertFalse(isolatedStore.contains(id: "img-b"))
        XCTAssertTrue(isolatedStore.contains(id: "img-c"))
        // Verify data-URI decode on fresh insert.
        _ = isolatedStore.register(id: "img-uri", mimeType: " ", base64Data: "data:image/png;base64,\(base64)")
        let decodedURI = try XCTUnwrap(isolatedStore.asset(for: "img-uri"))
        XCTAssertEqual(decodedURI.mimeType, "image/png")
        XCTAssertEqual(decodedURI.data, pngData)

        // 2. TranscriptWebRowCache hit self-heals evicted assets in TranscriptImageAssetStore.shared.
        let imageBlock = PiContentBlock(json: .object([
            "type": .string("image"),
            "mimeType": .string("image/png"),
            "data": .string(base64)
        ]))
        let preferences = PreferencesStore()
        let drafts = DraftStore()
        let controller = PiSessionController(
            projectPath: "/tmp/image-cache-test",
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
            sessionName: "Image Cache Test",
            sessionId: "img-cache-1",
            connection: .connected,
            items: [
                TranscriptItem(
                    id: "msg-0-user",
                    kind: .user,
                    text: "Check this screenshot",
                    images: [imageBlock]
                )
            ]
        )

        let rowCache = TranscriptWebRowCache()
        let firstRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil,
            rowCache: rowCache
        )
        let firstURL = try XCTUnwrap(firstRows.first?.userPrompt?.images.first?.url)
        let assetKey = String(firstURL.dropFirst("pie-asset://img/".count))
        XCTAssertTrue(TranscriptImageAssetStore.shared.contains(id: assetKey))

        // Simulate eviction: rowCache hit MUST re-register the image asset transparently.
        TranscriptImageAssetStore.shared.remove(id: assetKey)
        XCTAssertFalse(TranscriptImageAssetStore.shared.contains(id: assetKey))

        let cachedRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil,
            rowCache: rowCache
        )
        XCTAssertEqual(cachedRows.first?.userPrompt?.images.first?.url, firstURL)
        XCTAssertTrue(TranscriptImageAssetStore.shared.contains(id: assetKey))
        XCTAssertEqual(TranscriptImageAssetStore.shared.asset(for: assetKey)?.data, pngData)

        // Verify ensureImagesRegistered() restores evicted entries for parked WebView checkouts.
        TranscriptImageAssetStore.shared.remove(id: assetKey)
        XCTAssertFalse(TranscriptImageAssetStore.shared.contains(id: assetKey))
        rowCache.ensureImagesRegistered()
        XCTAssertTrue(TranscriptImageAssetStore.shared.contains(id: assetKey))

        // 3. Template omits loading="lazy" on local pie-asset://img/ thumbnails and supports Escape to close lightbox.
        XCTAssertFalse(TranscriptWebTemplate.html.contains(#"<img class="img-thumb" src="' + escapeAttr(img.url) + '" loading="lazy""#))
        XCTAssertTrue(TranscriptWebTemplate.html.contains("e.key === 'Escape' && lightbox.classList.contains('visible')"))

        // 4. End-to-end WKWebView rendering through real TranscriptAssetSchemeHandler with HTTPURLResponse(200).
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let config = WKWebViewConfiguration()
        config.setURLSchemeHandler(TranscriptAssetSchemeHandler(), forURLScheme: "pie-asset")
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 320), configuration: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 320),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        defer { window.contentView = nil }

        let loader = FinishDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML with pie-asset baseURL loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: URL(string: "pie-asset://transcript/"))
        await fulfillment(of: [loadExp], timeout: 5.0)

        let patch = TranscriptWebPatch(op: "full", rows: cachedRows, pinToBottom: false, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("window.__pie.applyPatch(\(patchJSON)); true;")

        // Wait briefly for WebKit's custom scheme fetch + PNG decode.
        var renderedSize: (Int, Int) = (0, 0)
        let deadline = Date().addingTimeInterval(3.0)
        while Date() < deadline {
            if let info = try await webView.evaluateJavaScript("""
            (() => {
              const img = document.querySelector('img.img-thumb');
              if (!img) return null;
              return { complete: img.complete, nw: img.naturalWidth, nh: img.naturalHeight };
            })()
            """) as? [String: Any],
               (info["complete"] as? Bool) == true,
               let nw = (info["nw"] as? NSNumber)?.intValue,
               let nh = (info["nh"] as? NSNumber)?.intValue,
               nw > 0 && nh > 0 {
                renderedSize = (nw, nh)
                break
            }
            try await Task.sleep(for: .milliseconds(30))
        }
        XCTAssertEqual(renderedSize.0, 16)
        XCTAssertEqual(renderedSize.1, 12)

        // Verify clicking thumbnail opens lightbox and Escape closes it.
        let lightboxFlow = try await webView.evaluateJavaScript("""
        (() => {
          const img = document.querySelector('img.img-thumb');
          const lb = document.getElementById('lightbox');
          img.click();
          const opened = lb.classList.contains('visible');
          document.dispatchEvent(new KeyboardEvent('keydown', { key: 'Escape', bubbles: true }));
          const closed = !lb.classList.contains('visible');
          return { opened, closed };
        })()
        """) as? [String: Any]
        XCTAssertEqual(lightboxFlow?["opened"] as? Bool, true)
        XCTAssertEqual(lightboxFlow?["closed"] as? Bool, true)
    }

    func testJumpToLatestStaysHiddenWhenTranscriptFitsViewportAndShowsWhenScrolledUp() async throws {
        final class BridgeCapture: NSObject, WKScriptMessageHandler {
            var pinnedEvents: [Bool] = []
            func userContentController(
                _ userContentController: WKUserContentController,
                didReceive message: WKScriptMessage
            ) {
                guard let dict = message.body as? [String: Any],
                      (dict["type"] as? String) == "pinnedChanged",
                      let pinned = dict["isPinned"] as? Bool else { return }
                pinnedEvents.append(pinned)
            }
        }

        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let bridge = BridgeCapture()
        let config = WKWebViewConfiguration()
        config.userContentController.add(bridge, name: "pieBridge")
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 640, height: 600), configuration: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderBack(nil)
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "pieBridge")
            window.orderOut(nil)
            window.contentView = nil
        }

        let loader = FinishDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        func flushAnimationFrames() async throws {
            _ = try await webView.callAsyncJavaScript(
                "await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))); return true;",
                arguments: [:],
                in: nil,
                contentWorld: .page
            )
        }

        // 1. Short single-turn conversation that fits inside the viewport.
        let preferences = PreferencesStore(defaults: UserDefaults(suiteName: "jump-to-latest-test-\(UUID().uuidString)")!)
        let drafts = DraftStore()
        let controller = PiSessionController(
            projectPath: "/tmp/jump-to-latest-test",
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
            sessionName: "Short Chat",
            sessionId: "short-1",
            connection: .connected,
            items: [
                TranscriptItem(id: "msg-0-user", kind: .user, text: "Single message")
            ]
        )
        let shortRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil
        )
        let shortPatch = TranscriptWebPatch(op: "full", rows: shortRows, pinToBottom: true, resetExpansion: true)
        let shortJSON = String(data: try JSONEncoder().encode(shortPatch), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("window.__pie.applyPatch(\(shortJSON)); true;")
        try await flushAnimationFrames()

        let shortMaxY = (try await webView.evaluateJavaScript(
            "Math.max(0, document.documentElement.scrollHeight - window.innerHeight)"
        ) as? NSNumber)?.doubleValue ?? -1
        XCTAssertLessThanOrEqual(shortMaxY, 28, "Single short message should fit inside viewport")

        // Upward and downward wheel gestures on non-scrollable content must NOT unpin.
        _ = try await webView.evaluateJavaScript("""
        (() => {
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: -40, bubbles: true }));
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: 40, bubbles: true }));
          window.dispatchEvent(new Event('scroll'));
          return true;
        })()
        """)
        try await flushAnimationFrames()
        XCTAssertTrue(
            bridge.pinnedEvents.isEmpty,
            "Short non-scrollable transcript must never emit unpinned state, got: \(bridge.pinnedEvents)"
        )

        // 2. Long scrollable conversation: scrolling up past threshold MUST emit isPinned == false,
        // and jumpToLatest must restore isPinned == true.
        let longMarkdown = (1...60).map { "Line \($0): filler content to exceed viewport height cleanly." }.joined(separator: "\n\n")
        controller.configureForPreview(
            sessionName: "Long Chat",
            sessionId: "long-1",
            connection: .connected,
            items: [
                TranscriptItem(id: "msg-0-assistant", kind: .assistant, text: longMarkdown)
            ]
        )
        let longRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil
        )
        let longPatch = TranscriptWebPatch(op: "full", rows: longRows, pinToBottom: true, resetExpansion: true)
        let longJSON = String(data: try JSONEncoder().encode(longPatch), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("window.__pie.applyPatch(\(longJSON)); true;")
        try await flushAnimationFrames()

        let longMaxY = (try await webView.evaluateJavaScript("""
        (() => {
          window.dispatchEvent(new WheelEvent('wheel', { deltaY: -40, bubbles: true }));
          window.scrollTo(0, 0);
          window.dispatchEvent(new Event('scroll'));
          return Math.max(0, document.documentElement.scrollHeight - window.innerHeight);
        })()
        """) as? NSNumber)?.doubleValue ?? 0
        try await flushAnimationFrames()
        XCTAssertGreaterThan(longMaxY, 200, "Long conversation should meaningfully overflow viewport")
        XCTAssertEqual(bridge.pinnedEvents.last, false, "Scrolling to top of a long transcript must show jump-to-latest")

        _ = try await webView.evaluateJavaScript("window.__pie.jumpToLatest(false); true;")
        try await flushAnimationFrames()
        XCTAssertEqual(bridge.pinnedEvents.last, true, "jumpToLatest must immediately restore pinned state")
    }

    @MainActor
    func testTranscriptColumnAndRowsUseFlexLayoutToPreventFullWidthSelectionBleedAndCodeBlowout() async throws {
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 600))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1100, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let loader = FinishDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        let preferences = PreferencesStore(defaults: UserDefaults(suiteName: "selection-layout-test-\(UUID().uuidString)")!)
        let drafts = DraftStore()
        let controller = PiSessionController(
            projectPath: "/tmp/selection-layout-test",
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
        let longCode = "let unbroken = \"" + String(repeating: "x", count: 240) + "\""
        controller.configureForPreview(
            sessionName: "Selection Layout",
            sessionId: "sel-layout-1",
            connection: .connected,
            items: [
                TranscriptItem(id: "u1", kind: .user, text: "ok"),
                TranscriptItem(
                    id: "a1",
                    kind: .assistant,
                    text: "First paragraph.\n\n```swift\n\(longCode)\n```\n\nSecond paragraph."
                )
            ]
        )
        let rows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 20,
            thinkingIndicatorStartedAt: nil
        )
        let patch = TranscriptWebPatch(op: "full", rows: rows, pinToBottom: true, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!
        _ = try await webView.evaluateJavaScript("window.__pie.applyPatch(\(patchJSON)); true;")
        _ = try await webView.callAsyncJavaScript(
            "await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve))); return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )

        let metrics = try await webView.evaluateJavaScript("""
        (() => {
          const col = document.getElementById('column');
          const rowsEl = document.getElementById('rows');
          const spacer = document.getElementById('bottom-spacer');
          const firstRow = rowsEl.querySelector('.pie-row');
          const pre = rowsEl.querySelector('.code-card pre');
          const colStyle = getComputedStyle(col);
          const rowsStyle = getComputedStyle(rowsEl);
          const spacerStyle = getComputedStyle(spacer);
          const rowStyle = firstRow ? getComputedStyle(firstRow) : null;
          return {
            colDisplay: colStyle.display,
            colDirection: colStyle.flexDirection,
            rowsDisplay: rowsStyle.display,
            rowsDirection: rowsStyle.flexDirection,
            rowsMinWidth: rowsStyle.minWidth,
            rowMinWidth: rowStyle ? rowStyle.minWidth : '',
            spacerUserSelect: spacerStyle.webkitUserSelect || spacerStyle.userSelect,
            colWidth: col.getBoundingClientRect().width,
            rowsWidth: rowsEl.getBoundingClientRect().width,
            preClientWidth: pre ? pre.clientWidth : 0,
            preScrollWidth: pre ? pre.scrollWidth : 0
          };
        })()
        """) as? [String: Any]

        let result = try XCTUnwrap(metrics)
        XCTAssertEqual(result["colDisplay"] as? String, "flex")
        XCTAssertEqual(result["colDirection"] as? String, "column")
        XCTAssertEqual(result["rowsDisplay"] as? String, "flex")
        XCTAssertEqual(result["rowsDirection"] as? String, "column")
        XCTAssertEqual(result["rowsMinWidth"] as? String, "0px")
        XCTAssertEqual(result["rowMinWidth"] as? String, "0px")
        XCTAssertEqual(result["spacerUserSelect"] as? String, "none")

        let colWidth = (result["colWidth"] as? NSNumber)?.doubleValue ?? 0
        let rowsWidth = (result["rowsWidth"] as? NSNumber)?.doubleValue ?? 0
        let preClientWidth = (result["preClientWidth"] as? NSNumber)?.doubleValue ?? 0
        let preScrollWidth = (result["preScrollWidth"] as? NSNumber)?.doubleValue ?? 0
        XCTAssertLessThanOrEqual(colWidth, 781, "Centered column must remain clamped to max-width + padding even with wide code")
        XCTAssertLessThanOrEqual(rowsWidth, 737, "Rows flex container must not expand beyond max content width")
        XCTAssertGreaterThan(preScrollWidth, preClientWidth + 100, "Wide code block must overflow-scroll inside its card rather than blowing out flex column width")
    }

    @MainActor
    func testStreamingMultiStepThinkingPreservesDomIdentityAndClearsStagger() async throws {
        final class FinishDelegate: NSObject, WKNavigationDelegate {
            var onFinish: (() -> Void)?
            func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
                onFinish?()
            }
        }

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 600))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        window.orderBack(nil)
        defer {
            window.orderOut(nil)
            window.contentView = nil
        }

        let loader = FinishDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        let startMs = Date().timeIntervalSince1970 * 1000 - 2000

        let toolStep = WebActivityStep(
            id: "step-tool-1",
            kind: "tool",
            icon: "note-01",
            fileIcon: nil,
            label: "Read",
            summary: "Makefile",
            directoryHint: nil,
            metaBadge: nil,
            isCommand: false,
            status: "success",
            durationText: "0.2s",
            additions: nil,
            deletions: nil,
            isStreaming: false,
            thinkingBlocks: [],
            images: [],
            subagentId: nil,
            opensToolDiff: false,
            diffPaths: [],
            filePath: "Makefile",
            startLine: nil,
            nestedCalls: [],
            nestedOmitted: 0,
            codemode: nil,
            toolDetail: nil
        )

        func makeThinkingRow(
            title: String,
            isActive: Bool,
            settledDurationText: String?,
            isStreaming: Bool,
            blocks: [WebMarkdownBlock]
        ) -> TranscriptWebRow {
            let thinkingStep = WebActivityStep(
                id: "step-think-1",
                kind: "thinking",
                icon: "bulb",
                fileIcon: nil,
                label: "思考中",
                summary: "Analyzing build process",
                directoryHint: nil,
                metaBadge: nil,
                isCommand: false,
                status: isStreaming ? "running" : "success",
                durationText: nil,
                additions: nil,
                deletions: nil,
                isStreaming: isStreaming,
                thinkingBlocks: blocks,
                images: [],
                subagentId: nil,
                opensToolDiff: false,
                diffPaths: [],
                filePath: nil,
                startLine: nil,
                nestedCalls: [],
                nestedOmitted: 0,
                codemode: nil,
                toolDetail: nil
            )
            return TranscriptWebRow(
                id: "row-group-1",
                kind: "activityGroup",
                scrollTargets: ["row-group-1", "step-tool-1", "step-think-1"],
                bottomGap: 16,
                activityGroup: WebActivityGroupPayload(
                    groupId: "group-1",
                    title: title,
                    subtitle: nil,
                    icon: "bulb",
                    isActive: isActive,
                    isThinkingOnly: false,
                    liveStartMs: isActive ? startMs : nil,
                    settledDurationText: settledDurationText,
                    liveThinkingPreviewBlocks: [],
                    additions: nil,
                    deletions: nil,
                    failedCount: 0,
                    defaultExpanded: false,
                    singleAction: nil,
                    steps: [toolStep, thinkingStep]
                )
            )
        }

        let initialRow = makeThinkingRow(
            title: "Analyzing build process",
            isActive: true,
            settledDurationText: nil,
            isStreaming: true,
            blocks: [
                WebMarkdownBlock(id: 0, markdown: "**Analyzing build process**", isStreaming: false),
                WebMarkdownBlock(id: 1, markdown: "Checking cached dependencies with `go mod download`.", isStreaming: true)
            ]
        )
        let fullPatch = TranscriptWebPatch(op: "full", rows: [initialRow], pinToBottom: true, resetExpansion: true)
        let fullJSON = String(data: try JSONEncoder().encode(fullPatch), encoding: .utf8)!

        _ = try await webView.evaluateJavaScript("""
        (() => {
          window.__pie.applyPatch(\(fullJSON));
          const header = document.querySelector('[data-group-id="group-1"]');
          header.click();
          window.__refs = {
            badge: header.querySelector(':scope > .tool-badge'),
            title: header.querySelector(':scope > .group-title'),
            toolRow: document.querySelector('[data-step-row="step-tool-1"]'),
            thinkRow: document.querySelector('[data-step-row="step-think-1"]'),
            thinkBtn: document.querySelector('[data-step-row="step-think-1"] > .step-btn'),
            firstBlock: document.querySelector('[data-step-row="step-think-1"] .thinking-body > .md-block')
          };
          return true;
        })()
        """)

        // Streaming delta: group title changes + thinking appends new streaming paragraph.
        let streamingRow = makeThinkingRow(
            title: "Configuring VS Code project",
            isActive: true,
            settledDurationText: nil,
            isStreaming: true,
            blocks: [
                WebMarkdownBlock(id: 0, markdown: "**Analyzing build process**", isStreaming: false),
                WebMarkdownBlock(id: 1, markdown: "Checking cached dependencies with `go mod download`.", isStreaming: false),
                WebMarkdownBlock(id: 2, markdown: "**Configuring VS Code project**\n\nInspecting `go.toolsEnvVars`.", isStreaming: true)
            ]
        )
        let deltaPatch = TranscriptWebPatch(
            op: "delta",
            commonPrefix: 1,
            removeMidCount: 0,
            insertMidRows: [],
            updatedRows: [TranscriptWebUpdatedRow(index: 0, row: streamingRow)],
            pinToBottom: true
        )
        let deltaJSON = String(data: try JSONEncoder().encode(deltaPatch), encoding: .utf8)!

        let midCheck = try await webView.evaluateJavaScript("""
        (() => {
          window.__pie.applyPatch(\(deltaJSON));
          const header = document.querySelector('[data-group-id="group-1"]');
          const thinkRow = document.querySelector('[data-step-row="step-think-1"]');
          const blocks = thinkRow ? thinkRow.querySelectorAll('.thinking-body > .md-block') : [];
          return {
            sameBadge: header.querySelector(':scope > .tool-badge') === window.__refs.badge,
            sameTitle: header.querySelector(':scope > .group-title') === window.__refs.title,
            titleText: header.querySelector(':scope > .group-title')?.textContent || '',
            titleHasShimmer: !!header.querySelector(':scope > .group-title')?.classList.contains('shimmer-text'),
            sameToolRow: document.querySelector('[data-step-row="step-tool-1"]') === window.__refs.toolRow,
            sameThinkRow: thinkRow === window.__refs.thinkRow,
            sameThinkBtn: thinkRow?.querySelector(':scope > .step-btn') === window.__refs.thinkBtn,
            sameFirstBlock: blocks[0] === window.__refs.firstBlock,
            blockCount: blocks.length,
            tailText: blocks[2]?.textContent || ''
          };
        })()
        """) as? [String: Any]

        let mid = try XCTUnwrap(midCheck)
        XCTAssertEqual(mid["sameBadge"] as? Bool, true, "Group header badge DOM must be preserved in-place so pulse animation never restarts")
        XCTAssertEqual(mid["sameTitle"] as? Bool, true, "Group header title DOM must be preserved in-place so shimmer animation never restarts")
        XCTAssertEqual(mid["titleText"] as? String, "Configuring VS Code project")
        XCTAssertEqual(mid["titleHasShimmer"] as? Bool, true)
        XCTAssertEqual(mid["sameToolRow"] as? Bool, true, "Unchanged sibling tool step must not be replaced on thinking deltas")
        XCTAssertEqual(mid["sameThinkRow"] as? Bool, true, "Streaming thinking step row must be patched in-place without replaceChild")
        XCTAssertEqual(mid["sameThinkBtn"] as? Bool, true, "Thinking step header button must not be recreated on deltas")
        XCTAssertEqual(mid["sameFirstBlock"] as? Bool, true, "Settled thinking paragraph must remain frozen without DOM replacement")
        XCTAssertEqual(mid["blockCount"] as? Int, 3)
        XCTAssertTrue((mid["tailText"] as? String ?? "").contains("go.toolsEnvVars"))

        // Wait past the 360ms stagger cleanup timeout and verify `.pie-stagger` was removed.
        _ = try await webView.callAsyncJavaScript(
            "await new Promise(resolve => setTimeout(resolve, 420)); return true;",
            arguments: [:],
            in: nil,
            contentWorld: .page
        )

        // Final settled delta: thinking finishes and group settles with final duration.
        let settledRow = makeThinkingRow(
            title: "Analyzing build process",
            isActive: false,
            settledDurationText: "4.2s",
            isStreaming: false,
            blocks: [
                WebMarkdownBlock(id: 0, markdown: "**Analyzing build process**\n\nDone.", isStreaming: false)
            ]
        )
        let settlePatch = TranscriptWebPatch(
            op: "delta",
            commonPrefix: 1,
            removeMidCount: 0,
            insertMidRows: [],
            updatedRows: [TranscriptWebUpdatedRow(index: 0, row: settledRow)],
            pinToBottom: true
        )
        let settleJSON = String(data: try JSONEncoder().encode(settlePatch), encoding: .utf8)!

        let endCheck = try await webView.evaluateJavaScript("""
        (() => {
          const listBeforeSettle = document.querySelector('.group-steps');
          const hadStaggerAfterExpand = !!(listBeforeSettle && listBeforeSettle.classList.contains('pie-stagger'));
          window.__pie.applyPatch(\(settleJSON));
          const header = document.querySelector('[data-group-id="group-1"]');
          const thinkRow = document.querySelector('[data-step-row="step-think-1"]');
          const durEl = header.querySelector(':scope > .group-dur');
          return {
            hadStaggerAfterExpand,
            sameThinkRow: thinkRow === window.__refs.thinkRow,
            glyphActive: !!thinkRow?.querySelector(':scope > .step-btn > .tool-glyph')?.classList.contains('active'),
            titleHasShimmer: !!header.querySelector(':scope > .group-title')?.classList.contains('shimmer-text'),
            durText: durEl?.textContent || '',
            durIsLive: !!durEl?.classList.contains('live-timer')
          };
        })()
        """) as? [String: Any]

        let end = try XCTUnwrap(endCheck)
        XCTAssertEqual(end["hadStaggerAfterExpand"] as? Bool, false, ".pie-stagger must be cleaned up after expand finishes")
        XCTAssertEqual(end["sameThinkRow"] as? Bool, true, "Settling thinking step must keep its DOM node")
        XCTAssertEqual(end["glyphActive"] as? Bool, false, "Bulb glyph must drop .active once streaming finishes")
        XCTAssertEqual(end["titleHasShimmer"] as? Bool, false, "Settled header title must drop shimmer-text")
        XCTAssertEqual(end["durText"] as? String, "4.2s")
        XCTAssertEqual(end["durIsLive"] as? Bool, false)
    }
}
