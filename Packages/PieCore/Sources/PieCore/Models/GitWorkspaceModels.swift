//
//  GitWorkspaceModels.swift
//  PiCode
//
//  Multi-repository Git inventory and selection state for a session.
//  Covers both explicit multi-root workspaces (`workspaces.json` / `--add-dir`)
//  and shallow auto-discovered child repositories inside non-Git parent folders.
//

import Foundation

/// One discovered Git checkout belonging to a project or multi-root workspace.
public struct GitRepositoryEntry: Identifiable, Equatable, Sendable {
    public enum Origin: String, Equatable, Hashable, Sendable {
        /// Discovered directly from one or more configured workspace roots.
        case workspaceRoot
        /// Auto-discovered inside a non-Git parent directory (bounded shallow scan).
        case discoveredSubrepo
        /// Linked Git worktree checkout.
        case worktree
    }

    public var id: String { rootPath }
    /// Canonical checkout root path (`git rev-parse --show-toplevel`).
    public var rootPath: String
    /// Human-readable label (directory basename, disambiguated with parent when colliding).
    public var displayName: String
    /// IDs of `WorkspaceRootDescriptor`s covered by this checkout.
    public var associatedRootIDs: [String] = []
    public var origin: Origin = .workspaceRoot
    public var isWorktree: Bool = false
    public var mainRepositoryRoot: String? = nil
    public var state: GitRepositoryState

    public init(
        rootPath: String,
        displayName: String,
        associatedRootIDs: [String] = [],
        origin: Origin = .workspaceRoot,
        isWorktree: Bool = false,
        mainRepositoryRoot: String? = nil,
        state: GitRepositoryState
    ) {
        self.rootPath = rootPath
        self.displayName = displayName
        self.associatedRootIDs = associatedRootIDs
        self.origin = origin
        self.isWorktree = isWorktree
        self.mainRepositoryRoot = mainRepositoryRoot
        self.state = state
    }

    public var branch: String? { state.branch }
    public var changes: [GitFileChange] { state.changes }
    public var hasChanges: Bool { state.hasChanges }
    public var changedFileCount: Int { state.changes.count }
    public var totalAdditions: Int { state.totalAdditions }
    public var totalDeletions: Int { state.totalDeletions }
    public var displayPath: String { rootPath.abbreviatingHomeDirectory }
}

/// Aggregated Git state across all repositories discovered for a session.
public struct GitWorkspaceState: Equatable, Sendable {
    public var repositories: [GitRepositoryEntry] = []
    /// View-level focused repository root (`nil` falls back to first dirty or primary/first).
    public var selectedRepositoryRoot: String? = nil
    /// True when shallow sub-repository scanning hit its safety limit.
    public var discoveryTruncated: Bool = false
    public var lastUpdated: Date? = nil

    public init(
        repositories: [GitRepositoryEntry] = [],
        selectedRepositoryRoot: String? = nil,
        discoveryTruncated: Bool = false,
        lastUpdated: Date? = nil
    ) {
        self.repositories = repositories
        self.selectedRepositoryRoot = selectedRepositoryRoot
        self.discoveryTruncated = discoveryTruncated
        self.lastUpdated = lastUpdated
    }

    public var hasAnyRepository: Bool { !repositories.isEmpty }
    public var isMultiRepository: Bool { repositories.count > 1 }
    public var dirtyRepositoryCount: Int { repositories.filter(\.hasChanges).count }
    public var totalChangedFiles: Int { repositories.reduce(0) { $0 + $1.changedFileCount } }
    public var totalAdditions: Int { repositories.reduce(0) { $0 + $1.totalAdditions } }
    public var totalDeletions: Int { repositories.reduce(0) { $0 + $1.totalDeletions } }

    /// Currently focused repository (explicit selection → first dirty → first repo).
    public var activeRepository: GitRepositoryEntry? {
        if let selected = selectedRepositoryRoot,
           let match = repositories.first(where: { $0.rootPath == selected }) {
            return match
        }
        return repositories.first(where: \.hasChanges) ?? repositories.first
    }

    /// True when every repository was auto-discovered under a non-Git parent folder
    /// (useful for offering one-click promotion into `~/.pi/agent/workspaces.json`).
    public var isPureDiscoveredSubrepos: Bool {
        repositories.count > 1 && repositories.allSatisfy { $0.origin == .discoveredSubrepo }
    }

    /// Flat list of all uncommitted changes across all repositories, each stamped with
    /// its owning `repositoryRoot`.
    public var allChanges: [GitFileChange] {
        repositories.flatMap(\.changes)
    }

    public func repository(forRoot rootPath: String) -> GitRepositoryEntry? {
        let canonical = CanonicalPath.of(rootPath)
        return repositories.first { $0.rootPath == canonical }
    }

    /// Resolves the deepest (longest-prefix) discovered repository containing `filePath`.
    public func repository(containingPath filePath: String, baseDirectory: String? = nil) -> GitRepositoryEntry? {
        guard !filePath.isEmpty, !repositories.isEmpty else { return nil }
        let expanded = filePath.expandedTildePath
        let candidate: String
        if expanded.isAbsolutePath {
            candidate = CanonicalPath.of(expanded)
        } else if let baseDirectory, !baseDirectory.isEmpty {
            candidate = CanonicalPath.of((baseDirectory as NSString).appendingPathComponent(expanded))
        } else {
            return nil
        }

        var bestMatch: GitRepositoryEntry?
        var bestLength = -1
        for repo in repositories {
            let root = repo.rootPath
            let prefix = root.hasSuffix("/") ? root : root + "/"
            if candidate == root || candidate.hasPrefix(prefix) {
                if root.count > bestLength {
                    bestLength = root.count
                    bestMatch = repo
                }
            }
        }
        return bestMatch
    }

    /// Wraps a single `GitRepositoryState` (used by tests and single-repo sync paths).
    public static func single(_ state: GitRepositoryState, fallbackRoot: String) -> GitWorkspaceState {
        guard state.isRepository else {
            return GitWorkspaceState(
                repositories: [],
                selectedRepositoryRoot: nil,
                discoveryTruncated: false,
                lastUpdated: state.lastUpdated
            )
        }
        let root = CanonicalPath.of(state.root ?? fallbackRoot)
        let wt = GitWorktreeLocator.identity(for: root)
        var stampedState = state
        stampedState.root = root
        stampedState.changes = state.changes.map { change in
            var copy = change
            copy.repositoryRoot = root
            return copy
        }
        let name = URL(fileURLWithPath: root).lastPathComponent
        let entry = GitRepositoryEntry(
            rootPath: root,
            displayName: name.isEmpty ? root : name,
            associatedRootIDs: ["primary"],
            origin: wt != nil ? .worktree : .workspaceRoot,
            isWorktree: wt != nil,
            mainRepositoryRoot: wt?.mainRepositoryRoot,
            state: stampedState
        )
        return GitWorkspaceState(
            repositories: [entry],
            selectedRepositoryRoot: root,
            discoveryTruncated: false,
            lastUpdated: state.lastUpdated
        )
    }

    /// Assigns disambiguated `displayName`s whenever two repositories share a basename
    /// (e.g. `frontend/app` vs `mobile/app`).
    public static func disambiguateDisplayNames(_ entries: [GitRepositoryEntry]) -> [GitRepositoryEntry] {
        var counts: [String: Int] = [:]
        for entry in entries {
            let base = URL(fileURLWithPath: entry.rootPath).lastPathComponent
            counts[base, default: 0] += 1
        }
        return entries.map { entry in
            var copy = entry
            let url = URL(fileURLWithPath: entry.rootPath)
            let base = url.lastPathComponent
            if (counts[base] ?? 0) > 1 {
                let parent = url.deletingLastPathComponent().lastPathComponent
                copy.displayName = parent.isEmpty || parent == "/" ? base : "\(parent)/\(base)"
            } else {
                copy.displayName = base.isEmpty ? entry.rootPath : base
            }
            return copy
        }
    }
}
