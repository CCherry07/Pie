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
}
