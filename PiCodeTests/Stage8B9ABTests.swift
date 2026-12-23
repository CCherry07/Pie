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

import AVFoundation
import Foundation
import Speech
import Synchronization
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

    @MainActor
    func testVisualReplyInspectorExportAndPromptHintContracts() {
        let htmlCode = "<html><head><title>Compound Calculator</title></head><body><h1>Demo</h1></body></html>"
        let artifact = VisualReplyArtifact(id: "slot-calc", language: "visual", code: htmlCode)
        XCTAssertEqual(artifact.title, "Compound Calculator")
        XCTAssertEqual(artifact.suggestedFileExtension, "html")
        XCTAssertEqual(artifact.suggestedFilename, "Compound-Calculator.html")

        let svgArtifact = VisualReplyArtifact(id: "slot-svg", language: "svg", code: "<svg><rect/></svg>")
        XCTAssertEqual(svgArtifact.title, "SVG Preview")
        XCTAssertEqual(svgArtifact.suggestedFileExtension, "svg")
        XCTAssertEqual(svgArtifact.suggestedFilename, "SVG-Preview.svg")

        let exportedHTML = VisualReplyClassifier.exportableDocument(
            code: "<div style=\"color: var(--pie-fg)\">Hello</div>",
            language: "visual"
        )
        XCTAssertTrue(exportedHTML.contains("<!DOCTYPE html>"))
        XCTAssertTrue(exportedHTML.contains("--pie-bg"))
        XCTAssertTrue(exportedHTML.contains("prefers-color-scheme: dark"))

        let exportedSVG = VisualReplyClassifier.exportableDocument(
            code: "<svg width=\"10\" height=\"10\"></svg>",
            language: "svg"
        )
        XCTAssertTrue(exportedSVG.hasPrefix("<svg"))

        let hostHTML = VisualReplyClassifier.buildInspectorHostHTML(
            code: "<div>中文演示</script></div>",
            language: "html",
            slotID: "slot-wide",
            palette: .dark
        )
        XCTAssertTrue(hostHTML.contains(VisualReplyClassifier.transcriptContentSecurityPolicy))
        XCTAssertTrue(hostHTML.contains("sandbox=\"allow-scripts\""))
        XCTAssertFalse(hostHTML.contains("allow-same-origin"))
        XCTAssertTrue(hostHTML.contains("TextDecoder('utf-8')"))
        XCTAssertTrue(hostHTML.contains("__pieSetInspectorVisualTheme"))

        // Prompt hint composition: opt-in only, preserves base prompt, avoids duplication.
        XCTAssertNil(VisualReplyClassifier.composeSystemPrompt(base: nil, includeVisualHint: false))
        XCTAssertEqual(
            VisualReplyClassifier.composeSystemPrompt(base: "Be concise.", includeVisualHint: false),
            "Be concise."
        )
        let composed = VisualReplyClassifier.composeSystemPrompt(base: "Be concise.", includeVisualHint: true)
        XCTAssertNotNil(composed)
        XCTAssertTrue(composed?.hasPrefix("Be concise.") == true)
        XCTAssertTrue(composed?.contains("```visual") == true)
        XCTAssertEqual(
            VisualReplyClassifier.composeSystemPrompt(base: composed, includeVisualHint: true),
            composed
        )

        // Preference defaults false and persists cleanly.
        let suiteName = "Stage8BVisualHint.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let prefs = PreferencesStore(defaults: defaults)
        XCTAssertFalse(prefs.visualRepliesPromptHintEnabled)
        prefs.visualRepliesPromptHintEnabled = true
        prefs.persist()
        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.visualRepliesPromptHintEnabled)

        // InspectorTab identity for visual preview.
        let tab = InspectorTab.visualPreview(id: artifact.id)
        XCTAssertEqual(tab.id, "visual:slot-calc")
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

    @MainActor
    func testSpeechDictationWaveformSamplesAndDurationFormatting() {
        let controller = SpeechDictationController()
        XCTAssertEqual(controller.audioSamples.count, SpeechDictationController.waveformBarCount)
        XCTAssertEqual(controller.audioSamples.reduce(0, +), 0)

        controller.recordAudioLevel(0.8)
        XCTAssertEqual(controller.audioSamples.count, SpeechDictationController.waveformBarCount)
        XCTAssertGreaterThan(controller.audioLevel, 0.4)
        XCTAssertEqual(controller.audioSamples.last, controller.audioLevel)

        let peak = controller.audioLevel
        controller.recordAudioLevel(0.0)
        XCTAssertLessThan(controller.audioLevel, peak)
        XCTAssertGreaterThan(controller.audioLevel, 0.1, "Decay should smooth downward instead of snapping immediately to zero")

        XCTAssertEqual(DictationDurationFormatter.format(elapsedSeconds: -2), "0:00")
        XCTAssertEqual(DictationDurationFormatter.format(elapsedSeconds: 0), "0:00")
        XCTAssertEqual(DictationDurationFormatter.format(elapsedSeconds: 7.9), "0:07")
        XCTAssertEqual(DictationDurationFormatter.format(elapsedSeconds: 65), "1:05")
    }

    func testSpeechDictationImmediateStopCancelsPendingStartWithoutBlocking() async {
        let controller = await MainActor.run { SpeechDictationController() }
        let updates = Mutex<[String]>([])

        await MainActor.run {
            controller.start(
                targetID: "composer-fast-cancel",
                initialText: "hello",
                preferOnDevice: true,
                localeIdentifier: "en-US",
                appLocale: Locale(identifier: "en-US"),
                onUpdate: { text in
                    updates.withLock { $0.append(text) }
                }
            )
            XCTAssertTrue(controller.isRequesting(for: "composer-fast-cancel"))

            controller.stop()
            XCTAssertEqual(controller.state, .idle)
            XCTAssertNil(controller.listeningStartedAt)
            XCTAssertEqual(controller.audioLevel, 0)

            // Late callback from superseded generation must be ignored cleanly.
            controller.handleRecognitionEvent(
                SpeechRecognitionCallbackEvent(transcript: "stale text", isFinal: false, errorMessage: nil),
                expectedGeneration: 1
            )
        }
        try? await Task.sleep(for: .milliseconds(40))
        await MainActor.run {
            XCTAssertEqual(controller.state, .idle)
            XCTAssertTrue(updates.withLock { $0.isEmpty })
        }
    }

    func testSpeechAudioTapBoxRunsOnDefaultQoSQueueAndStopsAfterInvalidation() throws {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let pcm = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 1024))
        pcm.frameLength = 1024
        let samples = try XCTUnwrap(pcm.floatChannelData?[0])
        for i in 0..<1024 {
            samples[i] = 0.12
        }
        let readOnly = AVReadOnlyAudioPCMBuffer(copying: pcm)

        let reportedLevels = Mutex<[Float]>([])
        let levelExpectation = expectation(description: "audio level reported from default-qos queue")
        let request = SFSpeechAudioBufferRecognitionRequest()
        let tapBox = SpeechAudioTapBox(request: request) { level in
            let isFirst = reportedLevels.withLock { levels -> Bool in
                levels.append(level)
                return levels.count == 1
            }
            if isFirst {
                levelExpectation.fulfill()
            }
        }

        // Exercise the exact queue (`com.apple.root.default-qos`) that Apple's
        // audio tap & speech callbacks use, verifying zero MainActor executor crashes.
        DispatchQueue.global(qos: .default).async {
            tapBox.handleBuffer(readOnly)
        }
        wait(for: [levelExpectation], timeout: 2.0)

        let firstLevels = reportedLevels.withLock { $0 }
        XCTAssertEqual(firstLevels.count, 1)
        XCTAssertGreaterThan(firstLevels[0], 0.1)
        XCTAssertLessThanOrEqual(firstLevels[0], 1.0)

        // After invalidation, late buffers arriving from the background queue must
        // neither crash nor emit additional audio levels.
        tapBox.endAudioAndInvalidate()
        let lateDone = expectation(description: "late buffer processed after invalidation")
        DispatchQueue.global(qos: .default).asyncAfter(deadline: .now() + 0.08) {
            tapBox.handleBuffer(readOnly)
            lateDone.fulfill()
        }
        wait(for: [lateDone], timeout: 2.0)
        XCTAssertEqual(reportedLevels.withLock { $0.count }, 1)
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
