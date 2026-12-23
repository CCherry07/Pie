//
//  GitWorktreeService.swift
//  PiCode
//
//  Zero-dependency Git linked-worktree lifecycle service (create, list,
//  safety audit, remove, prune). Uses only Foundation + system `git`.
//

import Foundation

enum GitWorktreeError: LocalizedError, Equatable {
    case notAGitRepository(String)
    case invalidBranchName(String)
    case creationFailed(String)
    case cannotRemoveMainRepository
    case dirtyWorktree(uncommitted: Int, unpushed: Int)
    case removalFailed(String)

    var errorDescription: String? {
        switch self {
        case .notAGitRepository(let path):
            return L10n.string("“\(path)” is not a Git repository.")
        case .invalidBranchName(let name):
            return L10n.string("“\(name)” is not a valid Git branch name.")
        case .creationFailed(let detail):
            return L10n.string("Could not create worktree: \(detail)")
        case .cannotRemoveMainRepository:
            return L10n.string("The main repository checkout cannot be removed as a worktree.")
        case .dirtyWorktree(let uncommitted, let unpushed):
            return L10n.string("Worktree has \(uncommitted) uncommitted change(s) and \(unpushed) unpushed commit(s).")
        case .removalFailed(let detail):
            return L10n.string("Could not remove worktree: \(detail)")
        }
    }
}

struct GitWorktreeService: Sendable {
    var executable: URL = URL(fileURLWithPath: "/usr/bin/git")
    var worktreesRoot: URL = PiPaths.worktreesDirectory

    // MARK: - Discovery & Listing

    /// Resolves the canonical main repository root for any directory inside a main
    /// checkout or linked worktree. Returns `nil` when not inside a Git repo.
    func resolveMainRepositoryRoot(for directory: String) async -> String? {
        if let linked = GitWorktreeLocator.resolveMainRepositoryRoot(for: directory) {
            return linked
        }
        let topLevel = await git(["-C", directory, "rev-parse", "--show-toplevel"])
        guard topLevel.exitCode == 0 else { return nil }
        let root = topLevel.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !root.isEmpty else { return nil }
        if let linked = GitWorktreeLocator.resolveMainRepositoryRoot(for: root) {
            return linked
        }
        return CanonicalPath.of(root)
    }

    /// Resolves the default base ref for new worktrees:
    /// `refs/remotes/origin/HEAD` → local `main` → `master` → `origin/main` → `origin/master` → `HEAD`.
    func resolveDefaultBaseRef(in directory: String) async -> String {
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

    func listWorktrees(in directory: String) async -> [GitWorktreeEntry] {
        let result = await git(["-C", directory, "worktree", "list", "--porcelain"])
        guard result.exitCode == 0 else { return [] }
        return Self.parsePorcelain(result.stdout)
    }

    /// Parses `git worktree list --porcelain` output into typed entries.
    /// The first stanza reported by Git is always the main worktree.
    static func parsePorcelain(_ output: String) -> [GitWorktreeEntry] {
        var entries: [GitWorktreeEntry] = []
        var currentPath: String?
        var headSHA: String?
        var branch: String?
        var isBare = false
        var isDetached = false
        var isLocked = false
        var isPrunable = false

        func flush() {
            guard let path = currentPath, !path.isEmpty else { return }
            entries.append(GitWorktreeEntry(
                path: CanonicalPath.of(path),
                headSHA: headSHA,
                branch: branch,
                isBare: isBare,
                isDetached: isDetached,
                isLocked: isLocked,
                isPrunable: isPrunable,
                isMain: entries.isEmpty
            ))
            currentPath = nil
            headSHA = nil
            branch = nil
            isBare = false
            isDetached = false
            isLocked = false
            isPrunable = false
        }

        for rawLine in output.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(rawLine)
            if line.isEmpty {
                flush()
                continue
            }
            if line.hasPrefix("worktree ") {
                flush()
                currentPath = String(line.dropFirst("worktree ".count))
            } else if line.hasPrefix("HEAD ") {
                headSHA = String(line.dropFirst("HEAD ".count))
            } else if line.hasPrefix("branch ") {
                let ref = String(line.dropFirst("branch ".count))
                branch = ref.hasPrefix("refs/heads/")
                    ? String(ref.dropFirst("refs/heads/".count))
                    : ref
            } else if line == "bare" {
                isBare = true
            } else if line == "detached" {
                isDetached = true
            } else if line == "locked" || line.hasPrefix("locked ") {
                isLocked = true
            } else if line == "prunable" || line.hasPrefix("prunable ") {
                isPrunable = true
            }
        }
        flush()
        return entries
    }

    // MARK: - Creation

    /// Creates a linked Git worktree under `<worktreesRoot>/<project-slug>/<dir-slug>`.
    /// If `branchName` already exists as a local branch and is not checked out elsewhere,
    /// checks out that branch; otherwise creates a new branch from `baseRef`.
    func createWorktree(
        repoDirectory: String,
        branchName: String? = nil,
        baseRef: String? = nil,
        checkoutSubmodules: Bool = true
    ) async throws -> GitWorktreeCreationResult {
        guard let mainRoot = await resolveMainRepositoryRoot(for: repoDirectory) else {
            throw GitWorktreeError.notAGitRepository(repoDirectory)
        }

        let shortID = UUID().uuidString.prefix(8).lowercased()
        let desiredBranch: String
        if let rawBranch = branchName?.trimmingCharacters(in: .whitespacesAndNewlines), !rawBranch.isEmpty {
            let check = await git(["-C", mainRoot, "check-ref-format", "--branch", rawBranch])
            guard check.exitCode == 0 else {
                throw GitWorktreeError.invalidBranchName(rawBranch)
            }
            desiredBranch = rawBranch
        } else {
            desiredBranch = "pie/\(shortID)"
        }

        let resolvedBase: String
        if let explicitBase = baseRef?.trimmingCharacters(in: .whitespacesAndNewlines), !explicitBase.isEmpty {
            resolvedBase = explicitBase
        } else {
            resolvedBase = await resolveDefaultBaseRef(in: mainRoot)
        }

        let projectSlug = GitWorktreeLocator.sanitizeSlug(URL(fileURLWithPath: mainRoot).lastPathComponent, maxLength: 36)
        let dirSlug = GitWorktreeLocator.sanitizeSlug(desiredBranch, maxLength: 44)
        let projectBucket = worktreesRoot.appendingPathComponent(projectSlug, isDirectory: true)
        try FileManager.default.createDirectory(at: projectBucket, withIntermediateDirectories: true)

        var targetURL = projectBucket.appendingPathComponent(dirSlug, isDirectory: true)
        if FileManager.default.fileExists(atPath: targetURL.path) {
            targetURL = projectBucket.appendingPathComponent("\(dirSlug)-\(shortID)", isDirectory: true)
        }

        let localBranchExists = await git(["-C", mainRoot, "show-ref", "--verify", "--quiet", "refs/heads/\(desiredBranch)"]).exitCode == 0
        let remoteBranchExists: Bool
        if localBranchExists {
            remoteBranchExists = false
        } else {
            remoteBranchExists = await git([
                "-C", mainRoot, "show-ref", "--verify", "--quiet", "refs/remotes/origin/\(desiredBranch)"
            ]).exitCode == 0
        }

        let addArgs: [String]
        if localBranchExists {
            addArgs = ["-C", mainRoot, "worktree", "add", targetURL.path, desiredBranch]
        } else if remoteBranchExists && baseRef == nil {
            addArgs = ["-C", mainRoot, "worktree", "add", "--track", "-b", desiredBranch, targetURL.path, "origin/\(desiredBranch)"]
        } else {
            addArgs = ["-C", mainRoot, "worktree", "add", "-b", desiredBranch, targetURL.path, resolvedBase]
        }

        let addResult = await git(addArgs, timeout: 60)
        guard addResult.exitCode == 0 else {
            let detail = addResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitWorktreeError.creationFailed(
                detail.isEmpty ? "git worktree add exited with code \(addResult.exitCode)." : detail
            )
        }

        let canonicalWorktree = CanonicalPath.of(targetURL.path)

        if checkoutSubmodules {
            let gitmodulesPath = URL(fileURLWithPath: canonicalWorktree).appendingPathComponent(".gitmodules").path
            if FileManager.default.fileExists(atPath: gitmodulesPath) {
                _ = await git(["-C", canonicalWorktree, "submodule", "update", "--init", "--recursive"], timeout: 120)
            }
        }

        let identity = GitWorktreeLocator.identity(for: canonicalWorktree) ?? WorktreeIdentity(
            worktreePath: canonicalWorktree,
            mainRepositoryRoot: mainRoot,
            worktreeName: URL(fileURLWithPath: canonicalWorktree).lastPathComponent,
            branch: desiredBranch
        )

        return GitWorktreeCreationResult(
            worktreePath: canonicalWorktree,
            mainRepositoryRoot: mainRoot,
            branch: identity.branch ?? desiredBranch,
            baseRef: resolvedBase,
            identity: identity
        )
    }

    // MARK: - Safety Audit & Removal

    func inspectRemovalSafety(worktreePath: String) async -> GitWorktreeRemovalSafety {
        let canonical = CanonicalPath.of(worktreePath)
        guard FileManager.default.fileExists(atPath: canonical) else {
            return GitWorktreeRemovalSafety(
                worktreePath: canonical,
                mainRepositoryRoot: nil,
                branch: nil,
                uncommittedFileCount: 0,
                unpushedCommitCount: 0,
                existsOnDisk: false
            )
        }

        let identity = GitWorktreeLocator.identity(for: canonical)
        let statusResult = await git([
            "-C", canonical, "--no-optional-locks",
            "status", "--porcelain=v1", "-z", "--untracked-files=all"
        ])
        let uncommittedCount = GitStatusService.parsePorcelain(statusResult.stdout).count

        let unpushedCount: Int
        let upstreamCount = await git(["-C", canonical, "rev-list", "--count", "@{u}..HEAD"])
        if upstreamCount.exitCode == 0,
           let parsed = Int(upstreamCount.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) {
            unpushedCount = parsed
        } else {
            let baseRef = await resolveDefaultBaseRef(in: canonical)
            let baseCount = await git(["-C", canonical, "rev-list", "--count", "\(baseRef)..HEAD"])
            if baseCount.exitCode == 0,
               let parsed = Int(baseCount.stdout.trimmingCharacters(in: .whitespacesAndNewlines)) {
                unpushedCount = parsed
            } else {
                unpushedCount = 0
            }
        }

        return GitWorktreeRemovalSafety(
            worktreePath: canonical,
            mainRepositoryRoot: identity?.mainRepositoryRoot,
            branch: identity?.branch,
            uncommittedFileCount: uncommittedCount,
            unpushedCommitCount: unpushedCount,
            existsOnDisk: true
        )
    }

    func removeWorktree(
        worktreePath: String,
        mainRepositoryRoot explicitMainRoot: String? = nil,
        force: Bool = false,
        deleteBranch: Bool = false
    ) async throws {
        let canonical = CanonicalPath.of(worktreePath)
        let identity = GitWorktreeLocator.identity(for: canonical)
        let mainRoot = explicitMainRoot.map(CanonicalPath.of) ?? identity?.mainRepositoryRoot

        guard let mainRoot, mainRoot != canonical else {
            throw GitWorktreeError.cannotRemoveMainRepository
        }

        if !force {
            let safety = await inspectRemovalSafety(worktreePath: canonical)
            if safety.existsOnDisk && !safety.isClean {
                throw GitWorktreeError.dirtyWorktree(
                    uncommitted: safety.uncommittedFileCount,
                    unpushed: safety.unpushedCommitCount
                )
            }
        }

        var args = ["-C", mainRoot, "worktree", "remove"]
        if force { args.append("--force") }
        args.append(canonical)

        let removeResult = await git(args, timeout: 60)
        if removeResult.exitCode != 0 {
            if !FileManager.default.fileExists(atPath: canonical) {
                _ = await git(["-C", mainRoot, "worktree", "prune"])
            } else {
                let detail = removeResult.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
                throw GitWorktreeError.removalFailed(
                    detail.isEmpty ? "git worktree remove exited with code \(removeResult.exitCode)." : detail
                )
            }
        }

        _ = await git(["-C", mainRoot, "worktree", "prune"])

        if deleteBranch, let branch = identity?.branch, !branch.isEmpty {
            let flag = force ? "-D" : "-d"
            _ = await git(["-C", mainRoot, "branch", flag, branch])
        }
    }

    func pruneWorktrees(in directory: String) async -> String? {
        let result = await git(["-C", directory, "worktree", "prune"])
        guard result.exitCode != 0 else { return nil }
        let detail = result.stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return detail.isEmpty ? "git worktree prune failed." : detail
    }

    // MARK: - Multi-Repository Worktree Groups

    struct MultiRepoWorktreeTarget: Equatable, Sendable {
        let repoDisplayName: String
        let repoDirectory: String
        let branchName: String?
        let baseRef: String?
    }

    /// Creates linked worktrees across multiple repositories atomically: if any
    /// repository fails, previously created worktrees in the batch are rolled back.
    func createWorktreeGroup(
        targets: [MultiRepoWorktreeTarget],
        checkoutSubmodules: Bool = true
    ) async throws -> [WorktreeGroupMember] {
        var created: [WorktreeGroupMember] = []
        do {
            for target in targets {
                let result = try await createWorktree(
                    repoDirectory: target.repoDirectory,
                    branchName: target.branchName,
                    baseRef: target.baseRef,
                    checkoutSubmodules: checkoutSubmodules
                )
                created.append(WorktreeGroupMember(
                    repoDisplayName: target.repoDisplayName,
                    mainRepositoryRoot: result.mainRepositoryRoot,
                    worktreePath: result.worktreePath,
                    branch: result.branch,
                    baseRef: result.baseRef
                ))
            }
            return created
        } catch {
            // Roll back partially created worktrees so failures leave no orphans.
            for member in created.reversed() {
                try? await removeWorktree(
                    worktreePath: member.worktreePath,
                    mainRepositoryRoot: member.mainRepositoryRoot,
                    force: true,
                    deleteBranch: true
                )
            }
            throw error
        }
    }

    func inspectGroupRemovalSafety(members: [WorktreeGroupMember]) async -> [WorktreeGroupMemberSafety] {
        var results: [WorktreeGroupMemberSafety] = []
        results.reserveCapacity(members.count)
        for member in members {
            let safety = await inspectRemovalSafety(worktreePath: member.worktreePath)
            results.append(WorktreeGroupMemberSafety(member: member, safety: safety))
        }
        return results
    }

    func removeWorktreeGroup(
        members: [WorktreeGroupMember],
        force: Bool = false,
        deleteBranch: Bool = false
    ) async throws {
        if !force {
            let audits = await inspectGroupRemovalSafety(members: members)
            let dirtyUncommitted = audits.reduce(0) { $0 + ($1.safety.existsOnDisk ? $1.safety.uncommittedFileCount : 0) }
            let dirtyUnpushed = audits.reduce(0) { $0 + ($1.safety.existsOnDisk ? $1.safety.unpushedCommitCount : 0) }
            if dirtyUncommitted > 0 || dirtyUnpushed > 0 {
                throw GitWorktreeError.dirtyWorktree(uncommitted: dirtyUncommitted, unpushed: dirtyUnpushed)
            }
        }

        var errors: [String] = []
        for member in members {
            do {
                try await removeWorktree(
                    worktreePath: member.worktreePath,
                    mainRepositoryRoot: member.mainRepositoryRoot,
                    force: force,
                    deleteBranch: deleteBranch
                )
            } catch {
                errors.append("\(member.repoDisplayName): \(error.localizedDescription)")
            }
        }
        if !errors.isEmpty {
            throw GitWorktreeError.removalFailed(errors.joined(separator: "; "))
        }
    }

    // MARK: - Process

    private func git(_ arguments: [String], timeout: TimeInterval = 30) async -> HarnessDiscoveryService.CommandResult {
        await GitStatusService.runProcess(
            executable: executable,
            arguments: arguments,
            timeout: timeout
        )
    }
}
