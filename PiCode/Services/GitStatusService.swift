//
//  GitStatusService.swift
//  PiCode
//
//  Read-only git inspection for the Changes inspector. PiCode never stages,
//  reverts, or commits: git remains the source of truth for repository state and
//  the agent remains responsible for edits.
//

import Foundation

struct GitEnvironmentInfo: Equatable, Sendable {
    var executablePath: String
    var version: String?
    var error: String?

    var isAvailable: Bool { version != nil && error == nil }
}

struct GitRepositoryIdentity: Equatable, Sendable {
    var root: String
    var branch: String
    var remoteURL: String?
    var effectiveUserName: String?
    var effectiveUserEmail: String?
    var localUserName: String?
    var localUserEmail: String?
}

/// Summary of one local Git commit surfaced in the Commits diff picker.
struct GitCommitSummary: Identifiable, Equatable, Hashable, Sendable {
    var id: String { sha }
    let sha: String
    let shortSHA: String
    let subject: String
    let authorName: String
    let relativeDate: String
}

struct GitStatusService {
    var executable: URL = URL(fileURLWithPath: "/usr/bin/git")
    /// Diff output is truncated for display; the full text stays available
    /// through "Show All".
    var maxDiffBytes = 2 * 1024 * 1024

    // MARK: - Environment & Identity

    /// Probes the configured `git` binary with `--version`.
    func environmentInfo() async -> GitEnvironmentInfo {
        let path = executable.path
        guard FileManager.default.isExecutableFile(atPath: path) else {
            return GitEnvironmentInfo(
                executablePath: path,
                version: nil,
                error: L10n.string("Executable not found at \(path).")
            )
        }
        let result = await git(["--version"])
        guard result.exitCode == 0 else {
            let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            return GitEnvironmentInfo(
                executablePath: path,
                version: nil,
                error: detail.isEmpty ? L10n.string("git exited with code \(result.exitCode).") : detail
            )
        }
        let versionLine = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return GitEnvironmentInfo(
            executablePath: path,
            version: versionLine.isEmpty ? "git" : versionLine,
            error: nil
        )
    }

    /// Reads repository root, branch, primary remote URL, and effective/local author identity.
    func repositoryIdentity(for directory: String) async -> GitRepositoryIdentity? {
        guard FileManager.default.fileExists(atPath: directory) else { return nil }
        let inside = await git(["-C", directory, "rev-parse", "--is-inside-work-tree"])
        guard inside.exitCode == 0,
              inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return nil
        }

        async let rootResult = git(["-C", directory, "rev-parse", "--show-toplevel"])
        async let branchResult = git(["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"])
        async let configResult = git(["-C", directory, "config", "--list", "--show-scope", "-z"])

        let root = await rootResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        var branch = await branchResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if branch.isEmpty || branch == "HEAD" {
            let short = await git(["-C", directory, "rev-parse", "--short", "HEAD"])
            let sha = short.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            branch = sha.isEmpty ? "(no commits)" : "detached @ \(sha)"
        }

        let parsedConfig = Self.parseConfigWithScope(await configResult.stdout)

        return GitRepositoryIdentity(
            root: root.isEmpty ? directory : root,
            branch: branch,
            remoteURL: parsedConfig.remoteURL,
            effectiveUserName: parsedConfig.effectiveUserName,
            effectiveUserEmail: parsedConfig.effectiveUserEmail,
            localUserName: parsedConfig.localUserName,
            localUserEmail: parsedConfig.localUserEmail
        )
    }

    private struct ParsedGitIdentityConfig {
        var remoteURL: String?
        var effectiveUserName: String?
        var effectiveUserEmail: String?
        var localUserName: String?
        var localUserEmail: String?
    }

    /// Parses `git config --list --show-scope -z` into effective and local identity values
    /// in a single process instead of 5 separate `git config --get` spawns.
    private static func parseConfigWithScope(_ output: String) -> ParsedGitIdentityConfig {
        var parsed = ParsedGitIdentityConfig()
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false)
        if tokens.last?.isEmpty == true {
            tokens.removeLast()
        }
        var index = 0
        while index + 1 < tokens.count {
            let scope = tokens[index]
            let entry = tokens[index + 1]
            index += 2
            guard let newlineIdx = entry.firstIndex(of: "\n") else { continue }
            let key = entry[..<newlineIdx]
            let rawValue = entry[entry.index(after: newlineIdx)...]
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !rawValue.isEmpty else { continue }
            let isLocal = (scope == "local" || scope == "worktree")
            switch key {
            case "remote.origin.url":
                parsed.remoteURL = rawValue
            case "user.name":
                parsed.effectiveUserName = rawValue
                if isLocal { parsed.localUserName = rawValue }
            case "user.email":
                parsed.effectiveUserEmail = rawValue
                if isLocal { parsed.localUserEmail = rawValue }
            default:
                break
            }
        }
        return parsed
    }

    /// Sets or unsets repository-local `user.name` and `user.email`.
    /// Passing `nil` or empty string clears the local override so global git config applies.
    func setLocalIdentity(
        directory: String,
        userName: String?,
        userEmail: String?
    ) async -> String? {
        for (key, rawValue) in [("user.name", userName), ("user.email", userEmail)] {
            let trimmed = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if trimmed.isEmpty {
                let result = await git(["-C", directory, "config", "--local", "--unset-all", key])
                // Exit code 5 means the key was not present — treat as clean no-op.
                if result.exitCode != 0 && result.exitCode != 5 {
                    let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return message.isEmpty ? L10n.string("Could not clear local \(key).") : message
                }
            } else {
                let result = await git(["-C", directory, "config", "--local", key, trimmed])
                if result.exitCode != 0 {
                    let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                    return message.isEmpty ? L10n.string("Could not save local \(key).") : message
                }
            }
        }
        return nil
    }

    // MARK: - Repository state

    func repositoryState(for directory: String) async -> GitRepositoryState {
        guard FileManager.default.fileExists(atPath: directory) else {
            return GitRepositoryState(isRepository: false, error: "Project folder is missing.")
        }

        let inside = await git(["-C", directory, "rev-parse", "--is-inside-work-tree"])
        guard inside.exitCode == 0, inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            return GitRepositoryState(isRepository: false)
        }

        async let rootResult = git(["-C", directory, "rev-parse", "--show-toplevel"])
        async let branchResult = git(["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"])
        async let statusResult = git([
            "-C", directory, "--no-optional-locks",
            "status", "--porcelain=v1", "-z", "--untracked-files=all"
        ])

        let root = await rootResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        var branch = await branchResult.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let status = await statusResult

        var changes = Self.parsePorcelain(status.stdout)
        let needsUnstagedStats = changes.contains { $0.hasUnstagedChanges && $0.status != .untracked }
        let needsStagedStats = changes.contains { $0.hasStagedChanges }

        let unstagedStats: [String: (additions: Int, deletions: Int)]
        let stagedStats: [String: (additions: Int, deletions: Int)]
        if needsUnstagedStats && needsStagedStats {
            async let unstaged = git(["-C", directory, "--no-optional-locks", "diff", "--numstat", "-z"])
            async let staged = git(["-C", directory, "--no-optional-locks", "diff", "--cached", "--numstat", "-z"])
            unstagedStats = Self.parseNumstat(await unstaged.stdout)
            stagedStats = Self.parseNumstat(await staged.stdout)
        } else if needsUnstagedStats {
            let unstaged = await git(["-C", directory, "--no-optional-locks", "diff", "--numstat", "-z"])
            unstagedStats = Self.parseNumstat(unstaged.stdout)
            stagedStats = [:]
        } else if needsStagedStats {
            let staged = await git(["-C", directory, "--no-optional-locks", "diff", "--cached", "--numstat", "-z"])
            unstagedStats = [:]
            stagedStats = Self.parseNumstat(staged.stdout)
        } else {
            unstagedStats = [:]
            stagedStats = [:]
        }

        if branch.isEmpty || branch == "HEAD" {
            let short = await git(["-C", directory, "rev-parse", "--short", "HEAD"])
            let sha = short.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            branch = sha.isEmpty ? "(no commits)" : "detached @ \(sha)"
        }

        for index in changes.indices {
            let path = changes[index].path
            let stagedStat = changes[index].hasStagedChanges ? stagedStats[path] : nil
            let unstagedStat = changes[index].hasUnstagedChanges ? unstagedStats[path] : nil
            if stagedStat != nil || unstagedStat != nil {
                changes[index].additions = (stagedStat?.additions ?? 0) + (unstagedStat?.additions ?? 0)
                changes[index].deletions = (stagedStat?.deletions ?? 0) + (unstagedStat?.deletions ?? 0)
            }
        }

        return GitRepositoryState(
            isRepository: true,
            root: root.isEmpty ? directory : root,
            branch: branch,
            changes: changes,
            error: status.exitCode == 0 ? nil : status.stderr.oneLinePreview(limit: 200),
            lastUpdated: Date()
        )
    }

    // MARK: - Branches

    /// Local branches, most recently committed first.
    func branches(directory: String) async -> [String] {
        let result = await git(["-C", directory, "for-each-ref", "--sort=-committerdate",
                                "--format=%(refname:short)", "refs/heads"])
        guard result.exitCode == 0 else { return [] }
        return result.stdout.split(separator: "\n").map(String.init)
    }

    /// Switches the working tree to `branch`, creating it first when `create`.
    /// Returns git's error text on failure. Only ever run for an explicit pick
    /// in the composer's branch menu.
    func switchBranch(directory: String, to branch: String, create: Bool = false) async -> String? {
        let args = create ? ["-C", directory, "switch", "-c", branch] : ["-C", directory, "switch", branch]
        let result = await git(args)
        return result.exitCode == 0 ? nil : result.stderr.oneLinePreview(limit: 200)
    }

    // MARK: - Diffs

    func diff(
        directory: String,
        path: String,
        staged: Bool,
        ignoreWhitespace: Bool = false
    ) async -> String {
        var arguments = ["-C", directory, "--no-optional-locks", "diff", "--no-color"]
        if staged { arguments.append("--cached") }
        if ignoreWhitespace { arguments.append("-w") }
        arguments.append(contentsOf: ["--", path])
        let result = await git(arguments, timeout: 30, maxOutputBytes: maxDiffBytes + 4096)
        if result.exitCode != 0, !result.stderr.isEmpty {
            return L10n.string("Could not read the diff for \(path):\n\(result.stderr)")
        }
        return truncate(result.stdout, wasProcessTruncated: result.wasTruncated)
    }

    func diff(
        directory: String,
        path: String,
        source: DiffSource,
        status: GitFileChange.Status,
        ignoreWhitespace: Bool = false
    ) async -> String {
        switch source {
        case .staged:
            return await diff(directory: directory, path: path, staged: true, ignoreWhitespace: ignoreWhitespace)
        case .workingTree:
            if status == .untracked {
                return untrackedDiff(directory: directory, path: path)
            }
            let result = await diff(directory: directory, path: path, staged: false, ignoreWhitespace: ignoreWhitespace)
            if result.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, status == .added {
                let fullPath = path.isAbsolutePath
                    ? path
                    : (directory as NSString).appendingPathComponent(path)
                if FileManager.default.fileExists(atPath: fullPath) {
                    return untrackedDiff(directory: directory, path: path)
                }
            }
            return result
        case .sessionWrite, .branchDiff, .commitDiff:
            return ""
        }
    }

    /// Reads the full UTF-8 lines of the new-side file so `DiffReviewView` can
    /// expand hidden unchanged lines between hunks. Returns `nil` for binary,
    /// oversized, unreadable, or session-write diffs.
    func fileLines(directory: String, path: String, source: DiffSource) async -> [String]? {
        switch source {
        case .workingTree:
            let fullPath = path.isAbsolutePath
                ? path
                : (directory as NSString).appendingPathComponent(path)
            let resolvedURL = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath()
            let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values?.isRegularFile == true,
                  let size = values?.fileSize, size < maxDiffBytes,
                  let data = try? Data(contentsOf: resolvedURL),
                  !data.prefix(8192).contains(0),
                  let text = String(data: data, encoding: .utf8) else {
                return nil
            }
            return Self.splitFileLines(text)

        case .staged:
            let relative = Self.relativePath(of: path, from: directory)
            let result = await git(
                ["-C", directory, "--no-optional-locks", "show", ":\(relative)"],
                timeout: 15,
                maxOutputBytes: maxDiffBytes + 1024
            )
            guard result.exitCode == 0,
                  !result.wasTruncated,
                  result.stdout.utf8.count < maxDiffBytes,
                  !result.stdout.utf8.prefix(8192).contains(0) else {
                return nil
            }
            return Self.splitFileLines(result.stdout)

        case .sessionWrite, .branchDiff, .commitDiff:
            return nil
        }
    }

    /// Reads the full UTF-8 lines of `path` at a specific Git ref/commit for
    /// expanding unchanged gap lines in Branch or Commit diffs.
    func fileLines(directory: String, path: String, atRef ref: String) async -> [String]? {
        let relative = Self.relativePath(of: path, from: directory)
        let result = await git(
            ["-C", directory, "--no-optional-locks", "show", "\(ref):\(relative)"],
            timeout: 15,
            maxOutputBytes: maxDiffBytes + 1024
        )
        guard result.exitCode == 0,
              !result.wasTruncated,
              result.stdout.utf8.count < maxDiffBytes,
              !result.stdout.utf8.prefix(8192).contains(0) else {
            return nil
        }
        return Self.splitFileLines(result.stdout)
    }

    // MARK: - Branch vs Base & Commit History Diffs

    /// Resolves the default comparison base branch (`origin/HEAD` → `main` → `master` → `origin/main` → `origin/master`).
    func resolveDefaultBaseRef(directory: String) async -> String {
        let originHead = await git(["-C", directory, "symbolic-ref", "--quiet", "--short", "refs/remotes/origin/HEAD"])
        if originHead.exitCode == 0 {
            let ref = originHead.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            if !ref.isEmpty { return ref }
        }
        for candidate in ["main", "master", "origin/main", "origin/master"] {
            let check = await git(["-C", directory, "rev-parse", "--verify", "--quiet", "\(candidate)^{commit}"])
            if check.exitCode == 0 {
                return candidate
            }
        }
        return "HEAD"
    }

    /// Resolves the merge-base commit between `baseRef` and `HEAD`.
    func mergeBase(directory: String, baseRef: String) async -> String? {
        let result = await git(["-C", directory, "--no-optional-locks", "merge-base", baseRef, "HEAD"])
        guard result.exitCode == 0 else { return nil }
        let sha = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return sha.isEmpty ? nil : sha
    }

    /// Returns all file changes introduced on the current branch relative to `baseRef` (`merge-base..HEAD`).
    func branchChanges(directory: String, baseRef: String) async -> [GitFileChange] {
        guard let baseCommit = await mergeBase(directory: directory, baseRef: baseRef) else {
            return []
        }
        async let nameStatus = git([
            "-C", directory, "--no-optional-locks",
            "diff", "--name-status", "-z", baseCommit, "HEAD"
        ])
        async let numstat = git([
            "-C", directory, "--no-optional-locks",
            "diff", "--numstat", "-z", baseCommit, "HEAD"
        ])
        let statusOutput = await nameStatus
        guard statusOutput.exitCode == 0 else { return [] }
        let stats = Self.parseNumstat(await numstat.stdout)
        return Self.parseNameStatusZ(statusOutput.stdout, numstat: stats)
    }

    /// Returns unified diff for one file between `merge-base(baseRef, HEAD)` and `HEAD`.
    func branchDiff(
        directory: String,
        baseRef: String,
        path: String,
        ignoreWhitespace: Bool = false
    ) async -> String {
        guard let baseCommit = await mergeBase(directory: directory, baseRef: baseRef) else {
            return ""
        }
        var args = ["-C", directory, "--no-optional-locks", "diff", "--no-color"]
        if ignoreWhitespace { args.append("-w") }
        args.append(contentsOf: [baseCommit, "HEAD", "--", path])
        let result = await git(args, timeout: 30, maxOutputBytes: maxDiffBytes + 4096)
        if result.exitCode != 0, !result.stderr.isEmpty {
            return L10n.string("Could not read the diff for \(path):\n\(result.stderr)")
        }
        return truncate(result.stdout, wasProcessTruncated: result.wasTruncated)
    }

    /// Returns all file changes between two Git refs (`fromRef` .. `toRef`), such as
    /// hidden turn checkpoint snapshots (`beforeRef` -> `afterRef`).
    /// Returns `nil` if either ref cannot be verified in this repository.
    func refRangeChanges(directory: String, fromRef: String, toRef: String) async -> [GitFileChange]? {
        async let verifyFrom = git(["-C", directory, "rev-parse", "--verify", "--quiet", "\(fromRef)^{commit}"])
        async let verifyTo = git(["-C", directory, "rev-parse", "--verify", "--quiet", "\(toRef)^{commit}"])
        guard (await verifyFrom).exitCode == 0, (await verifyTo).exitCode == 0 else {
            return nil
        }
        async let nameStatus = git([
            "-C", directory, "--no-optional-locks",
            "diff", "--name-status", "-z", fromRef, toRef
        ])
        async let numstat = git([
            "-C", directory, "--no-optional-locks",
            "diff", "--numstat", "-z", fromRef, toRef
        ])
        let statusOutput = await nameStatus
        guard statusOutput.exitCode == 0 else { return nil }
        let stats = Self.parseNumstat(await numstat.stdout)
        return Self.parseNameStatusZ(statusOutput.stdout, numstat: stats)
    }

    /// Returns unified diff for one file between two Git refs (`fromRef` .. `toRef`).
    func refRangeDiff(
        directory: String,
        fromRef: String,
        toRef: String,
        path: String,
        ignoreWhitespace: Bool = false
    ) async -> String {
        var args = ["-C", directory, "--no-optional-locks", "diff", "--no-color"]
        if ignoreWhitespace { args.append("-w") }
        args.append(contentsOf: [fromRef, toRef, "--", path])
        let result = await git(args, timeout: 30, maxOutputBytes: maxDiffBytes + 4096)
        if result.exitCode != 0, !result.stderr.isEmpty {
            return L10n.string("Could not read the diff for \(path):\n\(result.stderr)")
        }
        return truncate(result.stdout, wasProcessTruncated: result.wasTruncated)
    }

    /// Returns up to `limit` newest local commits on the current branch.
    func recentCommits(directory: String, limit: Int = 100) async -> [GitCommitSummary] {
        let clamped = max(1, min(limit, 200))
        let result = await git([
            "-C", directory, "--no-optional-locks",
            "log", "-n", "\(clamped)", "--format=%H%x1f%h%x1f%s%x1f%an%x1f%cr%x1e"
        ])
        guard result.exitCode == 0 else { return [] }
        return Self.parseCommitLog(result.stdout)
    }

    /// Returns all files modified in a specific commit `sha`.
    func commitChanges(directory: String, sha: String) async -> [GitFileChange] {
        async let nameStatus = git([
            "-C", directory, "--no-optional-locks",
            "diff-tree", "--no-commit-id", "--name-status", "-r", "--root", "-z", sha
        ])
        async let numstat = git([
            "-C", directory, "--no-optional-locks",
            "diff-tree", "--no-commit-id", "--numstat", "-r", "--root", "-z", sha
        ])
        let statusOutput = await nameStatus
        guard statusOutput.exitCode == 0 else { return [] }
        let stats = Self.parseNumstat(await numstat.stdout)
        return Self.parseNameStatusZ(statusOutput.stdout, numstat: stats)
    }

    /// Returns unified diff for one file in commit `sha`.
    func commitDiff(
        directory: String,
        sha: String,
        path: String,
        ignoreWhitespace: Bool = false
    ) async -> String {
        var args = ["-C", directory, "--no-optional-locks", "show", "--no-color", "--format="]
        if ignoreWhitespace { args.append("-w") }
        args.append(contentsOf: [sha, "--", path])
        let result = await git(args, timeout: 30, maxOutputBytes: maxDiffBytes + 4096)
        if result.exitCode != 0, !result.stderr.isEmpty {
            return L10n.string("Could not read the diff for \(path):\n\(result.stderr)")
        }
        return truncate(result.stdout, wasProcessTruncated: result.wasTruncated)
    }

    /// Parses `git log --format=%H%x1f%h%x1f%s%x1f%an%x1f%cr%x1e` output.
    static func parseCommitLog(_ output: String) -> [GitCommitSummary] {
        var commits: [GitCommitSummary] = []
        for rawRecord in output.split(separator: "\u{1E}", omittingEmptySubsequences: true) {
            let trimmed = String(rawRecord).trimmingCharacters(in: .newlines)
            guard !trimmed.isEmpty else { continue }
            let fields = trimmed.split(separator: "\u{1F}", omittingEmptySubsequences: false).map(String.init)
            guard fields.count >= 5, !fields[0].isEmpty else { continue }
            commits.append(GitCommitSummary(
                sha: fields[0],
                shortSHA: fields[1],
                subject: fields[2],
                authorName: fields[3],
                relativeDate: fields[4]
            ))
        }
        return commits
    }

    /// Parses `git diff --name-status -z` or `git diff-tree --name-status -r -z` output.
    static func parseNameStatusZ(
        _ output: String,
        numstat: [String: (additions: Int, deletions: Int)] = [:]
    ) -> [GitFileChange] {
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last?.isEmpty == true { tokens.removeLast() }

        var changes: [GitFileChange] = []
        var idx = 0
        while idx < tokens.count {
            let codeToken = tokens[idx]
            idx += 1
            guard let firstChar = codeToken.first else { continue }
            let code = String(firstChar)
            var oldPath: String?
            let path: String
            if code == "R" || code == "C" {
                guard idx + 1 < tokens.count else { break }
                oldPath = tokens[idx]
                path = tokens[idx + 1]
                idx += 2
            } else {
                guard idx < tokens.count else { break }
                path = tokens[idx]
                idx += 1
            }
            guard !path.isEmpty else { continue }
            let stat = numstat[path]
            changes.append(GitFileChange(
                path: path,
                oldPath: oldPath,
                status: Self.status(from: code),
                isStaged: false,
                hasStagedChanges: false,
                hasUnstagedChanges: false,
                additions: stat?.additions,
                deletions: stat?.deletions
            ))
        }
        return changes.sorted { $0.path < $1.path }
    }

    /// Applies a single-hunk unified patch using `git apply`.
    /// Returns `nil` on success, or git's stderr message on failure.
    func applyPatch(
        directory: String,
        patch: String,
        cached: Bool,
        reverse: Bool
    ) async -> String? {
        var arguments = ["-C", directory, "apply", "--whitespace=nowarn"]
        if cached { arguments.append("--cached") }
        if reverse { arguments.append("-R") }
        arguments.append("-")
        let result = await git(arguments, stdinData: Data(patch.utf8))
        if result.exitCode == 0 {
            return nil
        }
        let message = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return message.isEmpty ? L10n.string("git apply failed with exit code \(result.exitCode).") : message
    }

    private static func splitFileLines(_ text: String) -> [String] {
        guard !text.isEmpty else { return [] }
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        if text.hasSuffix("\n") {
            lines.removeLast()
        }
        return lines
    }

    private static func relativePath(of path: String, from directory: String) -> String {
        guard path.isAbsolutePath else { return path }
        let normalizedDir = directory.hasSuffix("/") ? directory : directory + "/"
        if path.hasPrefix(normalizedDir) {
            return String(path.dropFirst(normalizedDir.count))
        }
        let resolvedPath = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let resolvedDir = URL(fileURLWithPath: directory).resolvingSymlinksInPath().path
        let resolvedPrefix = resolvedDir.hasSuffix("/") ? resolvedDir : resolvedDir + "/"
        if resolvedPath.hasPrefix(resolvedPrefix) {
            return String(resolvedPath.dropFirst(resolvedPrefix.count))
        }
        return path
    }

    /// Synthesizes an all-addition unified diff for an untracked UTF-8 text file.
    /// Returns `nil` for binary data, invalid UTF-8, or content >= `maxBytes`.
    static func syntheticUntrackedDiff(
        content: String,
        path: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) -> String? {
        syntheticUntrackedDiff(data: Data(content.utf8), path: path, maxBytes: maxBytes)
    }

    static func syntheticUntrackedDiff(
        data: Data,
        path: String,
        maxBytes: Int = 2 * 1024 * 1024
    ) -> String? {
        guard data.count < maxBytes else { return nil }
        guard !data.prefix(8192).contains(0) else { return nil }
        guard let text = String(data: data, encoding: .utf8) else { return nil }

        var header: [String] = [
            "diff --git a/\(path) b/\(path)",
            "new file mode 100644",
            "--- /dev/null",
            "+++ b/\(path)"
        ]
        guard !text.isEmpty else {
            return header.joined(separator: "\n")
        }

        var lines = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let hasTrailingNewline = text.hasSuffix("\n")
        if hasTrailingNewline {
            lines.removeLast()
        }
        header.append("@@ -0,0 +1,\(lines.count) @@")
        for line in lines {
            header.append("+\(line)")
        }
        if !hasTrailingNewline {
            header.append("\\ No newline at end of file")
        }
        return header.joined(separator: "\n")
    }

    private func untrackedDiff(directory: String, path: String) -> String {
        let fullPath = path.isAbsolutePath
            ? path
            : (directory as NSString).appendingPathComponent(path)
        let resolvedURL = URL(fileURLWithPath: fullPath).resolvingSymlinksInPath()
        let values = try? resolvedURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values?.isRegularFile == true else {
            return L10n.string("Could not read the diff for \(path).")
        }
        if let size = values?.fileSize, size >= maxDiffBytes {
            return L10n.string("Untracked file is too large to preview as a diff (\(size / 1024) KB).")
        }
        guard let data = try? Data(contentsOf: resolvedURL) else {
            return L10n.string("Could not read the diff for \(path).")
        }
        guard let synthesized = Self.syntheticUntrackedDiff(data: data, path: path, maxBytes: maxDiffBytes) else {
            return L10n.string("Untracked binary or non-UTF-8 file cannot be previewed as a diff.")
        }
        return synthesized
    }

    func fullDiff(directory: String) async -> String {
        let cap = maxDiffBytes + 4096
        async let unstaged = git(["-C", directory, "--no-optional-locks", "diff", "--no-color"], timeout: 30, maxOutputBytes: cap)
        async let staged = git(["-C", directory, "--no-optional-locks", "diff", "--cached", "--no-color"], timeout: 30, maxOutputBytes: cap)
        var text = ""
        let stagedRes = await staged
        let unstagedRes = await unstaged
        let stagedText = stagedRes.stdout
        let unstagedText = unstagedRes.stdout
        if !stagedText.isEmpty {
            text += "# \(L10n.string("Staged"))\n" + stagedText
        }
        if !unstagedText.isEmpty {
            if !text.isEmpty { text += "\n" }
            text += "# \(L10n.string("Working tree"))\n" + unstagedText
        }
        if text.isEmpty {
            let status = await git([
                "-C", directory, "--no-optional-locks",
                "status", "--porcelain=v1", "-z", "--untracked-files=all"
            ])
            let untracked = Self.parsePorcelain(status.stdout).filter { $0.status == .untracked }
            if !untracked.isEmpty {
                text = L10n.string("Untracked files are not part of the diff view:") + "\n"
                    + untracked.map { "  \($0.path)" }.joined(separator: "\n")
            }
        }
        return truncate(text, wasProcessTruncated: stagedRes.wasTruncated || unstagedRes.wasTruncated)
    }

    // MARK: - Parsing

    /// Parses `git status --porcelain=v1 -z` output.
    static func parsePorcelain(_ output: String) -> [GitFileChange] {
        var changes: [GitFileChange] = []
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last?.isEmpty == true { tokens.removeLast() }

        var index = 0
        while index < tokens.count {
            let entry = tokens[index]
            index += 1
            guard entry.count > 3 else { continue }
            let statusField = String(entry.prefix(2))
            let path = String(entry.dropFirst(3))

            var oldPath: String?
            if statusField.contains("R") || statusField.contains("C") {
                if index < tokens.count {
                    oldPath = tokens[index]
                    index += 1
                }
            }

            let indexStatus = statusField.first.map(String.init) ?? " "
            let worktreeStatus = statusField.last.map(String.init) ?? " "
            let isUntracked = indexStatus == "?" && worktreeStatus == "?"
            let hasStagedChanges = indexStatus != " " && indexStatus != "?"
            let hasUnstagedChanges = worktreeStatus != " "
            let code = isUntracked ? "?" : (hasStagedChanges ? indexStatus : worktreeStatus)

            changes.append(GitFileChange(
                path: path,
                oldPath: oldPath,
                status: Self.status(from: code),
                isStaged: hasStagedChanges,
                hasStagedChanges: hasStagedChanges,
                hasUnstagedChanges: hasUnstagedChanges
            ))
        }
        return changes.sorted { $0.path < $1.path }
    }

    /// Parses `git diff --numstat -z` output into `[path: (additions, deletions)]`.
    static func parseNumstat(_ output: String) -> [String: (additions: Int, deletions: Int)] {
        var result: [String: (Int, Int)] = [:]
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last?.isEmpty == true { tokens.removeLast() }

        for token in tokens {
            let parts = token.split(separator: "\t", omittingEmptySubsequences: false)
            guard parts.count >= 3 else { continue }
            let additions = Int(parts[0]) ?? 0
            let deletions = Int(parts[1]) ?? 0
            let path = String(parts[2])
            guard !path.isEmpty else { continue }
            result[path] = (additions, deletions)
        }
        return result
    }

    static func status(from code: String) -> GitFileChange.Status {
        switch code {
        case "M": return .modified
        case "A": return .added
        case "D": return .deleted
        case "R": return .renamed
        case "C": return .copied
        case "?": return .untracked
        case "U": return .conflicted
        case "T": return .typeChanged
        default: return .modified
        }
    }

    func truncate(_ text: String, wasProcessTruncated: Bool = false) -> String {
        let utf8 = text.utf8
        guard wasProcessTruncated || utf8.count > maxDiffBytes else { return text }
        let slice: Substring
        if utf8.count > maxDiffBytes {
            var cut = utf8.index(utf8.startIndex, offsetBy: maxDiffBytes)
            // Walk back to a valid Unicode scalar boundary so we never split a multi-byte character.
            while cut > text.startIndex, cut.samePosition(in: text.unicodeScalars) == nil {
                cut = utf8.index(before: cut)
            }
            slice = text[..<cut]
        } else {
            slice = text[...]
        }
        return String(slice) + "\n\n[Diff truncated at \(maxDiffBytes / 1024) KB. Use Open in Editor for the full file.]"
    }

    // MARK: - Process

    private func git(
        _ arguments: [String],
        stdinData: Data? = nil,
        timeout: TimeInterval? = 30,
        maxOutputBytes: Int? = nil
    ) async -> HarnessDiscoveryService.CommandResult {
        await Self.runProcess(
            executable: executable,
            arguments: arguments,
            stdinData: stdinData,
            timeout: timeout,
            maxOutputBytes: maxOutputBytes
        )
    }

    static func runProcess(
        executable: URL,
        arguments: [String],
        stdinData: Data? = nil,
        timeout: TimeInterval? = nil,
        maxOutputBytes: Int? = nil
    ) async -> HarnessDiscoveryService.CommandResult {
        await HarnessDiscoveryService.runProcess(
            executable: executable,
            arguments: arguments,
            stdinData: stdinData,
            timeout: timeout,
            maxOutputBytes: maxOutputBytes
        )
    }
}
