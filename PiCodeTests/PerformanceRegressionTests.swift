//
//  PerformanceRegressionTests.swift
//  PiCodeTests
//
//  Verifies correctness and guards against regressions across Pie's performance
//  optimization paths (JSONScanner O(N) parsing, AppLocalization caching,
//  MarkdownInline static regexes, SharedDocumentStore stat fast-path,
//  TranscriptStore stable summary flags, TranscriptWebRowCache >400-row retention).
//

import AppKit
import WebKit
import XCTest
@testable import Pie

final class PerformanceRegressionTests: XCTestCase {

    // MARK: - JSONScanner O(N) & zero-copy parsing

    func testJSONScannerLargeArrayCompletesLinearlyAndAccurately() throws {
        // 5,000 objects would trigger ~12.5M array copies under the old O(N^2) CoW bug.
        var parts: [String] = []
        parts.reserveCapacity(5_000)
        for i in 0..<5_000 {
            parts.append(#"{"id":"entry-\#(i)","index":\#(i),"negative":-\#(i),"flag":\#(i % 2 == 0 ? "true" : "false"),"empty":null,"text":"hello \"world\" \u0041 line \#(i)"}"#)
        }
        let payload = "[\(parts.joined(separator: ","))]"
        let data = Data(payload.utf8)

        let start = CFAbsoluteTimeGetCurrent()
        let parsed = try JSONScanner.parse(data)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000

        guard case .array(let items) = parsed else {
            XCTFail("Expected JSON array")
            return
        }
        XCTAssertEqual(items.count, 5_000)
        XCTAssertEqual(items[0].string("id"), "entry-0")
        XCTAssertEqual(items[4_999].int("index"), 4_999)
        XCTAssertEqual(items[4_999].int("negative"), -4_999)
        XCTAssertEqual(items[4_999].string("text"), #"hello "world" A line 4999"#)
        XCTAssertLessThan(elapsedMs, 1_500, "5,000-item JSON parse should be O(N) (took \(elapsedMs)ms)")
    }

    func testJSONScannerSurrogatePairsAndFloats() throws {
        let json = #"{"emoji":"\uD83D\uDE80","float":3.14159,"exp":1.5e3,"negZero":-0,"bigInt":9007199254740991}"#
        let parsed = try JSONScanner.parse(json)
        XCTAssertEqual(parsed.string("emoji"), "🚀")
        XCTAssertEqual(parsed.double("float") ?? 0, 3.14159, accuracy: 1e-9)
        XCTAssertEqual(parsed.double("exp") ?? 0, 1500.0, accuracy: 1e-9)
        XCTAssertEqual(parsed.double("negZero"), 0)
        XCTAssertEqual(parsed.double("bigInt"), 9_007_199_254_740_991)
    }

    // MARK: - AppLocalization Caching

    func testAppLocalizationEffectiveLocaleCacheIsConsistentAndFast() {
        let original = AppLocalization.currentLanguage
        defer { AppLocalization.setLanguage(original) }

        AppLocalization.setLanguage(.system)
        let first = AppLocalization.effectiveLocale

        let start = CFAbsoluteTimeGetCurrent()
        for _ in 0..<5_000 {
            XCTAssertEqual(AppLocalization.effectiveLocale.identifier, first.identifier)
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertLessThan(elapsedMs, 250, "5,000 cached effectiveLocale reads should stay sub-250ms (took \(elapsedMs)ms)")

        AppLocalization.setLanguage(.english)
        XCTAssertEqual(AppLocalization.effectiveLocale.identifier, "en")
        AppLocalization.setLanguage(.simplifiedChinese)
        XCTAssertEqual(AppLocalization.effectiveLocale.identifier, "zh-Hans")
    }

    // MARK: - MarkdownInline Static Regex & Plain-Prose Path

    func testMarkdownInlinePlainProseLinkingMatchesFullLinking() {
        let prose = "Check Sources/App.swift:42 and PiCode/Models/JSONScanner.swift plus v1.2 and 3.14."
        let full = MarkdownInline.linkingFileReferences(prose)
        let fast = MarkdownInline.linkingFileReferencesInPlainProse(prose)
        XCTAssertEqual(fast, full)
        XCTAssertTrue(fast.contains("[Sources/App.swift:42](picode://file?path=Sources/App.swift&line=42)"))
        XCTAssertTrue(fast.contains("v1.2"))
        XCTAssertTrue(fast.contains("3.14"))

        // Existing authored links stay protected in full mode.
        let authored = "[Sources/App.swift](picode://file?path=Sources/App.swift)"
        XCTAssertEqual(MarkdownInline.linkingFileReferences(authored), authored)
    }

    // MARK: - TranscriptStore Stable Summary Flags

    @MainActor
    func testTranscriptStoreStableHasItemsAndFirstUserPrompt() {
        let store = TranscriptStore()
        XCTAssertFalse(store.hasItems)
        XCTAssertNil(store.firstUserMessageText)

        let user = TranscriptItem(id: "u1", kind: .user, text: "Optimize Pie performance")
        let live1 = TranscriptItem(id: "a1", kind: .assistant, text: "Step 1", isStreaming: true)
        store.updateBaseItems([user], optimisticUserItems: [], liveItems: [live1], isStreaming: true)
        XCTAssertTrue(store.hasItems)
        XCTAssertEqual(store.firstUserMessageText, "Optimize Pie performance")

        // Streaming updates do not flip `hasItems` or overwrite `firstUserMessageText`.
        let live2 = TranscriptItem(id: "a1", kind: .assistant, text: "Step 1 and Step 2", isStreaming: true)
        store.recompose(optimisticUserItems: [], liveItems: [live2], isStreaming: true)
        XCTAssertTrue(store.hasItems)
        XCTAssertEqual(store.firstUserMessageText, "Optimize Pie performance")

        store.reset()
        XCTAssertFalse(store.hasItems)
        XCTAssertNil(store.firstUserMessageText)
    }

    // MARK: - TranscriptWebRowCache >400-Row Retention

    @MainActor
    func testTranscriptWebRowCacheRetainsAbove400RowsWithoutWipeCliff() {
        let cache = TranscriptWebRowCache()
        var entries: [TranscriptRenderEntry] = []
        entries.reserveCapacity(520)
        for i in 0..<520 {
            let item = TranscriptItem(id: "msg-\(i)", kind: .assistant, text: "Row \(i) body")
            entries.append(.assistantProse(turnID: "turn-\(i)", item: item))
        }

        var buildCount = 0
        for pass in 0..<3 {
            var activeIDs = Set<String>()
            for entry in entries {
                activeIDs.insert(entry.id)
                _ = cache.row(
                    for: entry,
                    thinkingMode: .summary,
                    showTurnMetadata: true,
                    bottomGap: 16,
                    localeID: "en",
                    subagentsFingerprint: 0,
                    gitChangesFingerprint: pass // unrelated git change must not invalidate assistantProse
                ) {
                    buildCount += 1
                    return TranscriptWebRow(id: entry.id, kind: "assistantProse", scrollTargets: [entry.id], bottomGap: 16)
                }
            }
            cache.pruneUnused(keeping: activeIDs)
        }

        // All 520 rows should be built ONCE on pass 0, then 100% cache hits on passes 1 and 2.
        XCTAssertEqual(buildCount, 520)
    }

    // MARK: - SharedDocumentStore Stat Fast-Path

    @MainActor
    func testSharedDocumentStoreDetectsFastEditsAndSkipsUnchangedReads() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-doc-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("sample.swift")
        try Data("let a = 1\n".utf8).write(to: fileURL)

        let store = SharedDocumentStore()
        let initial = try store.open(path: fileURL.path, referrerKey: "s1")
        XCTAssertNotNil(initial.diskStat)

        // Unchanged file takes fast stat path cleanly.
        store.checkExternalChange(path: fileURL.path)
        XCTAssertEqual(store.buffer(for: fileURL.path)?.text, "let a = 1\n")

        // Same-length immediate write must still be detected (nanosecond mtime / atomic inode).
        try Data("let a = 2\n".utf8).write(to: fileURL, options: .atomic)
        store.checkExternalChange(path: fileURL.path)
        XCTAssertEqual(store.buffer(for: fileURL.path)?.text, "let a = 2\n")
    }

    // MARK: - Phase 2: Git, ProjectFileIndex & Incremental SessionIndex

    func testGitStatusServiceTruncatesByUTF8BytesSafely() {
        var service = GitStatusService()
        service.maxDiffBytes = 10
        // Each Chinese character is 3 UTF-8 bytes; 4 chars = 12 bytes > 10 bytes.
        // Slicing must align on a Unicode scalar boundary (3 chars = 9 bytes) and append the truncation notice.
        let input = "你好世界"
        let truncated = service.truncate(input)
        XCTAssertTrue(truncated.hasPrefix("你好世\n\n[Diff truncated"))
        XCTAssertFalse(truncated.hasPrefix("你好世界"))

        // Short strings pass through untouched unless `wasProcessTruncated` is true.
        XCTAssertEqual(service.truncate("abc"), "abc")
        XCTAssertTrue(service.truncate("abc", wasProcessTruncated: true).contains("[Diff truncated"))
    }

    func testProjectFileTreeSkipsHeavyBuildDirectoriesAndIndexSearchesFast() async throws {
        XCTAssertTrue(ProjectFileTree.skippedDirectories.contains("target"))
        XCTAssertTrue(ProjectFileTree.skippedDirectories.contains("vendor"))
        XCTAssertTrue(ProjectFileTree.skippedDirectories.contains(".swiftpm"))

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-idx-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("src"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("target/debug"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        try Data("fn main() {}".utf8).write(to: dir.appendingPathComponent("src/main.rs"))
        try Data("binary".utf8).write(to: dir.appendingPathComponent("target/debug/main.o"))

        await ProjectFileIndex.shared.invalidate(root: dir.path)
        let hits = await ProjectFileIndex.shared.search(root: dir.path, query: "main", limit: 20)
        XCTAssertEqual(hits.map(\.name), ["main.rs"])
    }

    func testSessionIndexReusesUnchangedFilesByMtimeAndSize() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-sessions-\(UUID().uuidString)")
        let projDir = dir.appendingPathComponent("--Users-test-demo--", isDirectory: true)
        try FileManager.default.createDirectory(at: projDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let sessionFile = projDir.appendingPathComponent("2026-01-01T00-00-00Z_s1.jsonl")
        let lines = [
            #"{"type":"session","version":4,"id":"s1","timestamp":"2026-01-01T00:00:00.000Z","cwd":"/Users/test/demo"}"#,
            #"{"type":"message","id":"m1","timestamp":"2026-01-01T00:00:01.000Z","message":{"role":"user","content":"Hello world"}}"#
        ].joined(separator: "\n") + "\n"
        try Data(lines.utf8).write(to: sessionFile)

        let index = SessionIndex(sessionsDirectory: dir)
        let firstPass = index.loadAllSessions()
        XCTAssertEqual(firstPass.count, 1)
        XCTAssertEqual(firstPass[0].fileSize, Int64(lines.utf8.count))
        XCTAssertEqual(firstPass[0].firstUserMessage, "Hello world")
        let indexedFilePath = try XCTUnwrap(firstPass[0].filePath)

        // Feed a cached map with sentinel firstUserMessage and identical (mtime, fileSize);
        // incremental load must reuse the cached entry without re-reading disk.
        var cached = firstPass[0]
        cached.firstUserMessage = "CACHED_SENTINEL"
        let secondPass = index.loadAllSessions(cachedByPath: [indexedFilePath: cached])
        XCTAssertEqual(secondPass.count, 1)
        XCTAssertEqual(secondPass[0].firstUserMessage, "CACHED_SENTINEL")

        // Modify file size -> must invalidate cache and re-parse from disk.
        let updatedLines = lines + #"{"type":"session_info","id":"i1","timestamp":"2026-01-01T00:00:02.000Z","name":"Renamed"}"# + "\n"
        try Data(updatedLines.utf8).write(to: sessionFile)
        let thirdPass = index.loadAllSessions(cachedByPath: [indexedFilePath: cached])
        XCTAssertEqual(thirdPass.count, 1)
        XCTAssertEqual(thirdPass[0].name, "Renamed")
        XCTAssertEqual(thirdPass[0].fileSize, Int64(updatedLines.utf8.count))
    }

    // MARK: - Phase 3: ANSI O(N), DiffWordHighlighter Caps, CSV UTF-8, Composer Scanner, UTF-8 Preview

    func testANSIParserHandles5000CarriageReturnsLinearlyAndStripsCSI() {
        var progress = "Start\n"
        progress.reserveCapacity(120_000)
        for i in 0..<5_000 {
            progress += "\u{1B}[32mDownloading \(i)/5000\u{1B}[0m\r"
        }
        progress += "\u{1B}[1;32mDone\u{1B}[0m\n"

        let start = CFAbsoluteTimeGetCurrent()
        let plain = ANSIParser.plainText(progress)
        let attributed = ANSIParser.attributed(progress, scheme: .dark)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000

        XCTAssertEqual(plain, "Start\nDone\n")
        XCTAssertEqual(String(attributed.characters), "Start\nDone\n")
        XCTAssertLessThan(elapsedMs, 1_000, "5,000 \\r overwrites must complete in O(N) (took \(elapsedMs)ms)")
    }

    func testDiffWordHighlighterRespectsPerFilePairBudgetAndTokenCap() {
        var lines: [GitDiffLine] = []
        lines.reserveCapacity(1_400)
        for i in 0..<700 {
            lines.append(GitDiffLine(id: i * 2, kind: .deletion, text: "let value\(i) = oldFunc(\(i))", oldLine: i + 1, newLine: nil))
            lines.append(GitDiffLine(id: i * 2 + 1, kind: .addition, text: "let value\(i) = newFunc(\(i))", oldLine: nil, newLine: i + 1))
        }
        let highlights = DiffWordHighlighter.highlights(for: lines)
        // Capped at maxPairsPerFile (500 pairs -> at most 1,000 line IDs).
        XCTAssertLessThanOrEqual(highlights.count, DiffWordHighlighter.maxPairsPerFile * 2)
        XCTAssertGreaterThan(highlights.count, 0)

        // Minified line exceeding maxTokensPerLine returns empty highlights quickly.
        let minifiedOld = (0..<300).map { "a\($0)" }.joined(separator: ",")
        let minifiedNew = (0..<300).map { "b\($0)" }.joined(separator: ",")
        let pair = DiffWordHighlighter.diffPair(old: minifiedOld, new: minifiedNew)
        XCTAssertTrue(pair.oldRanges.isEmpty)
        XCTAssertTrue(pair.newRanges.isEmpty)
    }

    func testFileCSVParserUTF8FastPathAndTailCounting() {
        var rows = ["id,name,note"]
        rows.reserveCapacity(5_001)
        for i in 1...5_000 {
            rows.append("\(i),\"Item, \(i)\",你好\(i)")
        }
        let csv = rows.joined(separator: "\n") + "\n"

        let start = CFAbsoluteTimeGetCurrent()
        let table = FileCSVParser.parse(csv, delimiter: ",", maxRows: 100)
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000

        XCTAssertEqual(table.headers, ["id", "name", "note"])
        XCTAssertEqual(table.rows.count, 100)
        XCTAssertEqual(table.totalRowCount, 5_000)
        XCTAssertTrue(table.isTruncated)
        XCTAssertEqual(table.rows[0], ["1", "Item, 1", "你好1"])
        XCTAssertLessThan(elapsedMs, 500, "5,000-row capped CSV parse should be fast (took \(elapsedMs)ms)")
    }

    func testComposerTriggerScannerMatchesCommandFileAndCJKUTF16Offsets() {
        let plain = "Hello world without triggers"
        XCTAssertTrue(ComposerTriggerScanner.highlightTokens(in: plain).isEmpty)
        XCTAssertNil(ComposerTriggerScanner.activeTrigger(in: plain, caretUTF16Offset: (plain as NSString).length))

        let text = "/review 你好 🚀 @Sources/App.swift"
        let ns = text as NSString
        let trigger = ComposerTriggerScanner.activeTrigger(in: text, caretUTF16Offset: ns.length)
        guard case .file(let query, let range) = trigger else {
            return XCTFail("Expected file trigger")
        }
        XCTAssertEqual(query, "Sources/App.swift")
        XCTAssertEqual(ns.substring(with: range), "@Sources/App.swift")

        let tokens = ComposerTriggerScanner.highlightTokens(in: text)
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(ns.substring(with: tokens[0].utf16Range), "/review")
        XCTAssertEqual(ns.substring(with: tokens[1].utf16Range), "@Sources/App.swift")
    }

    func testFilePreviewLoaderSafelyDecodesTruncatedMultiByteUTF8() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-utf8-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("cjk.txt")
        // 4 Chinese characters = 12 bytes; reading limit=10 bytes splits the 4th character mid-sequence.
        try Data("你好世界".utf8).write(to: fileURL)

        let preview = FilePreviewLoader.load(path: fileURL.path, limit: 10)
        XCTAssertTrue(preview.truncated)
        XCTAssertEqual(preview.text, "你好世")
    }

    // MARK: - Phase 4: Memory Caps, Incremental Tailing, Dirty-Key Persist & Skills Prefix Read

    func testPiDiagnosticsLogCapsPerEntryAndTotalBytes() {
        let log = PiDiagnosticsLog(limit: 100, maxEntryBytes: 64, maxTotalBytes: 256)
        // Oversized single entry with multibyte UTF-8 characters must truncate cleanly on scalar boundary.
        let hugeLine = String(repeating: "你", count: 40) // 120 bytes > 64 maxEntryBytes
        log.append(hugeLine)
        let firstSnapshot = log.snapshot()
        XCTAssertEqual(firstSnapshot.count, 1)
        XCTAssertTrue(firstSnapshot[0].contains("truncated 120 B"))

        // Appending enough entries to exceed maxTotalBytes evicts oldest entries.
        for i in 0..<20 {
            log.append("event-\(i)-" + String(repeating: "x", count: 40))
        }
        XCTAssertLessThanOrEqual(log.currentByteSize, 256)
        XCTAssertGreaterThan(log.count, 0)
        XCTAssertTrue(log.snapshot().last?.hasPrefix("event-19-") == true)
    }

    func testSessionEntryNumericTimestampMessageRawPruningAndIncrementalTail() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-tail-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("subagent.jsonl")
        let line1 = #"{"type":"session","version":4,"id":"s1","timestamp":"2026-01-01T00:00:00.000Z","cwd":"/tmp"}"# + "\n"
        let line2 = #"{"type":"message","id":"m1","timestamp":1767225601000,"message":{"role":"user","content":"Hello"}}"# + "\n"
        try Data((line1 + line2).utf8).write(to: fileURL)

        let first = await PiSessionJSONLDecoder.readEntriesIncremental(
            at: fileURL.path,
            fromOffset: 0,
            existingFormat: .unknown
        )
        XCTAssertTrue(first.didReset)
        XCTAssertEqual(first.entries.count, 1)
        let firstEntry = try XCTUnwrap(PiSessionEntry(json: first.entries[0]))
        XCTAssertEqual(firstEntry.id, "m1")
        XCTAssertEqual(firstEntry.raw, .null, "Message entries should drop duplicate raw JSON")
        XCTAssertNotNil(firstEntry.timestamp, "Numeric millisecond timestamps must parse directly")

        // Append a second entry (custom entry keeps raw JSON) and verify only delta is read.
        let line3 = #"{"type":"custom","id":"c1","timestamp":1767225602000,"customType":"note","data":{"k":"v"}}"# + "\n"
        let handle = try FileHandle(forWritingTo: fileURL)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(line3.utf8))
        try handle.close()

        let delta = await PiSessionJSONLDecoder.readEntriesIncremental(
            at: fileURL.path,
            fromOffset: first.nextOffset,
            existingFormat: first.format
        )
        XCTAssertFalse(delta.didReset)
        XCTAssertEqual(delta.entries.count, 1)
        let deltaEntry = try XCTUnwrap(PiSessionEntry(json: delta.entries[0]))
        XCTAssertEqual(deltaEntry.id, "c1")
        XCTAssertNotEqual(deltaEntry.raw, .null, "Non-message entries preserve raw JSON")
        XCTAssertGreaterThan(delta.nextOffset, first.nextOffset)
    }

    @MainActor
    func testSharedDocumentStorePruneCleanBuffersPreservesDirtyAndActiveReferrers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-prune-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = SharedDocumentStore()
        var urls: [URL] = []
        for i in 0..<5 {
            let url = dir.appendingPathComponent("f\(i).txt")
            try Data("file \(i)\n".utf8).write(to: url)
            urls.append(url)
            _ = try store.open(path: url.path, referrerKey: "ref-\(i)")
        }
        // Mark f1 dirty (must never be evicted) and keep ref-0 active (must never be evicted).
        store.updateText(path: urls[1].path, text: "file 1 edited\n")
        store.pruneCleanBuffers(keepingReferrers: ["ref-0"], limit: 2)

        XCTAssertNotNil(store.buffer(for: urls[0].path), "Active referrer buffer must be retained")
        XCTAssertNotNil(store.buffer(for: urls[1].path), "Dirty buffer must never be evicted")
        XCTAssertLessThanOrEqual(store.buffers.count, 2)
    }

    @MainActor
    func testPreferencesStoreDirtyKeyPersistOnlyWritesChangedKeys() {
        let suite = "app.picode.perf.prefs.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let prefs = PreferencesStore(defaults: defaults)
        prefs.persist()
        XCTAssertEqual(prefs.lastPersistWriteCount, 0, "Unmodified store should write 0 keys")

        prefs.showTerminal = true
        prefs.persist()
        XCTAssertEqual(prefs.lastPersistWriteCount, 1, "Single changed property should write exactly 1 key")

        let reloaded = PreferencesStore(defaults: defaults)
        XCTAssertTrue(reloaded.showTerminal)
    }

    func testPiSkillsServicePrefixReadParsesFrontmatterWithoutReadingHugeBody() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-skill-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let skillURL = dir.appendingPathComponent("SKILL.md")
        let content = """
        ---
        name: big-skill
        description: Parses from prefix only
        ---

        """ + String(repeating: "Documentation body line with UTF-8 你好世界.\n", count: 1_500)
        try Data(content.utf8).write(to: skillURL)

        let parsed = PiSkillsService.parseSkillFile(at: skillURL)
        XCTAssertEqual(parsed.name, "big-skill")
        XCTAssertEqual(parsed.description, "Parses from prefix only")
        XCTAssertNil(parsed.diagnostic)
    }

    // MARK: - Session Switch Optimizations (Deferred Details, Cache, Tail-First Template, SidebarSelection, Trust Cache)

    @MainActor
    func testDeferredCollapsedDetailsShrinkPayloadAndHydrateOnDemand() throws {
        let suite = "app.picode.perf.deferred.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let installation = PiInstallation(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            shellPath: nil,
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: "/tmp/demo-switch",
            sessionFile: nil,
            installation: installation,
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore()
        )
        let bigOutput = String(repeating: "line of stdout output for benchmark testing\n", count: 300)
        let editItem = TranscriptItem(
            id: "tool-edit-1",
            kind: .toolCall,
            text: "edit",
            toolCallId: "edit-1",
            toolName: "edit",
            toolArguments: .object([
                "path": .string("Sources/App.swift"),
                "old_string": .string("let a = 1"),
                "new_string": .string("let a = 2\nlet b = 3")
            ]),
            toolOutput: bigOutput,
            toolStatus: .success,
            toolDurationMs: 120
        )
        let bashItem = TranscriptItem(
            id: "tool-bash-1",
            kind: .toolCall,
            text: "bash",
            toolCallId: "bash-1",
            toolName: "bash",
            toolArguments: .object(["command": .string("swift test")]),
            toolOutput: bigOutput,
            toolStatus: .success,
            toolDurationMs: 420
        )
        controller.configureForPreview(
            items: [
                TranscriptItem(id: "u1", kind: .user, text: "Run tests"),
                editItem,
                bashItem,
                TranscriptItem(id: "a1", kind: .assistant, text: "All tests pass.")
            ]
        )

        let eagerRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil,
            rowCache: nil,
            deferCollapsedDetails: false
        )
        let deferredRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil,
            rowCache: controller.webRowCache,
            deferCollapsedDetails: true
        )

        let eagerBytes = try JSONEncoder().encode(eagerRows).count
        let deferredBytes = try JSONEncoder().encode(deferredRows).count
        XCTAssertLessThan(deferredBytes * 3, eagerBytes, "Deferred collapsed payload should be drastically smaller than eager payload")

        let deferredGroup = try XCTUnwrap(deferredRows.compactMap(\.activityGroup).first)
        XCTAssertEqual(deferredGroup.stepsDeferred, true)
        XCTAssertEqual(deferredGroup.hasExpandableBody, true)
        XCTAssertTrue(deferredGroup.steps.isEmpty)
        XCTAssertEqual(deferredGroup.deferredDiffAction?.kind, "toolDiff")
        XCTAssertEqual(deferredGroup.deferredDiffAction?.itemId, "tool-edit-1")
        XCTAssertEqual(deferredGroup.deferredDiffPaths, ["Sources/App.swift"])
        XCTAssertEqual(deferredGroup.additions, 2)
        XCTAssertEqual(deferredGroup.deletions, 1)

        // On-demand hydration restores full steps + tool details cleanly.
        let hydrated = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildHydratedActivityGroup(
                groupID: deferredGroup.groupId,
                controller: controller,
                thinkingDisplayMode: .summary,
                rowCache: controller.webRowCache
            )
        )
        XCTAssertNil(hydrated.stepsDeferred)
        XCTAssertEqual(hydrated.steps.count, 2)
        XCTAssertEqual(hydrated.steps[0].toolDetail?.kind, "diff")
        XCTAssertEqual(hydrated.steps[1].toolDetail?.kind, "terminal")

        // Hydrated group ID in subsequent buildRows bypasses deferral automatically.
        let postHydrateRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil,
            rowCache: controller.webRowCache,
            deferCollapsedDetails: true,
            hydratedGroupIDs: [deferredGroup.groupId]
        )
        let postHydrateGroup = try XCTUnwrap(postHydrateRows.compactMap(\.activityGroup).first)
        XCTAssertNil(postHydrateGroup.stepsDeferred)
        XCTAssertEqual(postHydrateGroup.steps.count, 2)
    }

    func testTranscriptWebTemplateIncludesTailFirstAndLazyHydrationHooks() {
        let html = TranscriptWebTemplate.html
        for hook in [
            "INITIAL_TAIL_RENDER_COUNT",
            "createVirtualizedShellEl",
            "scheduleDeferredHydration",
            "cancelDeferredHydration",
            "hydrateGroup(",
            "post('hydrateGroup'",
            "g.stepsDeferred",
            "g.deferredDiffAction",
            "g.deferredDiffPaths"
        ] {
            XCTAssertTrue(html.contains(hook), "Missing session-switch optimization hook: \(hook)")
        }
    }

    @MainActor
    func testSidebarSelectionUpdatesOnlyAffectedRowBoxes() {
        let selection = SidebarSelection()
        let boxA = selection.box(for: "session:/a.jsonl")
        let boxB = selection.box(for: "session:/b.jsonl")
        let boxC = selection.box(for: "session:/c.jsonl")

        XCTAssertFalse(boxA.isSelected)
        XCTAssertFalse(boxB.isSelected)
        XCTAssertFalse(boxC.isSelected)

        selection.update(selectedKey: "session:/a.jsonl")
        XCTAssertTrue(boxA.isSelected)
        XCTAssertFalse(boxB.isSelected)
        XCTAssertFalse(boxC.isSelected)

        selection.update(selectedKey: "session:/b.jsonl")
        XCTAssertFalse(boxA.isSelected)
        XCTAssertTrue(boxB.isSelected)
        XCTAssertFalse(boxC.isSelected)

        // Box created after selection was already active initializes to true.
        let boxBLate = selection.box(for: "session:/b.jsonl")
        XCTAssertTrue(boxBLate.isSelected)
    }

    @MainActor
    func testSessionControllerCachesSessionChangesAndDiffSummary() {
        let suite = "app.picode.perf.diffcache.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let installation = PiInstallation(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            shellPath: nil,
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: "/tmp/demo-diffcache",
            sessionFile: nil,
            installation: installation,
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore()
        )
        XCTAssertTrue(controller.sessionChanges.isEmpty)
        XCTAssertNil(controller.sessionDiffSummary)

        controller.configureForPreview(
            recentFileChanges: [
                FileChange(path: "b.swift", kind: .modified, additions: 10, deletions: 3),
                FileChange(path: "a.swift", kind: .created, additions: 25, deletions: nil),
                FileChange(path: "readme.md", kind: .read, additions: nil, deletions: nil)
            ]
        )
        XCTAssertEqual(controller.sessionChanges.map(\.path), ["a.swift", "b.swift"])
        XCTAssertEqual(controller.sessionDiffSummary?.additions, 35)
        XCTAssertEqual(controller.sessionDiffSummary?.deletions, 3)
    }

    func testProjectTrustServiceDefaultProjectTrustStatCacheDetectsUpdates() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pie-perf-trust-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let trust = ProjectTrustService(agentDirectory: dir)
        XCTAssertEqual(trust.defaultProjectTrust(), "ask")

        let settingsURL = dir.appendingPathComponent("settings.json")
        try Data(#"{"defaultProjectTrust":"always"}"#.utf8).write(to: settingsURL)
        XCTAssertEqual(trust.defaultProjectTrust(), "always")

        try Data(#"{"defaultProjectTrust":"never"}"#.utf8).write(to: settingsURL, options: .atomic)
        XCTAssertEqual(trust.defaultProjectTrust(), "never")
    }

    @MainActor
    func testLiveWebViewTailFirstRenderingAndLazyGroupHydration() async throws {
        let config = WKWebViewConfiguration()
        let bridgeRecorder = PerfTestBridgeRecorder()
        config.userContentController.add(bridgeRecorder, name: "pieBridge")

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 500), configuration: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "pieBridge")
            window.contentView = nil
        }

        let loader = PerfTestWebNavDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        // Build 36 rows ending with a deferred collapsed activity group.
        var rows: [TranscriptWebRow] = []
        for i in 0..<35 {
            rows.append(
                TranscriptWebRow(
                    id: "prose-\(i)",
                    kind: "assistantProse",
                    scrollTargets: ["prose-\(i)"],
                    bottomGap: 16,
                    assistantProse: WebAssistantProsePayload(
                        itemId: "prose-\(i)",
                        blocks: [WebMarkdownBlock(id: 0, markdown: "Paragraph **\(i)** content.", isStreaming: false)],
                        isStreaming: false,
                        images: []
                    )
                )
            )
        }
        let deferredGroup = WebActivityGroupPayload(
            groupId: "group-lazy-1",
            title: "Ran command",
            subtitle: "swift test",
            icon: "terminal",
            isActive: false,
            isThinkingOnly: false,
            liveStartMs: nil,
            settledDurationText: "1.2s",
            liveThinkingPreviewBlocks: [],
            additions: 4,
            deletions: 1,
            failedCount: 0,
            defaultExpanded: false,
            singleAction: nil,
            steps: [],
            stepsDeferred: true,
            hasExpandableBody: true,
            isDirectStyle: true,
            deferredDiffAction: WebGroupDiffAction(kind: "toolDiff", itemId: "step-bash-1", nestedId: nil),
            deferredDiffPaths: ["Sources/App.swift"]
        )
        rows.append(
            TranscriptWebRow(
                id: "group-lazy-1",
                kind: "activityGroup",
                scrollTargets: ["group-lazy-1", "step-bash-1"],
                bottomGap: 16,
                activityGroup: deferredGroup
            )
        )

        let patch = TranscriptWebPatch(op: "full", rows: rows, pinToBottom: true, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!

        // 1. Immediately after applyPatch, head rows are virtualized shells while tail rows are real DOM.
        let immediateEval = try await webView.evaluateJavaScript("""
            (() => {
              window.__pie.applyPatch(\(patchJSON));
              const els = Array.from(document.querySelectorAll('#rows > .pie-row'));
              const virtualizedHead = els.slice(0, 14).filter(el => el.dataset.virtualized === '1').length;
              const hydratedTail = els.slice(-22).filter(el => el.dataset.virtualized !== '1').length;
              const groupBtn = document.querySelector('[data-group-id="group-lazy-1"]');
              const hasChevron = !!groupBtn?.querySelector('.group-chevron');
              const diffBtn = groupBtn?.querySelector('[data-action="open-tool-diff"]');
              return JSON.stringify({
                total: els.length,
                virtualizedHead,
                hydratedTail,
                hasChevron,
                diffItemId: diffBtn?.dataset.itemId || ''
              });
            })();
            """)
        let immediateRaw = try XCTUnwrap(immediateEval as? String)
        let immediate = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(immediateRaw.utf8)) as? [String: Any])
        XCTAssertEqual(immediate["total"] as? Int, 36)
        XCTAssertEqual(immediate["virtualizedHead"] as? Int, 14, "Head rows beyond initial tail budget should start virtualized")
        XCTAssertEqual(immediate["hydratedTail"] as? Int, 22, "Tail rows should render immediately on frame 1")
        XCTAssertEqual(immediate["hasChevron"] as? Bool, true)
        XCTAssertEqual(immediate["diffItemId"] as? String, "step-bash-1")

        // 2. Clicking the deferred group emits `hydrateGroup` over pieBridge instead of expanding empty steps.
        _ = try await webView.evaluateJavaScript("""
        (() => {
          document.querySelector('[data-group-id="group-lazy-1"]')?.click();
          return true;
        })();
        """)
        let hydrateRequest = bridgeRecorder.messages.first { ($0["type"] as? String) == "hydrateGroup" }
        XCTAssertEqual(hydrateRequest?["groupId"] as? String, "group-lazy-1")

        // 3. Delivering hydrated group payload expands inline tool detail cleanly.
        let hydratedGroup = WebActivityGroupPayload(
            groupId: "group-lazy-1",
            title: "Ran command",
            subtitle: "swift test",
            icon: "terminal",
            isActive: false,
            isThinkingOnly: false,
            liveStartMs: nil,
            settledDurationText: "1.2s",
            liveThinkingPreviewBlocks: [],
            additions: 4,
            deletions: 1,
            failedCount: 0,
            defaultExpanded: false,
            singleAction: nil,
            steps: [
                WebActivityStep(
                    id: "step-bash-1",
                    kind: "tool",
                    icon: "terminal",
                    fileIcon: nil,
                    label: "Ran command",
                    summary: "swift test",
                    directoryHint: nil,
                    metaBadge: nil,
                    isCommand: true,
                    status: "success",
                    durationText: "1.2s",
                    additions: nil,
                    deletions: nil,
                    isStreaming: false,
                    thinkingBlocks: [],
                    images: [],
                    subagentId: nil,
                    opensToolDiff: false,
                    diffPaths: [],
                    filePath: nil,
                    startLine: nil,
                    nestedCalls: [],
                    nestedOmitted: 0,
                    codemode: nil,
                    toolDetail: WebToolDetailPayload(
                        kind: "terminal",
                        command: "swift test",
                        language: "sh",
                        code: nil,
                        arguments: nil,
                        output: "Executed 76 tests, with 0 failures",
                        details: nil,
                        isError: false,
                        isTruncated: false,
                        filePath: nil,
                        startLine: nil,
                        lineCountLabel: "1 line"
                    )
                )
            ]
        )
        let hydratedJSON = String(data: try JSONEncoder().encode(hydratedGroup), encoding: .utf8)!
        let afterHydrateEval = try await webView.evaluateJavaScript("""
            (() => {
              window.__pie.hydrateGroup('group-lazy-1', \(hydratedJSON));
              const wellText = document.querySelector('[data-row-id="group-lazy-1"] .tool-well')?.textContent || '';
              const expanded = document.querySelector('[data-row-id="group-lazy-1"]')?.dataset.expanded || '';
              return JSON.stringify({ wellText, expanded });
            })();
            """)
        let afterHydrateRaw = try XCTUnwrap(afterHydrateEval as? String)
        let afterHydrate = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(afterHydrateRaw.utf8)) as? [String: Any])
        XCTAssertEqual(afterHydrate["expanded"] as? String, "1")
        XCTAssertTrue((afterHydrate["wellText"] as? String)?.contains("Executed 76 tests") == true)
    }

    @MainActor
    func testTwoStageLazyHydrationKeepsStage1GroupPayloadTinyAndHydratesSingleStepsOnDemand() throws {
        let suite = "app.picode.perf.twostage.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }

        let installation = PiInstallation(
            executableURL: URL(fileURLWithPath: "/usr/bin/true"),
            version: "1.0.0",
            shellPath: nil,
            origin: "test"
        )
        let controller = PiSessionController(
            projectPath: "/tmp/two-stage-lazy-test",
            sessionFile: nil,
            installation: installation,
            preferences: PreferencesStore(defaults: defaults),
            drafts: DraftStore()
        )
        let bigOutput = String(repeating: "compile line output 0123456789abcdef\n", count: 350)
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        var items: [TranscriptItem] = [
            TranscriptItem(id: "u-turn-1", kind: .user, text: "Refactor and verify everything", timestamp: t0),
            TranscriptItem(
                id: "th-1",
                kind: .thinking,
                text: String(repeating: "Deep reasoning paragraph about module boundaries.\n\n", count: 60),
                timestamp: t0.addingTimeInterval(1)
            )
        ]
        for i in 0..<6 {
            items.append(
                TranscriptItem(
                    id: "tool-a-\(i)",
                    kind: .toolCall,
                    text: "",
                    timestamp: t0.addingTimeInterval(Double(2 + i)),
                    toolName: "bash",
                    toolArguments: .object(["command": .string("cargo test -p crate-\(i)")]),
                    toolOutput: bigOutput,
                    toolStatus: .success,
                    toolDurationMs: 250
                )
            )
        }
        items.append(
            TranscriptItem(
                id: "mid-commentary",
                kind: .assistant,
                text: "First pass done, now checking remaining targets.",
                timestamp: t0.addingTimeInterval(10),
                hasSiblingToolCall: true
            )
        )
        for i in 0..<4 {
            items.append(
                TranscriptItem(
                    id: "tool-b-\(i)",
                    kind: .toolCall,
                    text: "",
                    timestamp: t0.addingTimeInterval(Double(11 + i)),
                    toolName: "edit",
                    toolArguments: .object([
                        "path": .string("Sources/Module\(i).swift"),
                        "oldText": .string("let old\(i) = 1"),
                        "newText": .string("let new\(i) = 2")
                    ]),
                    toolStatus: .success,
                    toolDurationMs: 120,
                    toolDetails: .object([
                        "patch": .string("@@ -1,1 +1,1 @@\n-let old\(i) = 1\n+let new\(i) = 2\n" + String(repeating: "+// extra line\n", count: 120))
                    ])
                )
            )
        }
        items.append(
            TranscriptItem(
                id: "a-final",
                kind: .assistant,
                text: "All done.",
                timestamp: t0.addingTimeInterval(20),
                stopReason: "stop"
            )
        )

        controller.configureForPreview(items: items)

        let deferredRows = TranscriptWebPayloadBuilder.buildRows(
            controller: controller,
            thinkingDisplayMode: .summary,
            showTurnMetadata: true,
            rowSpacing: 16,
            thinkingIndicatorStartedAt: nil,
            rowCache: controller.webRowCache,
            deferCollapsedDetails: true
        )
        let deferredFold = try XCTUnwrap(
            deferredRows.compactMap { $0.activityGroup }.first(where: { $0.headerStyle == "turnSummary" })
        )
        XCTAssertEqual(deferredFold.stepsDeferred, true)

        // Stage 1 with deferStepDetails: true emits lightweight subGroup skeletons + commentary only.
        let stage1 = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildHydratedActivityGroup(
                groupID: deferredFold.groupId,
                controller: controller,
                thinkingDisplayMode: .summary,
                rowCache: controller.webRowCache,
                deferStepDetails: true
            )
        )
        let eagerFull = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildHydratedActivityGroup(
                groupID: deferredFold.groupId,
                controller: controller,
                thinkingDisplayMode: .summary,
                rowCache: nil,
                deferStepDetails: false
            )
        )

        let stage1Bytes = try JSONEncoder().encode(stage1).count
        let eagerFullBytes = try JSONEncoder().encode(eagerFull).count
        XCTAssertLessThan(stage1Bytes * 5, eagerFullBytes, "Stage 1 group hydration should be drastically smaller than eager full step hydration")
        XCTAssertEqual(stage1.steps.map(\.kind), ["subGroup", "commentary", "subGroup"])
        XCTAssertEqual(stage1.steps[0].detailDeferred, true)
        XCTAssertNil(stage1.steps[0].subSteps)
        XCTAssertEqual(stage1.steps[2].detailDeferred, true)
        XCTAssertNil(stage1.steps[2].subSteps)

        // Stage 2a: Hydrating a subGroup returns lightweight child step rows without full tool outputs.
        let hydratedSubGroup = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildHydratedActivityStep(
                groupID: deferredFold.groupId,
                stepID: stage1.steps[0].id,
                controller: controller,
                thinkingDisplayMode: .summary,
                rowCache: controller.webRowCache,
                deferNestedStepDetails: true
            )
        )
        XCTAssertNil(hydratedSubGroup.detailDeferred)
        let childSteps = try XCTUnwrap(hydratedSubGroup.subSteps)
        XCTAssertEqual(childSteps.count, 7) // 1 thinking + 6 bash steps
        XCTAssertEqual(childSteps[0].detailDeferred, true)
        XCTAssertTrue(childSteps[0].thinkingBlocks.isEmpty)
        XCTAssertEqual(childSteps[1].detailDeferred, true)
        XCTAssertNil(childSteps[1].toolDetail)

        // Stage 2b: Hydrating a single leaf tool step restores its full toolDetail.
        let hydratedLeaf = try XCTUnwrap(
            TranscriptWebPayloadBuilder.buildHydratedActivityStep(
                groupID: deferredFold.groupId,
                stepID: "tool-a-0",
                controller: controller,
                thinkingDisplayMode: .summary,
                rowCache: controller.webRowCache
            )
        )
        XCTAssertNil(hydratedLeaf.detailDeferred)
        XCTAssertEqual(hydratedLeaf.toolDetail?.kind, "terminal")
        XCTAssertTrue(hydratedLeaf.toolDetail?.output?.contains("compile line output") == true)
    }

    @MainActor
    func testWebViewTwoStageStepHydrationAndSilentPrefetchFlow() async throws {
        let config = WKWebViewConfiguration()
        let bridgeRecorder = PerfTestBridgeRecorder()
        config.userContentController.add(bridgeRecorder, name: "pieBridge")

        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 720, height: 500), configuration: config)
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 500),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.contentView = webView
        defer {
            config.userContentController.removeScriptMessageHandler(forName: "pieBridge")
            window.contentView = nil
        }

        let loader = PerfTestWebNavDelegate()
        webView.navigationDelegate = loader
        let loadExp = XCTestExpectation(description: "Transcript HTML loaded")
        loader.onFinish = { loadExp.fulfill() }
        webView.loadHTMLString(TranscriptWebTemplate.html, baseURL: nil)
        await fulfillment(of: [loadExp], timeout: 5.0)

        let deferredGroupRow = TranscriptWebRow(
            id: "turn-work-prefetch",
            kind: "activityGroup",
            scrollTargets: ["turn-work-prefetch"],
            bottomGap: 16,
            activityGroup: WebActivityGroupPayload(
                groupId: "turn-work-prefetch",
                title: "Worked for 12s",
                subtitle: nil,
                icon: "sparkles",
                isActive: false,
                isThinkingOnly: false,
                liveStartMs: nil,
                settledDurationText: nil,
                liveThinkingPreviewBlocks: [],
                additions: nil,
                deletions: nil,
                failedCount: 0,
                defaultExpanded: false,
                singleAction: nil,
                steps: [],
                stepsDeferred: true,
                hasExpandableBody: true,
                isDirectStyle: false,
                headerStyle: "turnSummary"
            )
        )
        let patch = TranscriptWebPatch(op: "full", rows: [deferredGroupRow], pinToBottom: false, resetExpansion: true)
        let patchJSON = String(data: try JSONEncoder().encode(patch), encoding: .utf8)!

        let shallowStep = WebActivityStep(
            id: "step-shallow-1",
            kind: "tool",
            icon: "terminal",
            fileIcon: nil,
            label: "Ran command",
            summary: "swift test",
            directoryHint: nil,
            metaBadge: nil,
            isCommand: true,
            status: "success",
            durationText: "0.4s",
            additions: nil,
            deletions: nil,
            isStreaming: false,
            thinkingBlocks: [],
            images: [],
            subagentId: nil,
            opensToolDiff: false,
            diffPaths: [],
            filePath: nil,
            startLine: nil,
            nestedCalls: [],
            nestedOmitted: 0,
            codemode: nil,
            toolDetail: nil,
            detailDeferred: true,
            hasExpandableBody: true
        )
        let stage1Group = WebActivityGroupPayload(
            groupId: "turn-work-prefetch",
            title: "Worked for 12s",
            subtitle: nil,
            icon: "sparkles",
            isActive: false,
            isThinkingOnly: false,
            liveStartMs: nil,
            settledDurationText: nil,
            liveThinkingPreviewBlocks: [],
            additions: nil,
            deletions: nil,
            failedCount: 0,
            defaultExpanded: false,
            singleAction: nil,
            steps: [shallowStep],
            headerStyle: "turnSummary"
        )
        var fullStep = shallowStep
        fullStep.detailDeferred = nil
        fullStep.toolDetail = WebToolDetailPayload(
            kind: "terminal",
            command: "swift test",
            language: "sh",
            code: nil,
            arguments: nil,
            output: "Two-stage hydration passed!",
            details: nil,
            isError: false,
            isTruncated: false,
            filePath: nil,
            startLine: nil,
            lineCountLabel: "1 line"
        )

        let stage1JSON = String(data: try JSONEncoder().encode(stage1Group), encoding: .utf8)!
        let fullStepJSON = String(data: try JSONEncoder().encode(fullStep), encoding: .utf8)!

        // 1. Silent prefetch (autoExpand = false) hydrates group payload without expanding DOM.
        let afterPrefetchEval = try await webView.evaluateJavaScript("""
            (() => {
              window.__pie.applyPatch(\(patchJSON));
              window.__pie.hydrateGroup('turn-work-prefetch', \(stage1JSON), false);
              const row = document.querySelector('[data-row-id="turn-work-prefetch"]');
              const expandedBeforeClick = row?.dataset.expanded || '';
              // 2. Clicking the prefetched group expands synchronously without posting hydrateGroup.
              row?.querySelector('[data-action="toggle-group"]')?.click();
              const expandedAfterClick = row?.dataset.expanded || '';
              const stepBtn = row?.querySelector('[data-action="toggle-step"][data-step-id="step-shallow-1"]');
              // 3. Clicking the shallow step rotates chevron immediately and requests hydrateStep.
              stepBtn?.click();
              const stepAriaAfterClick = stepBtn?.getAttribute('aria-expanded') || '';
              return JSON.stringify({ expandedBeforeClick, expandedAfterClick, stepAriaAfterClick });
            })();
            """)
        let afterPrefetchRaw = try XCTUnwrap(afterPrefetchEval as? String)
        let afterPrefetch = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(afterPrefetchRaw.utf8)) as? [String: Any])
        XCTAssertEqual(afterPrefetch["expandedBeforeClick"] as? String, "0")
        XCTAssertEqual(afterPrefetch["expandedAfterClick"] as? String, "1")
        XCTAssertEqual(afterPrefetch["stepAriaAfterClick"] as? String, "true")

        // No hydrateGroup message needed because prefetch already populated it; hydrateStep WAS emitted.
        XCTAssertFalse(bridgeRecorder.messages.contains { ($0["type"] as? String) == "hydrateGroup" })
        let stepReq = bridgeRecorder.messages.first { ($0["type"] as? String) == "hydrateStep" }
        XCTAssertEqual(stepReq?["groupId"] as? String, "turn-work-prefetch")
        XCTAssertEqual(stepReq?["stepId"] as? String, "step-shallow-1")

        // 4. Delivering hydrated step populates inline tool detail cleanly.
        let afterStepEval = try await webView.evaluateJavaScript("""
            (() => {
              window.__pie.hydrateStep('turn-work-prefetch', 'turn-work-prefetch', \(fullStepJSON), true);
              const wellText = document.querySelector('[data-row-id="turn-work-prefetch"] .tool-well')?.textContent || '';
              return JSON.stringify({ wellText });
            })();
            """)
        let afterStepRaw = try XCTUnwrap(afterStepEval as? String)
        let afterStep = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(afterStepRaw.utf8)) as? [String: Any])
        XCTAssertTrue((afterStep["wellText"] as? String)?.contains("Two-stage hydration passed!") == true)
    }

    // MARK: - Review Diff Accordion Scroll Optimizations

    func testTurnDiffCollapsedEntriesDoNotEmitDuplicateDividerRows() {
        var entries: [TurnDiffReviewView.FileDiffEntry] = []
        entries.reserveCapacity(350)
        for i in 0..<350 {
            entries.append(TurnDiffReviewView.FileDiffEntry(
                path: "apps/ad_web/src/views/module-\(i)/index.ts",
                source: .branchDiff,
                status: .modified,
                diffText: "",
                lines: [],
                hunks: [],
                wordHighlights: [:],
                fileLines: nil,
                additions: 10,
                deletions: 2
            ))
        }

        let flattened = TurnDiffReviewView.buildFlattenedRows(
            entries: entries,
            modelsByPath: [:],
            expandedPaths: []
        )
        // Collapsed rows draw their bottom hairline inline on the header, keeping LazyVStack 1:1 (350 rows, not 700).
        XCTAssertEqual(flattened.unified.count, 350)
        XCTAssertEqual(flattened.split.count, 350)

        let splitParts = TurnDiffReviewView.FileDiffEntry.splitDisplayPath("apps/ad_web/src/views/index.vue")
        XCTAssertEqual(splitParts.fileName, "index.vue")
        XCTAssertEqual(splitParts.directoryPrefix, "apps/ad_web/src/views/")

        let rootOnly = TurnDiffReviewView.FileDiffEntry.splitDisplayPath("README.md")
        XCTAssertEqual(rootOnly.fileName, "README.md")
        XCTAssertNil(rootOnly.directoryPrefix)

        let dotRelative = TurnDiffReviewView.FileDiffEntry.splitDisplayPath("./local.ts")
        XCTAssertEqual(dotRelative.fileName, "local.ts")
        XCTAssertNil(dotRelative.directoryPrefix)
    }

    @MainActor
    func testReviewRowHoverCoordinatorSuppressesHoverChurnWhileScrolling() {
        let coordinator = ReviewRowHoverCoordinator()
        let firstBox = coordinator.box(for: "file-0")
        coordinator.setHovering("file-0", hovering: true)
        XCTAssertTrue(firstBox.isHovering)

        // Start scrolling: active hover clears immediately and streamed rows never flip boxes.
        coordinator.setScrolling(true)
        XCTAssertFalse(firstBox.isHovering)

        var scrolledBoxes: [ReviewRowHoverBox] = []
        for i in 1...100 {
            let id = "file-\(i)"
            let box = coordinator.box(for: id)
            scrolledBoxes.append(box)
            coordinator.setHovering(id, hovering: true)
            XCTAssertFalse(box.isHovering, "Hover must stay suppressed during active scroll")
            if i < 100 {
                coordinator.setHovering(id, hovering: false)
            }
        }

        // Scroll settles on file-100: only that row lights up.
        coordinator.setScrolling(false)
        XCTAssertTrue(scrolledBoxes.last?.isHovering == true)
        XCTAssertFalse(firstBox.isHovering)
    }

    @MainActor
    func testIconBitmapCachesReuseSharedCGImageAcrossRows() {
        let firstFileIcon = FileIconBitmapCache.rasterizedImage(iconName: "typescript", size: 15)
        let secondFileIcon = FileIconBitmapCache.rasterizedImage(iconName: "typescript", size: 15)
        if let firstFileIcon, let secondFileIcon {
            XCTAssertTrue(firstFileIcon.image === secondFileIcon.image, "Repeated FileTypeIcon lookups should share one cached CGImage")
        }

        let firstGlyph = HugeIconBitmapCache.rasterizedImage(name: "arrow-right-01", size: 10.5)
        let secondGlyph = HugeIconBitmapCache.rasterizedImage(name: "arrow-right-01", size: 10.5)
        if let firstGlyph, let secondGlyph {
            XCTAssertTrue(firstGlyph.image === secondGlyph.image, "Repeated HugeIcon lookups should share one cached template CGImage")
        }

        let fit = FileIconBitmapCache.aspectFitRect(
            sourceSize: CGSize(width: 24, height: 12),
            targetSize: CGSize(width: 30, height: 30)
        )
        XCTAssertEqual(fit.width, 30, accuracy: 0.01)
        XCTAssertEqual(fit.height, 15, accuracy: 0.01)
        XCTAssertEqual(fit.origin.y, 7.5, accuracy: 0.01)
    }

    @MainActor
    func testDiffRowFrameTrackerInPlaceUpdatesStayFast() {
        let tracker = DiffRowFrameTracker()
        let start = CFAbsoluteTimeGetCurrent()
        for i in 0..<1_500 {
            let y = CGFloat(i) * 18
            tracker.setUnified(lineID: i, scopeID: "big.ts", yRange: y...(y + 18))
            tracker.setUnifiedTextRect(lineID: i, scopeID: "big.ts", rect: CGRect(x: 40, y: y, width: 400, height: 18))
        }
        let elapsedMs = (CFAbsoluteTimeGetCurrent() - start) * 1000
        XCTAssertEqual(tracker.lineID(atY: 905, scopeID: "big.ts", forcedSide: nil), 50)
        XCTAssertLessThan(elapsedMs, 250, "1,500 DiffRowFrameTracker updates should be O(N) without CoW cloning (took \(elapsedMs)ms)")
    }
}

private final class PerfTestWebNavDelegate: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        onFinish?()
    }
}

private final class PerfTestBridgeRecorder: NSObject, WKScriptMessageHandler {
    var messages: [[String: Any]] = []
    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        if let dict = message.body as? [String: Any] {
            messages.append(dict)
        }
    }
}
