//
//  GitCheckpointService.swift
//  PiCode
//
//  Zero-dependency hidden Git-ref workspace checkpoint service.
//  Captures pre-turn and post-turn snapshots under `refs/pie/checkpoints/...`
//  using a temporary `GIT_INDEX_FILE` so HEAD, branches, git log, and git stash
//  are never polluted. Protects against oversized untracked files and restores
//  via exact `diff-tree` deltas instead of destructive `git clean`.
//

import CryptoKit
import Foundation

/// A single hidden Git-ref snapshot of the working tree.
struct CheckpointSnapshot: Equatable, Codable, Sendable {
    let refName: String
    let commitSHA: String
    let treeSHA: String
    let headSHA: String?
    let skippedLargeUntrackedPaths: [String]
}

/// Persisted metadata linking a conversation turn to its hidden Git-ref snapshots.
struct TurnCheckpointRecord: Identifiable, Codable, Equatable, Sendable {
    let id: String
    let sessionKey: String
    let directory: String
    let turnIndex: Int
    var forkEntryId: String?
    let promptPreview: String
    let beforeRef: String
    let beforeTreeSHA: String
    let beforeHeadSHA: String?
    var afterRef: String?
    var afterTreeSHA: String?
    var afterHeadSHA: String?
    var skippedLargeUntrackedPaths: [String]
    let createdAt: Date
    /// Optional per-repository pre-turn snapshots keyed by canonical repository root
    /// for multi-repository workspaces (`nil` for single-repository checkpoints).
    var repoSnapshots: [String: CheckpointSnapshot]? = nil
    /// Optional per-repository post-turn snapshots keyed by canonical repository root.
    var afterRepoSnapshots: [String: CheckpointSnapshot]? = nil

    var isMultiRepository: Bool {
        (repoSnapshots?.count ?? 0) > 1
    }

    var trackedDirectories: [String] {
        if let repoSnapshots, !repoSnapshots.isEmpty {
            return repoSnapshots.keys.sorted()
        }
        return [CanonicalPath.of(directory)]
    }

    var hasWorkspaceDiff: Bool {
        if let repoSnapshots, !repoSnapshots.isEmpty {
            guard let afterRepoSnapshots else { return true }
            for (repoRoot, before) in repoSnapshots {
                guard let after = afterRepoSnapshots[repoRoot] else { return true }
                if after.treeSHA != before.treeSHA { return true }
            }
            return false
        }
        guard let afterTreeSHA else { return true }
        return afterTreeSHA != beforeTreeSHA
    }
}

/// One file operation that restoring a checkpoint will perform on disk.
struct CheckpointDiffEntry: Identifiable, Equatable, Sendable {
    enum ChangeKind: String, Sendable {
        /// File was deleted after the checkpoint and will be recreated.
        case recreate
        /// File was modified after the checkpoint and will be restored.
        case restore
        /// File was newly created after the checkpoint and will be deleted.
        case remove
    }

    var id: String {
        if let repositoryRoot, !repositoryRoot.isEmpty {
            return "\(repositoryRoot)::\(kind.rawValue):\(path)"
        }
        return "\(kind.rawValue):\(path)"
    }
    let path: String
    let kind: ChangeKind
    var repositoryRoot: String? = nil
    var repoDisplayName: String? = nil

    var displayPath: String {
        if let repoDisplayName, !repoDisplayName.isEmpty {
            return "\(repoDisplayName)/\(path)"
        }
        return path
    }
}

/// Safety and diff preview computed before applying a checkpoint restore.
struct CheckpointRestorePreview: Equatable, Sendable {
    let checkpoint: TurnCheckpointRecord
    let changes: [CheckpointDiffEntry]
    let headChangedSinceCheckpoint: Bool
    let currentHeadSHA: String?
    let concurrentActiveSessionCount: Int

    var isNoOp: Bool { changes.isEmpty }
}

/// Result returned after restoring files to a checkpoint (or undoing a restore).
struct CheckpointRestoreResult: Equatable, Sendable {
    let restoredPaths: [String]
    let removedPaths: [String]
    let undoSnapshot: CheckpointSnapshot?
    /// Per-repository undo snapshots for multi-repository restores.
    var undoSnapshotsByDirectory: [String: CheckpointSnapshot]? = nil
    /// Per-repository relative paths touched during restore (for accurate buffer reload).
    var touchedPathsByDirectory: [String: [String]]? = nil

    var hasUndoSnapshot: Bool {
        undoSnapshot != nil || !(undoSnapshotsByDirectory ?? [:]).isEmpty
    }

    var allTouchedPaths: [String] {
        restoredPaths + removedPaths
    }
}

enum GitCheckpointError: LocalizedError, Equatable {
    case notAGitRepository
    case snapshotFailed(String)
    case restoreFailed(String)

    var errorDescription: String? {
        switch self {
        case .notAGitRepository:
            return L10n.string("Checkpoints are only available inside a Git repository.")
        case .snapshotFailed(let detail):
            return L10n.string("Could not capture checkpoint: \(detail)")
        case .restoreFailed(let detail):
            return L10n.string("Could not restore checkpoint: \(detail)")
        }
    }
}

struct GitCheckpointService: Sendable {
    static let emptyTreeSHA = "4b825dc642cb6eb9a060e54bf8d69288f1ee4904"
    static let refPrefix = "refs/pie/checkpoints"

    var executable: URL = URL(fileURLWithPath: "/usr/bin/git")
    var maxUntrackedFileBytes: Int = 2 * 1024 * 1024

    // MARK: - Snapshot Capture

    /// Captures the full working tree (tracked changes + non-ignored untracked files
    /// up to `maxUntrackedFileBytes`) into a hidden Git ref without mutating the real
    /// Git index, HEAD, or stash.
    func captureSnapshot(
        directory: String,
        sessionKey: String,
        label: String
    ) async throws -> CheckpointSnapshot {
        let canonicalDir = CanonicalPath.of(directory)
        let inside = await git(["-C", canonicalDir, "rev-parse", "--is-inside-work-tree"])
        guard inside.exitCode == 0,
              inside.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "true" else {
            throw GitCheckpointError.notAGitRepository
        }

        let headCheck = await git(["-C", canonicalDir, "rev-parse", "--verify", "--quiet", "HEAD"])
        let headSHA: String? = headCheck.exitCode == 0
            ? headCheck.stdout.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty
            : nil

        let tempIndexURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("pie-checkpoint-index-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempIndexURL) }

        var env = ProcessInfo.processInfo.environment
        env["GIT_INDEX_FILE"] = tempIndexURL.path

        if let headSHA {
            let readTree = await git(["-C", canonicalDir, "read-tree", headSHA], environment: env)
            guard readTree.exitCode == 0 else {
                throw GitCheckpointError.snapshotFailed(readTree.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        // Stage all tracked modifications and deletions into the isolated temporary index.
        let addTracked = await git(["-C", canonicalDir, "add", "-u"], environment: env)
        guard addTracked.exitCode == 0 else {
            throw GitCheckpointError.snapshotFailed(addTracked.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        // Enumerate untracked non-ignored files and skip oversized or nested-repo entries.
        let untrackedResult = await git([
            "-C", canonicalDir, "ls-files", "--others", "--exclude-standard", "-z"
        ])
        var eligibleUntracked: [String] = []
        var skippedLarge: [String] = []

        if untrackedResult.exitCode == 0, !untrackedResult.stdout.isEmpty {
            let paths = untrackedResult.stdout
                .split(separator: "\0", omittingEmptySubsequences: true)
                .map(String.init)
            let fm = FileManager.default
            for relPath in paths {
                if relPath == ".git" || relPath.hasPrefix(".git/") || relPath.contains("/.git/") {
                    continue
                }
                let fullURL = URL(fileURLWithPath: canonicalDir).appendingPathComponent(relPath)
                var isDir: ObjCBool = false
                guard fm.fileExists(atPath: fullURL.path, isDirectory: &isDir), !isDir.boolValue else {
                    continue
                }
                // Check symlink/regular file size via lstat so broken symlinks or giant artifacts don't stall.
                var st = stat()
                if lstat(fullURL.path, &st) == 0 {
                    let isSymlink = (st.st_mode & S_IFMT) == S_IFLNK
                    if !isSymlink && Int64(st.st_size) > Int64(maxUntrackedFileBytes) {
                        skippedLarge.append(relPath)
                        continue
                    }
                }
                eligibleUntracked.append(relPath)
            }
        }

        if !eligibleUntracked.isEmpty {
            var nulPayload = Data()
            for path in eligibleUntracked {
                nulPayload.append(contentsOf: path.utf8)
                nulPayload.append(0)
            }
            let addUntracked = await git(
                ["-C", canonicalDir, "add", "--pathspec-from-file=-", "--pathspec-file-nul"],
                stdinData: nulPayload,
                environment: env
            )
            guard addUntracked.exitCode == 0 else {
                throw GitCheckpointError.snapshotFailed(addUntracked.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        }

        let writeTree = await git(["-C", canonicalDir, "write-tree"], environment: env)
        guard writeTree.exitCode == 0 else {
            throw GitCheckpointError.snapshotFailed(writeTree.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let treeSHA = writeTree.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        var commitArgs = ["-C", canonicalDir, "commit-tree", treeSHA]
        if let headSHA {
            commitArgs.append(contentsOf: ["-p", headSHA])
        }
        commitArgs.append(contentsOf: ["-m", "Pie checkpoint \(label)"])

        var commitEnv = env
        commitEnv["GIT_AUTHOR_NAME"] = commitEnv["GIT_AUTHOR_NAME"] ?? "Pie Checkpoint"
        commitEnv["GIT_AUTHOR_EMAIL"] = commitEnv["GIT_AUTHOR_EMAIL"] ?? "checkpoint@pie.local"
        commitEnv["GIT_COMMITTER_NAME"] = commitEnv["GIT_COMMITTER_NAME"] ?? "Pie Checkpoint"
        commitEnv["GIT_COMMITTER_EMAIL"] = commitEnv["GIT_COMMITTER_EMAIL"] ?? "checkpoint@pie.local"

        let commitTree = await git(commitArgs, environment: commitEnv)
        guard commitTree.exitCode == 0 else {
            throw GitCheckpointError.snapshotFailed(commitTree.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        let commitSHA = commitTree.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        let sessionSlug = Self.sessionRefSlug(for: sessionKey)
        let safeLabel = GitWorktreeLocator.sanitizeSlug(label, maxLength: 48)
        let refName = "\(Self.refPrefix)/\(sessionSlug)/\(safeLabel)"

        let updateRef = await git(["-C", canonicalDir, "update-ref", refName, commitSHA])
        guard updateRef.exitCode == 0 else {
            throw GitCheckpointError.snapshotFailed(updateRef.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }

        return CheckpointSnapshot(
            refName: refName,
            commitSHA: commitSHA,
            treeSHA: treeSHA,
            headSHA: headSHA,
            skippedLargeUntrackedPaths: skippedLarge
        )
    }

    /// Captures hidden Git-ref snapshots across multiple Git repositories concurrently.
    /// Non-Git directories are silently skipped; returns snapshots keyed by canonical repo root.
    func captureSnapshots(
        directories: [String],
        sessionKey: String,
        label: String
    ) async -> [String: CheckpointSnapshot] {
        var uniqueDirs: [String] = []
        var seen: Set<String> = []
        for dir in directories {
            let canonical = CanonicalPath.of(dir)
            if !canonical.isEmpty && seen.insert(canonical).inserted {
                uniqueDirs.append(canonical)
            }
        }
        guard !uniqueDirs.isEmpty else { return [:] }
        let service = self
        return await withTaskGroup(of: (String, CheckpointSnapshot?).self) { group in
            for dir in uniqueDirs {
                group.addTask {
                    let snap = try? await service.captureSnapshot(
                        directory: dir,
                        sessionKey: sessionKey,
                        label: label
                    )
                    return (dir, snap)
                }
            }
            var map: [String: CheckpointSnapshot] = [:]
            for await (dir, snap) in group {
                if let snap { map[dir] = snap }
            }
            return map
        }
    }

    // MARK: - Preview & Exact Delta Restore

    func previewRestore(
        checkpoint: TurnCheckpointRecord,
        concurrentActiveSessionCount: Int = 0,
        repoDisplayNames: [String: String] = [:]
    ) async throws -> CheckpointRestorePreview {
        if let repoSnapshots = checkpoint.repoSnapshots, repoSnapshots.count > 1 {
            var allEntries: [CheckpointDiffEntry] = []
            var anyHeadChanged = false
            var primaryCurrentHead: String?

            let sortedRoots = repoSnapshots.keys.sorted()
            for repoRoot in sortedRoots {
                guard let beforeSnap = repoSnapshots[repoRoot] else { continue }
                let canonicalDir = CanonicalPath.of(repoRoot)
                let current = try await captureSnapshot(
                    directory: canonicalDir,
                    sessionKey: checkpoint.sessionKey,
                    label: "preview-\(UUID().uuidString.prefix(8))"
                )
                await deleteRef(directory: canonicalDir, refName: current.refName)

                let repoLabel = repoDisplayNames[canonicalDir]
                    ?? repoDisplayNames[repoRoot]
                    ?? URL(fileURLWithPath: canonicalDir).lastPathComponent
                let entries = try await diffTreeEntries(
                    directory: canonicalDir,
                    fromTree: current.treeSHA,
                    toTree: beforeSnap.treeSHA
                ).map { entry in
                    CheckpointDiffEntry(
                        path: entry.path,
                        kind: entry.kind,
                        repositoryRoot: canonicalDir,
                        repoDisplayName: repoLabel
                    )
                }
                allEntries.append(contentsOf: entries)
                if beforeSnap.headSHA != current.headSHA {
                    anyHeadChanged = true
                }
                if canonicalDir == CanonicalPath.of(checkpoint.directory) || primaryCurrentHead == nil {
                    primaryCurrentHead = current.headSHA
                }
            }

            allEntries.sort { lhs, rhs in
                if lhs.repoDisplayName != rhs.repoDisplayName {
                    return (lhs.repoDisplayName ?? "") < (rhs.repoDisplayName ?? "")
                }
                return lhs.path < rhs.path
            }

            return CheckpointRestorePreview(
                checkpoint: checkpoint,
                changes: allEntries,
                headChangedSinceCheckpoint: anyHeadChanged,
                currentHeadSHA: primaryCurrentHead,
                concurrentActiveSessionCount: concurrentActiveSessionCount
            )
        }

        let canonicalDir = CanonicalPath.of(checkpoint.directory)
        let current = try await captureSnapshot(
            directory: canonicalDir,
            sessionKey: checkpoint.sessionKey,
            label: "preview-\(UUID().uuidString.prefix(8))"
        )
        defer {
            let service = self
            Task { await service.deleteRef(directory: canonicalDir, refName: current.refName) }
        }

        let entries = try await diffTreeEntries(
            directory: canonicalDir,
            fromTree: current.treeSHA,
            toTree: checkpoint.beforeTreeSHA
        )
        let headChanged = checkpoint.beforeHeadSHA != current.headSHA

        return CheckpointRestorePreview(
            checkpoint: checkpoint,
            changes: entries,
            headChangedSinceCheckpoint: headChanged,
            currentHeadSHA: current.headSHA,
            concurrentActiveSessionCount: concurrentActiveSessionCount
        )
    }

    /// Restores either a single-repository or multi-repository turn checkpoint.
    func restoreCheckpoint(
        _ checkpoint: TurnCheckpointRecord,
        sessionKey: String,
        captureUndoSnapshot: Bool = true,
        repoDisplayNames: [String: String] = [:]
    ) async throws -> CheckpointRestoreResult {
        if let repoSnapshots = checkpoint.repoSnapshots, repoSnapshots.count > 1 {
            var restoredPaths: [String] = []
            var removedPaths: [String] = []
            var undoByDir: [String: CheckpointSnapshot] = [:]
            var touchedByDir: [String: [String]] = [:]

            for repoRoot in repoSnapshots.keys.sorted() {
                guard let beforeSnap = repoSnapshots[repoRoot] else { continue }
                let canonicalDir = CanonicalPath.of(repoRoot)
                let res = try await restoreToTree(
                    directory: canonicalDir,
                    sessionKey: sessionKey,
                    targetTreeSHA: beforeSnap.treeSHA,
                    captureUndoSnapshot: captureUndoSnapshot
                )
                if let undo = res.undoSnapshot {
                    undoByDir[canonicalDir] = undo
                }
                if !res.allTouchedPaths.isEmpty {
                    touchedByDir[canonicalDir] = res.allTouchedPaths
                }
                let prefix = repoDisplayNames[canonicalDir]
                    ?? repoDisplayNames[repoRoot]
                    ?? URL(fileURLWithPath: canonicalDir).lastPathComponent
                restoredPaths.append(contentsOf: res.restoredPaths.map { "\(prefix)/\($0)" })
                removedPaths.append(contentsOf: res.removedPaths.map { "\(prefix)/\($0)" })
            }

            return CheckpointRestoreResult(
                restoredPaths: restoredPaths,
                removedPaths: removedPaths,
                undoSnapshot: undoByDir[CanonicalPath.of(checkpoint.directory)] ?? undoByDir.values.first,
                undoSnapshotsByDirectory: undoByDir.isEmpty ? nil : undoByDir,
                touchedPathsByDirectory: touchedByDir.isEmpty ? nil : touchedByDir
            )
        }

        let canonicalDir = CanonicalPath.of(checkpoint.directory)
        var res = try await restoreToTree(
            directory: canonicalDir,
            sessionKey: sessionKey,
            targetTreeSHA: checkpoint.beforeTreeSHA,
            captureUndoSnapshot: captureUndoSnapshot
        )
        if !res.allTouchedPaths.isEmpty {
            res.touchedPathsByDirectory = [canonicalDir: res.allTouchedPaths]
        }
        if let undo = res.undoSnapshot {
            res.undoSnapshotsByDirectory = [canonicalDir: undo]
        }
        return res
    }

    /// Restores a map of `[canonicalRepoRoot: CheckpointSnapshot]` (used for multi-repo Undo).
    func restoreSnapshots(
        _ snapshotsByDirectory: [String: CheckpointSnapshot],
        sessionKey: String,
        deleteSourceRefs: Bool = true,
        repoDisplayNames: [String: String] = [:]
    ) async throws -> CheckpointRestoreResult {
        var restoredPaths: [String] = []
        var removedPaths: [String] = []
        var touchedByDir: [String: [String]] = [:]
        let isMulti = snapshotsByDirectory.count > 1

        for repoRoot in snapshotsByDirectory.keys.sorted() {
            guard let snap = snapshotsByDirectory[repoRoot] else { continue }
            let canonicalDir = CanonicalPath.of(repoRoot)
            let res = try await restoreToTree(
                directory: canonicalDir,
                sessionKey: sessionKey,
                targetTreeSHA: snap.treeSHA,
                captureUndoSnapshot: false
            )
            if deleteSourceRefs {
                await deleteRef(directory: canonicalDir, refName: snap.refName)
            }
            if !res.allTouchedPaths.isEmpty {
                touchedByDir[canonicalDir] = res.allTouchedPaths
            }
            if isMulti {
                let prefix = repoDisplayNames[canonicalDir]
                    ?? repoDisplayNames[repoRoot]
                    ?? URL(fileURLWithPath: canonicalDir).lastPathComponent
                restoredPaths.append(contentsOf: res.restoredPaths.map { "\(prefix)/\($0)" })
                removedPaths.append(contentsOf: res.removedPaths.map { "\(prefix)/\($0)" })
            } else {
                restoredPaths.append(contentsOf: res.restoredPaths)
                removedPaths.append(contentsOf: res.removedPaths)
            }
        }

        return CheckpointRestoreResult(
            restoredPaths: restoredPaths,
            removedPaths: removedPaths,
            undoSnapshot: nil,
            undoSnapshotsByDirectory: nil,
            touchedPathsByDirectory: touchedByDir.isEmpty ? nil : touchedByDir
        )
    }

    /// Restores the working tree to `targetTreeSHA` by applying the exact diff between
    /// the current working tree and `targetTreeSHA`. Always captures a `beforeRestore`
    /// snapshot first so the operation can be undone in one click.
    func restoreToTree(
        directory: String,
        sessionKey: String,
        targetTreeSHA: String,
        captureUndoSnapshot: Bool = true
    ) async throws -> CheckpointRestoreResult {
        let canonicalDir = CanonicalPath.of(directory)
        let undoLabel = "undo-\(UUID().uuidString.prefix(8))"
        let current = try await captureSnapshot(
            directory: canonicalDir,
            sessionKey: sessionKey,
            label: undoLabel
        )
        if !captureUndoSnapshot {
            await deleteRef(directory: canonicalDir, refName: current.refName)
        }

        let entries = try await diffTreeEntries(
            directory: canonicalDir,
            fromTree: current.treeSHA,
            toTree: targetTreeSHA
        )
        if entries.isEmpty {
            if captureUndoSnapshot {
                await deleteRef(directory: canonicalDir, refName: current.refName)
            }
            return CheckpointRestoreResult(restoredPaths: [], removedPaths: [], undoSnapshot: nil)
        }

        var restoredPaths: [String] = []
        var removedPaths: [String] = []
        let fm = FileManager.default
        let repoRootURL = URL(fileURLWithPath: canonicalDir)

        for entry in entries {
            let targetURL = repoRootURL.appendingPathComponent(entry.path)
            switch entry.kind {
            case .remove:
                if fm.fileExists(atPath: targetURL.path) {
                    try fm.removeItem(at: targetURL)
                }
                pruneEmptyParentDirectories(startingAt: targetURL.deletingLastPathComponent(), stoppingAt: repoRootURL)
                removedPaths.append(entry.path)

            case .recreate, .restore:
                let blobMeta = try await readTreeObject(
                    directory: canonicalDir,
                    treeSHA: targetTreeSHA,
                    path: entry.path
                )
                try fm.createDirectory(
                    at: targetURL.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
                if blobMeta.mode == "120000" {
                    // Symlink entry stored in Git tree.
                    if let linkTarget = String(data: blobMeta.data, encoding: .utf8) {
                        if fm.fileExists(atPath: targetURL.path) {
                            try? fm.removeItem(at: targetURL)
                        }
                        try fm.createSymbolicLink(atPath: targetURL.path, withDestinationPath: linkTarget)
                    }
                } else {
                    let permissions: mode_t = blobMeta.mode == "100755" ? 0o755 : 0o644
                    try PiFileLock.writeAtomically(blobMeta.data, to: targetURL, permissions: permissions, fsync: false)
                }
                restoredPaths.append(entry.path)
            }
        }

        return CheckpointRestoreResult(
            restoredPaths: restoredPaths,
            removedPaths: removedPaths,
            undoSnapshot: captureUndoSnapshot ? current : nil
        )
    }

    // MARK: - Ref Cleanup

    func deleteRef(directory: String, refName: String) async {
        guard refName.hasPrefix(Self.refPrefix) else { return }
        _ = await git(["-C", CanonicalPath.of(directory), "update-ref", "-d", refName])
    }

    func deleteSessionRefs(directory: String, sessionKey: String) async {
        let canonicalDir = CanonicalPath.of(directory)
        let prefix = "\(Self.refPrefix)/\(Self.sessionRefSlug(for: sessionKey))/"
        let list = await git(["-C", canonicalDir, "for-each-ref", "--format=%(refname)", prefix])
        guard list.exitCode == 0 else { return }
        for line in list.stdout.split(whereSeparator: \.isNewline) {
            let ref = String(line).trimmingCharacters(in: .whitespaces)
            guard ref.hasPrefix(prefix) else { continue }
            _ = await git(["-C", canonicalDir, "update-ref", "-d", ref])
        }
    }

    func deleteSessionRefs(directories: [String], sessionKey: String) async {
        var seen: Set<String> = []
        for dir in directories {
            let canonical = CanonicalPath.of(dir)
            guard !canonical.isEmpty, seen.insert(canonical).inserted else { continue }
            await deleteSessionRefs(directory: canonical, sessionKey: sessionKey)
        }
    }

    // MARK: - Tree Diff Helpers

    func diffTreeEntries(
        directory: String,
        fromTree: String,
        toTree: String
    ) async throws -> [CheckpointDiffEntry] {
        guard fromTree != toTree else { return [] }
        let diff = await git([
            "-C", directory, "diff-tree", "-r", "--no-renames", "--name-status", "-z", fromTree, toTree
        ])
        guard diff.exitCode == 0 else {
            throw GitCheckpointError.restoreFailed(diff.stderr.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        return Self.parseDiffTreeNameStatusZ(diff.stdout)
    }

    /// Parses `git diff-tree -r --no-renames --name-status -z <from> <to>` output.
    static func parseDiffTreeNameStatusZ(_ output: String) -> [CheckpointDiffEntry] {
        var tokens = output.split(separator: "\0", omittingEmptySubsequences: false).map(String.init)
        if tokens.last?.isEmpty == true { tokens.removeLast() }
        var entries: [CheckpointDiffEntry] = []
        var idx = 0
        while idx + 1 < tokens.count {
            let status = tokens[idx]
            let path = tokens[idx + 1]
            idx += 2
            guard !path.isEmpty else { continue }
            switch status.first {
            case "A":
                entries.append(CheckpointDiffEntry(path: path, kind: .recreate))
            case "D":
                entries.append(CheckpointDiffEntry(path: path, kind: .remove))
            default:
                entries.append(CheckpointDiffEntry(path: path, kind: .restore))
            }
        }
        return entries.sorted { $0.path < $1.path }
    }

    private func readTreeObject(
        directory: String,
        treeSHA: String,
        path: String
    ) async throws -> (mode: String, data: Data) {
        let ls = await git(["-C", directory, "ls-tree", "-z", treeSHA, "--", path])
        guard ls.exitCode == 0 else {
            throw GitCheckpointError.restoreFailed("Could not inspect \(path) in checkpoint tree.")
        }
        let headerPart = ls.stdout.split(separator: "\t", maxSplits: 1).first.map(String.init) ?? ""
        let fields = headerPart.split(separator: " ")
        guard fields.count >= 3 else {
            throw GitCheckpointError.restoreFailed("Missing object metadata for \(path) in checkpoint tree.")
        }
        let mode = String(fields[0])
        let blobSHA = String(fields[2])

        let data = try await readBinaryGitStdout(
            arguments: ["-C", directory, "cat-file", "blob", blobSHA]
        )
        return (mode, data)
    }

    /// Reads raw binary stdout from a git command (preserving arbitrary binary files).
    private func readBinaryGitStdout(arguments: [String]) async throws -> Data {
        let execURL = executable
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = execURL
                process.arguments = arguments
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                do {
                    try process.run()
                } catch {
                    continuation.resume(throwing: GitCheckpointError.restoreFailed(error.localizedDescription))
                    return
                }

                let data = outPipe.fileHandleForReading.readDataToEndOfFile()
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                process.waitUntilExit()
                if process.terminationStatus == 0 {
                    continuation.resume(returning: data)
                } else {
                    let err = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    continuation.resume(throwing: GitCheckpointError.restoreFailed(err ?? "git cat-file failed."))
                }
            }
        }
    }

    private func pruneEmptyParentDirectories(startingAt dir: URL, stoppingAt root: URL) {
        let fm = FileManager.default
        let canonicalRoot = CanonicalPath.of(root.path)
        var current = dir
        while CanonicalPath.of(current.path) != canonicalRoot,
              CanonicalPath.of(current.path).hasPrefix(canonicalRoot + "/") {
            let contents = (try? fm.contentsOfDirectory(atPath: current.path)) ?? []
            guard contents.isEmpty else { break }
            try? fm.removeItem(at: current)
            current = current.deletingLastPathComponent()
        }
    }

    static func sessionRefSlug(for sessionKey: String) -> String {
        let digest = SHA256.hash(data: Data(sessionKey.utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Process Runner (supports custom GIT_INDEX_FILE environment)

    private func git(
        _ arguments: [String],
        stdinData: Data? = nil,
        environment: [String: String]? = nil,
        timeout: TimeInterval = 30
    ) async -> HarnessDiscoveryService.CommandResult {
        if environment == nil {
            return await GitStatusService.runProcess(
                executable: executable,
                arguments: arguments,
                stdinData: stdinData,
                timeout: timeout
            )
        }
        let execURL = executable
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = execURL
                process.arguments = arguments
                process.environment = environment
                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                var inPipe: Pipe?
                if stdinData != nil {
                    let pipe = Pipe()
                    process.standardInput = pipe
                    inPipe = pipe
                }

                do {
                    try process.run()
                } catch {
                    continuation.resume(returning: HarnessDiscoveryService.CommandResult(
                        stdout: "",
                        stderr: error.localizedDescription,
                        exitCode: -1,
                        wasTruncated: false
                    ))
                    return
                }

                if let stdinData, let handle = inPipe?.fileHandleForWriting {
                    handle.write(stdinData)
                    try? handle.close()
                }

                let group = DispatchGroup()
                let outBox = LockedDataBox()
                let errBox = LockedDataBox()
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    outBox.set(outPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }
                group.enter()
                DispatchQueue.global(qos: .userInitiated).async {
                    errBox.set(errPipe.fileHandleForReading.readDataToEndOfFile())
                    group.leave()
                }
                process.waitUntilExit()
                group.wait()

                continuation.resume(returning: HarnessDiscoveryService.CommandResult(
                    stdout: String(data: outBox.get(), encoding: .utf8) ?? "",
                    stderr: String(data: errBox.get(), encoding: .utf8) ?? "",
                    exitCode: process.terminationStatus,
                    wasTruncated: false
                ))
            }
        }
    }
}

// MARK: - Persisted Checkpoint Metadata Store

struct CheckpointCatalogStore: Sendable {
    let storageDirectory: URL
    var maxRecordsPerSession: Int = 50

    init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.storageDirectory = appSupport.appendingPathComponent("PiCode/checkpoints", isDirectory: true)
        }
    }

    func load(sessionKey: String) -> [TurnCheckpointRecord] {
        let url = fileURL(for: sessionKey)
        guard let data = try? Data(contentsOf: url),
              let records = try? JSONDecoder.piCode.decode([TurnCheckpointRecord].self, from: data) else {
            return []
        }
        return records
    }

    @discardableResult
    func save(_ records: [TurnCheckpointRecord], for sessionKey: String) -> [TurnCheckpointRecord] {
        let pruned: [TurnCheckpointRecord]
        let kept: [TurnCheckpointRecord]
        if records.count > maxRecordsPerSession {
            let overflow = records.count - maxRecordsPerSession
            pruned = Array(records.prefix(overflow))
            kept = Array(records.dropFirst(overflow))
        } else {
            pruned = []
            kept = records
        }

        let url = fileURL(for: sessionKey)
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder.piCode.encode(kept) {
            try? PiFileLock.writeAtomically(data, to: url, permissions: 0o644, fsync: false)
        }
        return pruned
    }

    func migrate(from oldKey: String, to newKey: String) {
        guard oldKey != newKey else { return }
        let oldRecords = load(sessionKey: oldKey)
        guard !oldRecords.isEmpty else { return }
        let updated = oldRecords.map { rec in
            TurnCheckpointRecord(
                id: rec.id,
                sessionKey: newKey,
                directory: rec.directory,
                turnIndex: rec.turnIndex,
                forkEntryId: rec.forkEntryId,
                promptPreview: rec.promptPreview,
                beforeRef: rec.beforeRef,
                beforeTreeSHA: rec.beforeTreeSHA,
                beforeHeadSHA: rec.beforeHeadSHA,
                afterRef: rec.afterRef,
                afterTreeSHA: rec.afterTreeSHA,
                afterHeadSHA: rec.afterHeadSHA,
                skippedLargeUntrackedPaths: rec.skippedLargeUntrackedPaths,
                createdAt: rec.createdAt,
                repoSnapshots: rec.repoSnapshots,
                afterRepoSnapshots: rec.afterRepoSnapshots
            )
        }
        _ = save(updated, for: newKey)
        try? FileManager.default.removeItem(at: fileURL(for: oldKey))
    }

    func remove(sessionKey: String) {
        try? FileManager.default.removeItem(at: fileURL(for: sessionKey))
    }

    private func fileURL(for sessionKey: String) -> URL {
        let slug = GitCheckpointService.sessionRefSlug(for: sessionKey)
        return storageDirectory.appendingPathComponent("\(slug).json")
    }
}

private extension String {
    var nilIfEmpty: String? {
        isEmpty ? nil : self
    }
}

final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var data = Data()
    func set(_ newValue: Data) {
        lock.lock()
        data = newValue
        lock.unlock()
    }
    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return data
    }
}
