//
//  Stage6Tests.swift
//  PiCodeTests
//
//  End-to-end integration tests for Stage 6 (Git Workbench):
//  - Track 6A: Linked Git worktree creation, zero-subprocess `.git` gitfile
//    main-repo resolution, unified SessionIndex grouping (live & deleted
//    worktrees), safety inspection, and guarded removal.
//  - Track 6B: Hidden Git-ref Turn Checkpoints, >maxUntrackedFileBytes skipping,
//    exact delta restore (revert modified, recreate deleted, remove ONLY newly
//    created untracked files), Undo snapshot round-trip, and `SharedDocumentStore`
//    clean reload / dirty external-conflict synchronization.
//  - Track 6C: Branch vs Base (`merge-base..HEAD`) and Commits history diff APIs.
//  - Track 6D: `GitWriteService` commit/amend/aheadBehind, `GitHubCLIService`
//    JSON parsing & prompt context formatting, and `#` Composer trigger scanning.
//

import Foundation
import XCTest
@testable import Pie

final class Stage6Tests: XCTestCase {

    // MARK: - Helpers

    private static func makeTempGitRepo() async throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-stage6-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        func runGit(_ args: [String]) async {
            let res = await GitStatusService.runProcess(
                executable: URL(fileURLWithPath: "/usr/bin/git"),
                arguments: ["-C", root.path] + args
            )
            XCTAssertEqual(res.exitCode, 0, "git \(args.joined(separator: " ")) failed: \(res.stderr)")
        }

        await runGit(["init", "-b", "main"])
        await runGit(["config", "user.name", "Pie Test"])
        await runGit(["config", "user.email", "test@pie.local"])

        try "hello world\n".write(to: root.appendingPathComponent("README.md"), atomically: true, encoding: .utf8)
        try "let version = 1\n".write(to: root.appendingPathComponent("App.swift"), atomically: true, encoding: .utf8)
        await runGit(["add", "-A"])
        await runGit(["commit", "-m", "Initial commit"])
        return root
    }

    // MARK: - Track 6A: Worktree Lifecycle & Grouping

    func testWorktreeCreateLocateGroupAndSafeRemove() async throws {
        let repo = try await Self.makeTempGitRepo()
        let worktreesRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("picode-wt-root-\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: repo)
            try? FileManager.default.removeItem(at: worktreesRoot)
        }

        let service = GitWorktreeService(worktreesRoot: worktreesRoot)
        let created = try await service.createWorktree(
            repoDirectory: repo.path,
            branchName: "feat/stage6-wt",
            baseRef: "main",
            checkoutSubmodules: false
        )

        XCTAssertEqual(created.mainRepositoryRoot, CanonicalPath.of(repo.path))
        XCTAssertEqual(created.branch, "feat/stage6-wt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: created.worktreePath))

        // Zero-subprocess locator resolves main repo and branch directly from `.git` file.
        let identity = try XCTUnwrap(GitWorktreeLocator.identity(for: created.worktreePath))
        XCTAssertEqual(identity.mainRepositoryRoot, CanonicalPath.of(repo.path))
        XCTAssertEqual(identity.branch, "feat/stage6-wt")
        XCTAssertNil(GitWorktreeLocator.identity(for: repo.path))

        // SessionIndex groups live worktree session under parent repository project.
        let mainBucket = PiPaths.sessionBucketDirectory(for: repo.path)
        let mainSession = SessionRef(
            id: "main-1",
            sessionId: "main-1",
            filePath: mainBucket.appendingPathComponent("main.jsonl").path,
            name: "Main Chat",
            cwd: repo.path,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 1,
            firstUserMessage: "hi",
            parentSession: nil
        )
        let wtSession = SessionRef(
            id: "wt-1",
            sessionId: "wt-1",
            filePath: mainBucket.appendingPathComponent("wt.jsonl").path,
            name: "Worktree Chat",
            cwd: created.worktreePath,
            createdAt: Date(),
            updatedAt: Date(),
            messageCount: 2,
            firstUserMessage: "work",
            parentSession: nil
        )

        let groupedLive = SessionIndex.groupByProject([mainSession, wtSession])
        XCTAssertEqual(groupedLive.count, 1)
        XCTAssertEqual(groupedLive[0].path, CanonicalPath.of(repo.path))
        let indexedWT = try XCTUnwrap(groupedLive[0].sessions.first(where: { $0.id == "wt-1" }))
        XCTAssertTrue(indexedWT.isWorktreeSession)
        XCTAssertEqual(indexedWT.worktreeBranch, "feat/stage6-wt")
        XCTAssertEqual(indexedWT.mainRepositoryRoot, CanonicalPath.of(repo.path))

        // Dirty worktree blocks non-force removal.
        let dirtyFile = URL(fileURLWithPath: created.worktreePath).appendingPathComponent("Scratch.txt")
        try "dirty\n".write(to: dirtyFile, atomically: true, encoding: .utf8)
        let dirtySafety = await service.inspectRemovalSafety(worktreePath: created.worktreePath)
        XCTAssertEqual(dirtySafety.uncommittedFileCount, 1)
        XCTAssertFalse(dirtySafety.isClean)

        do {
            try await service.removeWorktree(worktreePath: created.worktreePath, force: false)
            XCTFail("Expected dirtyWorktree error when force == false")
        } catch let err as GitWorktreeError {
            if case .dirtyWorktree(let uncommitted, _) = err {
                XCTAssertEqual(uncommitted, 1)
            } else {
                XCTFail("Unexpected error: \(err)")
            }
        }

        // Force remove + delete branch succeeds.
        try await service.removeWorktree(worktreePath: created.worktreePath, force: true, deleteBranch: true)
        XCTAssertFalse(FileManager.default.fileExists(atPath: created.worktreePath))

        // Even AFTER deletion, bucket-based grouping still keeps the historical worktree chat under main repo!
        let groupedAfterDelete = SessionIndex.groupByProject([mainSession, wtSession])
        XCTAssertEqual(groupedAfterDelete.count, 1)
        XCTAssertEqual(groupedAfterDelete[0].path, CanonicalPath.of(repo.path))
        XCTAssertEqual(groupedAfterDelete[0].sessions.count, 2)

        // Main checkout can never be removed as a worktree.
        do {
            try await service.removeWorktree(worktreePath: repo.path, force: true)
            XCTFail("Expected cannotRemoveMainRepository")
        } catch let err as GitWorktreeError {
            XCTAssertEqual(err, .cannotRemoveMainRepository)
        }
    }

    // MARK: - Track 6B: Hidden Git-Ref Checkpoints & SharedDocumentStore Sync

    @MainActor
    func testCheckpointCaptureRestoreUndoAndSharedDocumentSync() async throws {
        let repo = try await Self.makeTempGitRepo()
        defer { try? FileManager.default.removeItem(at: repo) }

        let service = GitCheckpointService(maxUntrackedFileBytes: 1024) // 1 KB cap for test
        let sessionKey = "session:stage6-cp-test"

        // Create a large untracked artifact (> 1 KB) that MUST be skipped and never deleted on restore.
        let largeFile = repo.appendingPathComponent("giant.bin")
        try Data(repeating: 0xAB, count: 2048).write(to: largeFile)

        // Capture beforeTurn snapshot.
        let before = try await service.captureSnapshot(directory: repo.path, sessionKey: sessionKey, label: "t1-before")
        XCTAssertTrue(before.skippedLargeUntrackedPaths.contains("giant.bin"))

        // Verify git log, git status, and git stash are completely unpolluted.
        let logRes = await GitStatusService.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", repo.path, "log", "--oneline"]
        )
        XCTAssertEqual(logRes.stdout.split(separator: "\n").count, 1)
        let stashRes = await GitStatusService.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", repo.path, "stash", "list"]
        )
        XCTAssertTrue(stashRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

        // Simulate agent turn mutations: modify App.swift, delete README.md, add Created.swift.
        let appURL = repo.appendingPathComponent("App.swift")
        let readmeURL = repo.appendingPathComponent("README.md")
        let createdURL = repo.appendingPathComponent("Created.swift")
        try "let version = 2\n".write(to: appURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: readmeURL)
        try "struct Created {}\n".write(to: createdURL, atomically: true, encoding: .utf8)

        // Open App.swift in SharedDocumentStore (clean) and simulate another dirty buffer check.
        let docStore = SharedDocumentStore()
        _ = try docStore.open(path: appURL.path, referrerKey: sessionKey)
        XCTAssertEqual(docStore.buffer(for: appURL.path)?.text, "let version = 2\n")
        XCTAssertFalse(docStore.buffer(for: appURL.path)?.isDirty ?? true)

        let record = TurnCheckpointRecord(
            id: "cp1",
            sessionKey: sessionKey,
            directory: repo.path,
            turnIndex: 0,
            forkEntryId: "entry-1",
            promptPreview: "Update version",
            beforeRef: before.refName,
            beforeTreeSHA: before.treeSHA,
            beforeHeadSHA: before.headSHA,
            afterRef: nil,
            afterTreeSHA: nil,
            afterHeadSHA: nil,
            skippedLargeUntrackedPaths: before.skippedLargeUntrackedPaths,
            createdAt: Date()
        )

        let preview = try await service.previewRestore(checkpoint: record, concurrentActiveSessionCount: 0)
        XCTAssertFalse(preview.headChangedSinceCheckpoint)
        XCTAssertEqual(preview.changes.map(\.path), ["App.swift", "Created.swift", "README.md"])

        // Restore files!
        let restored = try await service.restoreToTree(
            directory: repo.path,
            sessionKey: sessionKey,
            targetTreeSHA: before.treeSHA,
            captureUndoSnapshot: true
        )
        XCTAssertEqual(try String(contentsOf: appURL, encoding: .utf8), "let version = 1\n")
        XCTAssertEqual(try String(contentsOf: readmeURL, encoding: .utf8), "hello world\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: createdURL.path))
        // Skipped oversized artifact was untouched!
        XCTAssertTrue(FileManager.default.fileExists(atPath: largeFile.path))

        // Sync SharedDocumentStore: clean open buffer automatically reloads to disk contents!
        let absTouched = restored.allTouchedPaths.map { repo.appendingPathComponent($0).path }
        await docStore.checkExternalChangesAsync(paths: absTouched)
        XCTAssertEqual(docStore.buffer(for: appURL.path)?.text, "let version = 1\n")
        XCTAssertFalse(docStore.buffer(for: appURL.path)?.hasExternalConflict ?? true)

        // Dirty open buffer flags external conflict instead of silently discarding user edits!
        docStore.updateText(path: appURL.path, text: "let version = 999\n")
        let undoSnap = try XCTUnwrap(restored.undoSnapshot)
        let undone = try await service.restoreToTree(
            directory: repo.path,
            sessionKey: sessionKey,
            targetTreeSHA: undoSnap.treeSHA,
            captureUndoSnapshot: false
        )
        XCTAssertEqual(try String(contentsOf: appURL, encoding: .utf8), "let version = 2\n")
        XCTAssertTrue(FileManager.default.fileExists(atPath: createdURL.path))
        await docStore.checkExternalChangesAsync(paths: undone.allTouchedPaths.map { repo.appendingPathComponent($0).path })
        XCTAssertTrue(docStore.buffer(for: appURL.path)?.hasExternalConflict ?? false)
        XCTAssertEqual(docStore.buffer(for: appURL.path)?.text, "let version = 999\n")

        // Cleanup removes all hidden refs for this session.
        await service.deleteSessionRefs(directory: repo.path, sessionKey: sessionKey)
        let remainingRefs = await GitStatusService.runProcess(
            executable: URL(fileURLWithPath: "/usr/bin/git"),
            arguments: ["-C", repo.path, "for-each-ref", "\(GitCheckpointService.refPrefix)/"]
        )
        XCTAssertTrue(remainingRefs.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }

    // MARK: - Track 6C: Multi-View Branch & Commit Diff

    func testBranchAndCommitDiffServices() async throws {
        let repo = try await Self.makeTempGitRepo()
        defer { try? FileManager.default.removeItem(at: repo) }

        let statusService = GitStatusService()
        let writeService = GitWriteService()

        // Create feature branch and make two commits.
        let swErr = await statusService.switchBranch(directory: repo.path, to: "feat/multi-diff", create: true)
        XCTAssertNil(swErr)

        try "let version = 2\nlet added = true\n".write(
            to: repo.appendingPathComponent("App.swift"),
            atomically: true,
            encoding: .utf8
        )
        let c1 = await writeService.commit(directory: repo.path, message: "feat: bump version", stageAll: true)
        XCTAssertTrue(c1.success)
        XCTAssertNotNil(c1.commitSHA)

        try "struct Feature {}\n".write(
            to: repo.appendingPathComponent("Feature.swift"),
            atomically: true,
            encoding: .utf8
        )
        let c2 = await writeService.commit(directory: repo.path, message: "feat: add Feature", stageAll: true)
        XCTAssertTrue(c2.success)

        // Branch vs main shows both files across commits.
        let baseRef = await statusService.resolveDefaultBaseRef(directory: repo.path)
        XCTAssertEqual(baseRef, "main")
        let branchChanges = await statusService.branchChanges(directory: repo.path, baseRef: baseRef)
        XCTAssertEqual(branchChanges.map(\.path), ["App.swift", "Feature.swift"])

        let appBranchDiff = await statusService.branchDiff(directory: repo.path, baseRef: baseRef, path: "App.swift")
        XCTAssertTrue(appBranchDiff.contains("+let added = true"))

        // Commits list returns newest-first with 3 commits.
        let commits = await statusService.recentCommits(directory: repo.path, limit: 10)
        XCTAssertEqual(commits.count, 3)
        XCTAssertEqual(commits[0].subject, "feat: add Feature")
        XCTAssertEqual(commits[1].subject, "feat: bump version")

        let commitFiles = await statusService.commitChanges(directory: repo.path, sha: commits[0].sha)
        XCTAssertEqual(commitFiles.map(\.path), ["Feature.swift"])

        let commitDiff = await statusService.commitDiff(directory: repo.path, sha: commits[0].sha, path: "Feature.swift")
        XCTAssertTrue(commitDiff.contains("+struct Feature {}"))

        let linesAtCommit = await statusService.fileLines(directory: repo.path, path: "App.swift", atRef: commits[1].sha)
        XCTAssertEqual(linesAtCommit, ["let version = 2", "let added = true"])
    }

    // MARK: - Track 6D: GitHub CLI Parsers & `#` Composer Trigger

    func testGitHubCLIParsersAndHashComposerTrigger() {
        let prListJSON = """
        [
          {
            "number": 42,
            "title": "Add isolated worktree sessions",
            "state": "OPEN",
            "isDraft": false,
            "url": "https://github.com/example/pie/pull/42",
            "headRefName": "feat/worktrees",
            "baseRefName": "main",
            "author": { "login": "alice" },
            "updatedAt": "2026-12-21T07:00:00Z",
            "statusCheckRollup": [
              { "name": "build", "conclusion": "SUCCESS", "status": "COMPLETED" },
              { "name": "lint", "conclusion": "FAILURE", "status": "COMPLETED" }
            ]
          }
        ]
        """
        let prs = GitHubCLIService.parsePullRequestListJSON(prListJSON)
        XCTAssertEqual(prs.count, 1)
        XCTAssertEqual(prs[0].number, 42)
        XCTAssertEqual(prs[0].passingCheckCount, 1)
        XCTAssertEqual(prs[0].failingCheckCount, 1)

        let issueListJSON = """
        [
          {
            "number": 108,
            "title": "Fix dark mode separator contrast",
            "state": "OPEN",
            "url": "https://github.com/example/pie/issues/108",
            "author": { "login": "bob" },
            "labels": [{ "name": "ui" }, { "name": "bug" }]
          }
        ]
        """
        let issues = GitHubCLIService.parseIssueListJSON(issueListJSON)
        XCTAssertEqual(issues.count, 1)
        XCTAssertEqual(issues[0].labels, ["ui", "bug"])

        let ref = GitHubReferenceItem.pullRequest(prs[0])
        XCTAssertTrue(ref.matches(query: "42"))
        XCTAssertTrue(ref.matches(query: "worktree"))
        XCTAssertFalse(ref.matches(query: "unrelated"))
        let context = ref.toPromptContext()
        XCTAssertNotNil(context)
        XCTAssertEqual(context?.sourceLabel, "PR #42")

        XCTAssertEqual(
            GitHubCLIService.parseAuthAccount("  ✓ Logged in to github.com account octocat (keyring)"),
            "octocat"
        )

        // `#` trigger detects PR/Issue query while ignoring `##` markdown headings.
        let trigger = ComposerTriggerScanner.activeTrigger(in: "Please review #42", caretUTF16Offset: 17)
        XCTAssertEqual(trigger, .gitHubReference(query: "42", replaceRange: NSRange(location: 14, length: 3)))

        let headingTrigger = ComposerTriggerScanner.activeTrigger(in: "## Heading", caretUTF16Offset: 2)
        XCTAssertNil(headingTrigger)

        let tokens = ComposerTriggerScanner.highlightTokens(in: "Check #42 and ## not-a-ref and @App.swift")
        XCTAssertEqual(tokens.count, 2)
        XCTAssertEqual(tokens[0].kind, .gitHubReference)
        XCTAssertEqual(tokens[1].kind, .fileMention)
    }

    func testReviewScopePickerFilteringAndRanking() {
        let branches = [
            "origin/cdp_preonline",
            "feat-oc-anti-hack",
            "feat-oc-anti-hack-marketing-product",
            "cdp_preonline",
            "master",
            "fix/brief-search"
        ]

        // Exact > prefix/remote-tail > substring ranking.
        let ranked = ReviewScopePickerFilter.filterBranches(branches, query: "cdp_preonline")
        XCTAssertEqual(ranked, ["cdp_preonline", "origin/cdp_preonline"])

        // Multi-token AND search across dashed/slashed names.
        let multi = ReviewScopePickerFilter.filterBranches(branches, query: "anti marketing")
        XCTAssertEqual(multi, ["feat-oc-anti-hack-marketing-product"])

        XCTAssertTrue(ReviewScopePickerFilter.canUseCustomBranchRef("origin/main"))
        XCTAssertFalse(ReviewScopePickerFilter.canUseCustomBranchRef("bad ref name"))
        XCTAssertFalse(ReviewScopePickerFilter.canUseCustomBranchRef("   "))

        let commits = [
            GitCommitSummary(
                sha: "9793d0853faaaaaa",
                shortSHA: "9793d0853f",
                subject: "Merge branch 'feat-oc-anti-hack-marketing-product'",
                authorName: "Alice",
                relativeDate: "5 hours ago"
            ),
            GitCommitSummary(
                sha: "84e560bc34bbbbbb",
                shortSHA: "84e560bc34",
                subject: "feat(ad_web): align playlet anti-hack checks",
                authorName: "Bob",
                relativeDate: "5 hours ago"
            ),
            GitCommitSummary(
                sha: "17d28293f1cccccc",
                shortSHA: "17d28293f1",
                subject: "Merge 'cdp_preonline' into 'master'",
                authorName: "Alice",
                relativeDate: "5 days ago"
            ),
            GitCommitSummary(
                sha: "a2050cc0d3dddddd",
                shortSHA: "a2050cc0d3",
                subject: "refactor(ad_web): clean up validator 84e560 reference",
                authorName: "Charlie",
                relativeDate: "3 days ago"
            )
        ]

        XCTAssertTrue(ReviewScopePickerFilter.isMergeCommit(commits[0]))
        XCTAssertFalse(ReviewScopePickerFilter.isMergeCommit(commits[1]))
        XCTAssertTrue(ReviewScopePickerFilter.isMergeCommit(commits[2]))

        // Hide merges filters out both `Merge branch` and `Merge '...' into '...'`.
        let nonMerges = ReviewScopePickerFilter.filterCommits(commits, query: "", hideMerges: true)
        XCTAssertEqual(nonMerges.map(\.shortSHA), ["84e560bc34", "a2050cc0d3"])

        // SHA prefix hit ranks ahead of subject mention of the same hex string.
        let shaSearch = ReviewScopePickerFilter.filterCommits(commits, query: "84e560", hideMerges: false)
        XCTAssertEqual(shaSearch.map(\.shortSHA), ["84e560bc34", "a2050cc0d3"])

        // Multi-token search combines author + subject words.
        let authorAndTopic = ReviewScopePickerFilter.filterCommits(commits, query: "bob playlet", hideMerges: false)
        XCTAssertEqual(authorAndTopic.map(\.shortSHA), ["84e560bc34"])
    }

    func testSessionTurnDiffSelectionContiguityAndNetCheckpointRangeDiff() async throws {
        let dir = try await Self.makeTempGitRepo()
        defer { try? FileManager.default.removeItem(atPath: dir.path) }

        let checkpointService = GitCheckpointService()
        let gitService = GitStatusService()
        let fileURL = dir.appendingPathComponent("README.md")

        // Turn 1: add two lines
        let t1Before = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t0-before")
        try "hello world\nline-from-turn-1\ntemp-line\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let t1After = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t0-after")

        // Turn 2: pure Q&A (no workspace diff)
        let t2Before = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t1-before")

        // Turn 3: remove temp-line and add final line
        let t3Before = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t2-before")
        try "hello world\nline-from-turn-1\nline-from-turn-3\n".write(to: fileURL, atomically: true, encoding: .utf8)
        let t3After = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t2-after")

        // Turn 4: edit a second file
        let otherURL = dir.appendingPathComponent("Notes.md")
        let t4Before = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t3-before")
        try "notes\n".write(to: otherURL, atomically: true, encoding: .utf8)
        let t4After = try await checkpointService.captureSnapshot(directory: dir.path, sessionKey: "sess-turns", label: "t3-after")

        let cp1 = TurnCheckpointRecord(
            id: "cp1", sessionKey: "sess-turns", directory: dir.path, turnIndex: 0, forkEntryId: "u1",
            promptPreview: "Add turn 1 lines", beforeRef: t1Before.refName, beforeTreeSHA: t1Before.treeSHA,
            beforeHeadSHA: t1Before.headSHA, afterRef: t1After.refName, afterTreeSHA: t1After.treeSHA,
            afterHeadSHA: t1After.headSHA, skippedLargeUntrackedPaths: [], createdAt: Date()
        )
        let cp2 = TurnCheckpointRecord(
            id: "cp2", sessionKey: "sess-turns", directory: dir.path, turnIndex: 1, forkEntryId: "u2",
            promptPreview: "Explain it", beforeRef: t2Before.refName, beforeTreeSHA: t2Before.treeSHA,
            beforeHeadSHA: t2Before.headSHA, afterRef: nil, afterTreeSHA: t2Before.treeSHA,
            afterHeadSHA: t2Before.headSHA, skippedLargeUntrackedPaths: [], createdAt: Date()
        )
        let cp3 = TurnCheckpointRecord(
            id: "cp3", sessionKey: "sess-turns", directory: dir.path, turnIndex: 2, forkEntryId: "u3",
            promptPreview: "Refine README", beforeRef: t3Before.refName, beforeTreeSHA: t3Before.treeSHA,
            beforeHeadSHA: t3Before.headSHA, afterRef: t3After.refName, afterTreeSHA: t3After.treeSHA,
            afterHeadSHA: t3After.headSHA, skippedLargeUntrackedPaths: [], createdAt: Date()
        )
        let cp4 = TurnCheckpointRecord(
            id: "cp4", sessionKey: "sess-turns", directory: dir.path, turnIndex: 3, forkEntryId: "u4",
            promptPreview: "Create notes", beforeRef: t4Before.refName, beforeTreeSHA: t4Before.treeSHA,
            beforeHeadSHA: t4Before.headSHA, afterRef: t4After.refName, afterTreeSHA: t4After.treeSHA,
            afterHeadSHA: t4After.headSHA, skippedLargeUntrackedPaths: [], createdAt: Date()
        )

        func makeEditItem(id: String, path: String, diff: String) -> TranscriptItem {
            var item = TranscriptItem(id: id, kind: .toolCall, text: "")
            item.toolName = "edit"
            item.toolStatus = .success
            item.toolArguments = .object(["path": .string(path)])
            item.toolDetails = .object(["diff": .string(diff)])
            return item
        }

        let transcriptItems: [TranscriptItem] = [
            TranscriptItem(id: "u1", kind: .user, text: "Add turn 1 lines", forkEntryId: "u1"),
            makeEditItem(id: "tc1", path: "README.md", diff: "@@ -1 +1,3 @@\n hello world\n+line-from-turn-1\n+temp-line\n"),
            TranscriptItem(id: "u2", kind: .user, text: "Explain it", forkEntryId: "u2"),
            TranscriptItem(id: "a2", kind: .assistant, text: "Done."),
            TranscriptItem(id: "u3", kind: .user, text: "Refine README", forkEntryId: "u3"),
            makeEditItem(id: "tc3", path: "README.md", diff: "@@ -1,3 +1,3 @@\n hello world\n line-from-turn-1\n-temp-line\n+line-from-turn-3\n"),
            TranscriptItem(id: "u4", kind: .user, text: "Create notes", forkEntryId: "u4"),
            makeEditItem(id: "tc4", path: "Notes.md", diff: "@@ -0,0 +1 @@\n+notes\n")
        ]

        let built = SessionTurnDiffBuilder.buildSnapshots(
            from: transcriptItems,
            checkpoints: [cp1, cp2, cp3, cp4],
            gitChanges: []
        )
        XCTAssertEqual(built.snapshots.count, 4)
        XCTAssertTrue(built.snapshots[0].hasWorkspaceChanges)
        XCTAssertFalse(built.snapshots[1].hasWorkspaceChanges)
        XCTAssertTrue(built.snapshots[2].hasWorkspaceChanges)
        XCTAssertTrue(built.snapshots[3].hasWorkspaceChanges)

        // `.last(2)` picks the latest 2 turns WITH changes (Turn #3 and Turn #4) and yields a contiguous checkpoint range.
        let last2 = SessionTurnDiffBuilder.resolveScope(
            selection: .last(2),
            allTurns: built.snapshots,
            isGitRepository: true
        )
        XCTAssertEqual(last2.selectedTurns.map(\.turnNumber), [3, 4])
        XCTAssertEqual(last2.checkpointRefRange?.fromRef, t3Before.refName)
        XCTAssertEqual(last2.checkpointRefRange?.toRef, t4After.refName)

        // Selecting Turn #1 and Turn #3 (skipping unchanged Q&A Turn #2) IS contiguous for net checkpoint diff!
        let turns1And3 = SessionTurnDiffBuilder.resolveScope(
            selection: .custom(["u1", "u3"]),
            allTurns: built.snapshots,
            isGitRepository: true
        )
        let netRange = try XCTUnwrap(turns1And3.checkpointRefRange)
        XCTAssertEqual(netRange.fromRef, t1Before.refName)
        XCTAssertEqual(netRange.toRef, t3After.refName)

        // Real Git net diff collapses `temp-line` (added in Turn 1, removed in Turn 3)!
        let fetchedNetChanges = await gitService.refRangeChanges(directory: dir.path, fromRef: netRange.fromRef, toRef: netRange.toRef)
        let netChanges = try XCTUnwrap(fetchedNetChanges)
        XCTAssertEqual(netChanges.map(\.path), ["README.md"])
        let netDiff = await gitService.refRangeDiff(directory: dir.path, fromRef: netRange.fromRef, toRef: netRange.toRef, path: "README.md")
        XCTAssertTrue(netDiff.contains("+line-from-turn-1"))
        XCTAssertTrue(netDiff.contains("+line-from-turn-3"))
        XCTAssertFalse(netDiff.contains("temp-line"), "Intermediate edit added in Turn 1 and removed in Turn 3 should cancel out in net checkpoint diff")

        // Selecting Turn #1 and Turn #4 (skipping changed Turn #3) is non-contiguous -> falls back to tool patches.
        let nonContiguous = SessionTurnDiffBuilder.resolveScope(
            selection: .custom(["u1", "u4"]),
            allTurns: built.snapshots,
            isGitRepository: true
        )
        XCTAssertNil(nonContiguous.checkpointRefRange)
        let merged = SessionTurnDiffBuilder.mergedFileChanges(for: nonContiguous.selectedTurns)
        XCTAssertEqual(merged.map(\.path), ["Notes.md", "README.md"])

        // Invalid checkpoint ref safely returns nil instead of failing.
        let invalidRange = await gitService.refRangeChanges(directory: dir.path, fromRef: "refs/pie/checkpoints/missing", toRef: t3After.refName)
        XCTAssertNil(invalidRange)

        // Filtering turns by filename and turn number.
        let byFile = SessionTurnDiffBuilder.filterTurns(built.snapshots, query: "notes.md", includeUnchanged: false)
        XCTAssertEqual(byFile.map(\.turnNumber), [4])
        let byNumber = SessionTurnDiffBuilder.filterTurns(built.snapshots, query: "#2", includeUnchanged: true)
        XCTAssertEqual(byNumber.map(\.turnNumber), [2])
    }
}
