//
//  PiCodeIOSTests.swift
//  PiCodeIOSTests
//
//  Verifies iOS app model deep-link handling, host/session route state,
//  in-app i18n bundle resolution (en / zh-Hans), desktop-matched permission &
//  reasoning styling models, and Markdown code-card parsing inside the iOS
//  Simulator host app.
//

import Foundation
import PieCore
import XCTest
@testable import PieIOS

@MainActor
final class PiCodeIOSTests: XCTestCase {
    private var savedLanguage: IOSAppLanguage = .system

    override func setUp() async throws {
        try await super.setUp()
        savedLanguage = IOSLocalization.currentLanguage
    }

    override func tearDown() async throws {
        IOSLocalization.setLanguage(savedLanguage)
        try await super.tearDown()
    }

    func testIncomingPiePairDeepLinkOpensPairingSheet() {
        let model = IOSAppModel()
        let url = URL(string: "pie-pair://v1?host=h1&code=654321&route=https%3A%2F%2Fmac.local%3A7432")!
        model.handleIncomingURL(url)
        XCTAssertTrue(model.isPairSheetPresented)
        XCTAssertEqual(model.pendingPairingURI, url.absoluteString)
    }

    func testUnrelatedURLSchemeIsIgnored() {
        let model = IOSAppModel()
        let url = URL(string: "https://example.com")!
        model.handleIncomingURL(url)
        XCTAssertFalse(model.isPairSheetPresented)
        XCTAssertNil(model.pendingPairingURI)
    }

    func testActiveSessionRouteIdentityUniquelyCombinesHostAndSession() {
        let routeA = ActiveRemoteSessionRoute(
            hostID: "host-a",
            sessionID: "sess-1",
            cwd: "/repo",
            profile: .interactive,
            title: "Demo"
        )
        let routeB = ActiveRemoteSessionRoute(
            hostID: "host-b",
            sessionID: "sess-1",
            cwd: "/repo",
            profile: .interactive,
            title: "Demo"
        )
        XCTAssertNotEqual(routeA.id, routeB.id)
    }

    // MARK: - Session Classification

    func testSessionStatusGroupsPrioritizeApprovalsAndRunning() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))!
        let startToday = calendar.startOfDay(for: now)
        let today = startToday.addingTimeInterval(3600)
        let yesterday = startToday.addingTimeInterval(-3600)
        let older = startToday.addingTimeInterval(-10 * 86400)

        let sessions = try decodeSessions([
            sessionJSON(id: "approval", cwd: "/repo-a", isRunning: true, pendingApprovals: 2, updatedAtMs: Int64(older.timeIntervalSince1970 * 1000)),
            sessionJSON(id: "running", cwd: "/repo-a", isRunning: true, pendingApprovals: 0, updatedAtMs: Int64(today.timeIntervalSince1970 * 1000)),
            sessionJSON(id: "today", cwd: "/repo-a", isRunning: false, updatedAtMs: Int64(today.timeIntervalSince1970 * 1000) - 1000),
            sessionJSON(id: "yesterday", cwd: "/repo-b", isRunning: false, updatedAtMs: Int64(yesterday.timeIntervalSince1970 * 1000)),
            sessionJSON(id: "older", cwd: "/repo-b", isRunning: false, updatedAtMs: Int64(older.timeIntervalSince1970 * 1000)),
        ])

        let groups = IOSSessionGrouper.groups(sessions, by: .status, now: now, calendar: calendar)
        XCTAssertEqual(groups.map(\.id), ["approval", "running", "today", "yesterday", "older"])
        XCTAssertEqual(groups[0].sessions.map(\.sessionId), ["approval"])
        XCTAssertEqual(groups[1].sessions.map(\.sessionId), ["running"])
        XCTAssertEqual(groups[2].sessions.map(\.sessionId), ["today"])
    }

    func testProjectAndDateGroupsUseWorkspaceAndRecency() throws {
        let calendar = Calendar(identifier: .gregorian)
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 12))!
        let startToday = calendar.startOfDay(for: now)
        let today = startToday.addingTimeInterval(3600)
        let older = startToday.addingTimeInterval(-10 * 86400)

        let sessions = try decodeSessions([
            sessionJSON(id: "old-a", cwd: "/repo-a", isRunning: false, updatedAtMs: Int64(older.timeIntervalSince1970 * 1000)),
            sessionJSON(id: "new-b", cwd: "/repo-b", isRunning: false, updatedAtMs: Int64(today.timeIntervalSince1970 * 1000)),
        ])

        let projectGroups = IOSSessionGrouper.groups(sessions, by: .project, now: now, calendar: calendar)
        XCTAssertEqual(projectGroups.map(\.title), ["repo-b", "repo-a"])
        XCTAssertEqual(projectGroups.map(\.sessions.count), [1, 1])

        let dateGroups = IOSSessionGrouper.groups(sessions, by: .date, now: now, calendar: calendar)
        XCTAssertEqual(dateGroups.map(\.id), ["today", "older"])
    }

    func testOpenSessionUsesResolvedTitleOverWorkspacePreset() throws {
        let model = IOSAppModel()
        let host = HostDescriptor(
            id: "h1",
            displayName: "Mac",
            hostname: "mac.local",
            os: "macos",
            arch: "arm64",
            serverVersion: "1.0.6",
            routes: [],
            capabilities: [.remoteTransport, .interactiveRPC],
            deviceId: "d1",
            deviceName: "iPhone",
            role: .owner,
            scopes: [.hostRead, .sessionRead, .sessionWrite]
        )
        let named = RemoteUnifiedSessionSummary(
            sessionId: "sess-named",
            profile: .interactive,
            cwd: "/repo/Pie",
            title: "Mobile i18n Support",
            firstUserMessage: "Add i18n",
            workspacePreset: "WorkspaceA",
            isRunning: false,
            inMemory: true,
            activeSubscribers: 1,
            pendingApprovals: 0,
            updatedAtMs: 1000
        )
        model.openSession(named, on: host)
        XCTAssertEqual(model.activeSessionRoute?.title, "Mobile i18n Support")

        let unnamed = RemoteUnifiedSessionSummary(
            sessionId: "sess-prompt",
            profile: .interactive,
            cwd: "/repo/Pie",
            firstUserMessage: "Fix session list titles",
            workspacePreset: "WorkspaceA",
            isRunning: false,
            inMemory: false,
            activeSubscribers: 0,
            pendingApprovals: 0,
            updatedAtMs: 1000
        )
        model.openSession(unnamed, on: host)
        XCTAssertEqual(model.activeSessionRoute?.title, "Fix session list titles")
    }

    private func decodeSessions(_ values: [[String: Any]]) throws -> [RemoteUnifiedSessionSummary] {
        let data = try JSONSerialization.data(withJSONObject: ["sessions": values])
        return try JSONDecoder().decode(RemoteSessionsResponse.self, from: data).sessions
    }

    private func sessionJSON(
        id: String,
        cwd: String,
        isRunning: Bool,
        pendingApprovals: Int = 0,
        updatedAtMs: Int64
    ) -> [String: Any] {
        [
            "sessionId": id,
            "profile": "interactive",
            "cwd": cwd,
            "isRunning": isRunning,
            "inMemory": false,
            "activeSubscribers": 0,
            "pendingApprovals": pendingApprovals,
            "updatedAtMs": updatedAtMs,
        ]
    }

    // MARK: - i18n & Preferences

    func testLocalizationResolvesEnglishAndSimplifiedChineseFromAppBundle() {
        let en = Locale(identifier: "en")
        let zh = Locale(identifier: "zh-Hans")

        XCTAssertEqual(IOSL10n.string("Sessions", locale: en), "Sessions")
        XCTAssertEqual(IOSL10n.string("Sessions", locale: zh), "会话")

        XCTAssertEqual(IOSL10n.string("Approvals", locale: zh), "审批")
        XCTAssertEqual(IOSL10n.string("Hosts", locale: zh), "主机")
        XCTAssertEqual(
            IOSL10n.string("Ask anything, @ to mention, / for actions", locale: zh),
            "想做什么都可以，@ 引用文件，/ 触发指令"
        )
        XCTAssertEqual(
            IOSL10n.string("Steer Pi, or queue a follow-up…", locale: zh),
            "中途引导 Pi，或输入排队追问…"
        )
        XCTAssertEqual(IOSL10n.string("Permission Mode", locale: zh), "权限模式")
        XCTAssertEqual(IOSL10n.string("Reasoning effort", locale: zh), "思考深度")
        XCTAssertEqual(IOSL10n.string("Tool permission request", locale: zh), "工具权限请求")
        XCTAssertEqual(IOSL10n.string("Jump to latest", locale: zh), "跳至最新")

        // Verify interpolated format specifiers match compiled String Catalog.
        let seq: UInt64 = 42
        let host = "MacBook"
        XCTAssertEqual(
            IOSL10n.string("\(host) · Live (#\(seq))", locale: zh),
            "MacBook · 在线 (#42)"
        )
        XCTAssertEqual(
            IOSL10n.string("Sessions (\(3))", locale: zh),
            "会话（3）"
        )
        XCTAssertEqual(
            IOSL10n.string("What should we build in \("Pie")?", locale: zh),
            "要在 Pie 里做些什么？"
        )
    }

    func testAppModelLanguageAndAppearancePersistence() {
        let suiteName = "com.pi-rs.pieios.tests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = IOSAppModel(defaults: defaults)
        XCTAssertEqual(model.language, .system)
        XCTAssertEqual(model.appearance, .system)
        XCTAssertNil(model.resolvedColorScheme)

        model.language = .simplifiedChinese
        XCTAssertEqual(model.effectiveLocale.identifier, "zh-Hans")
        XCTAssertEqual(IOSLocalization.effectiveLocale.identifier, "zh-Hans")
        XCTAssertEqual("high".iosLocalizedReasoningEffort, "高")
        XCTAssertEqual(IOSPermissionMode.plan.title, "规划模式")

        model.language = .english
        XCTAssertEqual(model.effectiveLocale.identifier, "en")
        XCTAssertEqual("high".iosLocalizedReasoningEffort, "High")
        XCTAssertEqual(IOSPermissionMode.plan.title, "Plan Mode")

        model.appearance = .dark
        XCTAssertEqual(model.resolvedColorScheme, .dark)

        // Reloading from the same UserDefaults restores both preferences.
        let reloaded = IOSAppModel(defaults: defaults)
        XCTAssertEqual(reloaded.language, .english)
        XCTAssertEqual(reloaded.appearance, .dark)
        XCTAssertEqual(reloaded.thinkingDisplayMode, .summary)

        reloaded.thinkingDisplayMode = .expanded
        XCTAssertEqual(IOSAppModel(defaults: defaults).thinkingDisplayMode, .expanded)
        reloaded.thinkingDisplayMode = .hidden
        XCTAssertEqual(IOSAppModel(defaults: defaults).thinkingDisplayMode, .hidden)
    }

    func testThinkingProcessLocalizationResolvesInSimplifiedChinese() {
        let zh = Locale(identifier: "zh-Hans")
        XCTAssertEqual(IOSL10n.string("Thinking Process", locale: zh), "思考过程")
        XCTAssertEqual(IOSL10n.string("Folded Summary", locale: zh), "摘要折叠")
        XCTAssertEqual(IOSL10n.string("\(5) steps", locale: zh), "5 步")
        XCTAssertEqual(IOSL10n.string("\(3) reads", locale: zh), "读取 3 个文件")
        XCTAssertEqual(IOSL10n.string("Thought", locale: zh), "思考过程")
    }

    func testResolveSystemLocaleMatchesPreferredLanguages() {
        XCTAssertEqual(
            IOSLocalization.resolveSystemLocale(preferredLanguages: ["zh-Hans-CN"]).identifier,
            "zh-Hans"
        )
        XCTAssertEqual(
            IOSLocalization.resolveSystemLocale(preferredLanguages: ["en-US"]).identifier,
            "en"
        )
        XCTAssertEqual(
            IOSLocalization.resolveSystemLocale(preferredLanguages: ["ja-JP", "zh-Hans-CN"]).identifier,
            "zh-Hans"
        )
    }

    // MARK: - Desktop-Matched Composer Models & Markdown

    func testPermissionModeWireParsingAndRiskOrdering() {
        XCTAssertEqual(
            IOSPermissionMode.popoverRiskOrder,
            [.plan, .dontAsk, .default, .acceptEdits, .auto, .bypass]
        )
        XCTAssertEqual(IOSPermissionMode(wireValue: "accept-edits"), .acceptEdits)
        XCTAssertEqual(IOSPermissionMode(wireValue: "accept_edits"), .acceptEdits)
        XCTAssertEqual(IOSPermissionMode(wireValue: "dont_ask"), .dontAsk)
        XCTAssertEqual(IOSPermissionMode(wireValue: "bypass-permissions"), .bypass)
        XCTAssertEqual(IOSPermissionMode(wireValue: "unknown-future-mode"), .default)
        XCTAssertEqual(IOSPermissionMode.plan.riskLevel, 0)
        XCTAssertEqual(IOSPermissionMode.bypass.riskLevel, 4)
    }

    func testReasoningEffortVisualStyleTiersMatchDesktop() {
        XCTAssertEqual(IOSReasoningEffortVisualStyle.resolve(for: "off").tier, 0)
        XCTAssertFalse(IOSReasoningEffortVisualStyle.resolve(for: "off").isActive)
        XCTAssertEqual(IOSReasoningEffortVisualStyle.resolve(for: "minimal").tier, 1)
        XCTAssertEqual(IOSReasoningEffortVisualStyle.resolve(for: "low").litBars, 1)
        XCTAssertEqual(IOSReasoningEffortVisualStyle.resolve(for: "medium").tier, 2)
        XCTAssertEqual(IOSReasoningEffortVisualStyle.resolve(for: "high").tier, 3)
        XCTAssertEqual(IOSReasoningEffortVisualStyle.resolve(for: "xhigh").tier, 4)
        XCTAssertTrue(IOSReasoningEffortVisualStyle.resolve(for: "xhigh").isPeak)
        XCTAssertTrue(IOSReasoningEffortVisualStyle.resolve(for: "max").isPeak)
    }

    func testMarkdownBlockParserSplitsFencedCodeCardsAndStreamingFence() {
        let sample = """
        Here is a fix:

        ```swift
        let answer = 42
        print(answer)
        ```

        And a streaming tail:

        ```rust
        fn main() {
        """
        let blocks = IOSMarkdownBlock.parse(sample)
        XCTAssertEqual(blocks.count, 4)
        XCTAssertEqual(blocks[0], .prose("Here is a fix:\n"))
        XCTAssertEqual(blocks[1], .code(language: "swift", code: "let answer = 42\nprint(answer)"))
        XCTAssertEqual(blocks[2], .prose("\nAnd a streaming tail:\n"))
        XCTAssertEqual(blocks[3], .code(language: "rust", code: "fn main() {"))
    }

    func testRichMarkdownParserHandlesHeadingsListsTablesQuotesAndCode() {
        let md = """
        ## Summary

        Here is a paragraph with `inlineCode` and **bold**.

        - First item
          - Nested child
        - [x] Done task
        - [ ] Open task

        1. Ordered one
        2. Ordered two

        > [!WARNING]
        > Be careful with `rm -rf`.

        | File | Status | Lines |
        | :--- | :---: | ---: |
        | `ws.rs` | Fixed | 42 |

        ---

        ```swift
        let x = 1
        ```
        """

        let blocks = IOSRichMarkdownParser.parse(md)
        XCTAssertEqual(blocks.count, 8)
        XCTAssertEqual(blocks[0], .heading(level: 2, text: "Summary"))
        XCTAssertEqual(blocks[1], .paragraph("Here is a paragraph with `inlineCode` and **bold**."))

        if case .list(let bullets) = blocks[2] {
            XCTAssertEqual(bullets.count, 4)
            XCTAssertEqual(bullets[0], IOSMarkdownListItem(indentLevel: 0, marker: .bullet, text: "First item"))
            XCTAssertEqual(bullets[1], IOSMarkdownListItem(indentLevel: 1, marker: .bullet, text: "Nested child"))
            XCTAssertEqual(bullets[2], IOSMarkdownListItem(indentLevel: 0, marker: .task(checked: true), text: "Done task"))
            XCTAssertEqual(bullets[3], IOSMarkdownListItem(indentLevel: 0, marker: .task(checked: false), text: "Open task"))
        } else {
            XCTFail("Expected bullet/task list block")
        }

        if case .list(let ordered) = blocks[3] {
            XCTAssertEqual(ordered.map(\.marker), [.ordered("1."), .ordered("2.")])
        } else {
            XCTFail("Expected ordered list block")
        }

        if case .blockquote(let alert, let inner) = blocks[4] {
            XCTAssertEqual(alert, .warning)
            XCTAssertEqual(inner, [.paragraph("Be careful with `rm -rf`.")])
        } else {
            XCTFail("Expected warning alert blockquote")
        }

        if case .table(let headers, let alignments, let rows) = blocks[5] {
            XCTAssertEqual(headers, ["File", "Status", "Lines"])
            XCTAssertEqual(alignments, [.leading, .center, .trailing])
            XCTAssertEqual(rows, [["`ws.rs`", "Fixed", "42"]])
        } else {
            XCTFail("Expected GFM table block")
        }

        XCTAssertEqual(blocks[6], .thematicBreak)
        XCTAssertEqual(blocks[7], .code(language: "swift", code: "let x = 1"))
    }

    func testSpeechTextMergerAndDictationPreferences() {
        XCTAssertEqual(IOSSpeechTextMerger.merge(prefix: "", spoken: "帮我检查一下"), "帮我检查一下")
        XCTAssertEqual(IOSSpeechTextMerger.merge(prefix: "帮我看看", spoken: "这个报错"), "帮我看看这个报错")
        XCTAssertEqual(IOSSpeechTextMerger.merge(prefix: "Fix the", spoken: "composer layout"), "Fix the composer layout")
        XCTAssertEqual(IOSSpeechTextMerger.merge(prefix: "Hello.", spoken: "World"), "Hello. World")

        let suiteName = "com.pi-rs.pieios.speech.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let model = IOSAppModel(defaults: defaults)
        XCTAssertEqual(model.dictationLocale, .auto)
        XCTAssertTrue(model.dictationPreferOnDevice)

        model.dictationLocale = .zhCN
        model.dictationPreferOnDevice = false
        let reloaded = IOSAppModel(defaults: defaults)
        XCTAssertEqual(reloaded.dictationLocale, .zhCN)
        XCTAssertFalse(reloaded.dictationPreferOnDevice)
    }
}
