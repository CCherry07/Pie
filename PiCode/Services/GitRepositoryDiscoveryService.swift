//
//  GitRepositoryDiscoveryService.swift
//  PiCode
//
//  Discovers all Git repositories belonging to a session's workspace roots:
//  1. Resolves each explicit `WorkspaceRootDescriptor` to its containing Git checkout
//     (deduplicating roots within one checkout while preserving distinct linked worktrees).
//  2. For any root that is NOT inside a Git repository (such as a parent workspace
//     folder holding sibling repositories), performs a bounded, symlink-safe shallow
//     scan (`maxScanDepth = 2`) to auto-discover child `.git` repositories.
//  3. Fetches `GitRepositoryState` across all discovered repositories with bounded
//     concurrency and stamps every `GitFileChange` with its owning `repositoryRoot`.
//

import Foundation

struct GitRepositoryDiscoveryService: Sendable {
    var gitService: GitStatusService
    var maxScanDepth: Int = 2
    var maxDiscoveredRepositories: Int = 32
    var maxConcurrentStatusQueries: Int = 6

    private static let ignoredDirectoryNames: Set<String> = [
        ".git", "node_modules", "target", "DerivedData", ".build", "build",
        "dist", "out", "Pods", "Carthage", ".venv", "venv", "vendor",
        "__pycache__", ".next", ".nuxt", ".turbo", ".cache", ".gradle"
    ]

    struct CandidateCheckout: Equatable, Sendable {
        var rootPath: String
        var associatedRootIDs: [String]
        var origin: GitRepositoryEntry.Origin
        var isWorktree: Bool
        var mainRepositoryRoot: String?
    }

    init(
        gitService: GitStatusService = GitStatusService(),
        maxScanDepth: Int = 2,
        maxDiscoveredRepositories: Int = 32,
        maxConcurrentStatusQueries: Int = 6
    ) {
        self.gitService = gitService
        self.maxScanDepth = maxScanDepth
        self.maxDiscoveredRepositories = maxDiscoveredRepositories
        self.maxConcurrentStatusQueries = maxConcurrentStatusQueries
    }

    /// Discovers candidate checkouts synchronously (filesystem `.git` inspection only;
    /// zero subprocesses) for fast inventory tests and UI previews.
    func discoverCandidates(for roots: [WorkspaceRootDescriptor]) -> (candidates: [CandidateCheckout], truncated: Bool) {
        var byCanonicalRoot: [String: Int] = [:]
        var ordered: [CandidateCheckout] = []
        var nonGitContainers: [WorkspaceRootDescriptor] = []

        func register(
            rootPath: String,
            rootID: String?,
            origin: GitRepositoryEntry.Origin
        ) {
            let canonical = CanonicalPath.of(rootPath)
            if let existingIndex = byCanonicalRoot[canonical] {
                if let rootID, !ordered[existingIndex].associatedRootIDs.contains(rootID) {
                    ordered[existingIndex].associatedRootIDs.append(rootID)
                }
                return
            }
            let wt = GitWorktreeLocator.identity(for: canonical)
            let resolvedOrigin: GitRepositoryEntry.Origin = wt != nil ? .worktree : origin
            byCanonicalRoot[canonical] = ordered.count
            ordered.append(CandidateCheckout(
                rootPath: canonical,
                associatedRootIDs: rootID.map { [$0] } ?? [],
                origin: resolvedOrigin,
                isWorktree: wt != nil,
                mainRepositoryRoot: wt?.mainRepositoryRoot
            ))
        }

        // Stage 1: resolve explicit workspace roots against enclosing Git repositories.
        for root in roots {
            let canonicalDir = CanonicalPath.of(root.path)
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: canonicalDir, isDirectory: &isDir),
                  isDir.boolValue else {
                continue
            }
            if let gitRoot = RepoFileTreePolicy.findGitRootSync(from: canonicalDir) {
                register(rootPath: gitRoot, rootID: root.id, origin: .workspaceRoot)
            } else {
                nonGitContainers.append(root)
            }
        }

        // Stage 2: bounded BFS shallow scan for non-Git parent folders.
        var truncated = false
        for container in nonGitContainers {
            let remaining = maxDiscoveredRepositories - ordered.count
            if remaining <= 0 {
                truncated = true
                break
            }
            let scan = scanChildRepositories(
                in: CanonicalPath.of(container.path),
                maxDepth: maxScanDepth,
                limit: remaining
            )
            if scan.truncated { truncated = true }
            for discoveredPath in scan.roots {
                register(
                    rootPath: discoveredPath,
                    rootID: container.id,
                    origin: .discoveredSubrepo
                )
            }
        }

        return (ordered, truncated)
    }

    /// Discovers all repositories and fetches live `GitRepositoryState` with bounded concurrency.
    func workspaceState(
        for roots: [WorkspaceRootDescriptor],
        preferredSelectedRoot: String? = nil
    ) async -> GitWorkspaceState {
        let discovery = discoverCandidates(for: roots)
        guard !discovery.candidates.isEmpty else {
            return GitWorkspaceState(
                repositories: [],
                selectedRepositoryRoot: nil,
                discoveryTruncated: discovery.truncated,
                lastUpdated: Date()
            )
        }

        let candidates = discovery.candidates
        let service = gitService
        let concurrency = max(1, min(maxConcurrentStatusQueries, candidates.count))

        var fetchedByIndex: [Int: GitRepositoryEntry] = [:]
        await withTaskGroup(of: (Int, GitRepositoryEntry?).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < candidates.count else { return }
                let idx = nextIndex
                let candidate = candidates[idx]
                nextIndex += 1
                group.addTask {
                    let rawState = await service.repositoryState(for: candidate.rootPath)
                    guard rawState.isRepository else { return (idx, nil) }
                    let resolvedRoot = CanonicalPath.of(rawState.root ?? candidate.rootPath)
                    var stampedState = rawState
                    stampedState.root = resolvedRoot
                    stampedState.changes = rawState.changes.map { change in
                        var copy = change
                        copy.repositoryRoot = resolvedRoot
                        return copy
                    }
                    let baseName = URL(fileURLWithPath: resolvedRoot).lastPathComponent
                    let entry = GitRepositoryEntry(
                        rootPath: resolvedRoot,
                        displayName: baseName.isEmpty ? resolvedRoot : baseName,
                        associatedRootIDs: candidate.associatedRootIDs,
                        origin: candidate.origin,
                        isWorktree: candidate.isWorktree,
                        mainRepositoryRoot: candidate.mainRepositoryRoot,
                        state: stampedState
                    )
                    return (idx, entry)
                }
            }

            for _ in 0..<concurrency {
                enqueueNext()
            }
            while let (idx, entry) = await group.next() {
                if let entry {
                    fetchedByIndex[idx] = entry
                }
                enqueueNext()
            }
        }

        // Preserve deterministic discovery order, deduplicate any aliases resolved by git,
        // and disambiguate duplicate basenames.
        var orderedEntries: [GitRepositoryEntry] = []
        var seenResolvedRoots: Set<String> = []
        for idx in 0..<candidates.count {
            if let entry = fetchedByIndex[idx],
               seenResolvedRoots.insert(entry.rootPath).inserted {
                orderedEntries.append(entry)
            }
        }
        let disambiguated = GitWorkspaceState.disambiguateDisplayNames(orderedEntries)

        let selectedRoot: String?
        if let preferred = preferredSelectedRoot.map(CanonicalPath.of),
           disambiguated.contains(where: { $0.rootPath == preferred }) {
            selectedRoot = preferred
        } else {
            selectedRoot = disambiguated.first(where: \.hasChanges)?.rootPath
                ?? disambiguated.first?.rootPath
        }

        return GitWorkspaceState(
            repositories: disambiguated,
            selectedRepositoryRoot: selectedRoot,
            discoveryTruncated: discovery.truncated,
            lastUpdated: Date()
        )
    }

    // MARK: - Bounded BFS Sub-Repo Scan

    private func scanChildRepositories(
        in parentPath: String,
        maxDepth: Int,
        limit: Int
    ) -> (roots: [String], truncated: Bool) {
        guard maxDepth >= 1, limit > 0 else { return ([], false) }
        let fm = FileManager.default
        var found: [String] = []
        var seenDirs: Set<String> = [parentPath]
        var queue: [(path: String, depth: Int)] = [(parentPath, 0)]
        var truncated = false

        while !queue.isEmpty {
            let (dirPath, depth) = queue.removeFirst()
            guard depth < maxDepth else { continue }
            guard let childURLs = try? fm.contentsOfDirectory(
                at: URL(fileURLWithPath: dirPath),
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey, .isHiddenKey],
                options: [.skipsHiddenFiles, .skipsPackageDescendants]
            ) else {
                continue
            }

            let sortedChildren = childURLs.sorted {
                $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending
            }
            for childURL in sortedChildren {
                let name = childURL.lastPathComponent
                if name.isEmpty || name.hasPrefix(".") || Self.ignoredDirectoryNames.contains(name) {
                    continue
                }
                let values = try? childURL.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
                guard values?.isDirectory == true else { continue }
                let canonicalChild = CanonicalPath.of(childURL.path)
                guard seenDirs.insert(canonicalChild).inserted else { continue }

                let dotGitPath = (canonicalChild as NSString).appendingPathComponent(".git")
                if fm.fileExists(atPath: dotGitPath) {
                    if found.count >= limit {
                        truncated = true
                        return (found, true)
                    }
                    found.append(canonicalChild)
                    // Do not recurse inside a discovered repository (submodules belong to it).
                    continue
                }

                if depth + 1 < maxDepth {
                    queue.append((canonicalChild, depth + 1))
                }
            }
        }

        return (found, truncated)
    }
}
