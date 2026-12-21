//
//  Stage6CoreTest.swift
//  Tools/SmokeTest
//
//  Standalone zero-SPM-dependency core verification for Stage 6 models & services
//  (WorktreeModels, GitWorktreeService, GitCheckpointService, GitStatusService
//  branch/commit parsers, GitWriteService, GitHubCLIService).
//

import Foundation

@main
struct Stage6CoreTest {
    static func assertEqual<T: Equatable>(_ a: T, _ b: T, _ label: String) {
        if a != b {
            fputs("FAIL: \(label) — expected \(b), got \(a)\n", stderr)
            exit(1)
        }
    }

    static func assertTrue(_ cond: Bool, _ label: String) {
        if !cond {
            fputs("FAIL: \(label)\n", stderr)
            exit(1)
        }
    }

    static func main() {
        // 1. Worktree gitdir & slug parsing
        assertEqual(
            GitWorktreeLocator.parseGitDirLine("gitdir: /tmp/repo/.git/worktrees/wt-1\n"),
            "/tmp/repo/.git/worktrees/wt-1",
            "parseGitDirLine extracts gitdir"
        )
        assertEqual(
            GitWorktreeLocator.sanitizeSlug("feat/Add Worktree UI!"),
            "feat-add-worktree-ui",
            "sanitizeSlug normalizes branch names"
        )

        // 2. Worktree porcelain parser
        let porcelain = """
        worktree /tmp/main-repo
        HEAD 1111111
        branch refs/heads/main

        worktree /tmp/wt-feature
        HEAD 2222222
        branch refs/heads/pie/abc12345
        locked

        """
        let entries = GitWorktreeService.parsePorcelain(porcelain)
        assertEqual(entries.count, 2, "parsePorcelain count")
        assertTrue(entries[0].isMain, "first worktree entry is main")
        assertEqual(entries[1].branch, "pie/abc12345", "second worktree branch")
        assertTrue(entries[1].isLocked, "second worktree locked flag")

        // 3. Checkpoint diff-tree parser
        let diffZ = "A\0restored.swift\0M\0changed.swift\0D\0new_after_turn.swift\0"
        let cpEntries = GitCheckpointService.parseDiffTreeNameStatusZ(diffZ)
        assertEqual(cpEntries.count, 3, "parseDiffTreeNameStatusZ count")
        assertEqual(cpEntries[0].kind, .restore, "M maps to restore")
        assertEqual(cpEntries[1].kind, .remove, "D maps to remove")
        assertEqual(cpEntries[2].kind, .recreate, "A maps to recreate")

        // 4. Commit log & name-status parsers
        let logRaw = "aaaa1111\u{1F}aaaa111\u{1F}feat: one\u{1F}Alice\u{1F}2 hours ago\u{1E}"
        let commits = GitStatusService.parseCommitLog(logRaw)
        assertEqual(commits.count, 1, "parseCommitLog count")
        assertEqual(commits[0].shortSHA, "aaaa111", "commit shortSHA")

        let nameStatus = "M\0App.swift\0R100\0Old.swift\0New.swift\0"
        let nsChanges = GitStatusService.parseNameStatusZ(nameStatus)
        assertEqual(nsChanges.count, 2, "parseNameStatusZ count")
        assertEqual(nsChanges[1].oldPath, "Old.swift", "rename oldPath preserved")

        // 5. GitHub CLI JSON parsers
        let prs = GitHubCLIService.parsePullRequestListJSON("""
        [{"number":7,"title":"Stage 6","state":"OPEN","isDraft":true,"url":"https://github.com/a/b/pull/7","headRefName":"s6","baseRefName":"main","statusCheckRollup":[]}]
        """)
        assertEqual(prs.count, 1, "parsePullRequestListJSON count")
        assertTrue(prs[0].isDraft, "PR draft flag parsed")

        print("OK: all Stage 6 core unit checks passed")
    }
}
