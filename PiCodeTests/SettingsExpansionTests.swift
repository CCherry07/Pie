//
//  SettingsExpansionTests.swift
//  PiCodeTests
//
//  Unit tests for the expanded Settings navigation, Appearance & Git preferences,
//  MCP / Skills / Native Plugins services, and PaletteCommand routing.
//

import XCTest
@testable import Pie

@MainActor
final class SettingsExpansionTests: XCTestCase {
    private func makeIsolatedAppState() -> (state: AppState, cleanup: () -> Void) {
        let suiteName = "app.picode.settingsexpansion.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName) ?? .standard
        defaults.removePersistentDomain(forName: suiteName)

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-settings-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)

        var openedScenes: [String] = []
        let router = AppSceneRouter(windowsProvider: { [] })
        router.registerOpenWindowHandler { id in openedScenes.append(id) }

        let preferences = PreferencesStore(defaults: defaults)
        let drafts = DraftStore(fileURL: tempDir.appendingPathComponent("drafts.json"))
        let catalog = SessionCatalogDatabase(url: tempDir.appendingPathComponent("sessions.db"))
        let state = AppState(preferences: preferences, drafts: drafts, catalog: catalog, sceneRouter: router)

        let cleanup = {
            defaults.removePersistentDomain(forName: suiteName)
            try? FileManager.default.removeItem(at: tempDir)
            _ = openedScenes
        }
        return (state, cleanup)
    }

    func testSettingsTabsCoverPersonalExtensionsIntegrationsAndCodingGroups() {
        XCTAssertEqual(SettingsTab.Group.allCases, [.personal, .extensions, .integrations, .coding])

        XCTAssertEqual(SettingsTab.general.group, .personal)
        XCTAssertEqual(SettingsTab.appearance.group, .personal)
        XCTAssertEqual(SettingsTab.composer.group, .personal)
        XCTAssertEqual(SettingsTab.shortcuts.group, .personal)

        XCTAssertEqual(SettingsTab.mcp.group, .extensions)
        XCTAssertEqual(SettingsTab.skills.group, .extensions)
        XCTAssertEqual(SettingsTab.plugins.group, .extensions)

        XCTAssertEqual(SettingsTab.pi.group, .integrations)
        XCTAssertEqual(SettingsTab.providers.group, .integrations)

        XCTAssertEqual(SettingsTab.git.group, .coding)
        XCTAssertEqual(SettingsTab.sessions.group, .coding)
    }

    func testPaletteCommandsMatchNewSettingsTabsInEnglish() {
        XCTAssertTrue(PaletteCommand.appearanceSettings.matches(query: "appearance"))
        XCTAssertTrue(PaletteCommand.mcpSettings.matches(query: "mcp"))
        XCTAssertTrue(PaletteCommand.skillsSettings.matches(query: "skills"))
        XCTAssertTrue(PaletteCommand.pluginsSettings.matches(query: "plugins"))
        XCTAssertTrue(PaletteCommand.gitSettings.matches(query: "git"))

        XCTAssertFalse(PaletteCommand.appearanceSettings.requiresSession)
        XCTAssertFalse(PaletteCommand.mcpSettings.requiresSession)
        XCTAssertFalse(PaletteCommand.skillsSettings.requiresSession)
        XCTAssertFalse(PaletteCommand.pluginsSettings.requiresSession)
        XCTAssertFalse(PaletteCommand.gitSettings.requiresSession)
    }

    func testOpenSettingsSwitchesSelectedTab() {
        let (state, cleanup) = makeIsolatedAppState()
        defer { cleanup() }

        for tab: SettingsTab in [.appearance, .mcp, .skills, .plugins, .git] {
            state.openSettings(tab: tab)
            XCTAssertEqual(state.settingsTab, tab)
        }
    }

    func testAppearanceAndGitPreferencesRoundtripAndRevisionBump() {
        let suiteName = "app.picode.settingsexpansion.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let prefs = PreferencesStore(defaults: defaults)
        let initialRevision = prefs.appearanceRevision
        prefs.readingFontSize = 16
        prefs.codeFontFamily = .menlo
        prefs.syntaxPalette = .catppuccin
        prefs.editorTabWidth = 2
        prefs.reduceTransparencyOverride = true
        prefs.transcriptDensity = .compact
        prefs.diffLayoutMode = DiffLayoutMode.split.rawValue
        prefs.diffIgnoreWhitespace = true
        prefs.diffShowRawHeaders = true
        prefs.inspectorTextWrap = false
        prefs.gitMaxDiffKB = 5120
        prefs.confirmBeforeRevertHunk = false
        prefs.persistAppearanceSettings()

        XCTAssertEqual(prefs.appearanceRevision, initialRevision + 1)

        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertEqual(reloaded.readingFontSize, 16)
        XCTAssertEqual(reloaded.codeFontFamily, .menlo)
        XCTAssertEqual(reloaded.syntaxPalette, .catppuccin)
        XCTAssertEqual(reloaded.editorTabWidth, 2)
        XCTAssertTrue(reloaded.reduceTransparencyOverride)
        XCTAssertEqual(reloaded.transcriptDensity, .compact)
        XCTAssertEqual(reloaded.diffLayoutMode, DiffLayoutMode.split.rawValue)
        XCTAssertTrue(reloaded.diffIgnoreWhitespace)
        XCTAssertTrue(reloaded.diffShowRawHeaders)
        XCTAssertFalse(reloaded.inspectorTextWrap)
        XCTAssertEqual(reloaded.gitMaxDiffKB, 5120)
        XCTAssertFalse(reloaded.confirmBeforeRevertHunk)

        reloaded.resetAppearanceDefaults()
        XCTAssertEqual(reloaded.readingFontSize, 14)
        XCTAssertEqual(reloaded.syntaxPalette, .standard)
        XCTAssertFalse(reloaded.reduceTransparencyOverride)
    }

    func testMCPArgvBuilderAndLiveJSONDecoding() throws {
        let draft = PiMCPService.ServerDraft(
            name: "demo",
            scope: .project,
            transportKind: .http,
            url: "https://mcp.example.com/v1",
            bearerTokenEnvVar: "DEMO_TOKEN",
            headersText: "X-Workspace=alpha",
            exposure: .direct,
            description: "Demo server"
        )
        let argv = try PiMCPService.addServerArguments(for: draft)
        XCTAssertEqual(argv.prefix(3), ["mcp", "add", "demo"])
        XCTAssertTrue(argv.contains("--local"))
        XCTAssertTrue(argv.contains("--url"))
        XCTAssertTrue(argv.contains("https://mcp.example.com/v1"))
        XCTAssertTrue(argv.contains("--bearer-token-env-var"))
        XCTAssertTrue(argv.contains("DEMO_TOKEN"))
        XCTAssertTrue(argv.contains("X-Workspace=alpha"))
        XCTAssertTrue(argv.contains("--exposure"))
        XCTAssertTrue(argv.contains("direct"))

        let json = """
        {
          "servers": [
            {
              "name": "demo",
              "scope": "project",
              "source": "/tmp/proj/.pi/mcp.json",
              "enabled": true,
              "exposure": "direct",
              "transport": "https://mcp.example.com/v1",
              "state": "connected",
              "tools": ["search", "fetch"],
              "resources": true
            }
          ],
          "errors": []
        }
        """
        let report = try PiMCPService.decodeInspectionJSON(Data(json.utf8))
        XCTAssertEqual(report.servers.count, 1)
        XCTAssertEqual(report.servers[0].state, .connected)
        XCTAssertEqual(report.servers[0].tools, ["search", "fetch"])
        XCTAssertTrue(report.servers[0].hasResources)
    }

    func testSkillsDiscoveryAndPluginListParsing() throws {
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-skills-xctest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }
        let agentDir = tempRoot.appendingPathComponent("agent", isDirectory: true)
        let homeDir = tempRoot.appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)

        let created = try PiSkillsService.createSkill(
            name: "PR Checklist",
            description: "Validate PRs before merge",
            instructions: "Run tests and lint.",
            disableModelInvocation: true,
            scope: .user,
            projectPath: nil,
            agentDirectory: agentDir
        )
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.path))

        let discovery = PiSkillsService.discover(
            projectPath: nil,
            projectTrusted: true,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        XCTAssertEqual(discovery.skills.count, 1)
        XCTAssertEqual(discovery.skills[0].name, "pr-checklist")
        XCTAssertFalse(discovery.skills[0].modelVisible)
        XCTAssertNil(discovery.skills[0].diagnostic)

        let plugins = PiPluginService.parseListOutput(
            "mem-wiki\t1.0.0\tfeature\tgithub:pi-rs/mem-wiki@v1.0.0\n",
            scope: .global
        )
        XCTAssertEqual(plugins.count, 1)
        XCTAssertEqual(plugins[0].pluginID, "mem-wiki")
        XCTAssertEqual(plugins[0].version, "1.0.0")
    }

    func testAgentModesServiceRoundtripPreservesOtherSettings() throws {
        let agentDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-modes-xctest-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: agentDir) }
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)

        let seed = #"{"packages":["demo"],"compaction":{"reserveTokens":2048},"retry":{"maxRetries":4}}"#
        try Data(seed.utf8).write(to: agentDir.appendingPathComponent("settings.json"))

        let custom = PiAgentModesService.Modes(
            steeringMode: "all",
            followUpMode: "one-at-a-time",
            autoCompactionEnabled: false,
            autoRetryEnabled: false
        )
        try PiAgentModesService.save(custom, agentDirectory: agentDir)

        let loaded = PiAgentModesService.load(agentDirectory: agentDir)
        XCTAssertEqual(loaded, custom)

        let data = try Data(contentsOf: agentDir.appendingPathComponent("settings.json"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(obj["packages"] as? [String], ["demo"])
        let compaction = try XCTUnwrap(obj["compaction"] as? [String: Any])
        let retry = try XCTUnwrap(obj["retry"] as? [String: Any])
        XCTAssertEqual(compaction["reserveTokens"] as? Int, 2048)
        XCTAssertEqual(compaction["enabled"] as? Bool, false)
        XCTAssertEqual(retry["maxRetries"] as? Int, 4)
        XCTAssertEqual(retry["enabled"] as? Bool, false)
    }

    func testInspectorUnpinnedReviewAndManualTerminalTabs() {
        let (state, cleanup) = makeIsolatedAppState()
        defer {
            state.terminalSessions.stopAll()
            cleanup()
        }

        let tempProject = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-inspector-proj-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: tempProject, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempProject) }
        let projectPath = CanonicalPath.of(tempProject.path)

        let installation = HarnessInstallation(
            harnessID: .pi,
            executableURL: URL(fileURLWithPath: "/usr/local/bin/pi"),
            version: "1.0.3",
            origin: "test"
        )
        state.harnesses.installPreviewInstallations([.pi: installation])

        let sessionRef = SessionRef(
            id: "inspector-test-1",
            sessionId: "inspector-test-1",
            filePath: nil,
            name: "Inspector Test",
            cwd: projectPath,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 0,
            firstUserMessage: nil,
            isPinned: false,
            harnessID: .pi
        )
        let project = ProjectGroup(
            id: projectPath,
            path: projectPath,
            name: "proj",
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
            preferences: state.preferences,
            drafts: state.drafts,
            harness: .descriptor(for: .pi)
        )
        controller.configureForPreview(sessionName: "Inspector Test", sessionId: "inspector-test-1", connection: .connected)
        let key = sessionRef.controllerKey
        state.configureForPreview(
            phase: .ready,
            projects: [project],
            expandedProjects: [projectPath],
            selectedProjectPath: projectPath,
            selectedSessionKey: key,
            controllers: [key: controller]
        )

        XCTAssertEqual(InspectorTab.pinnedTabs, [])
        XCTAssertNil(state.activeInspectorWorkspace.activeTab)
        XCTAssertTrue(state.activeInspectorWorkspace.openTabs.isEmpty)

        state.openReviewTab()
        XCTAssertTrue(state.isInspectorVisible)
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .changes)

        let terminalTabID = state.openTerminalTab()
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .terminal(id: terminalTabID))
        XCTAssertEqual(state.activeInspectorWorkspace.openTabs, [.changes, .terminal(id: terminalTabID)])

        state.closeInspectorTab(.terminal(id: terminalTabID))
        XCTAssertEqual(state.activeInspectorWorkspace.activeTab, .changes)
        XCTAssertNil(state.terminalSessions.existingSession(for: AppState.inspectorTerminalSessionKey(for: terminalTabID)))

        state.closeInspectorTab(.changes)
        XCTAssertNil(state.activeInspectorWorkspace.activeTab)
        XCTAssertTrue(state.activeInspectorWorkspace.openTabs.isEmpty)
    }
}
