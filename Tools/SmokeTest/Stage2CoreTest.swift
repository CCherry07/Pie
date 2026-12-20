//
//  Stage2CoreTest.swift
//  PiCode Smoke Tests
//
//  Standalone Foundation-only test covering Stage 2 core models, dual-state
//  git status & synthetic untracked diffs, diff review comment anchoring and
//  formatting, multi-tab inspector workspace, shared document buffer store,
//  and safe notification policy.
//

import Foundation

@MainActor private var failures = 0
@MainActor private var assertions = 0

@MainActor
private func expect(_ condition: @autoclosure () -> Bool, _ message: String, line: Int = #line) {
    assertions += 1
    if !condition() {
        failures += 1
        print("FAIL [line \(line)]: \(message)")
    }
}

@MainActor
private func expectEqual<T: Equatable>(_ actual: T, _ expected: T, _ message: String, line: Int = #line) {
    assertions += 1
    if actual != expected {
        failures += 1
        print("FAIL [line \(line)]: \(message) — expected \(expected), got \(actual)")
    }
}

private func makeTempDir() throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("picode-stage2-core-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

@main
struct Stage2CoreTest {
    @MainActor
    static func main() async {
        print("Running Stage 2 core tests...")

        testPorcelainDualState()
        await testSyntheticUntrackedDiff()
        testSessionWriteDiffBuilder()
        testDiffCommentPartition()
        testDiffCommentFormat()
        testPairSplitRows()
        testInspectorWorkspace()
        await testSharedDocumentStore()
        testNotificationPolicyAndAttention()
        await testSystemNotificationServiceNoBundle()
        testMarkdownFileLinkPreprocessor()
        testDraftStorePreservingAttachments()
        testContextBudgetSnapshot()
        testFileIconResolver()
        testChangesFileTreePolicyAndBuilder()
        testDiffEnhancements()
        testMultiLineDiffCommentRanges()
        await testGitHunkApplyEndToEnd()

        if failures > 0 {
            print("FAILED: \(failures) failure(s) out of \(assertions) assertion(s)")
            exit(1)
        }
        print("PASS: \(assertions) assertion(s) passed")
    }

    // 1. Dual-state git porcelain parsing
    @MainActor private static func testPorcelainDualState() {
        let changes = GitStatusService.parsePorcelain("MM foo.swift\0?? new.txt\0A  staged.swift\0 M unstaged.swift\0")
        let byPath = Dictionary(uniqueKeysWithValues: changes.map { ($0.path, $0) })

        expectEqual(changes.count, 4, "parsePorcelain should return 4 entries")

        if let foo = byPath["foo.swift"] {
            expectEqual(foo.status, .modified, "MM foo.swift should be .modified")
            expect(foo.hasStagedChanges, "MM foo.swift should have staged changes")
            expect(foo.hasUnstagedChanges, "MM foo.swift should have unstaged changes")
            expect(foo.isStaged, "MM foo.swift should preserve isStaged == true")
        } else {
            expect(false, "Missing foo.swift from parsePorcelain output")
        }

        if let untracked = byPath["new.txt"] {
            expectEqual(untracked.status, .untracked, "?? new.txt should be .untracked")
            expect(!untracked.hasStagedChanges, "?? new.txt should not have staged changes")
            expect(untracked.hasUnstagedChanges, "?? new.txt should have unstaged changes")
            expect(!untracked.isStaged, "?? new.txt should have isStaged == false")
        } else {
            expect(false, "Missing new.txt from parsePorcelain output")
        }

        if let staged = byPath["staged.swift"] {
            expectEqual(staged.status, .added, "A  staged.swift should be .added")
            expect(staged.hasStagedChanges, "A  staged.swift should have staged changes")
            expect(!staged.hasUnstagedChanges, "A  staged.swift should not have unstaged changes")
        } else {
            expect(false, "Missing staged.swift from parsePorcelain output")
        }

        if let unstaged = byPath["unstaged.swift"] {
            expectEqual(unstaged.status, .modified, " M unstaged.swift should be .modified")
            expect(!unstaged.hasStagedChanges, " M unstaged.swift should not have staged changes")
            expect(unstaged.hasUnstagedChanges, " M unstaged.swift should have unstaged changes")
        } else {
            expect(false, "Missing unstaged.swift from parsePorcelain output")
        }

        // Legacy initializer compatibility
        let legacy = GitFileChange(path: "old.swift", oldPath: nil, status: .modified, isStaged: false, additions: 1, deletions: 2)
        expect(!legacy.hasStagedChanges, "legacy isStaged: false sets hasStagedChanges false")
        expect(legacy.hasUnstagedChanges, "legacy isStaged: false sets hasUnstagedChanges true")
        let legacyStaged = GitFileChange(path: "old2.swift", oldPath: nil, status: .added, isStaged: true, additions: 3, deletions: 0)
        expect(legacyStaged.hasStagedChanges, "legacy isStaged: true sets hasStagedChanges true")
        expect(!legacyStaged.hasUnstagedChanges, "legacy isStaged: true sets hasUnstagedChanges false")
    }

    // 2. Synthetic untracked diff
    @MainActor private static func testSyntheticUntrackedDiff() async {
        let diff = GitStatusService.syntheticUntrackedDiff(content: "a\nb\n", path: "new.txt")
        expect(diff != nil, "UTF-8 text should synthesize a diff")
        if let diff {
            expect(diff.contains("@@ -0,0 +1,2 @@"), "Synthetic diff should include @@ -0,0 +1,2 @@")
            expect(diff.contains("\n+a\n+b"), "Synthetic diff should prefix lines with +")
            expect(diff.contains("--- /dev/null"), "Synthetic diff should reference /dev/null")
            expect(diff.contains("+++ b/new.txt"), "Synthetic diff should reference +++ b/new.txt")
        }

        let noNewline = GitStatusService.syntheticUntrackedDiff(content: "solo", path: "solo.txt")
        expect(noNewline?.contains("@@ -0,0 +1,1 @@") == true, "Single-line diff header")
        expect(noNewline?.contains("+solo") == true, "Single-line diff body")
        expect(noNewline?.contains("\\ No newline at end of file") == true, "Missing trailing newline marker")

        expect(GitStatusService.syntheticUntrackedDiff(content: "abc\0def", path: "bin.dat") == nil,
               "NUL-containing content should return nil")
        expect(GitStatusService.syntheticUntrackedDiff(data: Data([0xFF, 0xFE, 0x80]), path: "bad.bin") == nil,
               "Invalid UTF-8 data should return nil")
        expect(GitStatusService.syntheticUntrackedDiff(content: String(repeating: "x", count: 64), path: "big.txt", maxBytes: 64) == nil,
               "Content equal to or larger than maxBytes should return nil")

        // Verify GitStatusService.diff(directory:path:source:status:) handles .untracked
        if let dir = try? makeTempDir() {
            defer { try? FileManager.default.removeItem(at: dir) }
            let fileURL = dir.appendingPathComponent("hello.txt")
            try? Data("a\nb\n".utf8).write(to: fileURL)
            let service = GitStatusService()
            let result = await service.diff(directory: dir.path, path: "hello.txt", source: .workingTree, status: .untracked)
            expect(result.contains("@@ -0,0 +1,2 @@"), "GitStatusService.diff should synthesize untracked diff")
            expect(result.contains("+a") && result.contains("+b"), "GitStatusService.diff should include added lines")

            // Untracked symlink pointing to a file >= maxDiffBytes must be rejected without loading full file
            let largeFileURL = dir.appendingPathComponent("huge.txt")
            let largeBytes = Data(repeating: UInt8(ascii: "a"), count: 1024)
            try? largeBytes.write(to: largeFileURL)
            let symlinkURL = dir.appendingPathComponent("huge-link.txt")
            try? FileManager.default.createSymbolicLink(at: symlinkURL, withDestinationURL: largeFileURL)
            var smallLimitService = GitStatusService()
            smallLimitService.maxDiffBytes = 512
            let symlinkResult = await smallLimitService.diff(directory: dir.path, path: "huge-link.txt", source: .workingTree, status: .untracked)
            expect(symlinkResult.contains("too large"), "Untracked symlink to oversized file must trigger maxDiffBytes guard, got: \(symlinkResult)")

            // Untracked non-regular file (directory and symlink to directory) must be rejected safely
            let subDirURL = dir.appendingPathComponent("subdir", isDirectory: true)
            try? FileManager.default.createDirectory(at: subDirURL, withIntermediateDirectories: true)
            let dirResult = await smallLimitService.diff(directory: dir.path, path: "subdir", source: .workingTree, status: .untracked)
            expect(dirResult.contains("Could not read the diff"), "Untracked directory must be rejected as non-regular file, got: \(dirResult)")
            let dirLinkURL = dir.appendingPathComponent("subdir-link")
            try? FileManager.default.createSymbolicLink(at: dirLinkURL, withDestinationURL: subDirURL)
            let dirLinkResult = await smallLimitService.diff(directory: dir.path, path: "subdir-link", source: .workingTree, status: .untracked)
            expect(dirLinkResult.contains("Could not read the diff"), "Untracked symlink to directory must be rejected as non-regular file, got: \(dirLinkResult)")
        } else {
            expect(false, "Failed to create temp directory for untracked diff test")
        }
    }

    // 3. SessionWriteDiffBuilder
    @MainActor private static func testSessionWriteDiffBuilder() {
        let first = TranscriptItem(
            id: "t1",
            kind: .toolCall,
            toolName: "write",
            toolArguments: .object([
                "file_path": .string("Sources/App.swift"),
                "content": .string("let value = 1\n")
            ]),
            toolStatus: .success
        )
        let unrelated = TranscriptItem(
            id: "t2",
            kind: .toolCall,
            toolName: "edit",
            toolArguments: .object([
                "file_path": .string("Sources/Other.swift"),
                "oldText": .string("old"),
                "newText": .string("new")
            ]),
            toolStatus: .success
        )
        let second = TranscriptItem(
            id: "t3",
            kind: .toolCall,
            toolName: "edit",
            toolArguments: .object([
                "file_path": .string("Sources/App.swift"),
                "oldText": .string("let value = 1"),
                "newText": .string("let value = 2")
            ]),
            toolStatus: .success,
            toolDetails: .object([
                "patch": .string("--- a/Sources/App.swift\n+++ b/Sources/App.swift\n@@ -1,1 +1,1 @@\n-let value = 1\n+let value = 2\n")
            ])
        )
        let failed = TranscriptItem(
            id: "t4",
            kind: .toolCall,
            toolName: "edit",
            toolArguments: .object([
                "file_path": .string("Sources/App.swift"),
                "oldText": .string("let value = 2"),
                "newText": .string("let value = 999")
            ]),
            toolStatus: .failure
        )

        let combined = SessionWriteDiffBuilder.combinedDiff(
            for: "Sources/App.swift",
            in: [first, unrelated, second, failed]
        )

        expect(combined.contains("#1"), "Combined diff should contain modification sequence #1")
        expect(combined.contains("#2"), "Combined diff should contain modification sequence #2")
        expect(!combined.contains("#3"), "Failed edit should not be included in combined diff")
        expect(combined.contains("let value = 1"), "Combined diff should include first write content")
        expect(combined.contains("let value = 2"), "Combined diff should include second edit content")
        expect(!combined.contains("Sources/Other.swift"), "Combined diff should exclude unrelated files")
        if let firstIdx = combined.range(of: "#1")?.lowerBound,
           let secondIdx = combined.range(of: "#2")?.lowerBound {
            expect(firstIdx < secondIdx, "Combined diff should preserve chronological order")
        } else {
            expect(false, "Missing #1 or #2 headers in combined diff")
        }
    }

    // 4. DiffCommentFormatter.partition
    @MainActor private static func testDiffCommentPartition() {
        let wtAnchored = DiffReviewComment(
            filePath: "Foo.swift",
            source: .workingTree,
            side: .new,
            lineNumber: 10,
            linePreview: "let a = 1",
            body: "Keep this"
        )
        let wtStale = DiffReviewComment(
            filePath: "Foo.swift",
            source: .workingTree,
            side: .new,
            lineNumber: 99,
            linePreview: "let gone = true",
            body: "Line vanished"
        )
        let stagedOther = DiffReviewComment(
            filePath: "Foo.swift",
            source: .staged,
            side: .new,
            lineNumber: 10,
            linePreview: "let staged = 1",
            body: "Staged comment"
        )
        let otherFile = DiffReviewComment(
            filePath: "Bar.swift",
            source: .workingTree,
            side: .new,
            lineNumber: 10,
            linePreview: "let other = 1",
            body: "Other file"
        )

        let lines: [GitDiffLine] = [
            GitDiffLine(id: 0, kind: .hunk, text: "@@ -10,1 +10,1 @@", oldLine: nil, newLine: nil),
            GitDiffLine(id: 1, kind: .deletion, text: "let a = 0", oldLine: 10, newLine: nil),
            GitDiffLine(id: 2, kind: .addition, text: "let a = 1", oldLine: nil, newLine: 10)
        ]

        let all = [wtAnchored, wtStale, stagedOther, otherFile]
        let wtPartition = DiffCommentFormatter.partition(
            comments: all,
            diffLines: lines,
            filePath: "Foo.swift",
            source: .workingTree
        )
        expectEqual(wtPartition.anchored, [wtAnchored], "Working tree should anchor matching line")
        expectEqual(wtPartition.stale, [wtStale], "Working tree should mark missing line stale")

        let stagedPartition = DiffCommentFormatter.partition(
            comments: [wtAnchored],
            diffLines: lines,
            filePath: "Foo.swift",
            source: .staged
        )
        expect(stagedPartition.anchored.isEmpty, "Working tree comment must not anchor in staged view")
        expect(stagedPartition.stale.isEmpty, "Working tree comment must not appear stale in staged view")

        // Shifted context line must move to stale so it matches commentAnchor(for:) (newLine ?? oldLine)
        let contextComment = DiffReviewComment(
            filePath: "Foo.swift",
            source: .workingTree,
            side: .context,
            lineNumber: 10,
            linePreview: "let unchanged = true",
            body: "Check shifted context"
        )
        let shiftedLines: [GitDiffLine] = [
            GitDiffLine(id: 0, kind: .context, text: "let unchanged = true", oldLine: 10, newLine: 11)
        ]
        let shiftedPartition = DiffCommentFormatter.partition(
            comments: [contextComment],
            diffLines: shiftedLines,
            filePath: "Foo.swift",
            source: .workingTree
        )
        expect(shiftedPartition.anchored.isEmpty, "Shifted context comment must not stay anchored by oldLine alone")
        expectEqual(shiftedPartition.stale, [contextComment], "Shifted context comment must surface in stale")

        // Context line with nil newLine still falls back to oldLine
        let oldOnlyLines: [GitDiffLine] = [
            GitDiffLine(id: 0, kind: .context, text: "let unchanged = true", oldLine: 10, newLine: nil)
        ]
        let oldOnlyPartition = DiffCommentFormatter.partition(
            comments: [contextComment],
            diffLines: oldOnlyLines,
            filePath: "Foo.swift",
            source: .workingTree
        )
        expectEqual(oldOnlyPartition.anchored, [contextComment], "Context comment falls back to oldLine when newLine is nil")
        expect(oldOnlyPartition.stale.isEmpty, "Context comment matching fallback oldLine is not stale")
    }

    // 5. DiffCommentFormatter.format
    @MainActor private static func testDiffCommentFormat() {
        let longLine = String(repeating: "x", count: 200)
        let comment = DiffReviewComment(
            filePath: "Sources/Demo.swift",
            source: .workingTree,
            side: .new,
            lineNumber: 42,
            linePreview: longLine,
            body: "Please simplify this condition."
        )
        expect(comment.linePreview.count <= 120, "linePreview should be truncated to <= 120 chars")

        let formatted = DiffCommentFormatter.format([comment])
        expect(formatted.contains("Sources/Demo.swift"), "Formatted markdown should include file path")
        expect(formatted.contains("Working Tree"), "Formatted markdown should include source")
        expect(formatted.contains("42"), "Formatted markdown should include line number")
        expect(formatted.contains(comment.linePreview), "Formatted markdown should include truncated preview")
        expect(formatted.contains("Please simplify this condition."), "Formatted markdown should include body")
        expectEqual(DiffCommentFormatter.format([]), "", "Empty comments format to empty string")
    }

    // 5b. DiffCommentFormatter.pairSplitRows
    @MainActor private static func testPairSplitRows() {
        expectEqual(DiffCommentFormatter.pairSplitRows([]), [], "Empty diff lines produce no split rows")

        let meta = GitDiffLine(id: 0, kind: .metadata, text: "diff --git a/F.swift b/F.swift", oldLine: nil, newLine: nil)
        let hunk = GitDiffLine(id: 1, kind: .hunk, text: "@@ -1,6 +1,7 @@", oldLine: nil, newLine: nil)
        let ctx1 = GitDiffLine(id: 2, kind: .context, text: "let header = 0", oldLine: 1, newLine: 1)
        let del1 = GitDiffLine(id: 3, kind: .deletion, text: "let a = 1", oldLine: 2, newLine: nil)
        let del2 = GitDiffLine(id: 4, kind: .deletion, text: "let b = 2", oldLine: 3, newLine: nil)
        let add1 = GitDiffLine(id: 5, kind: .addition, text: "let a = 10", oldLine: nil, newLine: 2)
        let add2 = GitDiffLine(id: 6, kind: .addition, text: "let b = 20", oldLine: nil, newLine: 3)
        let add3 = GitDiffLine(id: 7, kind: .addition, text: "let c = 30", oldLine: nil, newLine: 4)
        let ctx2 = GitDiffLine(id: 8, kind: .context, text: "let mid = 0", oldLine: 4, newLine: 5)
        let pureDel1 = GitDiffLine(id: 9, kind: .deletion, text: "let gone1 = true", oldLine: 5, newLine: nil)
        let pureDel2 = GitDiffLine(id: 10, kind: .deletion, text: "let gone2 = true", oldLine: 6, newLine: nil)
        let hunk2 = GitDiffLine(id: 11, kind: .hunk, text: "@@ -10,0 +10,2 @@", oldLine: nil, newLine: nil)
        let pureAdd1 = GitDiffLine(id: 12, kind: .addition, text: "let added1 = true", oldLine: nil, newLine: 10)
        let pureAdd2 = GitDiffLine(id: 13, kind: .addition, text: "let added2 = true", oldLine: nil, newLine: 11)
        let ctx3 = GitDiffLine(id: 14, kind: .context, text: "let tail = 0", oldLine: 10, newLine: 12)
        let extraDel1 = GitDiffLine(id: 15, kind: .deletion, text: "let old1 = 1", oldLine: 11, newLine: nil)
        let extraDel2 = GitDiffLine(id: 16, kind: .deletion, text: "let old2 = 2", oldLine: 12, newLine: nil)
        let shortAdd = GitDiffLine(id: 17, kind: .addition, text: "let merged = 3", oldLine: nil, newLine: 13)

        let rows = DiffCommentFormatter.pairSplitRows([
            meta, hunk, ctx1,
            del1, del2, add1, add2, add3,
            ctx2,
            pureDel1, pureDel2,
            hunk2,
            pureAdd1, pureAdd2,
            ctx3,
            extraDel1, extraDel2, shortAdd
        ])

        let expectedKinds: [SplitDiffRow.Kind] = [
            .metadata(meta),
            .hunk(hunk),
            .pair(old: ctx1, new: ctx1),
            .pair(old: del1, new: add1),
            .pair(old: del2, new: add2),
            .pair(old: nil, new: add3),
            .pair(old: ctx2, new: ctx2),
            .pair(old: pureDel1, new: nil),
            .pair(old: pureDel2, new: nil),
            .hunk(hunk2),
            .pair(old: nil, new: pureAdd1),
            .pair(old: nil, new: pureAdd2),
            .pair(old: ctx3, new: ctx3),
            .pair(old: extraDel1, new: shortAdd),
            .pair(old: extraDel2, new: nil)
        ]

        expectEqual(rows.map(\.kind), expectedKinds, "pairSplitRows should align metadata, hunks, context, paired edits, pure deletions, and pure additions")
        expectEqual(Set(rows.map(\.id)).count, rows.count, "SplitDiffRow ids must be unique")
        expectEqual(rows.count > 3 ? rows[3].oldLine : nil, del1, "Paired row oldLine accessor returns deletion")
        expectEqual(rows.count > 3 ? rows[3].newLine : nil, add1, "Paired row newLine accessor returns addition")
    }

    // 6. InspectorWorkspace state machine
    @MainActor private static func testInspectorWorkspace() {
        var workspace = InspectorWorkspace()
        expectEqual(workspace.activeTab, nil, "Default active tab is nil when no tabs are open")
        expectEqual(InspectorTab.pinnedTabs, [], "Pinned tabs should be empty (Review is unpinned and Context was removed)")
        expectEqual(workspace.openTabs.count, 0, "Workspace starts with zero open tabs")

        // Review (.changes) and Terminal (.terminal) are closable, reorderable tabs
        let terminalID = UUID()
        let terminalTab = InspectorTab.terminal(id: terminalID)
        expectEqual(InspectorTab.changes.isPinned, false, "Review (.changes) is not pinned")
        expectEqual(terminalTab.isPinned, false, "Terminal tab is not pinned")
        expectEqual(terminalTab.terminalTabID, terminalID, "terminalTabID extracts tab UUID")

        workspace.open(.changes)
        expectEqual(workspace.activeTab, .changes, "Opening Review activates .changes")
        workspace.close(.changes)
        expectEqual(workspace.activeTab, nil, "Closing Review leaves activeTab nil")
        expect(workspace.openTabs.isEmpty, "Closing Review removes it from openTabs")

        let fileA = InspectorTab.file(path: "/repo/A.swift")
        let diffA = InspectorTab.diff(path: "A.swift", source: .workingTree)
        let fileB = InspectorTab.file(path: "/repo/B.swift")

        workspace.open(fileA, highlightLine: 12)
        expectEqual(workspace.activeTab, fileA, "Should activate fileA")
        expectEqual(workspace.pendingHighlightLine, 12, "Should set pendingHighlightLine to 12")

        workspace.open(diffA)
        workspace.open(fileB)
        let countBeforeDup = workspace.openTabs.count

        // Duplicate open deduplicates and updates pendingHighlightLine
        workspace.open(fileA, highlightLine: 88)
        expectEqual(workspace.openTabs.count, countBeforeDup, "Re-opening fileA should not duplicate tab")
        expectEqual(workspace.activeTab, fileA, "Re-opening fileA should focus it")
        expectEqual(workspace.pendingHighlightLine, 88, "Re-opening fileA should update pendingHighlightLine")

        workspace.open(diffA, highlightLine: 5)
        expectEqual(workspace.openTabs.count, countBeforeDup, "Re-opening diffA should not duplicate tab")
        expectEqual(workspace.pendingHighlightLine, 5, "Re-opening diffA should update pendingHighlightLine")

        // Close active tab -> adjacent tab (right neighbor: fileB)
        workspace.close(diffA)
        expectEqual(workspace.activeTab, fileB, "Closing diffA should fall back to adjacent tab fileB")

        // Close fileB -> left neighbor fileA
        workspace.close(fileB)
        expectEqual(workspace.activeTab, fileA, "Closing last tab on right should fall back to fileA")

        // Close remaining tab -> empty workspace (nil)
        workspace.close(fileA)
        expectEqual(workspace.activeTab, nil, "When all tabs are closed, activeTab becomes nil")

        // closeOthers keeps only target tab
        workspace.open(.changes)
        workspace.open(fileA)
        workspace.open(fileB)
        workspace.open(terminalTab)
        workspace.closeOthers(except: fileA)
        expectEqual(workspace.openTabs, [fileA], "closeOthers retains only target tab")
        expectEqual(workspace.activeTab, fileA, "closeOthers activates target fileA")

        // Drag-to-reorder tabs preserves activeTab (including Review & Terminal)
        let sidecarTab = InspectorTab.sidecar(id: UUID())
        workspace.open(.changes)
        workspace.open(terminalTab)
        workspace.open(sidecarTab)
        // dynamicTabs: [fileA, .changes, terminalTab, sidecarTab]
        workspace.moveDynamicTab(fileA, to: sidecarTab)
        expectEqual(workspace.dynamicTabs, [.changes, terminalTab, sidecarTab, fileA], "moveDynamicTab rightward places source at target index")
        workspace.moveDynamicTab(.changes, to: terminalTab)
        expectEqual(workspace.dynamicTabs, [terminalTab, .changes, sidecarTab, fileA], "Review (.changes) can be reordered freely")
        workspace.moveDynamicTab(fileA, to: terminalTab)
        expectEqual(workspace.dynamicTabs, [fileA, terminalTab, .changes, sidecarTab], "moveDynamicTab leftward places source before target")
        expectEqual(workspace.dynamicTabsToRight(of: fileA), [terminalTab, .changes, sidecarTab], "dynamicTabsToRight returns tabs after anchor")
        expectEqual(workspace.dynamicTabsToRight(of: sidecarTab), [], "dynamicTabsToRight is empty for rightmost tab")
        workspace.closeOthers(except: fileA)

        // switchDiffTabSource replaces in place preserving tab index
        let diffWT = InspectorTab.diff(path: "Sources/Foo.swift", source: .workingTree)
        let diffStaged = InspectorTab.diff(path: "Sources/Foo.swift", source: .staged)
        let diffSession = InspectorTab.diff(path: "Sources/Foo.swift", source: .sessionWrite)
        workspace.open(diffWT)
        workspace.open(fileB)
        let indexBeforeSwitch = workspace.openTabs.firstIndex(of: diffWT)
        workspace.switchDiffTabSource(path: "Sources/Foo.swift", from: .workingTree, to: .staged)
        expectEqual(workspace.openTabs.firstIndex(of: diffStaged), indexBeforeSwitch, "switchDiffTabSource replaces diff tab in place at original index")
        expect(!workspace.openTabs.contains(diffWT), "switchDiffTabSource removes old diff source tab")
        expectEqual(workspace.activeTab, diffStaged, "switchDiffTabSource activates new diff source tab")

        // switchDiffTabSource deduplicates cleanly when target source is already open
        workspace.open(diffSession)
        let countBeforeDedup = workspace.openTabs.count
        workspace.switchDiffTabSource(path: "Sources/Foo.swift", from: .sessionWrite, to: .staged)
        expectEqual(workspace.openTabs.count, countBeforeDedup - 1, "switchDiffTabSource deduplicates when target source tab is already open")
        expect(!workspace.openTabs.contains(diffSession), "switchDiffTabSource removes duplicate source tab")
        expectEqual(workspace.activeTab, diffStaged, "switchDiffTabSource focuses existing target source tab")
        expectEqual(workspace.openTabs.filter { $0 == diffStaged }.count, 1, "Target diff source tab appears exactly once")
    }

    // 7. SharedDocumentStore
    @MainActor
    private static func testSharedDocumentStore() async {
        guard let dir = try? makeTempDir() else {
            expect(false, "Failed to create temp directory for SharedDocumentStore test")
            return
        }
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("note.swift")
        try? Data("let v = 1\n".utf8).write(to: fileURL)

        let store = SharedDocumentStore()
        do {
            let b1 = try store.open(path: fileURL.path, referrerKey: "session:1")
            expectEqual(b1.text, "let v = 1\n", "Initial buffer text matches disk")
            expect(!b1.isDirty, "Freshly opened buffer is clean")

            let b2 = try store.open(path: fileURL.path, referrerKey: "session:2")
            expectEqual(b2.referrerKeys, Set(["session:1", "session:2"]), "Both referrers share one buffer")

            // Clean external change -> auto hot reload
            try Data("let v = 2\n".utf8).write(to: fileURL)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.text, "let v = 2\n", "Clean buffer auto-reloads on disk change")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, false, "Auto-reloaded buffer stays clean")
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, false, "Clean auto-reload has no conflict")

            // Dirty edit + external change -> conflict flagged, local edits preserved
            store.updateText(path: fileURL.path, text: "let v = 999\n")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, true, "Edited buffer becomes dirty")
            expectEqual(store.dirtyBuffers(forReferrer: "session:1").count, 1, "Dirty buffer visible to session:1")
            expectEqual(store.dirtyBuffers(forReferrer: "session:2").count, 1, "Dirty buffer visible to session:2")
            expectEqual(store.allDirtyBuffers().count, 1, "allDirtyBuffers reports single shared buffer")

            try Data("let v = 3\n".utf8).write(to: fileURL)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, true, "Dirty buffer flags external conflict")
            expectEqual(store.buffer(for: fileURL.path)?.text, "let v = 999\n", "Dirty buffer preserves local edits")

            // Save atomically clears dirty and conflict
            try store.save(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, false, "Saved buffer clears isDirty")
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, false, "Saved buffer clears conflict")
            let diskAfterSave = try String(contentsOf: fileURL, encoding: .utf8)
            expectEqual(diskAfterSave, "let v = 999\n", "Atomic save persists buffer text")

            // Transient disappearance of clean buffer followed by byte-identical reappearance clears conflict & read-only
            try FileManager.default.removeItem(at: fileURL)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, true, "Missing clean buffer flags conflict")
            expectEqual(store.buffer(for: fileURL.path)?.isReadOnly, true, "Missing clean buffer marks read-only")
            try Data("let v = 999\n".utf8).write(to: fileURL)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, false, "Reappearing identical clean buffer clears conflict")
            expectEqual(store.buffer(for: fileURL.path)?.isReadOnly, false, "Reappearing identical clean buffer clears read-only")
            expectEqual(store.buffer(for: fileURL.path)?.readOnlyReason, nil, "Reappearing identical clean buffer clears readOnlyReason")

            // chmod without content change refreshes isReadOnly and readOnlyReason
            try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: fileURL.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path) }
            store.checkExternalChange(path: fileURL.path)
            let expectedReadOnlyAfterChmod = !FileManager.default.isWritableFile(atPath: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.isReadOnly, expectedReadOnlyAfterChmod, "chmod 444 refreshes isReadOnly on unchanged hash")
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: fileURL.path)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.isReadOnly, false, "chmod 644 restores writable state on unchanged hash")
            expectEqual(store.buffer(for: fileURL.path)?.readOnlyReason, nil, "chmod 644 clears readOnlyReason on unchanged hash")

            // Releasing one referrer retains buffer; releasing both clean referrers drops buffer
            store.release(path: fileURL.path, referrerKey: "session:1")
            expect(store.buffer(for: fileURL.path) != nil, "Buffer remains while session:2 still references it")
            store.release(path: fileURL.path, referrerKey: "session:2")
            expect(store.buffer(for: fileURL.path) == nil, "Clean buffer is removed after all referrers release")

            // Discarding edits on an existing modified file reloads disk and clears dirty/conflict
            _ = try store.open(path: fileURL.path, referrerKey: "session:3")
            store.updateText(path: fileURL.path, text: "let v = 1000\n")
            try Data("let v = 10\n".utf8).write(to: fileURL)
            store.discardEdits(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.text, "let v = 10\n", "discardEdits reloads readable file from disk")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, false, "discardEdits clears isDirty for readable file")
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, false, "discardEdits clears conflict for readable file")

            // Discarding edits on a deleted dirty file clears dirty and allows release to evict cleanly
            store.updateText(path: fileURL.path, text: "let v = 2000\n")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, true, "Buffer is dirty before deletion")
            try FileManager.default.removeItem(at: fileURL)
            store.discardEdits(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, false, "discardEdits clears isDirty on deleted file")
            expectEqual(store.buffer(for: fileURL.path)?.text, "let v = 10\n", "discardEdits reverts text to savedSnapshot on deleted file")
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, true, "discardEdits flags conflict on deleted file")
            expectEqual(store.buffer(for: fileURL.path)?.isReadOnly, true, "discardEdits marks deleted file read-only")
            store.release(path: fileURL.path, referrerKey: "session:3")
            expect(store.buffer(for: fileURL.path) == nil, "Deleted file buffer is evicted once released after discardEdits")

            // Reopening after file is recreated never resurrects discarded edits
            try Data("let v = 42\n".utf8).write(to: fileURL)
            let reopened = try store.open(path: fileURL.path, referrerKey: "session:4")
            expectEqual(reopened.text, "let v = 42\n", "Reopening recreated file loads disk content without discarded edits")

            // Discarding edits on an already-unreferenced dirty buffer evicts it immediately
            store.updateText(path: fileURL.path, text: "let v = 3000\n")
            try FileManager.default.removeItem(at: fileURL)
            store.release(path: fileURL.path, referrerKey: "session:4")
            expect(store.buffer(for: fileURL.path) != nil, "Dirty buffer survives release before explicit discard")
            store.discardEdits(path: fileURL.path)
            expect(store.buffer(for: fileURL.path) == nil, "discardEdits immediately evicts unreferenced dirty buffer")

            // keepLocalEdits updates savedSnapshot to new disk text so undoing back to old text remains isDirty == true
            try Data("A\n".utf8).write(to: fileURL)
            _ = try store.open(path: fileURL.path, referrerKey: "session:5")
            store.updateText(path: fileURL.path, text: "B\n")
            try Data("C\n".utf8).write(to: fileURL)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, true, "External change to C flags conflict")
            store.keepLocalEdits(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, false, "keepLocalEdits clears conflict")
            expectEqual(store.buffer(for: fileURL.path)?.savedSnapshot, "C\n", "keepLocalEdits updates savedSnapshot to disk text C")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, true, "Local edits B remain dirty against disk C")
            store.updateText(path: fileURL.path, text: "A\n")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, true, "Undoing back to pre-conflict text A still reports isDirty == true against disk C")
            store.updateText(path: fileURL.path, text: "C\n")
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, false, "Editing to match disk text C clears isDirty")

            // Dirty file deleted on disk sets removedReadOnlyReason while remaining editable, and save recreates it cleanly
            store.updateText(path: fileURL.path, text: "recreated\n")
            try FileManager.default.removeItem(at: fileURL)
            store.checkExternalChange(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, true, "Deleted dirty buffer flags conflict")
            expectEqual(store.buffer(for: fileURL.path)?.isReadOnly, false, "Deleted dirty buffer stays editable so user can save")
            expectEqual(store.buffer(for: fileURL.path)?.readOnlyReason, SharedDocumentStore.removedReadOnlyReason, "Deleted dirty buffer records removedReadOnlyReason")
            try store.save(path: fileURL.path)
            expectEqual(store.buffer(for: fileURL.path)?.isDirty, false, "Saving deleted dirty buffer clears isDirty")
            expectEqual(store.buffer(for: fileURL.path)?.hasExternalConflict, false, "Saving deleted dirty buffer clears conflict")
            expectEqual(store.buffer(for: fileURL.path)?.readOnlyReason, nil, "Saving deleted dirty buffer clears removedReadOnlyReason")
            expectEqual(try String(contentsOf: fileURL, encoding: .utf8), "recreated\n", "Saving deleted dirty buffer recreates file on disk")
            store.release(path: fileURL.path, referrerKey: "session:5")
        } catch {
            expect(false, "Unexpected SharedDocumentStore error: \(error)")
        }
    }

    // 8. NotificationPolicy & SessionAttention
    @MainActor private static func testNotificationPolicyAndAttention() {
        expect(SessionAttention.none < .unreadDone, "none < unreadDone")
        expect(SessionAttention.unreadDone < .failed, "unreadDone < failed")
        expect(SessionAttention.failed < .needsInput, "failed < needsInput")

        // Active + selected session suppresses everything
        for event in [NotificationEventKind.completion, .failure, .extensionDialog] {
            expect(!NotificationPolicy.shouldDeliver(event: event, enabled: true, isAppActive: true, isSelectedSession: true, turnDuration: 60),
                   "Active selected session must suppress \(event)")
            expect(!NotificationPolicy.shouldDeliver(event: event, enabled: false, isAppActive: false, isSelectedSession: false, turnDuration: 60),
                   "Disabled setting must suppress \(event)")
        }

        // Completion requires duration >= 5.0 AND (background OR non-selected)
        expect(!NotificationPolicy.shouldDeliver(event: .completion, enabled: true, isAppActive: false, isSelectedSession: true, turnDuration: 4.9),
               "Completion under 5s must be suppressed")
        expect(!NotificationPolicy.shouldDeliver(event: .completion, enabled: true, isAppActive: false, isSelectedSession: false, turnDuration: nil),
               "Completion with nil duration must be suppressed")
        expect(NotificationPolicy.shouldDeliver(event: .completion, enabled: true, isAppActive: false, isSelectedSession: true, turnDuration: 5.0),
               "Completion >= 5s in background must deliver")
        expect(NotificationPolicy.shouldDeliver(event: .completion, enabled: true, isAppActive: true, isSelectedSession: false, turnDuration: 5.0),
               "Completion >= 5s for non-selected session must deliver")

        // Failure & extensionDialog deliver immediately when background OR non-selected
        expect(NotificationPolicy.shouldDeliver(event: .failure, enabled: true, isAppActive: false, isSelectedSession: true, turnDuration: nil),
               "Failure in background delivers immediately")
        expect(NotificationPolicy.shouldDeliver(event: .failure, enabled: true, isAppActive: true, isSelectedSession: false, turnDuration: 0.2),
               "Failure in non-selected session delivers immediately")
        expect(NotificationPolicy.shouldDeliver(event: .extensionDialog, enabled: true, isAppActive: false, isSelectedSession: true, turnDuration: nil),
               "Extension dialog in background delivers immediately")
        expect(NotificationPolicy.shouldDeliver(event: .extensionDialog, enabled: true, isAppActive: true, isSelectedSession: false, turnDuration: nil),
               "Extension dialog in non-selected session delivers immediately")
    }

    // 9. SystemNotificationService safe no-op without .app bundle
    @MainActor
    private static func testSystemNotificationServiceNoBundle() async {
        expect(!SystemNotificationService.isNotificationCenterAvailable,
               "Standalone swiftc binary should not report .app notification center availability")
        let service = SystemNotificationService()
        let authorized = await service.requestAuthorizationIfNeeded()
        expect(!authorized, "requestAuthorizationIfNeeded should safely return false without .app bundle")
        let delivered = await service.deliver(
            event: .failure,
            title: "Test",
            body: "No crash",
            sessionKey: "session:test",
            enabled: true,
            isAppActive: false,
            isSelectedSession: false,
            turnDuration: 10
        )
        expect(!delivered, "deliver should safely return false without .app bundle")
    }

    // 10. MarkdownFileLinkPreprocessor
    @MainActor private static func testMarkdownFileLinkPreprocessor() {
        // 1. Bare path:line in prose is rewritten to picode:// link
        let prose = "Check Sources/Hit.swift:42 and Sources/Plain.swift next."
        let preprocessedProse = MarkdownFileLinkPreprocessor.preprocess(prose)
        expectEqual(
            preprocessedProse,
            "Check [Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42) and [Sources/Plain.swift](picode://file?path=Sources/Plain.swift) next.",
            "Prose path:line and path should rewrite to picode:// links"
        )

        // 2. Closed backtick and tilde fenced code blocks preserve contents verbatim; prose after fence still links
        let closedBacktickFence = """
        Before Sources/Hit.swift:42
        ```swift
        // Sources/Ignored.swift:9
        let path = "Sources/Ignored.swift:9"
        ```
        After Sources/After.swift:12
        """
        let closedBacktickResult = MarkdownFileLinkPreprocessor.preprocess(closedBacktickFence)
        expect(
            closedBacktickResult.contains("[Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42)"),
            "Prose before backtick fence should be linked"
        )
        expect(
            closedBacktickResult.contains("// Sources/Ignored.swift:9")
                && !closedBacktickResult.contains("picode://file?path=Sources/Ignored.swift"),
            "Paths inside closed backtick fence must remain untouched"
        )
        expect(
            closedBacktickResult.contains("[Sources/After.swift:12](picode://file?path=Sources/After.swift&line=12)"),
            "Prose after closed backtick fence should be linked"
        )

        let closedTildeFence = """
        ~~~text
        Sources/TildeIgnored.swift:7
        ~~~
        Then Sources/AfterTilde.swift:15
        """
        let closedTildeResult = MarkdownFileLinkPreprocessor.preprocess(closedTildeFence)
        expect(
            closedTildeResult.contains("Sources/TildeIgnored.swift:7")
                && !closedTildeResult.contains("picode://file?path=Sources/TildeIgnored.swift"),
            "Paths inside closed tilde fence must remain untouched"
        )
        expect(
            closedTildeResult.contains("[Sources/AfterTilde.swift:15](picode://file?path=Sources/AfterTilde.swift&line=15)"),
            "Prose after closed tilde fence should be linked"
        )

        // 3. Streaming unclosed fenced code blocks stay protected through EOF
        let unclosedBacktickFence = """
        Intro Sources/Hit.swift:42

        ```swift
        // Streaming partial block
        Sources/Ignored.swift:9
        """
        let unclosedBacktickResult = MarkdownFileLinkPreprocessor.preprocess(unclosedBacktickFence)
        expect(
            unclosedBacktickResult.contains("[Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42)"),
            "Prose before unclosed fence should still be linked"
        )
        expect(
            unclosedBacktickResult.contains("Sources/Ignored.swift:9")
                && !unclosedBacktickResult.contains("picode://file?path=Sources/Ignored.swift"),
            "Paths inside streaming unclosed backtick fence must remain untouched"
        )

        let unclosedTildeFence = "~~~\nSources/UnclosedTilde.swift:11"
        expectEqual(
            MarkdownFileLinkPreprocessor.preprocess(unclosedTildeFence),
            unclosedTildeFence,
            "Paths inside streaming unclosed tilde fence must remain untouched"
        )

        // 4. Inline code spans (single and multi-backtick, plus single-line triple-backtick inline span)
        let inlineCode = "Look at `Sources/AlsoIgnored.swift:3`, ``Sources/Double.swift:5``, and Sources/Hit.swift:42."
        let inlineCodeResult = MarkdownFileLinkPreprocessor.preprocess(inlineCode)
        expectEqual(
            inlineCodeResult,
            "Look at `Sources/AlsoIgnored.swift:3`, ``Sources/Double.swift:5``, and [Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42).",
            "Inline code spans must remain untouched while adjacent prose links"
        )

        let inlineTriple = "Inline ```Sources/InlineTriple.swift:8``` then Sources/Hit.swift:42"
        let inlineTripleResult = MarkdownFileLinkPreprocessor.preprocess(inlineTriple)
        expectEqual(
            inlineTripleResult,
            "Inline ```Sources/InlineTriple.swift:8``` then [Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42)",
            "Inline triple-backtick span must not falsely open a fenced code block"
        )

        let streamingUnclosedInline = "Opening `Sources/InProgress.swift:4"
        expectEqual(
            MarkdownFileLinkPreprocessor.preprocess(streamingUnclosedInline),
            streamingUnclosedInline,
            "Streaming unclosed inline code span must remain untouched"
        )

        // 5. Existing Markdown links, images, autolinks, and task checkboxes
        let existingLinks = """
        Keep [Foo](https://example.com) and [Sources/Already.swift:7](picode://file?path=Sources/Already.swift&line=7) and [See Sources/Label.swift:8](https://example.com/Sources/Dest.swift) and ![img](Assets/pic.png) and <https://example.com/Sources/Auto.swift>.
        - [x] Fix Sources/Hit.swift:42
        """
        let existingLinksResult = MarkdownFileLinkPreprocessor.preprocess(existingLinks)
        expect(existingLinksResult.contains("[Foo](https://example.com)"), "Standard Markdown link must remain untouched")
        expect(
            existingLinksResult.contains("[Sources/Already.swift:7](picode://file?path=Sources/Already.swift&line=7)")
                && !existingLinksResult.contains("[[Sources/Already.swift:7]"),
            "Existing picode:// link must not double-wrap or nest"
        )
        expect(
            existingLinksResult.contains("[See Sources/Label.swift:8](https://example.com/Sources/Dest.swift)"),
            "Existing link with file path in label/URL must not nest"
        )
        expect(existingLinksResult.contains("![img](Assets/pic.png)"), "Markdown image must remain untouched")
        expect(existingLinksResult.contains("<https://example.com/Sources/Auto.swift>"), "Autolink must remain untouched")
        expect(
            existingLinksResult.contains("- [x] Fix [Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42)"),
            "Task list checkbox must not block bare path linking on the same line"
        )

        // 6. 100KB mixed Markdown document completes quickly and preserves all invariants
        let chunk = """
        Review Sources/Hit.swift:42 along with `Sources/AlsoIgnored.swift:3` and [Foo](https://example.com).

        ```swift
        // Sources/Ignored.swift:9
        func render() { print("Sources/Ignored.swift:9") }
        ```

        ~~~bash
        echo Sources/TildeIgnored.swift:10
        ~~~

        """
        let repeats = (105_000 / chunk.utf8.count) + 1
        var largeDoc = String(repeating: chunk, count: repeats)
        largeDoc += "\n```swift\n// trailing unclosed Sources/TrailingIgnored.swift:99\n"
        expect(largeDoc.utf8.count >= 100_000, "Stress fixture must be >= 100KB (got \(largeDoc.utf8.count) bytes)")

        let start = CFAbsoluteTimeGetCurrent()
        let largeOutput = MarkdownFileLinkPreprocessor.preprocess(largeDoc)
        let elapsed = CFAbsoluteTimeGetCurrent() - start

        expect(elapsed < 2.0, "100KB preprocess should finish well within 2.0s (took \(String(format: "%.3f", elapsed))s)")
        expect(largeOutput.contains("[Sources/Hit.swift:42](picode://file?path=Sources/Hit.swift&line=42)"), "100KB output should link prose paths")
        expect(!largeOutput.contains("picode://file?path=Sources/Ignored.swift"), "100KB output must not link paths inside backtick fences")
        expect(!largeOutput.contains("picode://file?path=Sources/AlsoIgnored.swift"), "100KB output must not link inline code paths")
        expect(!largeOutput.contains("picode://file?path=Sources/TildeIgnored.swift"), "100KB output must not link paths inside tilde fences")
        expect(!largeOutput.contains("picode://file?path=Sources/TrailingIgnored.swift"), "100KB output must not link paths inside unclosed trailing fence")
        expect(largeOutput.contains("[Foo](https://example.com)"), "100KB output must preserve existing Markdown links")
    }

    // 11. DraftStore.setTextPreservingAttachments
    @MainActor private static func testDraftStorePreservingAttachments() {
        guard let dir = try? makeTempDir() else {
            expect(false, "Failed to create temp directory for DraftStore test")
            return
        }
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = DraftStore(fileURL: dir.appendingPathComponent("drafts.json"))
        let key = "session:/repo/test.jsonl"
        let attachment = Attachment(
            kind: .image,
            fileName: "screenshot.png",
            mimeType: "image/png",
            byteSize: 4,
            imageData: "iVBORw=="
        )

        store.setText("initial draft", for: key, attachments: [attachment])
        expectEqual(store.draft(for: key)?.attachmentNames, ["screenshot.png"], "Initial draft stores attachmentNames")

        // Updating text with non-empty content preserves attachmentNames
        store.setTextPreservingAttachments("initial draft\n\nreview comment", for: key)
        expectEqual(store.draft(for: key)?.text, "initial draft\n\nreview comment", "setTextPreservingAttachments updates text")
        expectEqual(store.draft(for: key)?.attachmentNames, ["screenshot.png"], "setTextPreservingAttachments preserves attachmentNames on non-empty text")

        // Updating text to empty/whitespace preserves draft when attachmentNames is non-empty
        store.setTextPreservingAttachments("   \n", for: key)
        expect(store.draft(for: key) != nil, "Draft stays present when text is empty but attachmentNames exist")
        expectEqual(store.draft(for: key)?.attachmentNames, ["screenshot.png"], "setTextPreservingAttachments preserves attachmentNames on empty text")

        // Clearing attachments and setting empty text deletes the draft
        let noAttachKey = "session:/repo/no-attach.jsonl"
        store.setTextPreservingAttachments("review only", for: noAttachKey)
        expectEqual(store.draft(for: noAttachKey)?.text, "review only", "Draft created for text without attachments")
        expectEqual(store.draft(for: noAttachKey)?.attachmentNames, [], "New draft has empty attachmentNames")
        store.setTextPreservingAttachments("  \t\n ", for: noAttachKey)
        expect(store.draft(for: noAttachKey) == nil, "Draft is deleted only when both trimmed text and attachmentNames are empty")
    }

    // 12. ContextBudget RPC decoding, snapshot resolution, and 10x8 waffle grid
    @MainActor private static func testContextBudgetSnapshot() {
        // 1. Decode full get_session_stats JSON including pi-rs contextBudget
        let statsJSON = JSONValue.object([
            "sessionId": .string("sess-budget-1"),
            "userMessages": .number(4),
            "assistantMessages": .number(4),
            "totalMessages": .number(10),
            "tokens": .object([
                "input": .number(3_000),
                "output": .number(12_000),
                "cacheRead": .number(49_000),
                "cacheWrite": .number(1_000),
                "total": .number(65_000),
            ]),
            "cost": .number(0.017),
            "contextUsage": .object([
                "tokens": .number(54_000),
                "contextWindow": .number(1_048_576),
                "percent": .number(5.15),
            ]),
            "contextBudget": .object([
                "request": .object([
                    "model": .string("claude-sonnet-4-5"),
                    "estimatedTokens": .number(54_000),
                    "categories": .array([
                        .object([
                            "category": .string("systemPrompt"),
                            "tokens": .number(1_100),
                            "items": .array([.object(["name": .string("System prompt"), "tokens": .number(1_100)])]),
                        ]),
                        .object([
                            "category": .string("systemTools"),
                            "tokens": .number(3_900),
                            "items": .array([
                                .object(["name": .string("read"), "tokens": .number(1_900)]),
                                .object(["name": .string("bash"), "tokens": .number(2_000)]),
                            ]),
                        ]),
                        .object([
                            "category": .string("skills"),
                            "tokens": .number(12_000),
                            "items": .array([.object(["name": .string("skill-a"), "tokens": .number(12_000)])]),
                        ]),
                        .object([
                            "category": .string("messages"),
                            "tokens": .number(37_000),
                            "items": .array([.object(["name": .string("10 messages"), "tokens": .number(37_000)])]),
                        ]),
                        .object([
                            "category": .string("mcpTools"),
                            "tokens": .number(0),
                            "items": .array([]),
                        ]),
                        .object([
                            "category": .string("memoryFiles"),
                            "tokens": .number(0),
                            "items": .array([]),
                        ]),
                    ]),
                    "undeclaredMcpTools": .array([]),
                ]),
                "contextWindow": .number(1_048_576),
                "reserveTokens": .number(0),
                "freeTokens": .number(994_576),
            ]),
        ])

        let stats = PiSessionStats(json: statsJSON)
        expect(stats.contextBudget != nil, "PiSessionStats decodes contextBudget payload")
        expectEqual(stats.contextBudget?.request.estimatedTokens, 54_000, "Decoded estimatedTokens matches payload")
        expectEqual(stats.contextBudget?.freeTokens, 994_576, "Decoded freeTokens matches payload")

        guard let snapshot = ContextBudgetSnapshot.resolve(stats: stats, modelContextWindow: 200_000) else {
            expect(false, "Expected non-nil ContextBudgetSnapshot")
            return
        }
        expectEqual(snapshot.contextWindow, 1_048_576, "Context window prefers RPC stats over model fallback")
        expectEqual(snapshot.usedTokens, 54_000, "Used tokens reads reported contextUsage tokens")
        expectEqual(snapshot.roundedPercent, 5, "Rounded percent rounds 5.15% to 5%")
        expect(snapshot.hasCategoryBreakdown, "Breakdown flag is true when contextBudget is present")
        expectEqual(
            snapshot.segments.map(\.kind),
            [.systemPrompt, .tools, .skills, .messages, .freeSpace],
            "Zero-token optional categories are omitted while non-zero categories stay in order"
        )
        expectEqual(snapshot.gridCells.count, 80, "Waffle grid always contains exactly 80 cells")
        expectEqual(snapshot.gridCells.filter { $0 == .systemPrompt }.count, 1, "0.1% systemPrompt still gets 1 visible cell")
        expectEqual(snapshot.gridCells.filter { $0 == .tools }.count, 1, "0.4% tools gets 1 visible cell")
        expectEqual(snapshot.gridCells.filter { $0 == .skills }.count, 1, "1.1% skills gets 1 visible cell")
        expectEqual(snapshot.gridCells.filter { $0 == .messages }.count, 3, "3.6% messages gets 3 cells")
        expectEqual(snapshot.gridCells.filter { $0 == .freeSpace }.count, 74, "Free space fills remaining 74 cells")

        expectEqual(snapshot.sessionSummary?.inputTokens, 53_000, "Session input totals uncached + cacheRead + cacheWrite")
        expectEqual(snapshot.sessionSummary?.outputTokens, 12_000, "Session output matches stats.tokens.output")
        expectEqual(snapshot.sessionSummary?.cacheHitPercent, 92, "Cache hit rate computes 49k / 53k = 92%")

        // 2. Breakdown with MCP tools, memory files, and autocompact reserve buffer
        let richBudgetJSON = JSONValue.object([
            "tokens": .object(["input": .number(10_000), "output": .number(2_000)]),
            "cost": .number(0.05),
            "contextBudget": .object([
                "request": .object([
                    "model": .string("gpt-5"),
                    "estimatedTokens": .number(40_000),
                    "categories": .array([
                        .object(["category": .string("systemPrompt"), "tokens": .number(2_000), "items": .array([])]),
                        .object(["category": .string("systemTools"), "tokens": .number(4_000), "items": .array([])]),
                        .object(["category": .string("mcpTools"), "tokens": .number(6_000), "items": .array([])]),
                        .object(["category": .string("memoryFiles"), "tokens": .number(3_000), "items": .array([])]),
                        .object(["category": .string("messages"), "tokens": .number(25_000), "items": .array([])]),
                    ]),
                    "undeclaredMcpTools": .array([.string("lazy_tool")]),
                ]),
                "contextWindow": .number(200_000),
                "reserveTokens": .number(16_000),
                "freeTokens": .number(144_000),
            ]),
        ])
        let richSnapshot = ContextBudgetSnapshot.resolve(stats: PiSessionStats(json: richBudgetJSON), modelContextWindow: nil)
        expectEqual(
            richSnapshot?.segments.map(\.kind),
            [.systemPrompt, .tools, .mcpTools, .memoryFiles, .messages, .reserve, .freeSpace],
            "MCP tools, memory files, and reserve buffer appear when non-zero"
        )
        expectEqual(richSnapshot?.undeclaredMcpToolCount, 1, "Tracks undeclared MCP tool count")
        expectEqual(richSnapshot?.sessionSummary?.cacheHitPercent, nil, "Cache hit percent is nil when cacheRead is 0")
        expectEqual(richSnapshot?.gridCells.count, 80, "Rich breakdown grid still totals 80 cells")

        // 3. Honest fallback when contextBudget is absent (e.g. restored session before next turn)
        let fallbackStats = PiSessionStats(json: .object([
            "contextUsage": .object([
                "tokens": .number(40_000),
                "contextWindow": .number(200_000),
                "percent": .number(20.0),
            ]),
        ]))
        let fallback = ContextBudgetSnapshot.resolve(stats: fallbackStats, modelContextWindow: 200_000)
        expectEqual(fallback?.hasCategoryBreakdown, false, "Fallback snapshot marks hasCategoryBreakdown false")
        expectEqual(fallback?.segments.map(\.kind), [.used, .freeSpace], "Fallback shows honest Used + Free space without fabricating categories")
        expectEqual(fallback?.gridCells.filter { $0 == .used }.count, 16, "20% fallback fills 16 of 80 cells")
        expectEqual(fallback?.gridCells.filter { $0 == .freeSpace }.count, 64, "80% free fills 64 of 80 cells")

        // 4. Fresh session with known model context window shows 0% all-free grid
        let fresh = ContextBudgetSnapshot.resolve(stats: nil, modelContextWindow: 200_000)
        expectEqual(fresh?.roundedPercent, 0, "Fresh session resolves to 0%")
        expectEqual(fresh?.segments.map(\.kind), [.freeSpace], "Fresh session shows only Free space")
        expectEqual(fresh?.gridCells.filter { $0 == .freeSpace }.count, 80, "Fresh session fills all 80 cells with freeSpace")

        // 5. Unknown context window resolves to nil; NaN percent is safely guarded
        expect(ContextBudgetSnapshot.resolve(stats: nil, modelContextWindow: nil) == nil, "No window returns nil")
        let nanStats = PiSessionStats(json: .object([
            "contextUsage": .object([
                "tokens": .number(50_000),
                "contextWindow": .number(100_000),
                "percent": .number(Double.nan),
            ]),
        ]))
        let nanResolved = ContextBudgetSnapshot.resolve(stats: nanStats, modelContextWindow: nil)
        expectEqual(nanResolved?.roundedPercent, 50, "Non-finite percent falls back to tokens/window calculation")

        // 6. Full / oversubscribed context window distributes all 80 cells without dropping non-zero categories
        let oversubscribedSegments = [
            ContextBudgetSegment(kind: .systemPrompt, tokens: 2_000, percent: 2.0),
            ContextBudgetSegment(kind: .tools, tokens: 4_000, percent: 4.0),
            ContextBudgetSegment(kind: .messages, tokens: 110_000, percent: 100.0),
            ContextBudgetSegment(kind: .freeSpace, tokens: 0, percent: 0.0),
        ]
        let fullCells = ContextBudgetSnapshot.allocateGridCells(segments: oversubscribedSegments, contextWindow: 100_000)
        expectEqual(fullCells.count, 80, "Oversubscribed grid still clamps strictly to 80 cells")
        expectEqual(fullCells.filter { $0 == .freeSpace }.count, 0, "Zero free tokens gets 0 free cells")
        expect(fullCells.contains(.systemPrompt) && fullCells.contains(.tools) && fullCells.contains(.messages), "Non-zero categories stay visible even when oversubscribed")

        // 7. Compact token & percent formatters
        expectEqual(ContextBudgetSnapshot.formatCompactTokens(420), "420", "Sub-1k tokens stay raw integer")
        expectEqual(ContextBudgetSnapshot.formatCompactTokens(1_100), "1.1k", "1.1k preserves one decimal")
        expectEqual(ContextBudgetSnapshot.formatCompactTokens(12_400), "12k", "10k+ rounds to whole k")
        expectEqual(ContextBudgetSnapshot.formatCompactTokens(994_000), "994k", "994k stays in k")
        expectEqual(ContextBudgetSnapshot.formatCompactTokens(1_048_576), "1.0M", "1M formats cleanly with M")
        expectEqual(ContextBudgetSnapshot.formatPercent(0.1), "0.1%", "Percent formats single decimal")
        expectEqual(ContextBudgetSnapshot.formatPercent(100.0), "100%", "100% drops redundant .0")

        // 8. Fresh session with zero measured tokens but non-zero live baseline budget
        let freshWithBaselineStats = PiSessionStats(json: .object([
            "contextUsage": .object([
                "tokens": .number(0),
                "contextWindow": .number(1_048_576),
                "percent": .number(0.0),
            ]),
            "contextBudget": .object([
                "request": .object([
                    "model": .string("claude-sonnet-4-5"),
                    "estimatedTokens": .number(17_000),
                    "categories": .array([
                        .object(["category": .string("systemPrompt"), "tokens": .number(1_100), "items": .array([])]),
                        .object(["category": .string("systemTools"), "tokens": .number(3_900), "items": .array([])]),
                        .object(["category": .string("skills"), "tokens": .number(12_000), "items": .array([])]),
                        .object(["category": .string("messages"), "tokens": .number(0), "items": .array([])]),
                    ]),
                    "undeclaredMcpTools": .array([]),
                ]),
                "contextWindow": .number(1_048_576),
                "reserveTokens": .number(0),
                "freeTokens": .number(1_031_576),
            ]),
        ]))
        let freshBaseline = ContextBudgetSnapshot.resolve(stats: freshWithBaselineStats, modelContextWindow: nil)
        expectEqual(freshBaseline?.usedTokens, 17_000, "Fresh session headline reflects live baseline prompt+tools+skills tokens instead of 0")
        expectEqual(freshBaseline?.roundedPercent, 2, "Fresh session baseline 17k / 1.05M rounds to 2%")
        expectEqual(
            freshBaseline?.segments.map(\.kind),
            [.systemPrompt, .tools, .skills, .freeSpace],
            "Fresh session with baseline budget shows systemPrompt, tools, skills, freeSpace"
        )

        // 9. Measured tokens reconcile Messages so category rows sum cleanly to headline usage
        let reconciledStats = PiSessionStats(json: .object([
            "contextUsage": .object([
                "tokens": .number(54_000),
                "contextWindow": .number(1_048_576),
                "percent": .number(5.15),
            ]),
            "contextBudget": .object([
                "request": .object([
                    "model": .string("claude-sonnet-4-5"),
                    "estimatedTokens": .number(49_000),
                    "categories": .array([
                        .object(["category": .string("systemPrompt"), "tokens": .number(1_100), "items": .array([])]),
                        .object(["category": .string("systemTools"), "tokens": .number(3_900), "items": .array([])]),
                        .object(["category": .string("skills"), "tokens": .number(12_000), "items": .array([])]),
                        .object(["category": .string("messages"), "tokens": .number(32_000), "items": .array([])]),
                    ]),
                    "undeclaredMcpTools": .array([]),
                ]),
                "contextWindow": .number(1_048_576),
                "reserveTokens": .number(0),
                "freeTokens": .number(999_576),
            ]),
        ]))
        let reconciled = ContextBudgetSnapshot.resolve(stats: reconciledStats, modelContextWindow: nil)
        expectEqual(
            reconciled?.segments.first(where: { $0.kind == .messages })?.tokens,
            37_000,
            "Messages reconciles to measuredTokens - staticTokens (54k - 17k = 37k)"
        )
        expectEqual(
            reconciled?.segments.first(where: { $0.kind == .freeSpace })?.tokens,
            1_048_576 - 54_000,
            "Free space stays consistent with reconciled total"
        )
    }

    // 13. Material Icon Theme file icon resolver & catalog integrity
    @MainActor private static func testFileIconResolver() {
        expectEqual(FileIconResolver.iconName(for: "PiCode/App/AppState.swift"), "swift", "Swift source maps to swift")
        expectEqual(FileIconResolver.iconName(for: "crates/pi-rpc/src/rpc.rs"), "rust", "Rust source maps to rust")
        expectEqual(FileIconResolver.iconName(for: "Cargo.toml"), "toml", "Cargo.toml maps to toml")
        expectEqual(FileIconResolver.iconName(for: "Cargo.lock"), "lock", "Cargo.lock maps to lock")
        expectEqual(FileIconResolver.iconName(for: "src/index.ts"), "typescript", "TypeScript maps to typescript")
        expectEqual(FileIconResolver.iconName(for: "src/types.d.ts"), "typescript-def", "Declaration files map to typescript-def")
        expectEqual(FileIconResolver.iconName(for: "src/Button.tsx"), "react_ts", "TSX maps to react_ts")
        expectEqual(FileIconResolver.iconName(for: "src/Button.test.tsx"), "test-jsx", "TSX test maps to test-jsx")
        expectEqual(FileIconResolver.iconName(for: "src/App.test.ts"), "test-ts", "TS test maps to test-ts")
        expectEqual(FileIconResolver.iconName(for: "src/App.vue"), "vue", "Vue maps to vue")
        expectEqual(FileIconResolver.iconName(for: "package.json"), "nodejs", "package.json maps to nodejs")
        expectEqual(FileIconResolver.iconName(for: "tsconfig.build.json"), "tsconfig", "tsconfig variant maps to tsconfig")
        expectEqual(FileIconResolver.iconName(for: "AGENTS.md"), "agent", "AGENTS.md maps to agent")
        expectEqual(FileIconResolver.iconName(for: "CLAUDE.md"), "claude", "CLAUDE.md maps to claude")
        expectEqual(FileIconResolver.iconName(for: "README.md"), "readme", "README.md maps to readme")
        expectEqual(FileIconResolver.iconName(for: "PiCode/Localizable.xcstrings"), "i18n", "xcstrings maps to i18n")
        expectEqual(FileIconResolver.iconName(for: ".github/workflows/ci.yml"), "github-actions-workflow", "GitHub Actions workflow maps to github-actions-workflow")
        expectEqual(FileIconResolver.iconName(for: ".env.local"), "tune", ".env.local maps to tune")
        expectEqual(FileIconResolver.iconName(for: "Dockerfile.prod"), "docker", "Dockerfile variant maps to docker")
        expectEqual(FileIconResolver.iconName(for: "pi-napi.darwin-arm64.node"), "hex", "Native node binary maps to hex")
        expectEqual(FileIconResolver.iconName(for: "scripts/build.sh"), "console", "Shell script maps to console")
        expectEqual(FileIconResolver.iconName(for: "unknown.foobarxyz"), "file", "Unknown extension falls back to file")
        expectEqual(FileIconResolver.iconName(for: ""), "file", "Empty path falls back to file")

        // Verify every referenced icon actually exists in Assets.xcassets/FileIcons
        let fileIconsDir = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("PiCode/Assets.xcassets/FileIcons", isDirectory: true)
        if FileManager.default.fileExists(atPath: fileIconsDir.path) {
            for iconName in FileIconResolver.allReferencedIconNames.sorted() {
                let imageset = fileIconsDir.appendingPathComponent("\(iconName).imageset/Contents.json")
                expect(
                    FileManager.default.fileExists(atPath: imageset.path),
                    "Bundled Material Icon Theme imageset must exist for '\(iconName)'"
                )
            }
        }
    }

    // 14. Native Diff Review enhancements: word diff, hunk patch extraction, context expansion, search
    @MainActor private static func testDiffEnhancements() {
        // 1. Intra-line word diff highlights only changed tokens
        let pair = DiffWordHighlighter.diffPair(
            old: "let timeout = 30 // seconds",
            new: "let timeout = 60 // seconds"
        )
        expectEqual(pair.oldRanges.count, 1, "Single token replacement yields 1 old highlight range")
        expectEqual(pair.newRanges.count, 1, "Single token replacement yields 1 new highlight range")
        let oldNS = "let timeout = 30 // seconds" as NSString
        let newNS = "let timeout = 60 // seconds" as NSString
        expectEqual(oldNS.substring(with: pair.oldRanges[0].nsRange), "30", "Old highlight isolates '30'")
        expectEqual(newNS.substring(with: pair.newRanges[0].nsRange), "60", "New highlight isolates '60'")

        // Completely unrelated lines skip noisy highlight
        let unrelated = DiffWordHighlighter.diffPair(
            old: "import Foundation",
            new: "return calculateTotal(items: cart)"
        )
        expectEqual(unrelated.oldRanges.count, 0, "Wildly different lines skip noisy old highlight")
        expectEqual(unrelated.newRanges.count, 0, "Wildly different lines skip noisy new highlight")

        // Unicode / CJK UTF-16 offset safety
        let cjk = DiffWordHighlighter.diffPair(
            old: "let title = \"你好世界\"",
            new: "let title = \"你好地球\""
        )
        expect(!cjk.oldRanges.isEmpty && !cjk.newRanges.isEmpty, "CJK replacement produces valid UTF-16 highlight ranges")

        // 2. Hunk header parsing (including section heading and omitted count)
        let parsedHeader = DiffHunkHeader.parse("@@ -42,7 +45,9 @@ func loadDiff() async")
        expectEqual(parsedHeader?.oldStart, 42, "Parsed oldStart")
        expectEqual(parsedHeader?.oldCount, 7, "Parsed oldCount")
        expectEqual(parsedHeader?.newStart, 45, "Parsed newStart")
        expectEqual(parsedHeader?.newCount, 9, "Parsed newCount")
        expectEqual(parsedHeader?.sectionHeading, "func loadDiff() async", "Parsed section heading")

        let singleLineHeader = DiffHunkHeader.parse("@@ -1 +1 @@")
        expectEqual(singleLineHeader?.oldCount, 1, "Omitted oldCount defaults to 1")
        expectEqual(singleLineHeader?.newCount, 1, "Omitted newCount defaults to 1")

        // 3. Single-hunk extraction & patch synthesis
        let sampleDiff = """
        diff --git a/Demo.swift b/Demo.swift
        index 1111111..2222222 100644
        --- a/Demo.swift
        +++ b/Demo.swift
        @@ -2,3 +2,3 @@ struct Demo {
         let a = 1
        -let b = 2
        +let b = 20
         let c = 3
        @@ -20,3 +20,4 @@ extension Demo {
         func run() {
        +    print("hi")
         }
        """
        let hunks = DiffHunkExtractor.extractHunks(from: sampleDiff)
        expectEqual(hunks.count, 2, "Extracts both hunks")
        expectEqual(hunks[0].additions, 1, "Hunk 0 additions")
        expectEqual(hunks[0].deletions, 1, "Hunk 0 deletions")
        expect(hunks[0].canApply, "Hunk 0 synthesizes valid standalone git apply patch")
        expect(hunks[0].patchText?.contains("--- a/Demo.swift\n+++ b/Demo.swift\n@@ -2,3 +2,3 @@") == true, "Hunk 0 patch includes git headers + hunk")
        expect(hunks[0].patchText?.contains("extension Demo") == false, "Hunk 0 patch excludes Hunk 1 body")
        expectEqual(hunks[1].additions, 1, "Hunk 1 additions")
        expectEqual(hunks[1].deletions, 0, "Hunk 1 deletions")
        expect(hunks[1].patchText?.contains("+    print(\"hi\")") == true, "Hunk 1 patch includes its addition")

        // 4. Expandable context gaps (leading, between, trailing)
        let fileLines = (1...30).map { "line \($0)" }
        let diffLines: [GitDiffLine] = [
            GitDiffLine(id: 0, kind: .metadata, text: "diff --git a/Demo.swift b/Demo.swift", oldLine: nil, newLine: nil),
            GitDiffLine(id: 1, kind: .metadata, text: "index 1111111..2222222 100644", oldLine: nil, newLine: nil),
            GitDiffLine(id: 2, kind: .metadata, text: "--- a/Demo.swift", oldLine: nil, newLine: nil),
            GitDiffLine(id: 3, kind: .metadata, text: "+++ b/Demo.swift", oldLine: nil, newLine: nil),
            GitDiffLine(id: 4, kind: .hunk, text: "@@ -5,2 +5,2 @@", oldLine: nil, newLine: nil),
            GitDiffLine(id: 5, kind: .deletion, text: "old 5", oldLine: 5, newLine: nil),
            GitDiffLine(id: 6, kind: .addition, text: "line 5", oldLine: nil, newLine: 5),
            GitDiffLine(id: 7, kind: .context, text: "line 6", oldLine: 6, newLine: 6),
            GitDiffLine(id: 8, kind: .hunk, text: "@@ -20,2 +20,2 @@", oldLine: nil, newLine: nil),
            GitDiffLine(id: 9, kind: .context, text: "line 20", oldLine: 20, newLine: 20),
            GitDiffLine(id: 10, kind: .addition, text: "line 21", oldLine: nil, newLine: 21),
        ]
        let mockHunks = [
            DiffHunk(id: 4, index: 0, header: DiffHunkHeader(oldStart: 5, oldCount: 2, newStart: 5, newCount: 2, sectionHeading: nil), additions: 1, deletions: 1, patchText: nil),
            DiffHunk(id: 8, index: 1, header: DiffHunkHeader(oldStart: 20, oldCount: 2, newStart: 20, newCount: 2, sectionHeading: nil), additions: 1, deletions: 0, patchText: nil),
        ]
        var expanded = DiffExpandedRanges()
        let itemsInitial = DiffContextExpander.buildDisplayItems(lines: diffLines, hunks: mockHunks, fileLines: fileLines, expanded: expanded)
        let gaps = itemsInitial.compactMap { item -> DiffContextGap? in
            if case .expandGap(let g) = item { return g }
            return nil
        }
        expectEqual(gaps.count, 3, "Generates leading (1..4), between (7..19), and trailing (22..30) gaps")
        expectEqual(gaps[0].hiddenCount, 4, "Leading gap hides lines 1..4")
        expectEqual(gaps[1].hiddenCount, 13, "Between gap hides lines 7..19")
        expectEqual(gaps[2].hiddenCount, 9, "Trailing gap hides lines 22..30")

        // Expand 5 lines down in the between gap -> remaining shrinks from 13 to 8
        expanded.expandDown(gapID: gaps[1].id, by: 5)
        let itemsAfterExpand = DiffContextExpander.buildDisplayItems(lines: diffLines, hunks: mockHunks, fileLines: fileLines, expanded: expanded)
        let remainingBetween = itemsAfterExpand.compactMap { item -> DiffContextGap? in
            if case .expandGap(let g) = item, g.id == gaps[1].id { return g }
            return nil
        }.first
        expectEqual(remainingBetween?.hiddenCount, 8, "Expanding 5 lines down leaves 8 hidden lines")
        expectEqual(remainingBetween?.newStartLine, 12, "Remaining between gap now starts at line 12")

        // 5. In-diff search skips metadata & hunk headers and finds case-insensitive UTF-16 ranges
        let searchMatches = DiffSearchMatcher.matches(query: "LINE", in: itemsAfterExpand)
        expect(searchMatches.count >= 8, "Search finds expanded and diff lines case-insensitively")
        expect(!searchMatches.contains { $0.lineID == 4 || $0.lineID == 8 }, "Search skips hunk header lines")
    }

    // 15. End-to-end single-hunk git apply (stage, unstage, revert) on a temp repo
    @MainActor private static func testGitHunkApplyEndToEnd() async {
        guard let dir = try? makeTempDir() else {
            expect(false, "Failed to create temp dir for git hunk test")
            return
        }
        defer { try? FileManager.default.removeItem(at: dir) }

        func runGit(_ args: [String]) -> Int32 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-C", dir.path] + args
            process.standardOutput = Pipe()
            process.standardError = Pipe()
            try? process.run()
            process.waitUntilExit()
            return process.terminationStatus
        }

        expectEqual(runGit(["init"]), 0, "git init succeeds")
        expectEqual(runGit(["config", "user.email", "test@pie.local"]), 0, "git config email")
        expectEqual(runGit(["config", "user.name", "Pie Test"]), 0, "git config name")

        let fileURL = dir.appendingPathComponent("Sample.swift")
        let initialLines = (1...24).map { "let line\($0) = \($0)" }
        try? (initialLines.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)
        expectEqual(runGit(["add", "Sample.swift"]), 0, "git add succeeds")
        expectEqual(runGit(["commit", "-m", "init"]), 0, "git commit succeeds")

        // Modify line 2 (hunk 0) and line 22 (hunk 1)
        var modified = initialLines
        modified[1] = "let line2 = 200"
        modified[21] = "let line22 = 2200"
        try? (modified.joined(separator: "\n") + "\n").write(to: fileURL, atomically: true, encoding: .utf8)

        let service = GitStatusService()
        let rawDiff = await service.diff(directory: dir.path, path: "Sample.swift", staged: false)
        let hunks = DiffHunkExtractor.extractHunks(from: rawDiff)
        expectEqual(hunks.count, 2, "Real git diff yields 2 separate hunks")

        // Stage ONLY hunk 0
        guard let hunk0Patch = hunks.first?.patchText else {
            expect(false, "Hunk 0 should produce an applicable patch")
            return
        }
        let stageErr = await service.applyPatch(directory: dir.path, patch: hunk0Patch, cached: true, reverse: false)
        expect(stageErr == nil, "Staging hunk 0 via git apply --cached succeeds (got: \(stageErr ?? "nil"))")

        let stagedDiffAfter = await service.diff(directory: dir.path, path: "Sample.swift", staged: true)
        expect(stagedDiffAfter.contains("+let line2 = 200"), "Staged diff now contains hunk 0")
        expect(!stagedDiffAfter.contains("+let line22 = 2200"), "Staged diff does not contain hunk 1")

        let unstagedDiffAfterStage = await service.diff(directory: dir.path, path: "Sample.swift", staged: false)
        expect(!unstagedDiffAfterStage.contains("+let line2 = 200"), "Working tree diff no longer shows staged hunk 0")
        expect(unstagedDiffAfterStage.contains("+let line22 = 2200"), "Working tree diff still shows hunk 1")

        // Unstage hunk 0
        let stagedHunks = DiffHunkExtractor.extractHunks(from: stagedDiffAfter)
        guard let stagedHunk0Patch = stagedHunks.first?.patchText else {
            expect(false, "Staged hunk 0 should produce an applicable patch")
            return
        }
        let unstageErr = await service.applyPatch(directory: dir.path, patch: stagedHunk0Patch, cached: true, reverse: true)
        expect(unstageErr == nil, "Unstaging hunk 0 via git apply --cached -R succeeds (got: \(unstageErr ?? "nil"))")
        let stagedDiffEmpty = await service.diff(directory: dir.path, path: "Sample.swift", staged: true)
        expect(stagedDiffEmpty.isEmpty, "Staged diff is empty after unstaging hunk 0")

        // Revert ONLY hunk 1 in working tree
        guard let hunk1Patch = hunks.last?.patchText else {
            expect(false, "Hunk 1 should produce an applicable patch")
            return
        }
        let revertErr = await service.applyPatch(directory: dir.path, patch: hunk1Patch, cached: false, reverse: true)
        expect(revertErr == nil, "Reverting hunk 1 via git apply -R succeeds (got: \(revertErr ?? "nil"))")
        let finalDisk = (try? String(contentsOf: fileURL, encoding: .utf8)) ?? ""
        expect(finalDisk.contains("let line2 = 200"), "Hunk 0 edit remains intact on disk")
        expect(finalDisk.contains("let line22 = 22\n"), "Hunk 1 edit was cleanly reverted on disk")

        // Also verify fileLines loads working tree lines
        let loadedLines = await service.fileLines(directory: dir.path, path: "Sample.swift", source: .workingTree)
        expectEqual(loadedLines?.count, 24, "fileLines loads all 24 lines cleanly")

        // Verify concurrent stdin/stdout pipe I/O does not deadlock when payload > 64KB pipe buffer
        let largePayload = Data(repeating: 0x61, count: 256 * 1024)
        let catResult = await GitStatusService.runProcess(
            executable: URL(fileURLWithPath: "/bin/cat"),
            arguments: [],
            stdinData: largePayload
        )
        expectEqual(catResult.exitCode, 0, "256KB concurrent pipe echo succeeds")
        expectEqual(catResult.stdout.utf8.count, 256 * 1024, "256KB concurrent pipe preserves all bytes without deadlock")

        // Also verify staging a real >128KB patch succeeds cleanly
        let largeFileURL = dir.appendingPathComponent("Large.txt")
        let baseLines = (1...2600).map { "line-\($0) original content padding 0123456789abcdef" }
        try? (baseLines.joined(separator: "\n") + "\n").write(to: largeFileURL, atomically: true, encoding: .utf8)
        expectEqual(runGit(["add", "Large.txt"]), 0, "git add Large.txt")
        expectEqual(runGit(["commit", "-m", "add large"]), 0, "git commit Large.txt")
        let updatedLines = (1...2600).map { "line-\($0) modified content padding 0123456789abcdef" }
        try? (updatedLines.joined(separator: "\n") + "\n").write(to: largeFileURL, atomically: true, encoding: .utf8)
        let largeDiff = await service.diff(directory: dir.path, path: "Large.txt", staged: false)
        expect(largeDiff.utf8.count > 128_000, "large working-tree diff exceeds 128KB")
        let stageLargeErr = await service.applyPatch(directory: dir.path, patch: largeDiff, cached: true, reverse: false)
        expect(stageLargeErr == nil, "staging >128KB patch succeeds without deadlock (got: \(stageLargeErr ?? "nil"))")
    }

    @MainActor private static func testMultiLineDiffCommentRanges() {
        let lines: [GitDiffLine] = [
            GitDiffLine(id: 1, kind: .hunk, text: "@@ -10,6 +9,5 @@", oldLine: nil, newLine: nil),
            GitDiffLine(id: 2, kind: .deletion, text: "## React Compiler", oldLine: 10, newLine: nil),
            GitDiffLine(id: 3, kind: .deletion, text: "The React Compiler is enabled.", oldLine: 11, newLine: nil),
            GitDiffLine(id: 4, kind: .deletion, text: "Note: impacts perf.", oldLine: 12, newLine: nil),
            GitDiffLine(id: 5, kind: .addition, text: "```sh", oldLine: nil, newLine: 9),
            GitDiffLine(id: 6, kind: .addition, text: "npm install", oldLine: nil, newLine: 10),
            GitDiffLine(id: 7, kind: .addition, text: "npm run dev", oldLine: nil, newLine: 11),
            GitDiffLine(id: 8, kind: .addition, text: "```", oldLine: nil, newLine: 12),
            GitDiffLine(id: 9, kind: .context, text: "footer", oldLine: 13, newLine: 13),
        ]

        // 1. Pure deletion range (old lines 10-12)
        let delRange = DiffCommentRangeBuilder.build(from: Array(lines[1...3]))
        expectEqual(delRange?.side, .old, "Pure deletion range resolves to .old side")
        expectEqual(delRange?.startLine, 10, "Deletion range starts at 10")
        expectEqual(delRange?.endLine, 12, "Deletion range ends at 12")
        expectEqual(delRange?.isMultiLine, true, "Deletion range is multi-line")
        expectEqual(delRange?.selectedLineIDs, Set([2, 3, 4]), "Deletion range tracks exact line IDs")

        // 2. Addition + context range containing fenced backticks (new lines 9-13)
        let addContextRange = DiffCommentRangeBuilder.build(from: Array(lines[4...8]))
        expectEqual(addContextRange?.side, .new, "Addition + context range resolves to .new side")
        expectEqual(addContextRange?.startLine, 9, "Addition + context range starts at 9")
        expectEqual(addContextRange?.endLine, 13, "Addition + context range ends at 13")
        expect(addContextRange?.codeSnippet?.contains("```sh") == true, "Snippet preserves fenced code lines")

        // 3. Mixed deletion + addition range in Unified view includes diff markers
        let mixedRange = DiffCommentRangeBuilder.build(from: Array(lines[2...6]))
        expectEqual(mixedRange?.side, .new, "Mixed range ending on addition anchors to .new")
        expectEqual(mixedRange?.endLine, 11, "Mixed range ends on last added line 11")
        expect(mixedRange?.codeSnippet?.contains("-The React Compiler is enabled.") == true, "Mixed snippet prefixes deletions with -")
        expect(mixedRange?.codeSnippet?.contains("+npm install") == true, "Mixed snippet prefixes additions with +")

        // 4. Reverse lineNumber/endLineNumber normalizes automatically
        let fourLineSnippet = DiffCommentRangeBuilder.build(from: Array(lines[4...7]))?.codeSnippet
        let reversedComment = DiffReviewComment(
            filePath: "README.md",
            source: .workingTree,
            side: .new,
            lineNumber: 12,
            endLineNumber: 9,
            linePreview: "```sh",
            codeSnippet: fourLineSnippet,
            body: "Use pnpm instead"
        )
        expectEqual(reversedComment.lineNumber, 9, "Start line normalizes to lower bound")
        expectEqual(reversedComment.endLineNumber, 12, "End line normalizes to upper bound")
        expectEqual(reversedComment.isMultiLine, true, "Comment reports isMultiLine")
        expectEqual(reversedComment.selectedLineCount, 4, "Comment reports 4 lines")

        // 5. Partition anchors multi-line comments using endLineNumber
        let partition = DiffCommentFormatter.partition(
            comments: [reversedComment],
            diffLines: lines,
            filePath: "README.md",
            source: .workingTree
        )
        expectEqual(partition.anchored.count, 1, "Multi-line comment anchors cleanly when endLine exists")
        expectEqual(partition.stale.count, 0, "Multi-line comment is not stale")

        // 6. Format escapes nested triple backticks with a 4-backtick outer fence
        let formatted = DiffCommentFormatter.format([reversedComment])
        expect(formatted.contains("- **Lines 9–12 (new)**"), "Formatted header includes line range")
        expect(formatted.contains("  ````\n"), "Outer code fence widens to 4 backticks when snippet contains ```")
        expect(formatted.contains("  npm install"), "Formatted snippet includes selected code")
        expect(formatted.contains("  Use pnpm instead"), "Formatted output includes comment body")

        // 7. Mixed 1-deletion + 1-addition pair still reports 2 selected lines
        let pairComment = DiffReviewComment(
            filePath: "README.md",
            source: .workingTree,
            side: .new,
            lineNumber: 5,
            endLineNumber: 5,
            linePreview: "old",
            codeSnippet: "-old\n+new",
            body: "Keep old wording"
        )
        expectEqual(pairComment.isMultiLine, true, "1-deletion + 1-addition pair reports isMultiLine")
        expectEqual(pairComment.selectedLineCount, 2, "1-deletion + 1-addition pair reports 2 lines")

        // 8. SessionWriteDiffBuilder emits @@ hunk headers so deleted & added lines get real line numbers
        let editItem = TranscriptItem(
            id: "edit-1",
            kind: .toolCall,
            toolName: "edit",
            toolArguments: .object([
                "file_path": .string("README.md"),
                "oldText": .string("old one\nold two"),
                "newText": .string("new one")
            ]),
            toolStatus: .success
        )
        let sessionDiff = SessionWriteDiffBuilder.combinedDiff(for: "README.md", in: [editItem])
        expect(sessionDiff.contains("@@ -1,2 +1,1 @@"), "SessionWriteDiffBuilder emits synthetic @@ header for edit deletions/additions")

        // 9. Single-line intra-line snippet selection slices exact substring and formats cleanly inline
        let inlineSnippet = DiffCommentRangeBuilder.build(
            from: [lines[2]], // "The React Compiler is enabled."
            startUTF16Offset: 4,
            endUTF16Offset: 18
        )
        expectEqual(inlineSnippet?.side, .old, "Single deleted line snippet resolves to .old")
        expectEqual(inlineSnippet?.startLine, 11, "Single line startLine == 11")
        expectEqual(inlineSnippet?.endLine, 11, "Single line endLine == 11")
        expectEqual(inlineSnippet?.codeSnippet, "React Compiler", "Exact intra-line substring extracted")
        let inlineComment = DiffReviewComment(
            filePath: "README.md",
            source: .workingTree,
            side: .old,
            lineNumber: 11,
            linePreview: inlineSnippet?.linePreview ?? "",
            codeSnippet: inlineSnippet?.codeSnippet,
            body: "Keep this mention"
        )
        let inlineFormatted = DiffCommentFormatter.format([inlineComment])
        expect(inlineFormatted.contains("- **Line 11 (old)**: `React Compiler`"), "Single-line snippet formats inline without noisy fenced block")

        // 10. Multi-line partial boundary selection slices start of first line and end of last line
        let partialMulti = DiffCommentRangeBuilder.build(
            from: [lines[2], lines[3]], // "The React Compiler is enabled." + "Note: impacts perf."
            startUTF16Offset: 4,
            endUTF16Offset: 13
        )
        expectEqual(partialMulti?.codeSnippet, "React Compiler is enabled.\nNote: impacts", "Multi-line partial selection trims unselected prefix/suffix")
    }

    @MainActor private static func testChangesFileTreePolicyAndBuilder() {
        guard let sandbox = try? makeTempDir() else {
            expect(false, "Failed to create sandbox dir for ChangesFileTree tests")
            return
        }
        defer { try? FileManager.default.removeItem(at: sandbox) }

        let repo = sandbox.appendingPathComponent("Repo", isDirectory: true)
        let outside = sandbox.appendingPathComponent("Repo-ext", isDirectory: true)
        let deep = repo.appendingPathComponent("PiCode/Features/Inspector", isDirectory: true)
        try? FileManager.default.createDirectory(at: repo.appendingPathComponent(".git"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: deep, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)

        let realFile = deep.appendingPathComponent("Template.swift")
        let tmpFile = deep.appendingPathComponent("draft.tmp")
        let outsideFile = outside.appendingPathComponent("outside.swift")
        try? Data("ok".utf8).write(to: realFile)
        try? Data("tmp".utf8).write(to: tmpFile)
        try? Data("ext".utf8).write(to: outsideFile)
        try? FileManager.default.createSymbolicLink(
            at: deep.appendingPathComponent("escape.swift"),
            withDestinationURL: outsideFile
        )

        // Default temp roots must reject temp sandbox as a repository root
        expectEqual(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: repo.path,
                gitState: GitRepositoryState(isRepository: true, root: repo.path)
            ),
            nil,
            "Temporary directory is rejected as repository root under default temp roots"
        )

        let canonicalRepo = CanonicalPath.of(repo.path)
        expectEqual(
            RepoFileTreePolicy.eligibleRepositoryRoot(
                projectPath: deep.path,
                gitState: GitRepositoryState(isRepository: false),
                temporaryRoots: []
            ),
            canonicalRepo,
            "Nested folder discovers ancestor .git root"
        )

        let built = ChangesFileTreeBuilder.build(
            changes: [
                GitFileChange(path: "PiCode/Features/Inspector/Template.swift", status: .modified, additions: 4, deletions: 1),
                GitFileChange(path: "PiCode/Features/Inspector/draft.tmp", status: .untracked, additions: 1, deletions: 0),
                GitFileChange(path: "PiCode/Features/Inspector/escape.swift", status: .modified, additions: 1, deletions: 0),
                GitFileChange(path: outsideFile.path, status: .modified, additions: 2, deletions: 0),
                GitFileChange(path: "PiCode/Features/Inspector/Missing.swift", status: .modified, additions: 1, deletions: 0)
            ],
            source: .sessionWrite,
            repoRoot: canonicalRepo,
            projectPath: canonicalRepo,
            temporaryRoots: []
        )
        expectEqual(built.eligibleCount, 1, "Only the real non-temp repo file is included in tree")
        expectEqual(built.excludedChanges.count, 4, "Temp, symlink escape, external, and missing files are excluded")
        if case .directory(let rel, let display, let children, let count, let add, let del) = built.roots.first?.kind {
            expectEqual(rel, "PiCode/Features/Inspector", "Compacted folder retains full relative path")
            expectEqual(display, "PiCode/Features/Inspector", "Single-child folders compact into one row")
            expectEqual(count, 1, "Compacted folder counts eligible files")
            expectEqual(add, 4, "Compacted folder sums additions")
            expectEqual(del, 1, "Compacted folder sums deletions")
            expectEqual(children.count, 1, "Compacted folder has 1 file child")
        } else {
            expect(false, "Expected compacted directory node")
        }

        let listed = RepoFileTreePolicy.eligibleDirectoryChildren(
            of: deep.path,
            repoRoot: canonicalRepo,
            includeHidden: true,
            temporaryRoots: []
        )
        expectEqual(listed.map(\.name), ["Template.swift"], "Directory listing excludes .tmp and escaping symlinks")
    }
}
