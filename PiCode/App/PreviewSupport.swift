//
//  PreviewSupport.swift
//  PiCode
//
//  Isolated, side-effect-free fixtures and container for Xcode SwiftUI Previews.
//  Never touches real UserDefaults, drafts, SQLite caches, or external harness
//  processes.
//

#if DEBUG
import Foundation
import SwiftUI

/// Hosts a previewed view with an isolated `AppState` and propagates live
/// appearance and locale changes inside Xcode Canvas.
struct PreviewHost<Content: View>: View {
    @State private var state: AppState
    private let content: (AppState) -> Content

    init(
        state: @autoclosure () -> AppState,
        @ViewBuilder content: @escaping (AppState) -> Content
    ) {
        _state = State(initialValue: state())
        self.content = content
    }

    private var previewLocale: Locale {
        switch state.preferences.language {
        case .english:
            return Locale(identifier: "en")
        case .simplifiedChinese:
            return Locale(identifier: "zh-Hans")
        case .system:
            return state.preferences.effectiveLocale
        }
    }

    var body: some View {
        content(state)
            .preferredColorScheme(state.preferences.appearance.colorScheme)
            .environment(\.locale, previewLocale)
            .onAppear {
                AppLocalization.setLanguage(state.preferences.language)
            }
            .onChange(of: state.preferences.language) { _, newLanguage in
                AppLocalization.setLanguage(newLanguage)
            }
    }
}

@MainActor
enum PreviewFixtures {
    static func makeAppState(
        language: AppLanguage = .simplifiedChinese,
        appearance: PreferencesStore.Appearance = .system,
        isSettingsPresented: Bool = false,
        settingsTab: SettingsTab = .general,
        isInspectorVisible: Bool = false
    ) -> AppState {
        let suiteName = "app.picode.preview.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-preview-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDirectory, withIntermediateDirectories: true)

        let preferences = PreferencesStore(defaults: defaults)
        preferences.appearance = appearance
        preferences.language = language
        preferences.showSidebar = true
        preferences.showInspector = isInspectorVisible
        preferences.showTerminal = false

        let drafts = DraftStore(fileURL: tempDirectory.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDirectory.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog)

        let piInstallation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "0.42.0",
            origin: "preview"
        )
        let claudeInstallation = HarnessInstallation(
            harnessID: .claudeCode,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/claude"),
            version: "2.1.14",
            origin: "preview"
        )
        let codexInstallation = HarnessInstallation(
            harnessID: .codex,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/codex"),
            version: "0.98.0",
            origin: "preview"
        )
        state.harnesses.installPreviewInstallations([
            .pi: piInstallation,
            .claudeCode: claudeInstallation,
            .codex: codexInstallation
        ])

        let piePath = CanonicalPath.of("/Users/preview/Projects/Pie")
        let gatewayPath = CanonicalPath.of("/Users/preview/Projects/api-gateway")
        let now = Date()

        let pieSession1 = SessionRef(
            id: "preview-pie-1",
            sessionId: "preview-pie-1",
            filePath: nil,
            name: language == .simplifiedChinese ? "优化侧边栏与多语言切换" : "Refine sidebar and live localization",
            cwd: piePath,
            createdAt: now.addingTimeInterval(-3600),
            updatedAt: now.addingTimeInterval(-120),
            messageCount: 4,
            firstUserMessage: language == .simplifiedChinese
                ? "帮我检查设置页切换语言时，侧边栏和对话区是否立即刷新。"
                : "Check whether sidebar and conversation refresh immediately when switching language in Settings.",
            isPinned: true,
            harnessID: .pi
        )
        let pieSession2 = SessionRef(
            id: "preview-pie-2",
            sessionId: "preview-pie-2",
            filePath: nil,
            name: language == .simplifiedChinese ? "升级 macOS 27 与 Swift 6" : "Upgrade to macOS 27 and Swift 6",
            cwd: piePath,
            createdAt: now.addingTimeInterval(-86_400),
            updatedAt: now.addingTimeInterval(-7_200),
            messageCount: 8,
            firstUserMessage: "Update MACOSX_DEPLOYMENT_TARGET to 27.0 and SWIFT_VERSION to 6.0.",
            isPinned: false,
            harnessID: .pi
        )
        let pieSession3 = SessionRef(
            id: "preview-pie-3",
            sessionId: "preview-pie-3",
            filePath: nil,
            name: language == .simplifiedChinese ? "修复滚动定位抖动" : "Fix transcript scroll anchor jump",
            cwd: piePath,
            createdAt: now.addingTimeInterval(-172_800),
            updatedAt: now.addingTimeInterval(-90_000),
            messageCount: 12,
            firstUserMessage: "Keep bottom anchor steady while streaming tool call cards.",
            isPinned: false,
            harnessID: .claudeCode
        )
        let gatewaySession1 = SessionRef(
            id: "preview-gw-1",
            sessionId: "preview-gw-1",
            filePath: nil,
            name: language == .simplifiedChinese ? "排查限流中间件延迟" : "Investigate rate-limiter latency spike",
            cwd: gatewayPath,
            createdAt: now.addingTimeInterval(-259_200),
            updatedAt: now.addingTimeInterval(-14_400),
            messageCount: 6,
            firstUserMessage: "Profile p99 latency on the token bucket middleware.",
            isPinned: false,
            harnessID: .codex
        )

        let projects: [ProjectGroup] = [
            ProjectGroup(
                id: piePath,
                path: piePath,
                name: "Pie",
                sessions: [pieSession1, pieSession2, pieSession3],
                isPinned: true,
                trustState: .trusted
            ),
            ProjectGroup(
                id: gatewayPath,
                path: gatewayPath,
                name: "api-gateway",
                sessions: [gatewaySession1],
                isPinned: false,
                trustState: .notRequired
            )
        ]

        let models = makePreviewModels()
        let activeModel = models.first

        let primaryController = PiSessionController(
            projectPath: piePath,
            sessionFile: nil,
            installation: piInstallation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        primaryController.configureForPreview(
            sessionName: pieSession1.name,
            sessionId: pieSession1.sessionId,
            connection: .connected,
            runtime: .idle,
            model: activeModel,
            availableModels: models,
            thinkingLevel: "medium",
            thinkingLevels: ["off", "low", "medium", "high"],
            items: makePrimaryTranscript(language: language, now: now),
            git: GitRepositoryState(
                isRepository: true,
                root: piePath,
                branch: "feat/platform-upgrade-and-localization",
                changes: [
                    GitFileChange(
                        path: "PiCode/Features/Settings/SettingsView.swift",
                        oldPath: nil,
                        status: .modified,
                        isStaged: false,
                        additions: 18,
                        deletions: 4
                    ),
                    GitFileChange(
                        path: "PiCode/App/PreviewSupport.swift",
                        oldPath: nil,
                        status: .added,
                        isStaged: false,
                        additions: 140,
                        deletions: 0
                    )
                ],
                lastUpdated: now
            ),
            recentFileChanges: [
                FileChange(
                    path: "PiCode/Features/Settings/SettingsView.swift",
                    kind: .modified,
                    additions: 18,
                    deletions: 4
                ),
                FileChange(
                    path: "PiCode/App/PreviewSupport.swift",
                    kind: .created,
                    additions: 140,
                    deletions: nil
                )
            ]
        )

        let secondaryController = PiSessionController(
            projectPath: piePath,
            sessionFile: nil,
            installation: piInstallation,
            preferences: preferences,
            drafts: drafts,
            harness: .descriptor(for: .pi)
        )
        secondaryController.configureForPreview(
            sessionName: pieSession2.name,
            sessionId: pieSession2.sessionId,
            connection: .connected,
            runtime: .idle,
            model: activeModel,
            availableModels: models,
            thinkingLevel: "high",
            thinkingLevels: ["off", "low", "medium", "high"],
            items: makeSecondaryTranscript(language: language, now: now)
        )

        state.configureForPreview(
            phase: .ready,
            activeHarness: .descriptor(for: .pi),
            projects: projects,
            expandedProjects: [piePath],
            selectedProjectPath: piePath,
            selectedSessionKey: pieSession1.controllerKey,
            controllers: [
                pieSession1.controllerKey: primaryController,
                pieSession2.controllerKey: secondaryController
            ]
        )
        state.isSettingsPresented = isSettingsPresented
        state.settingsTab = settingsTab
        state.isInspectorVisible = isInspectorVisible
        return state
    }

    private static func makePreviewModels() -> [PiModel] {
        let payloads: [JSONValue] = [
            .object([
                "id": .string("claude-sonnet-4-6"),
                "provider": .string("anthropic"),
                "name": .string("Claude Sonnet 4.6"),
                "reasoning": .bool(true),
                "thinking": .object(["efforts": .array([.string("low"), .string("medium"), .string("high")])]),
                "input": .array([.string("text"), .string("image")]),
                "contextWindow": .number(200_000)
            ]),
            .object([
                "id": .string("gpt-5.4"),
                "provider": .string("openai"),
                "name": .string("GPT-5.4"),
                "reasoning": .bool(true),
                "thinking": .object(["efforts": .array([.string("low"), .string("medium"), .string("high")])]),
                "input": .array([.string("text"), .string("image")]),
                "contextWindow": .number(256_000)
            ])
        ]
        return payloads.compactMap(PiModel.init(json:))
    }

    private static func makePrimaryTranscript(language: AppLanguage, now: Date) -> [TranscriptItem] {
        let isChinese = language == .simplifiedChinese
        let usage = PiUsage(json: .object([
            "input": .number(4_820),
            "output": .number(612),
            "cacheRead": .number(18_400),
            "totalTokens": .number(23_832),
            "cost": .object(["total": .number(0.024)])
        ]))

        return [
            TranscriptItem(
                id: "preview-user-1",
                kind: .user,
                text: isChinese
                    ? "帮我检查设置页切换语言时，侧边栏和对话区是否会立即刷新，并且不要打断正在运行的会话。"
                    : "Check whether switching languages in Settings updates the sidebar and transcript immediately without restarting active sessions.",
                timestamp: now.addingTimeInterval(-300)
            ),
            TranscriptItem(
                id: "preview-tool-1",
                kind: .toolCall,
                timestamp: now.addingTimeInterval(-285),
                toolCallId: "tool-read-1",
                toolName: "read",
                toolArguments: .object(["path": .string("PiCode/Features/Settings/SettingsView.swift")]),
                toolOutput: "struct SettingsView: View {\n    @Bindable var state: AppState\n    @Environment(\\.locale) private var locale\n}",
                toolStatus: .success,
                toolStartedAt: now.addingTimeInterval(-285),
                toolEndedAt: now.addingTimeInterval(-284.4)
            ),
            TranscriptItem(
                id: "preview-tool-2",
                kind: .toolCall,
                timestamp: now.addingTimeInterval(-280),
                toolCallId: "tool-bash-1",
                toolName: "bash",
                toolArguments: .object(["command": .string("xcodebuild -project PiCode.xcodeproj -scheme PiCode build")]),
                toolOutput: "** BUILD SUCCEEDED **",
                toolStatus: .success,
                toolStartedAt: now.addingTimeInterval(-280),
                toolEndedAt: now.addingTimeInterval(-276.2)
            ),
            TranscriptItem(
                id: "preview-assistant-1",
                kind: .assistant,
                text: isChinese
                    ? """
                    已确认热切换链路工作正常：

                    - `RootView` 与 `SettingsView` 都通过 `@Environment(\\.locale)` 订阅了 `state.preferences.effectiveLocale`。
                    - 非 SwiftUI 文案统一走 `L10n.string(...)`，并随 `AppLocalization.setLanguage(_:)` 即时更新。
                    - 根视图没有使用 `.id(language)` 重建，因此侧边栏宽度、Inspector 状态与运行中的子进程全部保持不变。

                    ```swift
                    #Preview("Workspace · 简体中文") {
                        PreviewHost(state: PreviewFixtures.makeAppState(language: .simplifiedChinese)) { state in
                            RootView(state: state)
                        }
                        .frame(width: 1280, height: 800)
                    }
                    ```
                    """
                    : """
                    Verified the live locale refresh pipeline end to end:

                    - Both `RootView` and `SettingsView` observe `@Environment(\\.locale)` driven by `state.preferences.effectiveLocale`.
                    - Non-SwiftUI surfaces resolve strings through `L10n.string(...)` backed by `AppLocalization.setLanguage(_:)`.
                    - The root hierarchy avoids `.id(language)` teardown, preserving sidebar widths, Inspector state, and running harness processes.

                    ```swift
                    #Preview("Workspace · English") {
                        PreviewHost(state: PreviewFixtures.makeAppState(language: .english)) { state in
                            RootView(state: state)
                        }
                        .frame(width: 1280, height: 800)
                    }
                    ```
                    """,
                timestamp: now.addingTimeInterval(-270),
                modelName: "Claude Sonnet 4.6",
                provider: "anthropic",
                usage: usage,
                stopReason: "end_turn"
            )
        ]
    }

    private static func makeSecondaryTranscript(language: AppLanguage, now: Date) -> [TranscriptItem] {
        let isChinese = language == .simplifiedChinese
        return [
            TranscriptItem(
                id: "preview-sec-user-1",
                kind: .user,
                text: isChinese
                    ? "把工程目标升级到 macOS 27.0 和 Swift 6.0，并验证所有编译告警清零。"
                    : "Upgrade the deployment target to macOS 27.0 and Swift 6.0 with zero compiler warnings.",
                timestamp: now.addingTimeInterval(-7_500)
            ),
            TranscriptItem(
                id: "preview-sec-assistant-1",
                kind: .assistant,
                text: isChinese
                    ? "已完成 `MACOSX_DEPLOYMENT_TARGET = 27.0`、`SWIFT_VERSION = 6.0` 升级，并清理了全部 Swift 6 严格并发告警。"
                    : "Upgraded `MACOSX_DEPLOYMENT_TARGET = 27.0` and `SWIFT_VERSION = 6.0`, and resolved all Swift 6 strict concurrency warnings.",
                timestamp: now.addingTimeInterval(-7_200),
                modelName: "Claude Sonnet 4.6",
                provider: "anthropic",
                stopReason: "end_turn"
            )
        ]
    }
}
#endif
