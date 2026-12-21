//
//  Stage8B9ABTests.swift
//  PiCodeTests
//
//  Integration & regression tests for pure-Pie Stage 8B + 9A + 9B:
//  - Track 8B: Sandboxed Visual Replies (CSP, allow-scripts-only sandbox,
//    language/default-mode classification, persistent ID-anchored DOM slots).
//  - Track 9B: Native Apple Speech offline dictation text merging, locale
//    resolution, and `⇧⌘D` shortcut responder stack lifecycles.
//  - Track 9A: `.pi/settings.json` project lifecycle scripts, read-only
//    `t3.json` fallback, ProjectTrustService gating, and script execution.
//

import Foundation
import XCTest
@testable import Pie

final class Stage8B9ABTests: XCTestCase {

    // MARK: - Track 8B: Visual Replies

    func testVisualReplyClassifierAndTranscriptTemplateSecurityContracts() {
        XCTAssertTrue(VisualReplyClassifier.isSupportedVisualLanguage("visual"))
        XCTAssertTrue(VisualReplyClassifier.isSupportedVisualLanguage("html-preview"))
        XCTAssertTrue(VisualReplyClassifier.isSupportedVisualLanguage("svg"))
        XCTAssertFalse(VisualReplyClassifier.isSupportedVisualLanguage("rust"))

        XCTAssertEqual(
            VisualReplyClassifier.defaultDisplayMode(language: "visual", code: "<p>Chart</p>"),
            .preview
        )
        XCTAssertEqual(
            VisualReplyClassifier.defaultDisplayMode(language: "html", code: "<span>inline</span>"),
            .code
        )
        XCTAssertEqual(
            VisualReplyClassifier.defaultDisplayMode(
                language: "html",
                code: "<!DOCTYPE html><html><body><div>Hi</div></body></html>"
            ),
            .preview
        )

        let html = TranscriptWebTemplate.html
        XCTAssertTrue(html.contains(VisualReplyClassifier.transcriptContentSecurityPolicy))
        XCTAssertTrue(html.contains("setAttribute('sandbox', 'allow-scripts')"))
        XCTAssertFalse(html.contains("allow-same-origin"))
        XCTAssertTrue(html.contains("syncBlockContent"))
        XCTAssertTrue(html.contains("syncVisualThemes"))

        let wrapped = VisualReplyClassifier.buildSandboxedDocument(
            code: "<svg width=\"24\" height=\"24\"></svg>",
            language: "svg",
            slotID: "row-1::b0::v0",
            palette: .light
        )
        XCTAssertTrue(wrapped.contains("pie-svg-stage"))
        XCTAssertTrue(wrapped.contains(VisualReplyClassifier.sandboxInnerContentSecurityPolicy))
        XCTAssertTrue(wrapped.contains("pie-visual-resize"))
    }

    // MARK: - Track 9B: Apple Speech Dictation

    func testSpeechDictationTextMergerAndLocaleResolution() {
        XCTAssertEqual(
            SpeechDictationTextMerger.merge(prefix: "Review", spoken: "this diff", suffix: ""),
            "Review this diff"
        )
        XCTAssertEqual(
            SpeechDictationTextMerger.merge(prefix: "Please", spoken: "check", suffix: "now."),
            "Please check now."
        )
        XCTAssertEqual(
            SpeechDictationTextMerger.merge(prefix: "修复", spoken: "这个问题", suffix: "吧"),
            "修复这个问题吧"
        )
        XCTAssertEqual(
            SpeechDictationTextMerger.merge(prefix: "foo(", spoken: "bar", suffix: ")"),
            "foo(bar)"
        )

        let slice = SpeechDictationTextMerger.slice(text: "abcdef", utf16Offset: 3)
        XCTAssertEqual(slice.prefix, "abc")
        XCTAssertEqual(slice.suffix, "def")

        XCTAssertEqual(
            SpeechDictationLocaleOption.resolveLocale(identifier: "auto", appLocale: Locale(identifier: "zh-Hans")).identifier,
            "zh-CN"
        )
        XCTAssertEqual(
            SpeechDictationLocaleOption.resolveLocale(identifier: "en-US", appLocale: Locale(identifier: "zh-Hans")).identifier,
            "en-US"
        )
    }

    @MainActor
    func testSpeechDictationShortcutResponderStackOrder() {
        let controller = SpeechDictationController()
        var invoked: [String] = []

        controller.registerShortcutTarget(id: "composer") {
            invoked.append("composer")
        }
        controller.registerShortcutTarget(id: "modal") {
            invoked.append("modal")
        }

        XCTAssertTrue(controller.triggerActiveShortcut())
        XCTAssertEqual(invoked, ["modal"])

        controller.unregisterShortcutTarget(id: "modal")
        XCTAssertTrue(controller.triggerActiveShortcut())
        XCTAssertEqual(invoked, ["modal", "composer"])

        controller.unregisterShortcutTarget(id: "composer")
        XCTAssertFalse(controller.triggerActiveShortcut())
    }

    // MARK: - Track 9A: Project Scripts & Worktree Hooks

    func testProjectScriptsLoadingFallbackTrustGatingAndExecution() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picode-stage9a-test-\(UUID().uuidString)", isDirectory: true)
        let agentDir = root.appendingPathComponent("agent", isDirectory: true)
        let repoDir = root.appendingPathComponent("project", isDirectory: true)
        defer { try? fm.removeItem(at: root) }

        try fm.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)

        let trust = ProjectTrustService(agentDirectory: agentDir)
        let service = ProjectScriptsService(trustService: trust)

        // Read-only `t3.json` fallback
        let t3Payload = """
        {
          "scripts": [
            { "id": "setup", "name": "Setup", "command": "echo from-t3", "runOnWorktreeCreate": true }
          ]
        }
        """
        try t3Payload.write(to: repoDir.appendingPathComponent("t3.json"), atomically: true, encoding: .utf8)

        let t3Config = service.loadConfiguration(projectRoot: repoDir.path)
        XCTAssertEqual(t3Config.source, .t3Fallback)
        XCTAssertEqual(t3Config.setupScripts.count, 1)
        XCTAssertFalse(service.isTrustedToRunScripts(projectRoot: repoDir.path))

        do {
            _ = try await service.runScript(
                t3Config.setupScripts[0],
                in: repoDir.path,
                mainRepositoryRoot: repoDir.path
            )
            XCTFail("Expected untrusted project to block script execution")
        } catch let error as ProjectScriptError {
            XCTAssertEqual(error, .untrustedProject(repoDir.path))
        }

        // Write `.pi/settings.json` preserving unrelated keys & overriding `t3.json`
        let piDir = repoDir.appendingPathComponent(".pi", isDirectory: true)
        try fm.createDirectory(at: piDir, withIntermediateDirectories: true)
        try "{\"customFlag\":true}\n".write(
            to: piDir.appendingPathComponent("settings.json"),
            atomically: true,
            encoding: .utf8
        )

        try service.saveScript(
            projectRoot: repoDir.path,
            id: "setup",
            name: "Project Setup",
            command: "printf '%s|%s' \"$PIE_SCRIPT_ID\" \"$PIE_WORKTREE_BRANCH\"",
            runOnWorktreeCreate: true,
            runOnWorktreeRemove: false
        )
        try service.saveScript(
            projectRoot: repoDir.path,
            id: "cleanup",
            name: "Cleanup",
            command: "echo cleaned",
            runOnWorktreeCreate: false,
            runOnWorktreeRemove: true
        )

        let savedText = try String(contentsOf: piDir.appendingPathComponent("settings.json"), encoding: .utf8)
        XCTAssertTrue(savedText.contains("\"customFlag\""))
        XCTAssertFalse(fm.fileExists(atPath: piDir.appendingPathComponent("workspace.json").path))

        let piConfig = service.loadConfiguration(projectRoot: repoDir.path)
        XCTAssertEqual(piConfig.source, .piSettings)
        XCTAssertEqual(piConfig.setupScripts.map(\.id), ["setup"])
        XCTAssertEqual(piConfig.cleanupScripts.map(\.id), ["cleanup"])

        // Trust project and execute setup script
        _ = try service.trustProject(projectRoot: repoDir.path)
        XCTAssertTrue(service.isTrustedToRunScripts(projectRoot: repoDir.path))

        let result = try await service.runScript(
            piConfig.setupScripts[0],
            in: repoDir.path,
            mainRepositoryRoot: repoDir.path,
            branch: "pie/wt-1"
        )
        XCTAssertTrue(result.succeeded)
        XCTAssertEqual(result.stdout, "setup|pie/wt-1")

        // Delete script cleanly
        try service.deleteScript(projectRoot: repoDir.path, id: "cleanup")
        let afterDelete = service.loadConfiguration(projectRoot: repoDir.path)
        XCTAssertTrue(afterDelete.cleanupScripts.isEmpty)
        XCTAssertEqual(afterDelete.setupScripts.count, 1)
    }
}
