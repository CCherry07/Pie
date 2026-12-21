//
//  GitWriteService.swift
//  PiCode
//
//  Explicit user-initiated Git write actions (stage, unstage, commit, push,
//  fetch, ahead/behind status). Kept strictly separate from read-only
//  `GitStatusService` so every mutation is intentional and auditable.
//

import Foundation

struct GitWriteResult: Equatable, Sendable {
    let success: Bool
    let output: String
    let errorMessage: String?
    let commitSHA: String?
}

struct GitAheadBehind: Equatable, Sendable {
    let ahead: Int
    let behind: Int
    let hasUpstream: Bool
}

struct GitWriteService: Sendable {
    var executable: URL = URL(fileURLWithPath: "/usr/bin/git")

    // MARK: - Staging

    func stageFiles(directory: String, paths: [String]) async -> String? {
        guard !paths.isEmpty else { return nil }
        var args = ["-C", directory, "add", "--"]
        args.append(contentsOf: paths)
        let res = await git(args)
        return res.exitCode == 0 ? nil : nonEmptyError(from: res, fallback: "git add failed.")
    }

    func stageAll(directory: String) async -> String? {
        let res = await git(["-C", directory, "add", "-A"])
        return res.exitCode == 0 ? nil : nonEmptyError(from: res, fallback: "git add -A failed.")
    }

    func unstageFiles(directory: String, paths: [String]) async -> String? {
        guard !paths.isEmpty else { return nil }
        var args = ["-C", directory, "restore", "--staged", "--"]
        args.append(contentsOf: paths)
        let res = await git(args)
        return res.exitCode == 0 ? nil : nonEmptyError(from: res, fallback: "git restore --staged failed.")
    }

    // MARK: - Commit

    func commit(
        directory: String,
        message: String,
        amend: Bool = false,
        stageAll: Bool = false
    ) async -> GitWriteResult {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return GitWriteResult(
                success: false,
                output: "",
                errorMessage: L10n.string("Commit message cannot be empty."),
                commitSHA: nil
            )
        }

        if stageAll {
            if let stageError = await self.stageAll(directory: directory) {
                return GitWriteResult(success: false, output: "", errorMessage: stageError, commitSHA: nil)
            }
        }

        var args = ["-C", directory, "commit", "-m", trimmed]
        if amend { args.append("--amend") }

        let res = await git(args, timeout: 120)
        let combined = [res.stdout, res.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        guard res.exitCode == 0 else {
            return GitWriteResult(
                success: false,
                output: combined,
                errorMessage: nonEmptyError(from: res, fallback: "git commit failed."),
                commitSHA: nil
            )
        }

        let shaRes = await git(["-C", directory, "rev-parse", "--short", "HEAD"])
        let sha = shaRes.exitCode == 0
            ? shaRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            : nil
        return GitWriteResult(success: true, output: combined, errorMessage: nil, commitSHA: sha)
    }

    // MARK: - Push & Fetch

    func aheadBehind(directory: String) async -> GitAheadBehind {
        let upstream = await git(["-C", directory, "rev-parse", "--abbrev-ref", "--symbolic-full-name", "@{u}"])
        guard upstream.exitCode == 0 else {
            return GitAheadBehind(ahead: 0, behind: 0, hasUpstream: false)
        }
        let counts = await git(["-C", directory, "rev-list", "--left-right", "--count", "@{u}...HEAD"])
        guard counts.exitCode == 0 else {
            return GitAheadBehind(ahead: 0, behind: 0, hasUpstream: true)
        }
        let parts = counts.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            .split(whereSeparator: \.isWhitespace)
        let behind = parts.count >= 1 ? (Int(parts[0]) ?? 0) : 0
        let ahead = parts.count >= 2 ? (Int(parts[1]) ?? 0) : 0
        return GitAheadBehind(ahead: ahead, behind: behind, hasUpstream: true)
    }

    func push(
        directory: String,
        remote: String = "origin",
        branch: String? = nil,
        setUpstream: Bool = false,
        forceWithLease: Bool = false
    ) async -> GitWriteResult {
        var args = ["-C", directory, "push"]
        if setUpstream { args.append("-u") }
        if forceWithLease { args.append("--force-with-lease") }
        if setUpstream {
            let resolvedBranch: String
            if let branch, !branch.isEmpty {
                resolvedBranch = branch
            } else {
                let b = await git(["-C", directory, "rev-parse", "--abbrev-ref", "HEAD"])
                resolvedBranch = b.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
            }
            if !resolvedBranch.isEmpty && resolvedBranch != "HEAD" {
                args.append(contentsOf: [remote, resolvedBranch])
            }
        }

        let res = await git(args, timeout: 120)
        let combined = [res.stdout, res.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")

        guard res.exitCode == 0 else {
            return GitWriteResult(
                success: false,
                output: combined,
                errorMessage: nonEmptyError(from: res, fallback: "git push failed."),
                commitSHA: nil
            )
        }
        return GitWriteResult(success: true, output: combined, errorMessage: nil, commitSHA: nil)
    }

    func fetch(directory: String, remote: String = "origin") async -> GitWriteResult {
        let res = await git(["-C", directory, "fetch", remote], timeout: 90)
        let combined = [res.stdout, res.stderr]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n")
        return GitWriteResult(
            success: res.exitCode == 0,
            output: combined,
            errorMessage: res.exitCode == 0 ? nil : nonEmptyError(from: res, fallback: "git fetch failed."),
            commitSHA: nil
        )
    }

    // MARK: - Helpers

    private func nonEmptyError(from result: HarnessDiscoveryService.CommandResult, fallback: String) -> String {
        let err = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        if !err.isEmpty { return err }
        let out = result.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return out.isEmpty ? fallback : out
    }

    private func git(_ arguments: [String], timeout: TimeInterval = 30) async -> HarnessDiscoveryService.CommandResult {
        await GitStatusService.runProcess(
            executable: executable,
            arguments: arguments,
            timeout: timeout
        )
    }
}
