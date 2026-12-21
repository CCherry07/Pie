//
//  Stage8B9ABCoreTest.swift
//  Standalone zero-dependency verification harness for Stage 8B + 9A + 9B core.
//

import Foundation
import Synchronization

private let failures = Mutex<Int>(0)

private func check(_ condition: @autoclosure () -> Bool, _ message: String) {
    if condition() {
        print("  ok   \(message)")
    } else {
        print("  FAIL \(message)")
        failures.withLock { $0 += 1 }
    }
}

private func runVisualReplyChecks() {
    print("== Track 8B: VisualReplyClassifier & Sandboxed Document ==")

    check(VisualReplyClassifier.isSupportedVisualLanguage("visual"), "supports visual")
    check(VisualReplyClassifier.isSupportedVisualLanguage("html-preview title=Demo"), "supports html-preview with info args")
    check(VisualReplyClassifier.isSupportedVisualLanguage("svg"), "supports svg")
    check(!VisualReplyClassifier.isSupportedVisualLanguage("swift"), "ignores non-visual swift")
    check(!VisualReplyClassifier.isSupportedVisualLanguage("json"), "ignores non-visual json")

    check(
        VisualReplyClassifier.defaultDisplayMode(language: "visual", code: "<div>Hello</div>") == .preview,
        "explicit visual fence defaults to preview"
    )
    check(
        VisualReplyClassifier.defaultDisplayMode(language: "svg", code: "<svg viewBox='0 0 10 10'></svg>") == .preview,
        "svg fence with <svg> defaults to preview"
    )
    check(
        VisualReplyClassifier.defaultDisplayMode(language: "html", code: "<div class=\"x\">hi</div>") == .code,
        "single-tag html snippet stays in code mode by default"
    )
    check(
        VisualReplyClassifier.defaultDisplayMode(language: "html", code: "<style>body{color:red}</style><div>hi</div>") == .preview,
        "styled html widget defaults to preview"
    )
    check(
        VisualReplyClassifier.defaultDisplayMode(language: "html", code: "<section><h1>Title</h1><p>Body</p></section>") == .preview,
        "multi-tag html widget defaults to preview"
    )

    let doc = VisualReplyClassifier.buildSandboxedDocument(
        code: "<div><button id=\"b\">Click</button></div>",
        language: "html",
        slotID: "msg1::b0::v0",
        palette: .dark
    )
    check(doc.contains(VisualReplyClassifier.sandboxInnerContentSecurityPolicy), "injects strict inner CSP")
    check(doc.contains("pie-visual-resize"), "injects ResizeObserver postMessage bridge")
    check(doc.contains("pie-visual-theme"), "injects live theme postMessage listener")
    check(doc.contains("color-scheme: dark"), "applies dark theme variables")
    check(!VisualReplyClassifier.iframeSandboxAttribute.contains("allow-same-origin"), "sandbox omits allow-same-origin")
    check(VisualReplyClassifier.iframeSandboxAttribute == "allow-scripts", "sandbox is strictly allow-scripts")
}

private func runSpeechDictationChecks() {
    print("== Track 9B: SpeechDictationTextMerger & Locale Resolution ==")

    check(
        SpeechDictationTextMerger.merge(prefix: "Hello", spoken: "world", suffix: "") == "Hello world",
        "inserts space between ASCII words on append"
    )
    check(
        SpeechDictationTextMerger.merge(prefix: "Fix ", spoken: "the bug", suffix: "now") == "Fix the bug now",
        "inserts space before ASCII suffix without double spaces"
    )
    check(
        SpeechDictationTextMerger.merge(prefix: "请帮我检查", spoken: "这个文件", suffix: "") == "请帮我检查这个文件",
        "avoids spurious space between CJK text"
    )
    check(
        SpeechDictationTextMerger.merge(prefix: "Line 1\n", spoken: "Line 2", suffix: "") == "Line 1\nLine 2",
        "avoids space after newline"
    )
    check(
        SpeechDictationTextMerger.merge(prefix: "Hello", spoken: "   ", suffix: "!") == "Hello!",
        "empty spoken text leaves prefix+suffix untouched"
    )

    let sliced = SpeechDictationTextMerger.slice(text: "Hello world", utf16Offset: 5)
    check(sliced.prefix == "Hello" && sliced.suffix == " world", "slices UTF-16 offset accurately")

    let zhLocale = SpeechDictationLocaleOption.resolveLocale(identifier: "auto", appLocale: Locale(identifier: "zh-Hans"))
    check(zhLocale.identifier == "zh-CN", "auto resolves zh-Hans app locale to zh-CN")
    let enLocale = SpeechDictationLocaleOption.resolveLocale(identifier: "auto", appLocale: Locale(identifier: "en"))
    check(enLocale.identifier == "en-US", "auto resolves en app locale to en-US")
    let jpLocale = SpeechDictationLocaleOption.resolveLocale(identifier: "ja-JP", appLocale: Locale(identifier: "en"))
    check(jpLocale.identifier == "ja-JP", "explicit locale override preserved")
}

private func runProjectScriptsChecks() async {
    print("== Track 9A: ProjectScriptsService (.pi/settings.json + t3.json + Trust Gate) ==")

    let fm = FileManager.default
    let tempRoot = fm.temporaryDirectory.appendingPathComponent("picode-stage9a-\(UUID().uuidString)", isDirectory: true)
    let agentDir = tempRoot.appendingPathComponent("agent", isDirectory: true)
    let repoDir = tempRoot.appendingPathComponent("repo", isDirectory: true)
    defer { try? fm.removeItem(at: tempRoot) }

    do {
        try fm.createDirectory(at: agentDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: repoDir, withIntermediateDirectories: true)

        let trust = ProjectTrustService(agentDirectory: agentDir)
        let service = ProjectScriptsService(trustService: trust)

        // 1. Read-only `t3.json` fallback when `.pi/settings.json` has no scripts.
        let t3JSON = """
        {
          "scripts": [
            { "id": "setup", "name": "Bootstrap", "command": "echo bootstrap-$PIE_SCRIPT_ID", "icon": "build", "runOnWorktreeCreate": true },
            { "id": "dev", "name": "Dev Server", "command": "echo dev", "icon": "play" }
          ]
        }
        """
        try t3JSON.write(to: repoDir.appendingPathComponent("t3.json"), atomically: true, encoding: .utf8)

        let fallbackCfg = service.loadConfiguration(projectRoot: repoDir.path)
        check(fallbackCfg.source == .t3Fallback, "falls back read-only to t3.json")
        check(fallbackCfg.scripts.count == 2, "loads 2 scripts from t3.json")
        check(fallbackCfg.setupScripts.first?.name == "Bootstrap", "detects runOnWorktreeCreate from t3.json")
        check(!service.isTrustedToRunScripts(projectRoot: repoDir.path), "untrusted t3.json repo is blocked by default")

        // 2. Execution fails closed when project is untrusted.
        var threwUntrusted = false
        do {
            _ = try await service.runScript(
                fallbackCfg.scripts[0],
                in: repoDir.path,
                mainRepositoryRoot: repoDir.path,
                branch: "pie/demo"
            )
        } catch ProjectScriptError.untrustedProject {
            threwUntrusted = true
        }
        check(threwUntrusted, "blocks executing script when project is untrusted")

        // 3. `.pi/settings.json` preserves unrelated keys and takes precedence over `t3.json`.
        let piDir = repoDir.appendingPathComponent(".pi", isDirectory: true)
        try fm.createDirectory(at: piDir, withIntermediateDirectories: true)
        try "{\"defaultThinkingLevel\":\"high\"}\n".write(
            to: piDir.appendingPathComponent("settings.json"),
            atomically: true,
            encoding: .utf8
        )

        try service.saveScript(
            projectRoot: repoDir.path,
            id: "setup",
            name: "Install Deps",
            command: "echo setup:$PIE_WORKTREE_BRANCH:$PIE_SCRIPT_ID",
            runOnWorktreeCreate: true,
            runOnWorktreeRemove: false
        )
        try service.saveScript(
            projectRoot: repoDir.path,
            id: "cleanup",
            name: "Clean Temp",
            command: "echo clean:$PIE_SCRIPT_ID",
            runOnWorktreeCreate: false,
            runOnWorktreeRemove: true
        )

        let rawSaved = try String(contentsOf: piDir.appendingPathComponent("settings.json"), encoding: .utf8)
        check(rawSaved.contains("defaultThinkingLevel"), "saveScript preserves existing .pi/settings.json keys")
        check(!fm.fileExists(atPath: piDir.appendingPathComponent("workspace.json").path), "never creates .pi/workspace.json")

        let piCfg = service.loadConfiguration(projectRoot: repoDir.path)
        check(piCfg.source == .piSettings, ".pi/settings.json overrides t3.json fallback")
        check(piCfg.setupScripts.count == 1 && piCfg.cleanupScripts.count == 1, "resolves setup and cleanup hooks")

        // 4. After trusting project, script runs and receives PIE_* environment variables.
        _ = try service.trustProject(projectRoot: repoDir.path)
        check(service.isTrustedToRunScripts(projectRoot: repoDir.path), "trustProject enables script execution")

        let execRes = try await service.runScript(
            piCfg.setupScripts[0],
            in: repoDir.path,
            mainRepositoryRoot: repoDir.path,
            branch: "pie/abc123"
        )
        check(execRes.succeeded, "trusted script executes successfully")
        check(execRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "setup:pie/abc123:setup", "passes PIE_* env variables")
    } catch {
        print("  FAIL unexpected error: \(error)")
        failures.withLock { $0 += 1 }
    }
}

@main
struct Stage8B9ABCoreMain {
    static func main() async {
        runVisualReplyChecks()
        runSpeechDictationChecks()
        await runProjectScriptsChecks()

        let failCount = failures.withLock { $0 }
        if failCount > 0 {
            print("\nRESULT: \(failCount) check(s) failed")
            exit(1)
        }
        print("\nRESULT: all Stage 8B / 9A / 9B core checks passed")
    }
}
