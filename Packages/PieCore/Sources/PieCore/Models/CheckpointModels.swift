//
//  CheckpointModels.swift
//  PieCore
//
//  Value models for hidden Git-ref workspace checkpoints.
//

import Foundation

/// A single hidden Git-ref snapshot of the working tree.
public struct CheckpointSnapshot: Equatable, Codable, Sendable {
    public let refName: String
    public let commitSHA: String
    public let treeSHA: String
    public let headSHA: String?
    public let skippedLargeUntrackedPaths: [String]

    public init(
        refName: String,
        commitSHA: String,
        treeSHA: String,
        headSHA: String?,
        skippedLargeUntrackedPaths: [String]
    ) {
        self.refName = refName
        self.commitSHA = commitSHA
        self.treeSHA = treeSHA
        self.headSHA = headSHA
        self.skippedLargeUntrackedPaths = skippedLargeUntrackedPaths
    }
}

/// Persisted metadata linking a conversation turn to its hidden Git-ref snapshots.
public struct TurnCheckpointRecord: Identifiable, Codable, Equatable, Sendable {
    public let id: String
    public let sessionKey: String
    public let directory: String
    public let turnIndex: Int
    public var forkEntryId: String?
    public let promptPreview: String
    public let beforeRef: String
    public let beforeTreeSHA: String
    public let beforeHeadSHA: String?
    public var afterRef: String?
    public var afterTreeSHA: String?
    public var afterHeadSHA: String?
    public var skippedLargeUntrackedPaths: [String]
    public let createdAt: Date
    /// Optional per-repository pre-turn snapshots keyed by canonical repository root
    /// for multi-repository workspaces (`nil` for single-repository checkpoints).
    public var repoSnapshots: [String: CheckpointSnapshot]? = nil
    /// Optional per-repository post-turn snapshots keyed by canonical repository root.
    public var afterRepoSnapshots: [String: CheckpointSnapshot]? = nil

    public init(
        id: String,
        sessionKey: String,
        directory: String,
        turnIndex: Int,
        forkEntryId: String? = nil,
        promptPreview: String,
        beforeRef: String,
        beforeTreeSHA: String,
        beforeHeadSHA: String?,
        afterRef: String? = nil,
        afterTreeSHA: String? = nil,
        afterHeadSHA: String? = nil,
        skippedLargeUntrackedPaths: [String],
        createdAt: Date,
        repoSnapshots: [String: CheckpointSnapshot]? = nil,
        afterRepoSnapshots: [String: CheckpointSnapshot]? = nil
    ) {
        self.id = id
        self.sessionKey = sessionKey
        self.directory = directory
        self.turnIndex = turnIndex
        self.forkEntryId = forkEntryId
        self.promptPreview = promptPreview
        self.beforeRef = beforeRef
        self.beforeTreeSHA = beforeTreeSHA
        self.beforeHeadSHA = beforeHeadSHA
        self.afterRef = afterRef
        self.afterTreeSHA = afterTreeSHA
        self.afterHeadSHA = afterHeadSHA
        self.skippedLargeUntrackedPaths = skippedLargeUntrackedPaths
        self.createdAt = createdAt
        self.repoSnapshots = repoSnapshots
        self.afterRepoSnapshots = afterRepoSnapshots
    }

    public var isMultiRepository: Bool {
        (repoSnapshots?.count ?? 0) > 1
    }

    public var trackedDirectories: [String] {
        if let repoSnapshots, !repoSnapshots.isEmpty {
            return repoSnapshots.keys.sorted()
        }
        return [CanonicalPath.of(directory)]
    }

    public var hasWorkspaceDiff: Bool {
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
public struct CheckpointDiffEntry: Identifiable, Equatable, Sendable {
    public enum ChangeKind: String, Sendable {
        /// File was deleted after the checkpoint and will be recreated.
        case recreate
        /// File was modified after the checkpoint and will be restored.
        case restore
        /// File was newly created after the checkpoint and will be deleted.
        case remove
    }

    public var id: String {
        if let repositoryRoot, !repositoryRoot.isEmpty {
            return "\(repositoryRoot)::\(kind.rawValue):\(path)"
        }
        return "\(kind.rawValue):\(path)"
    }
    public let path: String
    public let kind: ChangeKind
    public var repositoryRoot: String? = nil
    public var repoDisplayName: String? = nil

    public init(
        path: String,
        kind: ChangeKind,
        repositoryRoot: String? = nil,
        repoDisplayName: String? = nil
    ) {
        self.path = path
        self.kind = kind
        self.repositoryRoot = repositoryRoot
        self.repoDisplayName = repoDisplayName
    }

    public var displayPath: String {
        if let repoDisplayName, !repoDisplayName.isEmpty {
            return "\(repoDisplayName)/\(path)"
        }
        return path
    }
}

/// Safety and diff preview computed before applying a checkpoint restore.
public struct CheckpointRestorePreview: Equatable, Sendable {
    public let checkpoint: TurnCheckpointRecord
    public let changes: [CheckpointDiffEntry]
    public let headChangedSinceCheckpoint: Bool
    public let currentHeadSHA: String?
    public let concurrentActiveSessionCount: Int

    public init(
        checkpoint: TurnCheckpointRecord,
        changes: [CheckpointDiffEntry],
        headChangedSinceCheckpoint: Bool,
        currentHeadSHA: String?,
        concurrentActiveSessionCount: Int
    ) {
        self.checkpoint = checkpoint
        self.changes = changes
        self.headChangedSinceCheckpoint = headChangedSinceCheckpoint
        self.currentHeadSHA = currentHeadSHA
        self.concurrentActiveSessionCount = concurrentActiveSessionCount
    }

    public var isNoOp: Bool { changes.isEmpty }
}

/// Result returned after restoring files to a checkpoint (or undoing a restore).
public struct CheckpointRestoreResult: Equatable, Sendable {
    public let restoredPaths: [String]
    public let removedPaths: [String]
    public let undoSnapshot: CheckpointSnapshot?
    /// Per-repository undo snapshots for multi-repository restores.
    public var undoSnapshotsByDirectory: [String: CheckpointSnapshot]? = nil
    /// Per-repository relative paths touched during restore (for accurate buffer reload).
    public var touchedPathsByDirectory: [String: [String]]? = nil

    public init(
        restoredPaths: [String],
        removedPaths: [String],
        undoSnapshot: CheckpointSnapshot?,
        undoSnapshotsByDirectory: [String: CheckpointSnapshot]? = nil,
        touchedPathsByDirectory: [String: [String]]? = nil
    ) {
        self.restoredPaths = restoredPaths
        self.removedPaths = removedPaths
        self.undoSnapshot = undoSnapshot
        self.undoSnapshotsByDirectory = undoSnapshotsByDirectory
        self.touchedPathsByDirectory = touchedPathsByDirectory
    }

    public var hasUndoSnapshot: Bool {
        undoSnapshot != nil || !(undoSnapshotsByDirectory ?? [:]).isEmpty
    }

    public var allTouchedPaths: [String] {
        restoredPaths + removedPaths
    }
}
