//
//  Stage4CoreTest.swift
//  PiCode smoke test — not part of the app target.
//
//  Verifies zero-dependency Stage 4 core models, storage, context builder,
//  harness launch flags, and preferences persistence:
//  - ReviewAnnotation multi-surface normalization, DiffReviewComment round-trip,
//    and heterogeneous Markdown formatting.
//  - SidecarContextBuilder bounding and non-mutation prompt decoration.
//  - SidecarSessionStore persistence, main-key migration, safe delete boundary,
//    and promotion into Pi's sessions directory.
//  - HarnessLaunch `--session-dir` argv handling (never conflicts with `--session`).
//  - PiPaths.sidecarSessionsDirectory isolation from PiPaths.sessionsDirectory.
//  - PreferencesStore Stage 4 defaults and persistence.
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

@main
struct Stage4CoreTest {
    @MainActor
    static func main() {
        print("Running Stage 4 core tests...")
        testReviewAnnotationDiffRoundTripAndFormatting()
        testReviewAnnotationDirectQuotesAndSidecarConclusion()
        testSidecarContextBuilder()
        testSidecarSessionStoreLifecycleAndPromotion()
        testHarnessLaunchSessionDirectory()
        testPiPathsSidecarIsolation()
        testPreferencesStage4DefaultsAndPersistence()
        testSidecarPresentationAndPillStatusPriority()

        if failures > 0 {
            fputs("FAIL: \(failures) of \(checks) assertion(s) failed\n", stderr)
            exit(1)
        }
        print("PASS: \(checks) assertion(s) passed")
    }

    @MainActor
    private static func testReviewAnnotationDiffRoundTripAndFormatting() {
        let diffComment = DiffReviewComment(
            filePath: "PiCode/App/AppState.swift",
            source: .workingTree,
            side: .new,
            lineNumber: 42,
            endLineNumber: 45,
            linePreview: "func launch() async {",
            codeSnippet: "func launch() async {\n    await boot()\n}",
            body: "Guard against double launch."
        )
        let fromDiff = ReviewAnnotation(diffComment: diffComment)
        expect(fromDiff.source.isDiff, "Diff annotation reports isDiff = true")
        expectEqual(fromDiff.source.compactBadgeText, "+ L42–45", "Diff compact badge renders + L42–45")
        expectEqual(fromDiff.asDiffComment, diffComment, "DiffReviewComment round-trips losslessly")

        // Pure diff batch preserves exact DiffCommentFormatter output
        expectEqual(
            ReviewAnnotationFormatter.format([fromDiff]),
            DiffCommentFormatter.format([diffComment]),
            "Diff-only annotation batch matches DiffCommentFormatter exactly"
        )

        // Mixed multi-surface batch includes diff, file, transcript, tool, and terminal sections
        let fileNote = ReviewAnnotation(
            source: .file(filePath: "PiCode/Shared/UI/LiquidGlass.swift", startLine: 10, endLine: 14),
            quote: "struct PiGlassSurfaceModifier: ViewModifier",
            body: "Check Reduce Transparency fallback."
        )
        let transcriptNote = ReviewAnnotation(
            source: .transcript(messageID: "msg-1", role: .assistant, label: nil),
            quote: "We should isolate sidecar sessions.",
            body: "Why not use --no-session?"
        )
        let toolNote = ReviewAnnotation(
            source: .toolOutput(itemID: "tool-1", toolName: "bash"),
            quote: "error: cannot find 'Foo' in scope",
            body: "Fix missing import."
        )
        let terminalNote = ReviewAnnotation(
            source: .terminal(workingDirectory: "/Users/dev/Pie"),
            quote: "exit status 65",
            body: "Diagnose xcodebuild failure."
        )

        let mixed = ReviewAnnotationFormatter.format([fromDiff, fileNote, transcriptNote, toolNote, terminalNote])
        expect(mixed.hasPrefix("Review annotations:"), "Mixed batch uses Review annotations heading")
        expect(mixed.contains("### `PiCode/App/AppState.swift` (Working Tree)"), "Mixed batch preserves diff heading")
        expect(mixed.contains("### `PiCode/Shared/UI/LiquidGlass.swift` (Lines 10–14)"), "Mixed batch includes file line range")
        expect(mixed.contains("```swift\nstruct PiGlassSurfaceModifier: ViewModifier\n```"), "File quote gets swift code fence")
        expect(mixed.contains("### Assistant reply\n> We should isolate sidecar sessions."), "Transcript quote renders as Markdown blockquote")
        expect(mixed.contains("### Tool `bash`"), "Tool output heading includes tool name")
        expect(mixed.contains("### Terminal (`/Users/dev/Pie`)"), "Terminal heading includes directory")

        // Quote normalization caps long multi-line excerpts
        let huge = (1...60).map { "line \($0)" }.joined(separator: "\n")
        let normalized = ReviewAnnotation.normalizeQuote(huge) ?? ""
        expect(normalized.split(separator: "\n").count == 41, "Long quotes clip at 40 lines + ellipsis")
        expect(normalized.hasSuffix("…"), "Clipped quote ends with ellipsis")
    }

    @MainActor
    private static func testReviewAnnotationDirectQuotesAndSidecarConclusion() {
        let snap = TextSelectionSnapshot(
            source: .transcript(messageID: "m-2", role: .assistant, label: nil),
            selectedText: "Line one\nLine two",
            screenRect: CGRect(x: 100, y: 200, width: 120, height: 24),
            windowNumber: 7
        )
        let formatted = ReviewAnnotationFormatter.formatDirectQuote(snap, note: "Explain this tradeoff")
        expect(formatted.contains("Regarding assistant reply:"), "Direct transcript quote labels role")
        expect(formatted.contains("> Line one\n> Line two"), "Direct transcript quote uses blockquote")
        expect(formatted.hasSuffix("Explain this tradeoff"), "Direct quote appends optional user note")

        let codeSnap = TextSelectionSnapshot(
            source: .file(filePath: "Sources/Main.rs", startLine: 8, endLine: 8),
            selectedText: "let x = ```raw```;",
            screenRect: .zero,
            windowNumber: 1
        )
        let codeQuote = ReviewAnnotationFormatter.formatDirectQuote(codeSnap)
        expect(codeQuote.contains("Regarding `Sources/Main.rs:L8`:"), "File direct quote formats path and line")
        expect(codeQuote.contains("````rs\nlet x = ```raw```;\n````"), "Code fence escapes embedded triple backticks")

        expectEqual(
            ReviewAnnotationFormatter.formatSidecarConclusion("  Use `--session-dir` for isolation.  "),
            "From Sidecar:\n\nUse `--session-dir` for isolation.",
            "Sidecar conclusion wraps cleanly"
        )
        expectEqual(
            ReviewAnnotationFormatter.formatSidecarConclusion("   \n "),
            "",
            "Blank Sidecar conclusion returns empty string"
        )
    }

    @MainActor
    private static func testSidecarContextBuilder() {
        let empty = SidecarContextBuilder.buildContextPrefix(
            from: SidecarContextSummaryInput(
                projectName: "Pie",
                gitBranch: "main",
                activeFilePath: nil,
                recentTurns: []
            )
        )
        expect(empty == nil, "Empty main conversation with no active file yields nil context prefix")

        let turns = (1...10).map { i in
            SidecarTurnDigest(
                role: i.isMultiple(of: 2) ? .assistant : .user,
                text: "Turn \(i): " + String(repeating: "abc ", count: 120)
            )
        }
        let prefix = SidecarContextBuilder.buildContextPrefix(
            from: SidecarContextSummaryInput(
                projectName: "Pie",
                gitBranch: "feat/stage4",
                activeFilePath: "PiCode/App/AppState.swift",
                recentTurns: turns
            )
        )
        expect(prefix != nil, "Non-empty input produces linked context prefix")
        expect((prefix?.count ?? 0) <= SidecarContextBuilder.maxTotalCharacters, "Context prefix stays within 2000-char cap")
        expect(prefix?.contains("Project: Pie (branch: feat/stage4)") == true, "Context prefix includes project and branch")
        expect(prefix?.contains("Active inspector file: PiCode/App/AppState.swift") == true, "Context prefix includes active file")
        expect(prefix?.contains("Turn 10:") == true, "Context prefix retains most recent turns")
        expect(prefix?.contains("Turn 1:") == false, "Context prefix drops turns older than maxTurns")

        let decorated = SidecarContextBuilder.decoratePrompt("Why does this lock?", contextPrefix: prefix)
        expect(decorated.hasSuffix("\n\n---\n\nWhy does this lock?"), "Decorated prompt cleanly separates context and user ask")
    }

    @MainActor
    private static func testSidecarSessionStoreLifecycleAndPromotion() {
        let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("picode-stage4-store-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let storeURL = tmp.appendingPathComponent("sidecar-bindings.json")
        let sidecarRoot = tmp.appendingPathComponent("sidecar-sessions", isDirectory: true)
        let mainSessionsRoot = tmp.appendingPathComponent("sessions", isDirectory: true)

        let store = SidecarSessionStore(storageURL: storeURL)
        expect(store.binding(for: "new:/tmp/proj") == nil, "Fresh store has no binding")

        let sidecarBucket = sidecarRoot.appendingPathComponent("--tmp-proj--", isDirectory: true)
        try? FileManager.default.createDirectory(at: sidecarBucket, withIntermediateDirectories: true)
        let sidecarFile = sidecarBucket.appendingPathComponent("2026-12-20_sidecar1.jsonl")
        try? "{\"type\":\"session\",\"version\":4}\n".write(to: sidecarFile, atomically: true, encoding: .utf8)

        store.updateSessionFile(sidecarFile.path, for: "new:/tmp/proj")
        store.setIncludeMainContext(false, for: "new:/tmp/proj")

        // Reload from disk verifies JSON persistence
        let reloaded = SidecarSessionStore(storageURL: storeURL)
        expectEqual(reloaded.binding(for: "new:/tmp/proj")?.sidecarSessionFile, sidecarFile.path, "Sidecar file path persists across reload")
        expectEqual(reloaded.binding(for: "new:/tmp/proj")?.includeMainContextSummary, false, "Linked context preference persists across reload")

        // Migrate ephemeral key -> materialized main session key
        reloaded.migrate(from: "new:/tmp/proj", to: "/tmp/main-session.jsonl")
        expect(reloaded.binding(for: "new:/tmp/proj") == nil, "Old key cleared on migration")
        expectEqual(reloaded.binding(for: "/tmp/main-session.jsonl")?.sidecarSessionFile, sidecarFile.path, "New key inherits sidecar binding")

        // Safe delete refuses files outside sidecarRoot
        let mainSentinel = tmp.appendingPathComponent("outside.jsonl")
        try? "keep".write(to: mainSentinel, atomically: true, encoding: .utf8)
        reloaded.deleteSidecarFile(at: mainSentinel.path, sidecarSessionsRoot: sidecarRoot)
        expect(FileManager.default.fileExists(atPath: mainSentinel.path), "deleteSidecarFile refuses paths outside sidecarSessionsRoot")

        // Promote moves sidecar file into main sessions bucket
        let promotedURL = try? reloaded.promoteSidecarFile(
            at: sidecarFile.path,
            projectPath: "/tmp/proj",
            sessionsRoot: mainSessionsRoot
        )
        expect(promotedURL != nil, "promoteSidecarFile succeeds")
        expect(promotedURL.map { FileManager.default.fileExists(atPath: $0.path) } == true, "Promoted file exists in main sessions directory")
        expect(!FileManager.default.fileExists(atPath: sidecarFile.path), "Original sidecar file moved out of sidecar directory")
        expect(promotedURL?.path.hasPrefix(mainSessionsRoot.path + "/") == true, "Promoted file lands under sessionsRoot")
    }

    @MainActor
    private static func testHarnessLaunchSessionDirectory() {
        let pi = HarnessDescriptor.descriptor(for: .pi)

        let freshSidecarArgs = HarnessLaunch.piFamilyArguments(
            for: pi,
            sessionFile: nil,
            sessionDirectory: "/tmp/agent/sidecar-sessions/--proj--",
            systemPrompt: nil,
            model: "anthropic/claude-sonnet-4",
            trustArguments: [],
            extra: []
        )
        expect(freshSidecarArgs.contains("--session-dir"), "Fresh sidecar passes --session-dir")
        expect(freshSidecarArgs.contains("/tmp/agent/sidecar-sessions/--proj--"), "Fresh sidecar passes directory value")
        expect(!freshSidecarArgs.contains("--session"), "Fresh sidecar does not pass --session")

        let resumedSidecarArgs = HarnessLaunch.piFamilyArguments(
            for: pi,
            sessionFile: "/tmp/agent/sidecar-sessions/--proj--/abc.jsonl",
            sessionDirectory: "/tmp/agent/sidecar-sessions/--proj--",
            systemPrompt: nil,
            model: "anthropic/claude-sonnet-4",
            trustArguments: [],
            extra: []
        )
        expect(resumedSidecarArgs.contains("--session"), "Resumed sidecar passes --session")
        expect(!resumedSidecarArgs.contains("--session-dir"), "Resumed sidecar omits --session-dir when sessionFile is set")
    }

    @MainActor
    private static func testPiPathsSidecarIsolation() {
        let mainDir = PiPaths.sessionsDirectory.standardizedFileURL.path
        let sidecarDir = PiPaths.sidecarSessionsDirectory.standardizedFileURL.path
        expect(sidecarDir != mainDir, "Sidecar sessions directory differs from main sessions directory")
        expect(!sidecarDir.hasPrefix(mainDir + "/"), "Sidecar sessions directory is not nested inside main sessions directory")
        expectEqual(PiPaths.workspaceBucketName(for: "/Users/dev/Pie"), "--Users-dev-Pie--", "Workspace bucket sanitizes slashes")
    }

    @MainActor
    private static func testPreferencesStage4DefaultsAndPersistence() {
        let suite = "com.picode.stage4.core.test.\(UUID().uuidString)"
        guard let defaults = UserDefaults(suiteName: suite) else {
            expect(false, "Created isolated UserDefaults suite")
            return
        }
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        expectEqual(prefs.showSelectionActionPill, true, "showSelectionActionPill defaults to true")
        expectEqual(prefs.sidecarLinkMainContext, true, "sidecarLinkMainContext defaults to true")
        expectEqual(prefs.sidecarMainDefaultPresentation, .inspectorTab, "sidecarMainDefaultPresentation defaults to .inspectorTab")
        expectEqual(prefs.sidecarTabDefaultPresentation, .capsule, "sidecarTabDefaultPresentation defaults to .capsule")
        expectEqual(prefs.sidecarAlwaysOnTop, false, "sidecarAlwaysOnTop defaults to false")

        prefs.showSelectionActionPill = false
        prefs.sidecarLinkMainContext = false
        prefs.sidecarMainDefaultPresentation = .floatingWindow
        prefs.sidecarTabDefaultPresentation = .inspectorTab
        prefs.sidecarAlwaysOnTop = true
        prefs.persist()

        let reloaded = PreferencesStore(defaults: defaults)
        expectEqual(reloaded.showSelectionActionPill, false, "showSelectionActionPill persists false")
        expectEqual(reloaded.sidecarLinkMainContext, false, "sidecarLinkMainContext persists false")
        expectEqual(reloaded.sidecarMainDefaultPresentation, .floatingWindow, "sidecarMainDefaultPresentation persists .floatingWindow")
        expectEqual(reloaded.sidecarTabDefaultPresentation, .inspectorTab, "sidecarTabDefaultPresentation persists .inspectorTab")
        expectEqual(reloaded.sidecarAlwaysOnTop, true, "sidecarAlwaysOnTop persists true")
    }

    @MainActor
    private static func testSidecarPresentationAndPillStatusPriority() {
        expectEqual(SidecarPresentation.hidden.isVisible, false, "hidden is not visible")
        expectEqual(SidecarPresentation.hidden.isExpanded, false, "hidden is not expanded")
        expectEqual(SidecarPresentation.hidden.isInMainWindowOverlay, false, "hidden is not in overlay")

        expectEqual(SidecarPresentation.minimizedPill.isVisible, true, "minimizedPill is visible")
        expectEqual(SidecarPresentation.minimizedPill.isExpanded, false, "minimizedPill is not expanded")
        expectEqual(SidecarPresentation.minimizedPill.isInMainWindowOverlay, true, "minimizedPill renders in overlay")

        expectEqual(SidecarPresentation.dockedFloating.isVisible, true, "dockedFloating is visible")
        expectEqual(SidecarPresentation.dockedFloating.isExpanded, true, "dockedFloating is expanded")
        expectEqual(SidecarPresentation.dockedFloating.isInMainWindowOverlay, true, "dockedFloating renders in overlay")

        expectEqual(SidecarPresentation.inspectorTab.isVisible, true, "inspectorTab is visible")
        expectEqual(SidecarPresentation.inspectorTab.isExpanded, true, "inspectorTab is expanded")
        expectEqual(SidecarPresentation.inspectorTab.isInMainWindowOverlay, false, "inspectorTab renders in right Inspector, not overlay")

        // User-facing SidecarDefaultPresentation mapping & overlay host identity
        expectEqual(SidecarDefaultPresentation.inspectorTab.presentation, .inspectorTab, "Fixed Tab maps to .inspectorTab")
        expectEqual(SidecarDefaultPresentation.capsule.presentation, .dockedFloating, "Capsule maps to .dockedFloating")
        expectEqual(SidecarDefaultPresentation.floatingWindow.presentation, .poppedOutWindow, "Floating Window maps to .poppedOutWindow")
        expectEqual(SidecarOverlayHost.mainPane.inspectorTabID, nil, "Main pane overlay host has nil inspectorTabID")
        let diffHost = SidecarOverlayHost.inspectorTab(tabID: InspectorTab.diff(path: "A.swift", source: .workingTree).id)
        expectEqual(diffHost.inspectorTabID, "diff:workingTree:A.swift", "Inspector tab overlay host preserves exact tab ID")
        let anchoredThread = SidecarThread(title: "A.swift:10", anchoredInspectorTabID: diffHost.inspectorTabID)
        expectEqual(anchoredThread.anchoredInspectorTabID, "diff:workingTree:A.swift", "SidecarThread records anchored inspector tab ID")

        // AnnotationSource trigger origin classification and snapshot override
        expectEqual(AnnotationSource.transcript(messageID: "m1", role: .assistant, label: nil).defaultSidecarTriggerOrigin, .mainSession, "Transcript defaults to .mainSession")
        expectEqual(AnnotationSource.terminal(workingDirectory: nil).defaultSidecarTriggerOrigin, .mainSession, "Bottom terminal defaults to .mainSession")
        expectEqual(AnnotationSource.diff(filePath: "A.swift", diffSource: .workingTree, side: .new, startLine: 1, endLine: 1).defaultSidecarTriggerOrigin, .inspectorTab, "Diff defaults to .inspectorTab")
        expectEqual(AnnotationSource.file(filePath: "A.swift", startLine: 1, endLine: 1).defaultSidecarTriggerOrigin, .inspectorTab, "Code file defaults to .inspectorTab")
        expectEqual(AnnotationSource.toolOutput(itemID: "t1", toolName: "bash").defaultSidecarTriggerOrigin, .inspectorTab, "Tool output defaults to .inspectorTab")
        expectEqual(AnnotationSource.browser(tabID: UUID(), url: "http://localhost:3000", title: nil, selector: nil).defaultSidecarTriggerOrigin, .inspectorTab, "Browser defaults to .inspectorTab")
        let inspectorTerminalSnap = TextSelectionSnapshot(
            source: .terminal(workingDirectory: "/tmp"),
            selectedText: "npm test",
            screenRect: .zero,
            windowNumber: 0,
            origin: .inspectorTab
        )
        expectEqual(inspectorTerminalSnap.origin, .inspectorTab, "Explicit origin overrides default source origin for Inspector terminal tabs")
        let sidecarA = InspectorTab.sidecar(id: UUID())
        let sidecarB = InspectorTab.sidecar(id: UUID())
        expectEqual(sidecarA.isPinned, false, "InspectorTab.sidecar is an on-demand dynamic tab")
        expect(sidecarA != sidecarB && sidecarA.id != sidecarB.id, "Distinct Sidecar threads have distinct InspectorTab identities")
        expectEqual(InspectorTab.pinnedTabs, [], "Inspector has no permanently pinned tabs")
        expectEqual(InspectorTab.changes.isPinned, false, "Review (.changes) is an on-demand closable tab")
        expectEqual(InspectorTab.terminal(id: UUID()).isPinned, false, "Terminal tab is an on-demand closable tab")

        // SidecarThread title generation from selection snapshots and fallback indices
        let fileSnap = TextSelectionSnapshot(
            source: .file(filePath: "PiCode/App/AppState.swift", startLine: 42, endLine: 50),
            selectedText: "func openSidecar()",
            screenRect: .zero,
            windowNumber: 0
        )
        expectEqual(SidecarThread.makeTitle(for: fileSnap, fallbackIndex: 2), "AppState.swift:42", "File selection titles thread as filename:line")
        let toolSnap = TextSelectionSnapshot(
            source: .toolOutput(itemID: "t1", toolName: "bash"),
            selectedText: "exit 1",
            screenRect: .zero,
            windowNumber: 0
        )
        expectEqual(SidecarThread.makeTitle(for: toolSnap, fallbackIndex: 3), "bash", "Tool output selection titles thread by tool name")
        let transcriptSnap = TextSelectionSnapshot(
            source: .transcript(messageID: "m1", role: .assistant, label: "Assistant #1"),
            selectedText: "## Check `draftKey` isolation",
            screenRect: .zero,
            windowNumber: 0
        )
        expectEqual(SidecarThread.makeTitle(for: transcriptSnap, fallbackIndex: 4), "Check draftKey is…", "Transcript selection sanitizes & truncates preview title")
        expectEqual(SidecarThread.makeTitle(for: nil, fallbackIndex: 1), SidecarThread.fallbackTitle(index: 1), "Nil snapshot uses fallback title")
        expect(SidecarThread.fallbackTitle(index: 2).hasSuffix(" 2"), "Second unnamed Sidecar thread appends sequence number")

        // Subagent InspectorTab identity and custom message preamble stripping
        let subTab = InspectorTab.subagent(id: "01a28f68-e557-774b-adb8-d6608be270fa")
        expectEqual(subTab.isPinned, false, "InspectorTab.subagent is a dynamic tab")
        expectEqual(subTab.subagentID, "01a28f68-e557-774b-adb8-d6608be270fa", "subagentID extracts agent ID")

        let msgPayload = SubagentSessionParser.parseCustomMessage(
            customType: "agent_message",
            text: "Message from agent 01a28f68-e557-774b-adb8-d6608be270fa:\nNeed git diff input.",
            details: .object(["from": .string("01a28f68-e557-774b-adb8-d6608be270fa")])
        )
        expectEqual(msgPayload?.eventKind, .message, "agent_message parses as .message")
        expectEqual(msgPayload?.agentId, "01a28f68-e557-774b-adb8-d6608be270fa", "agent_message extracts agentId")
        expectEqual(msgPayload?.body, "Need git diff input.", "agent_message strips UUID preamble")

        let settledPayload = SubagentSessionParser.parseCustomMessage(
            customType: "agent_settled",
            text: "Agent 01a28f68-e557-774b-adb8-d6608be270fa (reviewer) finished with outcome succeeded.\n\n## Review\n- P1 finding",
            details: nil
        )
        expectEqual(settledPayload?.eventKind, .settled, "agent_settled parses as .settled")
        expectEqual(settledPayload?.agentId, "01a28f68-e557-774b-adb8-d6608be270fa", "agent_settled extracts agentId")
        expectEqual(settledPayload?.profileName, "reviewer", "agent_settled extracts profile name")
        expectEqual(settledPayload?.outcome, "succeeded", "agent_settled extracts outcome")
        expectEqual(settledPayload?.body, "## Review\n- P1 finding", "agent_settled strips noisy header preamble")

        expectEqual(SidecarPresentation.poppedOutWindow.isVisible, true, "poppedOutWindow is visible")
        expectEqual(SidecarPresentation.poppedOutWindow.isExpanded, true, "poppedOutWindow is expanded")
        expectEqual(SidecarPresentation.poppedOutWindow.isInMainWindowOverlay, false, "poppedOutWindow is not in overlay")

        // Priority: needsInput > thinking > failed > replyReady > idle
        expectEqual(
            SidecarPillStatus.resolve(isBusy: true, isFailed: true, needsInput: true, hasUnreadReply: true),
            .needsInput,
            "needsInput wins over all other states"
        )
        expectEqual(
            SidecarPillStatus.resolve(isBusy: true, isFailed: true, needsInput: false, hasUnreadReply: true),
            .thinking,
            "thinking wins over failed and replyReady"
        )
        expectEqual(
            SidecarPillStatus.resolve(isBusy: false, isFailed: true, needsInput: false, hasUnreadReply: true),
            .failed,
            "failed wins over replyReady"
        )
        expectEqual(
            SidecarPillStatus.resolve(isBusy: false, isFailed: false, needsInput: false, hasUnreadReply: true),
            .replyReady,
            "replyReady shows when unread reply exists"
        )
        expectEqual(
            SidecarPillStatus.resolve(isBusy: false, isFailed: false, needsInput: false, hasUnreadReply: false),
            .idle,
            "idle when no active work or attention"
        )

        // Markdown sanitization & code-fence skipping for live capsule preview
        let md = """
        ```swift
        let hidden = true
        ```
        ## **Use** `SidecarWindowScene.id` in router
        Second line ignored
        """
        expectEqual(
            SidecarPillSnapshot.sanitizePreview(md, maxLength: 44),
            "Use SidecarWindowScene.id in router",
            "sanitizePreview skips code fences and strips light markdown"
        )
        expectEqual(
            SidecarPillSnapshot.sanitizePreview("   \n---\n\n- Check edge clamping   logic  ", maxLength: 16),
            "Check edge clam…",
            "sanitizePreview skips rules, strips bullets, collapses spaces, and truncates"
        )
        expectEqual(
            SidecarPillSnapshot.formatToolDetail(name: "read", path: "/Users/dev/Pie/PiCode/App/AppState.swift", command: nil, query: nil),
            "AppState.swift",
            "formatToolDetail extracts basename for file path"
        )
        expectEqual(
            SidecarPillSnapshot.formatToolDetail(name: "bash", path: nil, command: "xcodebuild test -scheme PiCode", query: nil),
            "xcodebuild test -scheme P…",
            "formatToolDetail truncates long shell command"
        )
        expectEqual(
            SidecarPillSnapshot.formatToolDetail(name: "grep", path: nil, command: nil, query: "SidecarPresentation"),
            "SidecarPresentation",
            "formatToolDetail surfaces search pattern"
        )
    }
}
