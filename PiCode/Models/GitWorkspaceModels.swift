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
struct GitRepositoryEntry: Identifiable, Equatable, Sendable {
    enum Origin: String, Equatable, Hashable, Sendable {
        /// Discovered directly from one or more configured workspace roots.
        case workspaceRoot
        /// Auto-discovered inside a non-Git parent directory (bounded shallow scan).
        case discoveredSubrepo
        /// Linked Git worktree checkout.
        case worktree
    }

    var id: String { rootPath }
    /// Canonical checkout root path (`git rev-parse --show-toplevel`).
    var rootPath: String
    /// Human-readable label (directory basename, disambiguated with parent when colliding).
    var displayName: String
    /// IDs of `WorkspaceRootDescriptor`s covered by this checkout.
    var associatedRootIDs: [String] = []
    var origin: Origin = .workspaceRoot
    var isWorktree: Bool = false
    var mainRepositoryRoot: String? = nil
    var state: GitRepositoryState

    var branch: String? { state.branch }
    var changes: [GitFileChange] { state.changes }
    var hasChanges: Bool { state.hasChanges }
    var changedFileCount: Int { state.changes.count }
    var totalAdditions: Int { state.totalAdditions }
    var totalDeletions: Int { state.totalDeletions }
    var displayPath: String { rootPath.abbreviatingHomeDirectory }
}

/// Aggregated Git state across all repositories discovered for a session.
struct GitWorkspaceState: Equatable, Sendable {
    var repositories: [GitRepositoryEntry] = []
    /// View-level focused repository root (`nil` falls back to first dirty or primary/first).
    var selectedRepositoryRoot: String? = nil
    /// True when shallow sub-repository scanning hit its safety limit.
    var discoveryTruncated: Bool = false
    var lastUpdated: Date? = nil

    var hasAnyRepository: Bool { !repositories.isEmpty }
    var isMultiRepository: Bool { repositories.count > 1 }
    var dirtyRepositoryCount: Int { repositories.filter(\.hasChanges).count }
    var totalChangedFiles: Int { repositories.reduce(0) { $0 + $1.changedFileCount } }
    var totalAdditions: Int { repositories.reduce(0) { $0 + $1.totalAdditions } }
    var totalDeletions: Int { repositories.reduce(0) { $0 + $1.totalDeletions } }

    /// Currently focused repository (explicit selection → first dirty → first repo).
    var activeRepository: GitRepositoryEntry? {
        if let selected = selectedRepositoryRoot,
           let match = repositories.first(where: { $0.rootPath == selected }) {
            return match
        }
        return repositories.first(where: \.hasChanges) ?? repositories.first
    }

    /// True when every repository was auto-discovered under a non-Git parent folder
    /// (useful for offering one-click promotion into `~/.pi/agent/workspaces.json`).
    var isPureDiscoveredSubrepos: Bool {
        repositories.count > 1 && repositories.allSatisfy { $0.origin == .discoveredSubrepo }
    }

    /// Flat list of all uncommitted changes across all repositories, each stamped with
    /// its owning `repositoryRoot`.
    var allChanges: [GitFileChange] {
        repositories.flatMap(\.changes)
    }

    func repository(forRoot rootPath: String) -> GitRepositoryEntry? {
        let canonical = CanonicalPath.of(rootPath)
        return repositories.first { $0.rootPath == canonical }
    }

    /// Resolves the deepest (longest-prefix) discovered repository containing `filePath`.
    func repository(containingPath filePath: String, baseDirectory: String? = nil) -> GitRepositoryEntry? {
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
    static func single(_ state: GitRepositoryState, fallbackRoot: String) -> GitWorkspaceState {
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
    static func disambiguateDisplayNames(_ entries: [GitRepositoryEntry]) -> [GitRepositoryEntry] {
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
