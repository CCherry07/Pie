//
//  PerformanceRegressionTests.swift
//  PiCodeTests
//
//  Verifies correctness and guards against regressions across Pie's performance
//  optimization paths (JSONScanner O(N) parsing, AppLocalization caching,
//  MarkdownInline static regexes, SharedDocumentStore stat fast-path,
//  TranscriptStore stable summary flags, TranscriptWebRowCache >400-row retention).
//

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
}
