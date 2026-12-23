//
//  ProjectInsightsTests.swift
//  PiCodeTests
//
//  Unit and integration tests for `ProjectInsightsService` powering Settings → Projects:
//  - `pi-rs` `bytes.div_ceil(4)` token estimator parity
//  - Instruction file precedence (`AGENTS.override.md` > `AGENTS.md` > `CLAUDE.md`)
//  - Trust gating for `.pi/APPEND_SYSTEM.md`, `.pi/skills`, and `.pi/mcp.json`
//  - Multi-root workspace aggregation, per-repository comparison, and single-repo drill-down
//  - Multi-root skill discovery, shadowing detection, manual-only exclusion from prompt tokens
//  - Non-Git parent folder shallow child-repo breakdown
//  - Session count, message total, disk footprint, worktree & ranking analysis
//

import AppKit
import Foundation
import SwiftUI
import XCTest
@testable import Pie

final class ProjectInsightsTests: XCTestCase {

    private static func makeTempDir(prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("\(prefix)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private static func makeTempGitRepo(at url: URL) async throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        func runGit(_ args: [String]) async {
            let res = await GitStatusService.runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", url.path] + args
            )
            XCTAssertEqual(res.exitCode, 0, "git \(args.joined(separator: " ")) failed: \(res.stderr)")
        }
        await runGit(["init", "-b", "main"])
        await runGit(["config", "user.name", "Pie Test"])
        await runGit(["config", "user.email", "test@pie.local"])
        try "init\n".write(to: url.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        await runGit(["add", "-A"])
        await runGit(["commit", "-m", "Initial commit"])
    }

    func testTokenEstimatorMatchesPiRsDivCeil4() {
        XCTAssertEqual(ProjectInsightsService.estimateTokens(utf8Bytes: 0), 0)
        XCTAssertEqual(ProjectInsightsService.estimateTokens(utf8Bytes: 1), 1)
        XCTAssertEqual(ProjectInsightsService.estimateTokens(utf8Bytes: 4), 1)
        XCTAssertEqual(ProjectInsightsService.estimateTokens(utf8Bytes: 5), 2)
        XCTAssertEqual(ProjectInsightsService.estimateTokens(utf8Bytes: 400), 100)
        XCTAssertEqual(ProjectInsightsService.estimateTokens(text: "hello"), 2)
    }

    func testSingleRepoInitContextTrustGatingAndSessionsSummary() async throws {
        let sandbox = try Self.makeTempDir(prefix: "picode-insights-single")
        let agentDir = sandbox.appendingPathComponent("agent", isDirectory: true)
        let homeDir = sandbox.appendingPathComponent("home", isDirectory: true)
        let repo = sandbox.appendingPathComponent("demo-repo", isDirectory: true)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        try await Self.makeTempGitRepo(at: repo)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // Put both AGENTS.override.md and CLAUDE.md in repo; override must win.
        try "Override instructions for repo.".write(
            to: repo.appendingPathComponent("AGENTS.override.md"),
            atomically: true,
            encoding: .utf8
        )
        try "Fallback claude instructions.".write(
            to: repo.appendingPathComponent("CLAUDE.md"),
            atomically: true,
            encoding: .utf8
        )
        // Add project `.pi/APPEND_SYSTEM.md`, `.pi/skills`, and `.pi/mcp.json`.
        let piDir = repo.appendingPathComponent(".pi", isDirectory: true)
        try FileManager.default.createDirectory(at: piDir, withIntermediateDirectories: true)
        try "Always run swift test before concluding.".write(
            to: piDir.appendingPathComponent("APPEND_SYSTEM.md"),
            atomically: true,
            encoding: .utf8
        )
        try """
        {"mcpServers":{"local-docs":{"command":"npx"}}}
        """.write(to: piDir.appendingPathComponent("mcp.json"), atomically: true, encoding: .utf8)

        _ = try PiSkillsService.createSkill(
            name: "deploy-check",
            description: "Run release checks",
            instructions: "Check changelog and tags.",
            disableModelInvocation: false,
            scope: .project,
            projectPath: repo.path,
            agentDirectory: agentDir
        )

        // Create two session files on disk to verify disk size and rankings.
        let s1File = sandbox.appendingPathComponent("s1.jsonl")
        let s2File = sandbox.appendingPathComponent("s2.jsonl")
        try String(repeating: "a", count: 1200).write(to: s1File, atomically: true, encoding: .utf8)
        try String(repeating: "b", count: 4800).write(to: s2File, atomically: true, encoding: .utf8)

        let now = Date()
        let canonicalRepo = CanonicalPath.of(repo.path)
        let project = ProjectGroup(
            id: canonicalRepo,
            path: canonicalRepo,
            name: "demo-repo",
            sessions: [
                SessionRef(
                    id: "s1",
                    sessionId: "s1",
                    filePath: s1File.path,
                    name: "Small Recent",
                    cwd: canonicalRepo,
                    createdAt: now.addingTimeInterval(-600),
                    updatedAt: now.addingTimeInterval(-60),
                    messageCount: 5,
                    firstUserMessage: "hi",
                    parentSession: nil
                ),
                SessionRef(
                    id: "s2",
                    sessionId: "s2",
                    filePath: s2File.path,
                    name: "Large Older",
                    cwd: canonicalRepo,
                    createdAt: now.addingTimeInterval(-7200),
                    updatedAt: now.addingTimeInterval(-3600),
                    messageCount: 24,
                    firstUserMessage: "refactor",
                    parentSession: nil,
                    mainRepositoryRoot: canonicalRepo,
                    worktreeBranch: "feat/x"
                )
            ]
        )

        var settings = ProjectSettings()
        settings.systemPrompt = "Custom Pie project instruction."

        // 1. Untrusted run: `.pi/APPEND_SYSTEM.md`, project skill, and project MCP should be marked inactive.
        let untrusted = await ProjectInsightsService.analyze(
            project: project,
            projectSettings: settings,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        XCTAssertFalse(untrusted.effectiveTrusted)
        XCTAssertTrue(untrusted.contextItems.contains(where: { $0.title == "AGENTS.override.md" && $0.isActive }))
        XCTAssertFalse(untrusted.contextItems.contains(where: { $0.title == "CLAUDE.md" }))
        XCTAssertTrue(untrusted.contextItems.contains(where: { $0.title == ".pi/APPEND_SYSTEM.md" && !$0.isActive }))
        XCTAssertEqual(untrusted.untrustedSkillsCount, 1)
        XCTAssertEqual(untrusted.activeSkillsCount, 0)
        XCTAssertEqual(untrusted.mcpServers.first?.isActive, false)

        // Sessions summary checks.
        XCTAssertEqual(untrusted.sessions.totalSessions, 2)
        XCTAssertEqual(untrusted.sessions.totalMessages, 29)
        XCTAssertEqual(untrusted.sessions.totalBytes, 6000)
        XCTAssertEqual(untrusted.sessions.worktreeSessions, 1)
        XCTAssertEqual(untrusted.sessions.recentEntries.first?.session.id, "s1")
        XCTAssertEqual(untrusted.sessions.largestEntries.first?.session.id, "s2")

        // 2. Trust the folder and re-analyze -> project prompt, skill, and MCP become active!
        _ = try ProjectTrustService(agentDirectory: agentDir).setDecision(cwd: repo.path, decision: true)
        let trusted = await ProjectInsightsService.analyze(
            project: project,
            projectSettings: settings,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        XCTAssertTrue(trusted.effectiveTrusted)
        XCTAssertTrue(trusted.contextItems.contains(where: { $0.title == ".pi/APPEND_SYSTEM.md" && $0.isActive }))
        XCTAssertEqual(trusted.activeSkillsCount, 1)
        XCTAssertGreaterThan(trusted.totalSkillsPromptTokens, 0)
        XCTAssertGreaterThan(trusted.activeInitContextTokens, untrusted.activeInitContextTokens)
        XCTAssertEqual(trusted.mcpServers.first?.isActive, true)
    }

    func testMultiRepoWorkspaceComparisonSkillsShadowingAndDrillDown() async throws {
        let sandbox = try Self.makeTempDir(prefix: "picode-insights-ws")
        let agentDir = sandbox.appendingPathComponent("agent", isDirectory: true)
        let homeDir = sandbox.appendingPathComponent("home", isDirectory: true)
        let repoA = sandbox.appendingPathComponent("frontend", isDirectory: true)
        let repoB = sandbox.appendingPathComponent("backend", isDirectory: true)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        try await Self.makeTempGitRepo(at: repoA)
        try await Self.makeTempGitRepo(at: repoB)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let trust = ProjectTrustService(agentDirectory: agentDir)
        _ = try trust.setDecision(cwd: repoA.path, decision: true)
        _ = try trust.setDecision(cwd: repoB.path, decision: true)

        try "# Frontend Guide\nUse Vue 3.".write(to: repoA.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try "# Backend Guide\nUse Rust tokio.".write(to: repoB.appendingPathComponent("AGENTS.md"), atomically: true, encoding: .utf8)
        try "Shared contract rules.".write(to: repoA.appendingPathComponent("WORKSPACE.md"), atomically: true, encoding: .utf8)

        // Create a project skill in repoA, a manual-only skill in repoB, and a global skill shadowed by repoA.
        _ = try PiSkillsService.createSkill(
            name: "shared-skill",
            description: "Project version in frontend",
            instructions: "Project body",
            disableModelInvocation: false,
            scope: .project,
            projectPath: repoA.path,
            agentDirectory: agentDir
        )
        _ = try PiSkillsService.createSkill(
            name: "shared-skill",
            description: "Global version shadowed",
            instructions: "Global body",
            disableModelInvocation: false,
            scope: .user,
            projectPath: nil,
            agentDirectory: agentDir
        )
        _ = try PiSkillsService.createSkill(
            name: "manual-release",
            description: "Manual only release flow",
            instructions: "Run manually",
            disableModelInvocation: true,
            scope: .project,
            projectPath: repoB.path,
            agentDirectory: agentDir
        )

        let canonA = CanonicalPath.of(repoA.path)
        let canonB = CanonicalPath.of(repoB.path)
        let preset = WorkspacePreset(
            name: "fullstack",
            primaryRoot: canonA,
            roots: [WorkspacePresetRootEntry(name: "backend", path: canonB)],
            instructions: "Keep REST contracts synchronized.",
            instructionsFile: "WORKSPACE.md"
        )
        let project = ProjectGroup(
            id: ProjectIdentity.workspaceProjectID(for: "fullstack"),
            path: canonA,
            name: "fullstack",
            sessions: [],
            kind: .workspace(presetName: "fullstack"),
            roots: preset.resolvedRoots(agentDirectory: agentDir)
        )

        // Whole workspace analysis
        let whole = await ProjectInsightsService.analyze(
            project: project,
            workspacePreset: preset,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        XCTAssertTrue(whole.isWorkspace)
        XCTAssertEqual(whole.repositories.count, 2)
        XCTAssertEqual(whole.repositories.map(\.name), ["frontend", "backend"])
        // Both repo AGENTS.md + inline workspace instructions + WORKSPACE.md should be active.
        let activeMemory = whole.activeContextItems.filter { $0.category == .memoryFiles }
        XCTAssertGreaterThanOrEqual(activeMemory.count, 4)

        // Skills: 1 active model-visible (`shared-skill` from frontend), 1 manual-only (`manual-release`), 1 shadowed (`shared-skill` global).
        XCTAssertEqual(whole.skills.count, 3)
        XCTAssertEqual(whole.activeSkillsCount, 1)
        XCTAssertEqual(whole.manualOnlySkillsCount, 1)
        XCTAssertEqual(whole.shadowedSkillsCount, 1)

        // Drill-down to repoB (`backend`): should only include backend's AGENTS.md + backend's skill + global skill (not frontend's).
        let focusedB = await ProjectInsightsService.analyze(
            project: project,
            workspacePreset: preset,
            focusedRepositoryPath: canonB,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        XCTAssertEqual(focusedB.focusedRepositoryPath, canonB)
        XCTAssertEqual(focusedB.focusedRepositoryName, "backend")
        XCTAssertTrue(focusedB.contextItems.contains(where: { $0.filePath == repoB.appendingPathComponent("AGENTS.md").path }))
        XCTAssertFalse(focusedB.contextItems.contains(where: { $0.filePath == repoA.appendingPathComponent("AGENTS.md").path }))
        // Now global `shared-skill` is no longer shadowed by frontend!
        XCTAssertEqual(focusedB.shadowedSkillsCount, 0)
        XCTAssertEqual(focusedB.activeSkillsCount, 1)
    }

    func testNonGitParentFolderExposesDiscoveredChildRepositories() async throws {
        let sandbox = try Self.makeTempDir(prefix: "picode-insights-parent")
        let agentDir = sandbox.appendingPathComponent("agent", isDirectory: true)
        let homeDir = sandbox.appendingPathComponent("home", isDirectory: true)
        let parent = sandbox.appendingPathComponent("community", isDirectory: true)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        try await Self.makeTempGitRepo(at: parent.appendingPathComponent("Pie", isDirectory: true))
        try await Self.makeTempGitRepo(at: parent.appendingPathComponent("pi-rs", isDirectory: true))
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let canonParent = CanonicalPath.of(parent.path)
        let project = ProjectGroup(id: canonParent, path: canonParent, name: "community", sessions: [])
        let report = await ProjectInsightsService.analyze(
            project: project,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        XCTAssertEqual(report.repositories.count, 2)
        XCTAssertEqual(Set(report.repositories.map(\.name)), Set(["Pie", "pi-rs"]))
    }

    func testWorkspaceSettingsSkillsAncestorAgentsAndHermesSkillsAreDiscovered() async throws {
        let sandbox = try Self.makeTempDir(prefix: "picode-insights-ws-skills")
        let agentDir = sandbox.appendingPathComponent("agent", isDirectory: true)
        let homeDir = sandbox.appendingPathComponent("home", isDirectory: true)
        let monorepo = sandbox.appendingPathComponent("monorepo", isDirectory: true)
        let appSubdir = monorepo.appendingPathComponent("apps/ad_web", isDirectory: true)
        let sharedSkillsDir = sandbox.appendingPathComponent("exported-skills", isDirectory: true)
        try FileManager.default.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: homeDir, withIntermediateDirectories: true)
        try await Self.makeTempGitRepo(at: monorepo)
        try FileManager.default.createDirectory(at: appSubdir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: sandbox) }

        // 1. Ancestor `.agents/skills` at monorepo root (2 levels above `apps/ad_web`).
        let ancestorSkillDir = monorepo.appendingPathComponent(".agents/skills/monorepo-lint", isDirectory: true)
        try FileManager.default.createDirectory(at: ancestorSkillDir, withIntermediateDirectories: true)
        try "---\nname: monorepo-lint\ndescription: Monorepo ancestor skill\n---\nRun lint.\n"
            .write(to: ancestorSkillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        // 2. Enclosing Git root `.hermes/skills`.
        let hermesSkillDir = monorepo.appendingPathComponent(".hermes/skills/hermes-diag", isDirectory: true)
        try FileManager.default.createDirectory(at: hermesSkillDir, withIntermediateDirectories: true)
        try "---\nname: hermes-diag\ndescription: Hermes repo procedure\n---\nDiagnose.\n"
            .write(to: hermesSkillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        // 3. External skills directory declared in `workspaces.json` `settings.skills`.
        let wsSkillDir = sharedSkillsDir.appendingPathComponent("brief-helper", isDirectory: true)
        try FileManager.default.createDirectory(at: wsSkillDir, withIntermediateDirectories: true)
        try "---\nname: brief-helper\ndescription: Workspace preset skill\n---\nBuild brief.\n"
            .write(to: wsSkillDir.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        // 4. Supplemental second repo root with its own `.agents/skills` (including a duplicate name
        //    to verify `workspaces.json` `settings.skills` wins Rank 0 over repo auto-discovery).
        let secondRepo = sandbox.appendingPathComponent("second-repo", isDirectory: true)
        try await Self.makeTempGitRepo(at: secondRepo)
        let secondRepoSkill = secondRepo.appendingPathComponent(".agents/skills/backend-helper", isDirectory: true)
        try FileManager.default.createDirectory(at: secondRepoSkill, withIntermediateDirectories: true)
        try "---\nname: backend-helper\ndescription: Second repo skill\n---\nBackend.\n"
            .write(to: secondRepoSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let shadowedRepoSkill = secondRepo.appendingPathComponent(".agents/skills/brief-helper", isDirectory: true)
        try FileManager.default.createDirectory(at: shadowedRepoSkill, withIntermediateDirectories: true)
        try "---\nname: brief-helper\ndescription: Lower-precedence repo copy\n---\nShadowed.\n"
            .write(to: shadowedRepoSkill.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)

        // Note: NO explicit trust.json entry, but workspace sets `"defaultProjectTrust": "always"`.
        let canonSubdir = CanonicalPath.of(appSubdir.path)
        let canonSecond = CanonicalPath.of(secondRepo.path)
        let preset = WorkspacePreset(
            name: "oc-test",
            primaryRoot: canonSubdir,
            roots: [WorkspacePresetRootEntry(name: "second", path: canonSecond)],
            settings: [
                "skills": .array([.string(sharedSkillsDir.path)]),
                "defaultProjectTrust": .string("always")
            ]
        )
        let project = ProjectGroup(
            id: ProjectIdentity.workspaceProjectID(for: "oc-test"),
            path: canonSubdir,
            name: "oc-test",
            sessions: [],
            kind: .workspace(presetName: "oc-test"),
            roots: preset.resolvedRoots(agentDirectory: agentDir)
        )

        let report = await ProjectInsightsService.analyze(
            project: project,
            workspacePreset: preset,
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )

        XCTAssertTrue(report.effectiveTrusted, "Workspace defaultProjectTrust=always must be honored")
        let skillNames = Set(report.skills.map { $0.skill.name })
        XCTAssertTrue(skillNames.contains("monorepo-lint"), "Should discover ancestor .agents/skills")
        XCTAssertTrue(skillNames.contains("hermes-diag"), "Should discover enclosing .hermes/skills")
        XCTAssertTrue(skillNames.contains("brief-helper"), "Should discover workspaces.json settings.skills")
        XCTAssertTrue(skillNames.contains("backend-helper"), "Should discover supplemental root .agents/skills")
        XCTAssertEqual(report.activeSkillsCount, 4)
        XCTAssertEqual(report.workspaceConfiguredSkillsCount, 1)
        XCTAssertEqual(report.repoLocalSkillsCount, 4)
        XCTAssertEqual(report.shadowedSkillsCount, 1)
        let activeBrief = report.skills.first { $0.skill.name == "brief-helper" && $0.isActiveInPrompt }
        XCTAssertEqual(activeBrief?.skill.origin, .workspaceConfigured, "workspaces.json settings.skills must win precedence over repo auto-discovery")
        XCTAssertGreaterThan(report.totalSkillsPromptTokens, 0)

        // Verify PiSkillsService.discover also supports multi-root + workspaceSkillPaths (Settings -> Skills).
        let directScan = PiSkillsService.discover(
            projectPath: canonSubdir,
            projectTrusted: true,
            additionalProjectPaths: [canonSecond],
            workspaceSkillPaths: PiSkillsService.configuredSkillPaths(from: preset, agentDirectory: agentDir),
            agentDirectory: agentDir,
            homeDirectory: homeDir
        )
        let directNames = Set(directScan.skills.map(\.name))
        XCTAssertEqual(directNames, Set(["brief-helper", "monorepo-lint", "hermes-diag", "backend-helper"]))
    }

    @MainActor
    func testCodeViewerWithInitialWrapEnabledHasNonZeroTextViewFrame() async throws {
        let sampleMarkdown = """
        # AGENTS.md

        Always keep changes minimal and well-tested.
        - Rule 1: Run targeted tests after every edit.
        - Rule 2: Verify Markdown raw source renders cleanly when wrapped.
        """
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let host = NSHostingView(
            rootView: CodeViewer(
                text: sampleMarkdown,
                language: SyntaxLanguage(identifier: "markdown"),
                highlightLine: nil,
                wrapsText: true,
                annotationFilePath: nil,
                state: nil
            )
            .frame(width: 760, height: 520)
        )
        host.frame = NSRect(x: 0, y: 0, width: 760, height: 520)
        window.contentView = host
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }

        host.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(60))
        host.layoutSubtreeIfNeeded()

        func findScrollView(in view: NSView) -> NSScrollView? {
            if let sv = view as? NSScrollView { return sv }
            for child in view.subviews {
                if let hit = findScrollView(in: child) { return hit }
            }
            return nil
        }

        let scrollView = try XCTUnwrap(findScrollView(in: host))
        let textView = try XCTUnwrap(scrollView.documentView as? NSTextView)
        XCTAssertEqual(textView.string, sampleMarkdown)
        XCTAssertGreaterThan(textView.maxSize.height, 1_000, "NSTextView.maxSize must not stay at (0, 0) when mounted with wrapsText == true")
        XCTAssertGreaterThan(textView.frame.width, 600, "Wrapped NSTextView must fill the scroll viewport width")
        XCTAssertGreaterThan(textView.frame.height, 400, "Wrapped NSTextView must have non-zero height instead of collapsing blank")
        XCTAssertEqual(textView.frame.width, scrollView.contentSize.width, accuracy: 2.0)

        // Verify glyphs are actually rendered onto the dark canvas (not blank background).
        let darkWindow = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 520),
            styleMask: [.titled, .closable, .resizable],
            backing: .buffered,
            defer: false
        )
        let darkHost = NSHostingView(
            rootView: CodeViewer(
                text: sampleMarkdown,
                language: SyntaxLanguage(family: .markdown, label: "Markdown"),
                highlightLine: nil,
                wrapsText: true,
                annotationFilePath: nil,
                state: nil
            )
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .frame(width: 520, height: 520)
            .preferredColorScheme(.dark)
        )
        darkHost.frame = NSRect(x: 0, y: 0, width: 520, height: 520)
        darkWindow.contentView = darkHost
        darkWindow.makeKeyAndOrderFront(nil)
        defer { darkWindow.orderOut(nil) }

        darkHost.layoutSubtreeIfNeeded()
        try? await Task.sleep(for: .milliseconds(100))
        darkHost.layoutSubtreeIfNeeded()

        // Verify both the line-number gutter and the text canvas render visible glyphs
        // in Dark Mode inside a rounded clipShape (regression test for macOS 27
        // NSRulerView / NSScrollPocket occlusion).
        let darkSV = try XCTUnwrap(findScrollView(in: darkHost))
        let darkTV = try XCTUnwrap(darkSV.documentView as? NSTextView)
        XCTAssertFalse(darkSV.hasVerticalRuler, "CodeViewer must avoid NSScrollView.hasVerticalRuler on macOS 27")
        XCTAssertEqual(darkTV.string, sampleMarkdown)

        let rep = try XCTUnwrap(darkHost.bitmapImageRepForCachingDisplay(in: darkHost.bounds))
        darkHost.cacheDisplay(in: darkHost.bounds, to: rep)

        let scaleX = max(1, rep.pixelsWide / max(1, Int(darkHost.bounds.width)))
        let gutterEndX = min(rep.pixelsWide, 36 * scaleX)
        let textStartX = min(rep.pixelsWide, 46 * scaleX)
        let textEndX = max(textStartX, rep.pixelsWide - 24 * scaleX)

        var gutterBrightPixels = 0
        var textBrightPixels = 0
        for y in 0..<rep.pixelsHigh {
            for x in 0..<gutterEndX {
                if let c = rep.colorAt(x: x, y: y),
                   c.redComponent > 0.25 || c.greenComponent > 0.25 || c.blueComponent > 0.25 {
                    gutterBrightPixels += 1
                }
            }
            for x in textStartX..<textEndX {
                if let c = rep.colorAt(x: x, y: y),
                   c.redComponent > 0.35 || c.greenComponent > 0.35 || c.blueComponent > 0.35 {
                    textBrightPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(gutterBrightPixels, 20, "Line-number gutter must render visible digits in Dark Mode")
        XCTAssertGreaterThan(textBrightPixels, 500, "CodeViewer document canvas must render visible text glyphs (not blank background)")
    }
}
