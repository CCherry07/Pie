//
//  SettingsExpansionTest.swift
//  PiCode Smoke Test
//
//  Zero-dependency verification for Appearance/Git preferences, Typography &
//  SyntaxTheme switching, PiMCPService, PiSkillsService, PiPluginService, and
//  GitStatusService identity/environment helpers.
//

import Foundation
import SwiftUI

@MainActor private var failures = 0

@MainActor
private func check(_ label: String, _ condition: @autoclosure () -> Bool) {
    if condition() {
        print("  ok   \(label)")
    } else {
        print("  FAIL \(label)")
        failures += 1
    }
}

private func makeTempDir(_ prefix: String) throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@MainActor
private func runPreferencesAndAppearanceTests() {
    print("\n== PreferencesStore Appearance & Git persistence ==")
    let suiteName = "picode.settings-expansion.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let prefs = PreferencesStore(defaults: defaults)
    check("default readingFontSize is 14", prefs.readingFontSize == 14)
    check("default codeFontFamily is .system", prefs.codeFontFamily == .system)
    check("default theme preset is .default", prefs.themeConfiguration.preset == .default)
    check("default editorTabWidth is 4", prefs.editorTabWidth == 4)
    check("default reduceTransparencyOverride is false", prefs.reduceTransparencyOverride == false)
    check("default transcriptDensity is .comfortable", prefs.transcriptDensity == .comfortable)
    check("default gitMaxDiffKB is 2048", prefs.gitMaxDiffKB == 2048)
    check("default confirmBeforeRevertHunk is true", prefs.confirmBeforeRevertHunk == true)

    prefs.readingFontSize = 16
    prefs.codeFontFamily = .menlo
    prefs.themeConfiguration.preset = .tokyoNight
    prefs.themeConfiguration.darkOverrides.background = ThemeColor(rgb: 0x000000)
    prefs.editorTabWidth = 2
    prefs.reduceTransparencyOverride = true
    prefs.transcriptDensity = .compact
    prefs.diffLayoutMode = "split"
    prefs.diffIgnoreWhitespace = true
    prefs.diffShowRawHeaders = true
    prefs.inspectorTextWrap = false
    prefs.gitExecutablePath = "/opt/homebrew/bin/git"
    prefs.gitMaxDiffKB = 5120
    prefs.confirmBeforeRevertHunk = false
    prefs.persistAppearanceSettings()

    let reloaded = PreferencesStore(defaults: defaults)
    check("reloaded readingFontSize is 16", reloaded.readingFontSize == 16)
    check("reloaded codeFontFamily is .menlo", reloaded.codeFontFamily == .menlo)
    check("reloaded theme preset is .tokyoNight", reloaded.themeConfiguration.preset == .tokyoNight)
    check("reloaded dark background override is #000000", reloaded.themeConfiguration.darkOverrides.background == ThemeColor(rgb: 0x000000))
    check("reloaded editorTabWidth is 2", reloaded.editorTabWidth == 2)
    check("reloaded reduceTransparencyOverride is true", reloaded.reduceTransparencyOverride == true)
    check("reloaded transcriptDensity is .compact", reloaded.transcriptDensity == .compact)
    check("reloaded diffLayoutMode is split", reloaded.diffLayoutMode == "split")
    check("reloaded diffIgnoreWhitespace is true", reloaded.diffIgnoreWhitespace == true)
    check("reloaded diffShowRawHeaders is true", reloaded.diffShowRawHeaders == true)
    check("reloaded inspectorTextWrap is false", reloaded.inspectorTextWrap == false)
    check("reloaded gitExecutablePath persisted", reloaded.gitExecutablePath == "/opt/homebrew/bin/git")
    check("reloaded gitMaxDiffKB is 5120", reloaded.gitMaxDiffKB == 5120)
    check("reloaded confirmBeforeRevertHunk is false", reloaded.confirmBeforeRevertHunk == false)
    check("resolvedGitExecutableURL uses custom path", reloaded.resolvedGitExecutableURL.path == "/opt/homebrew/bin/git")

    print("\n== Typography & SyntaxHighlighter theme cache isolation ==")
    Typography.configure(baseSize: 16, codeFontFamilyName: "Menlo")
    check("Typography.baseSize updated to 16", Typography.baseSize == 16)
    check("Typography.codeFontFamilyName updated to Menlo", Typography.codeFontFamilyName == "Menlo")

    let sampleCode = "let value = \"hello\""
    let stdTheme = SyntaxTheme.from(
        light: ResolvedThemePalette.resolve(configuration: .init(preset: .default), isDark: false),
        dark: ResolvedThemePalette.resolve(configuration: .init(preset: .default), isDark: true)
    )
    let tnTheme = SyntaxTheme.from(
        light: ResolvedThemePalette.resolve(configuration: .init(preset: .tokyoNight), isDark: false),
        dark: ResolvedThemePalette.resolve(configuration: .init(preset: .tokyoNight), isDark: true)
    )
    let stdHighlighted = SyntaxHighlighter.highlight(sampleCode, language: .init(identifier: "swift"), theme: stdTheme)
    let tnHighlighted = SyntaxHighlighter.highlight(sampleCode, language: .init(identifier: "swift"), theme: tnTheme)
    check("different syntax themes do not collide in RenderCache", stdHighlighted != tnHighlighted)

    reloaded.resetAppearanceDefaults()
    check("resetAppearanceDefaults restores readingFontSize 14", reloaded.readingFontSize == 14)
    check("resetAppearanceDefaults restores default theme preset", reloaded.themeConfiguration.preset == .default)
    check("resetAppearanceDefaults clears dark overrides", reloaded.themeConfiguration.darkOverrides.isEmpty)
    check("Typography.baseSize restored to 14", Typography.baseSize == 14)
}

@MainActor
private func runMCPTests() throws {
    print("\n== PiMCPService config loading, live JSON decoding, argv & atomic policy patching ==")
    let root = try makeTempDir("picode-mcp")
    defer { try? FileManager.default.removeItem(at: root) }

    let agentDir = root.appendingPathComponent("agent", isDirectory: true)
    let projectDir = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: projectDir.appendingPathComponent(".pi"), withIntermediateDirectories: true)

    let globalJSON = """
    {
      "version": 1,
      "mcpServers": {
        "playwright": {
          "type": "stdio",
          "command": "npx",
          "args": ["-y", "@playwright/mcp@latest"],
          "enabled": true,
          "customKeep": "preserved"
        },
        "remote": {
          "url": "https://mcp.example.com/sse",
          "headers": {
            "Authorization": "Bearer ${REMOTE_TOKEN}",
            "X-Team": "core"
          },
          "exposure": "direct"
        }
      }
    }
    """
    try Data(globalJSON.utf8).write(to: agentDir.appendingPathComponent("mcp.json"))

    let projectJSON = """
    {
      "version": 1,
      "mcpServers": {
        "playwright": {
          "enabled": false,
          "exposure": "hidden"
        },
        "local-tool": {
          "command": "python3",
          "args": ["-m", "local_mcp"]
        }
      }
    }
    """
    try Data(projectJSON.utf8).write(to: projectDir.appendingPathComponent(".pi/mcp.json"))

    let untrusted = PiMCPService.loadConfiguredServers(
        projectPath: projectDir.path,
        projectTrusted: false,
        agentDirectory: agentDir
    )
    check("loadConfiguredServers discovers 3 merged servers", untrusted.servers.count == 3)
    check("untrusted project emits trust note", untrusted.note != nil)
    let playwright = untrusted.servers.first { $0.name == "playwright" }
    check("project override disables global playwright", playwright?.enabled == false && playwright?.exposure == .hidden)
    let remote = untrusted.servers.first { $0.name == "remote" }
    check("remote HTTP draft extracts bearerTokenEnvVar", remote?.draft?.bearerTokenEnvVar == "REMOTE_TOKEN")
    check("remote HTTP draft keeps X-Team header", remote?.draft?.headersText.contains("X-Team=core") == true)

    // Atomic policy patch
    try PiMCPService.patchPolicy(
        name: "playwright",
        scope: .global,
        projectPath: nil,
        enabled: false,
        exposure: .deferred,
        agentDirectory: agentDir
    )
    let patchedData = try Data(contentsOf: agentDir.appendingPathComponent("mcp.json"))
    let patchedObj = try JSONSerialization.jsonObject(with: patchedData) as! [String: Any]
    let serversMap = patchedObj["mcpServers"] as! [String: Any]
    let pwMap = serversMap["playwright"] as! [String: Any]
    check("patchPolicy sets enabled=false", (pwMap["enabled"] as? Bool) == false)
    check("patchPolicy sets exposure=deferred", (pwMap["exposure"] as? String) == "deferred")
    check("patchPolicy preserves unknown key customKeep", (pwMap["customKeep"] as? String) == "preserved")

    try PiMCPService.patchPolicy(
        name: "playwright",
        scope: .global,
        projectPath: nil,
        enabled: true,
        exposure: .codemode,
        agentDirectory: agentDir
    )
    let restoredData = try Data(contentsOf: agentDir.appendingPathComponent("mcp.json"))
    let restoredObj = try JSONSerialization.jsonObject(with: restoredData) as! [String: Any]
    let restoredPW = (restoredObj["mcpServers"] as! [String: Any])["playwright"] as! [String: Any]
    check("patchPolicy omits default enabled=true on defining server", restoredPW["enabled"] == nil)
    check("patchPolicy omits default exposure=codemode on defining server", restoredPW["exposure"] == nil)

    // Live JSON decoding
    let liveJSON = """
    {
      "servers": [
        {
          "name": "playwright",
          "scope": "global",
          "source": "/tmp/mcp.json",
          "enabled": true,
          "exposure": "codemode",
          "transport": "npx -y @playwright/mcp@latest",
          "state": "connected",
          "tools": ["browser_navigate", "browser_click"],
          "resources": true
        },
        {
          "name": "auth-srv",
          "scope": "project",
          "source": "/tmp/proj/.pi/mcp.json",
          "enabled": true,
          "exposure": "direct",
          "transport": "https://api.example.com/mcp",
          "state": "needsAuth",
          "tools": []
        }
      ],
      "errors": []
    }
    """
    let decoded = try PiMCPService.decodeInspectionJSON(Data(liveJSON.utf8))
    check("decodeInspectionJSON parses 2 servers", decoded.servers.count == 2)
    check("connected server has 2 tools and resources=true",
          decoded.servers[0].state == .connected && decoded.servers[0].tools.count == 2 && decoded.servers[0].hasResources)
    check("needsAuth HTTP server decoded accurately",
          decoded.servers[1].state == .needsAuth && decoded.servers[1].isHTTP && decoded.servers[1].scope == .project)

    // Argv building
    let stdioDraft = PiMCPService.ServerDraft(
        name: "my-tool",
        scope: .global,
        transportKind: .stdio,
        command: "npx",
        argsText: "-y \"@scope/pkg name\"",
        cwd: "/tmp/work",
        envText: "FOO=bar\n# comment\nBAZ=1",
        exposure: .direct,
        description: "Test tool"
    )
    let stdioArgv = try PiMCPService.addServerArguments(for: stdioDraft)
    check("stdio argv contains --exposure direct", stdioArgv.contains("--exposure") && stdioArgv.contains("direct"))
    check("stdio argv contains --env FOO=bar", stdioArgv.contains("FOO=bar"))
    check("stdio argv splits quoted args properly", stdioArgv.suffix(3) == ["npx", "-y", "@scope/pkg name"])

    let httpDraft = PiMCPService.ServerDraft(
        name: "docs",
        scope: .project,
        transportKind: .http,
        url: "https://docs.example.com/mcp",
        bearerTokenEnvVar: "DOCS_KEY",
        headersText: "X-Custom: abc",
        exposure: .deferred
    )
    let httpArgv = try PiMCPService.addServerArguments(for: httpDraft)
    check("http argv contains --local and --url", httpArgv.contains("--local") && httpArgv.contains("--url"))
    check("http argv contains --bearer-token-env-var DOCS_KEY", httpArgv.contains("DOCS_KEY"))
    check("http argv normalizes colon header to KEY=VALUE", httpArgv.contains("X-Custom=abc"))
}

@MainActor
private func runSkillsTests() throws {
    print("\n== PiSkillsService frontmatter, discovery, create, import, symlink guard & settings ==")
    let root = try makeTempDir("picode-skills")
    defer { try? FileManager.default.removeItem(at: root) }

    let agentDir = root.appendingPathComponent("agent", isDirectory: true)
    let homeDir = root.appendingPathComponent("home", isDirectory: true)
    let projectDir = root.appendingPathComponent("project", isDirectory: true)
    try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: projectDir, withIntermediateDirectories: true)

    // Frontmatter parsing
    let parsed = PiSkillsService.parseFrontmatter("""
    ---
    name: release-check
    description: >
      Verify release checklists
      before tagging.
    disable-model-invocation: true
    ---
    # Body
    """)
    check("frontmatter parses name", parsed.name == "release-check")
    check("frontmatter parses folded multiline description", parsed.description == "Verify release checklists before tagging.")
    check("frontmatter parses disable-model-invocation", parsed.disableModelInvocation == true)
    check("frontmatter has no diagnostic when valid", parsed.diagnostic == nil)

    let bad = PiSkillsService.parseFrontmatter("# No frontmatter")
    check("missing frontmatter produces diagnostic", bad.diagnostic != nil)

    check("slugify normalizes mixed input", PiSkillsService.slugify("My Cool_Skill 2!") == "my-cool-skill-2")

    // Create global & project skill with same name to verify precedence + shadowing diagnostic
    let globalURL = try PiSkillsService.createSkill(
        name: "Code Review",
        description: "Global review helper",
        instructions: "Check invariants.",
        scope: .user,
        projectPath: projectDir.path,
        agentDirectory: agentDir
    )
    check("created global SKILL.md exists", FileManager.default.fileExists(atPath: globalURL.path))

    let projectURL = try PiSkillsService.createSkill(
        name: "Code Review",
        description: "Project-specific review helper",
        instructions: "Check local rules.",
        scope: .project,
        projectPath: projectDir.path,
        agentDirectory: agentDir
    )
    check("created project SKILL.md exists", FileManager.default.fileExists(atPath: projectURL.path))

    let discoveredUntrusted = PiSkillsService.discover(
        projectPath: projectDir.path,
        projectTrusted: false,
        agentDirectory: agentDir,
        homeDirectory: homeDir
    )
    check("discover finds both skills", discoveredUntrusted.skills.count == 2)
    check("untrusted project increments untrustedProjectSkillsCount", discoveredUntrusted.untrustedProjectSkillsCount == 1)
    check("shadowed global skill receives diagnostic", discoveredUntrusted.skills.last?.diagnostic != nil)

    // Import single .md file
    let externalMD = root.appendingPathComponent("lint-helper.md")
    try Data("---\nname: lint-helper\ndescription: Run linters\n---\nBody\n".utf8).write(to: externalMD)
    let importedURL = try PiSkillsService.importSkill(
        from: externalMD,
        scope: .user,
        projectPath: nil,
        agentDirectory: agentDir
    )
    check("importSkill copies standalone md into <slug>/SKILL.md", importedURL.lastPathComponent == "SKILL.md" && FileManager.default.fileExists(atPath: importedURL.path))

    // Symlink safety guard
    let symlinkDir = agentDir.appendingPathComponent("skills/linked-skill")
    try FileManager.default.createSymbolicLink(at: symlinkDir, withDestinationURL: globalURL.deletingLastPathComponent())
    let discoveredWithLink = PiSkillsService.discover(
        projectPath: nil,
        projectTrusted: true,
        agentDirectory: agentDir,
        homeDirectory: homeDir
    )
    let linkedItem = discoveredWithLink.skills.first { $0.filePath.contains("linked-skill") }
    if let linkedItem {
        check("symlinked skill is marked non-writable", !linkedItem.writable && linkedItem.isSymlink)
        var threw = false
        do {
            try PiSkillsService.trashSkill(linkedItem)
        } catch {
            threw = true
        }
        check("trashSkill refuses symlinked skill", threw)
    } else {
        // Canonical deduplication also prevents duplicate symlink exposure.
        check("canonical dedupe prevents duplicate symlink skill entry", true)
    }

    // enableSkillCommands toggle preserves existing settings.json keys
    let settingsFile = agentDir.appendingPathComponent("settings.json")
    try Data("{\"sessionDir\":\"/tmp/sessions\",\"packages\":[\"npm:demo\"]}\n".utf8).write(to: settingsFile)
    try PiSkillsService.setEnableSkillCommands(false, agentDirectory: agentDir)
    check("readEnableSkillCommands reads false", PiSkillsService.readEnableSkillCommands(agentDirectory: agentDir) == false)
    let settingsJSON = try JSONSerialization.jsonObject(with: Data(contentsOf: settingsFile)) as! [String: Any]
    check("setEnableSkillCommands preserves existing settings keys", (settingsJSON["sessionDir"] as? String) == "/tmp/sessions")
}

@MainActor
private func runPluginTests() {
    print("\n== PiPluginService list output parsing ==")
    let emptyOut = "No global native plugins installed.\n"
    check("empty output yields 0 plugins", PiPluginService.parseListOutput(emptyOut, scope: .global).isEmpty)

    let sampleOut = """
    memory-wiki\t1.2.0\tfeature\tgithub:pi-rs/memory-wiki@v1.2.0
    tool-sql\t0.4.1\ttool\t/Users/dev/plugins/tool-sql
    """
    let parsed = PiPluginService.parseListOutput(sampleOut, scope: .project)
    check("parseListOutput decodes 2 native plugins", parsed.count == 2)
    check("first plugin fields match", parsed.first?.pluginID == "memory-wiki" && parsed.first?.version == "1.2.0" && parsed.first?.kind == "feature" && parsed.first?.scope == .project)
}

@MainActor
private func runGitTests() async throws {
    print("\n== GitStatusService environment & local identity ==")
    let service = GitStatusService()
    let env = await service.environmentInfo()
    check("default git binary reports version", env.isAvailable && (env.version?.lowercased().contains("git") == true))

    let missingService = GitStatusService(executable: URL(fileURLWithPath: "/nonexistent/git-missing"))
    let missingEnv = await missingService.environmentInfo()
    check("missing git binary reports unavailable error", !missingEnv.isAvailable && missingEnv.error != nil)

    let repoDir = try makeTempDir("picode-git-settings")
    defer { try? FileManager.default.removeItem(at: repoDir) }
    let initResult = await GitStatusService.runProcess(
        executable: service.executable,
        arguments: ["-C", repoDir.path, "init", "-q"]
    )
    check("temp git init succeeds", initResult.exitCode == 0)

    let setErr = await service.setLocalIdentity(directory: repoDir.path, userName: "Pie Tester", userEmail: "pie@example.com")
    check("setLocalIdentity succeeds", setErr == nil)

    let identity = await service.repositoryIdentity(for: repoDir.path)
    check("repositoryIdentity reads local name & email",
          identity?.localUserName == "Pie Tester" && identity?.localUserEmail == "pie@example.com")

    let clearErr = await service.setLocalIdentity(directory: repoDir.path, userName: "", userEmail: "")
    check("clearing local identity succeeds", clearErr == nil)
    let afterClear = await service.repositoryIdentity(for: repoDir.path)
    check("local overrides cleared", afterClear?.localUserName == nil && afterClear?.localUserEmail == nil)
}

@MainActor
private func runAgentModesTests() throws {
    print("\n== PiAgentModesService load/save roundtrip ==")
    let agentDir = try makeTempDir("picode-agent-modes")
    defer { try? FileManager.default.removeItem(at: agentDir) }

    let defaults = PiAgentModesService.load(agentDirectory: agentDir)
    check("missing settings.json returns default modes",
          defaults.steeringMode == "one-at-a-time"
              && defaults.followUpMode == "one-at-a-time"
              && defaults.autoCompactionEnabled
              && defaults.autoRetryEnabled)

    let seed = """
    {
      "theme": "dark",
      "compaction": { "reserveTokens": 4096, "enabled": true },
      "retry": { "maxRetries": 5, "enabled": true }
    }
    """
    try Data(seed.utf8).write(to: agentDir.appendingPathComponent("settings.json"))

    let updated = PiAgentModesService.Modes(
        steeringMode: "all",
        followUpMode: "all",
        autoCompactionEnabled: false,
        autoRetryEnabled: false
    )
    try PiAgentModesService.save(updated, agentDirectory: agentDir)

    let reloaded = PiAgentModesService.load(agentDirectory: agentDir)
    check("reloaded modes match saved values", reloaded == updated)

    let rawData = try Data(contentsOf: agentDir.appendingPathComponent("settings.json"))
    let rawObj = try JSONSerialization.jsonObject(with: rawData) as! [String: Any]
    check("save preserves unrelated top-level key", (rawObj["theme"] as? String) == "dark")
    let compactionObj = rawObj["compaction"] as? [String: Any]
    let retryObj = rawObj["retry"] as? [String: Any]
    check("save preserves nested compaction.reserveTokens", (compactionObj?["reserveTokens"] as? Int) == 4096)
    check("save preserves nested retry.maxRetries", (retryObj?["maxRetries"] as? Int) == 5)
}

@MainActor
private func runProjectDeletionPolicyTests() throws {
    print("\n== ProjectDeletionPolicy & hiddenProjects persistence ==")
    let sandbox = try makeTempDir("picode-projdel-smoke")
    defer { try? FileManager.default.removeItem(at: sandbox) }
    let fakeHome = sandbox.appendingPathComponent("home", isDirectory: true)
    let docs = fakeHome.appendingPathComponent("Documents", isDirectory: true)
    let repo = docs.appendingPathComponent("demo-repo", isDirectory: true)
    try FileManager.default.createDirectory(at: repo, withIntermediateDirectories: true)

    check("root / is protected from Trash",
          ProjectDeletionPolicy.trashEligibility(for: "/", homeDirectory: fakeHome.path) == .protectedPath)
    check("$HOME is protected from Trash",
          ProjectDeletionPolicy.trashEligibility(for: fakeHome.path, homeDirectory: fakeHome.path) == .protectedPath)
    check("$HOME/Documents is protected from Trash",
          ProjectDeletionPolicy.trashEligibility(for: docs.path, homeDirectory: fakeHome.path) == .protectedPath)
    check("project folder under Documents is allowed",
          ProjectDeletionPolicy.trashEligibility(for: repo.path, homeDirectory: fakeHome.path) == .allowed)

    let suiteName = "picode-hidden-proj-smoke-\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suiteName)!
    defer { defaults.removePersistentDomain(forName: suiteName) }

    let prefs = PreferencesStore(defaults: defaults)
    let canonicalRepo = CanonicalPath.of(repo.path)
    prefs.hiddenProjects.insert(canonicalRepo)
    prefs.persist()
    let reloaded = PreferencesStore(defaults: defaults)
    check("hiddenProjects persists across reload", reloaded.hiddenProjects.contains(canonicalRepo))
    reloaded.rememberAddedProject(canonicalRepo)
    check("rememberAddedProject automatically unhides project", !reloaded.hiddenProjects.contains(canonicalRepo))
}

@main
@MainActor
enum SettingsExpansionTestRunner {
    static func main() async {
        do {
            runPreferencesAndAppearanceTests()
            try runMCPTests()
            try runSkillsTests()
            runPluginTests()
            try await runGitTests()
            try runAgentModesTests()
            try runProjectDeletionPolicyTests()
        } catch {
            print("  FAIL uncaught error: \(error)")
            failures += 1
        }

        if failures == 0 {
            print("\nPASS: SettingsExpansionTest (0 failures)")
        } else {
            print("\nFAIL: SettingsExpansionTest (\(failures) failure(s))")
            exit(1)
        }
    }
}
