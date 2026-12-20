//
//  ReviewHardeningTests.swift
//  PiCodeTests
//
//  Regression tests covering security, runtime, config/pi-rs interop, storage,
//  and localization hardening fixes.
//

import Darwin
import XCTest
@testable import Pie

final class ReviewHardeningTests: XCTestCase {

    // MARK: - Helpers

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    // MARK: - ProjectTrustService (pi-rs parity & fail-closed)

    func testTrustDetectsMCPPluginsAgentsAndHermesSkills() throws {
        let root = try makeTempDir("pie-trust-resources")
        defer { try? FileManager.default.removeItem(at: root) }
        let isolatedAgentDir = root.appendingPathComponent("agent", isDirectory: true)
        try FileManager.default.createDirectory(at: isolatedAgentDir, withIntermediateDirectories: true)
        let trust = ProjectTrustService(agentDirectory: isolatedAgentDir)

        // 1. Clean repo without trust-requiring resources
        let cleanRepo = root.appendingPathComponent("clean", isDirectory: true)
        try FileManager.default.createDirectory(at: cleanRepo, withIntermediateDirectories: true)
        XCTAssertFalse(trust.hasTrustRequiringResources(cwd: cleanRepo.path))
        // Defense-in-depth: never emit `--approve` for a project without an explicit decision.
        XCTAssertEqual(trust.launchArguments(cwd: cleanRepo.path), [])

        // 2. `.pi/mcp.json`
        let mcpRepo = root.appendingPathComponent("mcp-only", isDirectory: true)
        try FileManager.default.createDirectory(at: mcpRepo.appendingPathComponent(".pi"), withIntermediateDirectories: true)
        try Data("{\"version\":1,\"mcpServers\":{}}".utf8)
            .write(to: mcpRepo.appendingPathComponent(".pi/mcp.json"))
        XCTAssertTrue(trust.hasTrustRequiringResources(cwd: mcpRepo.path))
        XCTAssertEqual(trust.launchArguments(cwd: mcpRepo.path), ["--no-approve"])

        // Explicitly trusting emits `--approve`
        try trust.setDecision(cwd: mcpRepo.path, decision: true)
        XCTAssertEqual(trust.launchArguments(cwd: mcpRepo.path), ["--approve"])

        // Corrupt `trust.json` must fail closed instead of wiping existing entries
        let trustFile = isolatedAgentDir.appendingPathComponent("trust.json")
        try Data("{ broken json".utf8).write(to: trustFile)
        XCTAssertThrowsError(try trust.setDecision(cwd: cleanRepo.path, decision: true))
        XCTAssertEqual(try String(contentsOf: trustFile, encoding: .utf8), "{ broken json")

        // 3. `.pi/plugins.json`
        let pluginRepo = root.appendingPathComponent("plugin-only", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginRepo.appendingPathComponent(".pi"), withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: pluginRepo.appendingPathComponent(".pi/plugins.json"))
        XCTAssertTrue(trust.hasTrustRequiringResources(cwd: pluginRepo.path))

        // 4. Ancestor `.pi/agents` within a Git repo
        let gitRepo = root.appendingPathComponent("git-agents", isDirectory: true)
        let nested = gitRepo.appendingPathComponent("packages/sub", isDirectory: true)
        try FileManager.default.createDirectory(at: gitRepo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: gitRepo.appendingPathComponent(".pi/agents"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        XCTAssertTrue(trust.hasTrustRequiringResources(cwd: nested.path))

        // 5. `.hermes/skills` at Git root
        let hermesRepo = root.appendingPathComponent("git-hermes", isDirectory: true)
        let hermesNested = hermesRepo.appendingPathComponent("src", isDirectory: true)
        try FileManager.default.createDirectory(at: hermesRepo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hermesRepo.appendingPathComponent(".hermes/skills"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: hermesNested, withIntermediateDirectories: true)
        XCTAssertTrue(trust.hasTrustRequiringResources(cwd: hermesNested.path))
    }

    // MARK: - HarnessUpdateChecker dist-tag sanitization

    @MainActor
    func testUpdateCheckerRejectsUnsafeNpmDistTags() {
        XCTAssertTrue(HarnessUpdateChecker.isSafeNpmDistTag("latest"))
        XCTAssertTrue(HarnessUpdateChecker.isSafeNpmDistTag("rc.1-beta_2"))
        XCTAssertFalse(HarnessUpdateChecker.isSafeNpmDistTag(""))
        XCTAssertFalse(HarnessUpdateChecker.isSafeNpmDistTag("latest; touch /tmp/pwn"))
        XCTAssertFalse(HarnessUpdateChecker.isSafeNpmDistTag("$(id)"))
        XCTAssertFalse(HarnessUpdateChecker.isSafeNpmDistTag("latest && rm -rf /"))

        let descriptor = HarnessDescriptor.descriptor(for: .pi)
        let method = HarnessUpdateChecker.updateMethod(
            for: descriptor,
            installation: nil,
            tag: "latest; touch /tmp/pwn"
        )
        XCTAssertNotNil(method)
        XCTAssertTrue(method?.command.contains("'@pi-rs/cli@latest'") == true, "Got: \(method?.command ?? "")")
        XCTAssertFalse(method?.command.contains("touch") == true)
    }

    // MARK: - JSONLDecoder maxRecordBytes & overflow recovery

    func testJSONLDecoderRespectsMaxRecordBytesAndDiscardsRemainder() {
        var decoder = JSONLDecoder(maxRecordBytes: 16)
        // First chunk exceeds 16 bytes without newline -> triggers overflow + discard mode.
        let r1 = decoder.append(Data(repeating: 0x61, count: 20))
        XCTAssertTrue(r1.isEmpty)
        XCTAssertTrue(decoder.consumeOverflowFlag())

        // Remainder of oversized line + newline followed by a valid small record.
        let r2 = decoder.append(Data("tail-ignored\n{\"ok\":true}\n".utf8))
        XCTAssertEqual(r2.count, 1)
        XCTAssertEqual(String(data: r2[0], encoding: .utf8), "{\"ok\":true}")
        XCTAssertFalse(decoder.consumeOverflowFlag())
    }

    // MARK: - PiRPCClient immediate stop & task cancellation

    func testPiRPCClientStopRejectsSubsequentCallsImmediately() async throws {
        let client = PiRPCClient(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            workingDirectory: FileManager.default.temporaryDirectory,
            arguments: [],
            environment: [:]
        )
        client.stop()
        do {
            _ = try await client.send(.getState, timeout: 30)
            XCTFail("Expected PiRPCError.notRunning after stop()")
        } catch let error as PiRPCError {
            XCTAssertEqual(error, .notRunning)
        }
    }

    // MARK: - JSONC stripping, 0600 atomic write & OAuth cleanup

    func testJSONCStripperPreservesURLsInsideStrings() throws {
        let raw = """
        {
          // Top-level comment
          "providers": {
            "custom": {
              "baseUrl": "https://api.example.com/v1", /* inline block */
              "note": "keep // and /* inside strings */"
            }
          }
        }
        """
        let stripped = JSONCStripper.strip(Data(raw.utf8))
        let decoded = try JSONCoding.decode(stripped)
        XCTAssertEqual(
            decoded["providers"]?["custom"]?["baseUrl"]?.stringValue,
            "https://api.example.com/v1"
        )
        XCTAssertEqual(
            decoded["providers"]?["custom"]?["note"]?.stringValue,
            "keep // and /* inside strings */"
        )
    }

    func testProviderStoreFailClosedAndPrivatePermissions() throws {
        let dir = try makeTempDir("pie-provider-store")
        defer { try? FileManager.default.removeItem(at: dir) }

        let modelsURL = dir.appendingPathComponent("models.json")
        try Data("{ invalid json".utf8).write(to: modelsURL)

        XCTAssertThrowsError(try ProviderConfigurationStore.save([], to: modelsURL))
        // Corrupted file must not have been wiped.
        XCTAssertEqual(try String(contentsOf: modelsURL, encoding: .utf8), "{ invalid json")

        let authURL = dir.appendingPathComponent("auth.json")
        try Data("""
        {
          "openai": {
            "type": "oauth",
            "access": "tok-access",
            "refresh": "tok-refresh",
            "expires": 9999999999
          }
        }
        """.utf8).write(to: authURL)

        try PiProviderService.setAPIKey("sk-test-1234567890", for: "openai", at: authURL)

        let updated = try ProviderConfigurationStore.readObject(at: authURL)
        let openai = updated["openai"]?.objectValue
        XCTAssertEqual(openai?["type"]?.stringValue, "api_key")
        XCTAssertEqual(openai?["key"]?.stringValue, "sk-test-1234567890")
        XCTAssertNil(openai?["access"])
        XCTAssertNil(openai?["refresh"])
        XCTAssertNil(openai?["expires"])

        var st = stat()
        XCTAssertEqual(stat(authURL.path, &st), 0)
        XCTAssertEqual(st.st_mode & 0o777, 0o600)
    }

    // MARK: - PiMCPService wire parity & validation

    func testMCPServerStateDecodesKebabCaseNeedsAuthAndValidatesName() {
        XCTAssertEqual(PiMCPService.ServerState(wireValue: "needs-auth"), .needsAuth)
        XCTAssertEqual(PiMCPService.ServerState(wireValue: "NEEDS-AUTH"), .needsAuth)

        var badDraft = PiMCPService.ServerDraft()
        badDraft.name = "--evil-flag"
        badDraft.transportKind = .stdio
        badDraft.command = "echo"
        XCTAssertThrowsError(try PiMCPService.addServerArguments(for: badDraft))

        var entry = PiMCPService.ServerEntry(
            name: "gh",
            scope: .global,
            sourcePath: "/tmp/global/mcp.json",
            projectOverridePath: "/tmp/proj/.pi/mcp.json",
            enabled: true,
            exposure: .codemode,
            transportSummary: "stdio",
            isHTTP: false,
            state: .configured,
            authProvider: nil,
            tools: [],
            hasResources: false,
            error: nil,
            draft: nil
        )
        XCTAssertEqual(entry.managementScope, .project)
        entry.projectOverridePath = nil
        XCTAssertEqual(entry.managementScope, .global)
    }

    // MARK: - PiSkillsService skips untrusted project settings.json

    func testSkillsDiscoveryIgnoresUntrustedProjectSettingsPaths() throws {
        let root = try makeTempDir("pie-skills-trust")
        defer { try? FileManager.default.removeItem(at: root) }

        let agentDir = root.appendingPathComponent("agent", isDirectory: true)
        let projectDir = root.appendingPathComponent("project", isDirectory: true)
        let outsideSkills = root.appendingPathComponent("outside-skills", isDirectory: true)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: projectDir.appendingPathComponent(".pi"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: outsideSkills, withIntermediateDirectories: true)

        try Data("---\nname: secret-skill\ndescription: outside\n---\nBody\n".utf8)
            .write(to: outsideSkills.appendingPathComponent("secret.md"))
        let settingsJSON = "{\"skills\": [\"\(outsideSkills.path)\"]}\n"
        try Data(settingsJSON.utf8).write(to: projectDir.appendingPathComponent(".pi/settings.json"))

        let untrusted = PiSkillsService.discover(
            projectPath: projectDir.path,
            projectTrusted: false,
            agentDirectory: agentDir,
            homeDirectory: root
        )
        XCTAssertFalse(untrusted.skills.contains { $0.name == "secret-skill" })

        let trusted = PiSkillsService.discover(
            projectPath: projectDir.path,
            projectTrusted: true,
            agentDirectory: agentDir,
            homeDirectory: root
        )
        XCTAssertTrue(trusted.skills.contains { $0.name == "secret-skill" })
    }

    // MARK: - SharedDocumentStore preserves POSIX permissions

    @MainActor
    func testSharedDocumentStorePreservesExecutableAndSecretPermissions() throws {
        let dir = try makeTempDir("pie-doc-perms")
        defer { try? FileManager.default.removeItem(at: dir) }

        let scriptURL = dir.appendingPathComponent("run.sh")
        try Data("#!/bin/sh\necho hi\n".utf8).write(to: scriptURL)
        XCTAssertEqual(Darwin.chmod(scriptURL.path, 0o755), 0)

        let secretURL = dir.appendingPathComponent(".env")
        try Data("SECRET=1\n".utf8).write(to: secretURL)
        XCTAssertEqual(Darwin.chmod(secretURL.path, 0o600), 0)

        let store = SharedDocumentStore()
        _ = try store.open(path: scriptURL.path, referrerKey: "s1")
        store.updateText(path: scriptURL.path, text: "#!/bin/sh\necho updated\n")
        try store.save(path: scriptURL.path)

        _ = try store.open(path: secretURL.path, referrerKey: "s1")
        store.updateText(path: secretURL.path, text: "SECRET=2\n")
        try store.save(path: secretURL.path)

        var stScript = stat()
        XCTAssertEqual(stat(scriptURL.path, &stScript), 0)
        XCTAssertEqual(stScript.st_mode & 0o777, 0o755)

        var stSecret = stat()
        XCTAssertEqual(stat(secretURL.path, &stSecret), 0)
        XCTAssertEqual(stSecret.st_mode & 0o777, 0o600)
    }

    // MARK: - SessionCatalogDatabase corruption recovery

    func testSessionCatalogDatabaseRebuildsCorruptedFile() throws {
        let dir = try makeTempDir("pie-corrupt-db")
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("sessions.db")
        try Data("NOT A VALID SQLITE DATABASE FILE AT ALL".utf8).write(to: dbURL)

        let db = SessionCatalogDatabase(url: dbURL)
        XCTAssertEqual(db.loadProjects(), [])

        let group = ProjectGroup(
            id: "/tmp/demo",
            path: "/tmp/demo",
            name: "demo",
            sessions: [],
            isPinned: true,
            workingDirectory: "/tmp/demo"
        )
        db.save(projects: [group])
        db.flush()

        let reloaded = SessionCatalogDatabase(url: dbURL)
        XCTAssertEqual(reloaded.loadProjects().count, 1)
        XCTAssertEqual(reloaded.loadProjects().first?.path, "/tmp/demo")
    }

    // MARK: - TranscriptWebRowCache & TranscriptWebTemplate contract

    @MainActor
    func testTranscriptWebRowCacheInvalidatesOnLocaleAndSubagentStateChange() {
        let cache = TranscriptWebRowCache()
        let item = TranscriptItem(
            id: "tool-1",
            kind: .toolCall,
            text: "subagent",
            toolName: "subagent",
            toolStatus: .success
        )
        let entry = TranscriptRenderEntry.activityGroup(
            turnID: "t1",
            row: .group([item], isLiveTurn: false)
        )

        var builds = 0
        let running = ["a1": SubagentSessionSummary(
            id: "a1", profileName: "worker", task: "t", childSessionId: nil, childPath: nil,
            state: .running, outcome: nil, lastReportSummary: nil,
            totalTokens: nil, cost: nil, createdAt: nil, updatedAt: nil
        )]
        let completed = ["a1": SubagentSessionSummary(
            id: "a1", profileName: "worker", task: "t", childSessionId: nil, childPath: nil,
            state: .completed, outcome: "ok", lastReportSummary: "done",
            totalTokens: nil, cost: nil, createdAt: nil, updatedAt: nil
        )]

        let fpRunning = TranscriptWebRowCache.fingerprint(subagents: running)
        let fpCompleted = TranscriptWebRowCache.fingerprint(subagents: completed)
        XCTAssertNotEqual(fpRunning, fpCompleted)

        let stub = TranscriptWebRow(id: "g1", kind: "activityGroup", scrollTargets: ["g1"], bottomGap: 16)
        _ = cache.row(for: entry, thinkingMode: .summary, showTurnMetadata: true, bottomGap: 16, localeID: "en", subagentsFingerprint: fpRunning) {
            builds += 1; return stub
        }
        // Same locale + same subagent state -> cache hit
        _ = cache.row(for: entry, thinkingMode: .summary, showTurnMetadata: true, bottomGap: 16, localeID: "en", subagentsFingerprint: fpRunning) {
            builds += 1; return stub
        }
        XCTAssertEqual(builds, 1)

        // Subagent transitioned running -> completed (count still 1!) -> must invalidate
        _ = cache.row(for: entry, thinkingMode: .summary, showTurnMetadata: true, bottomGap: 16, localeID: "en", subagentsFingerprint: fpCompleted) {
            builds += 1; return stub
        }
        XCTAssertEqual(builds, 2)

        // Locale switched en -> zh-Hans -> must invalidate
        _ = cache.row(for: entry, thinkingMode: .summary, showTurnMetadata: true, bottomGap: 16, localeID: "zh-Hans", subagentsFingerprint: fpCompleted) {
            builds += 1; return stub
        }
        XCTAssertEqual(builds, 3)
    }

    func testTranscriptWebTemplateMatchesSwiftTimerSchemaAndSetsCSP() {
        let html = TranscriptWebTemplate.html
        XCTAssertTrue(html.contains("Content-Security-Policy"))
        XCTAssertTrue(html.contains("row.thinkingStartedMs"))
        XCTAssertTrue(html.contains("row.activityGroup.isActive"))
        XCTAssertFalse(html.contains("row.thinkingIndicator.startMs"))
        XCTAssertFalse(html.contains("row.activityGroup.isLive"))
    }
}
