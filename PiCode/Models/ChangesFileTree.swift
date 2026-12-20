//
//  ChangesFileTree.swift
//  PiCode
//
//  Repository path eligibility rules and hierarchical tree builder for the
//  Review (Changes) panel. Enforces strict containment inside the current
//  repository root and excludes temporary locations/files and symlink escapes.
//
//  Zero third-party dependencies so standalone smoke tests compile it directly.
//

import Foundation

/// A validated repository-local, non-temporary file entry.
struct EligibleRepoFile: Equatable, Hashable, Sendable {
    /// Path relative to the canonical repository root (never starts with `/` or `..`).
    var relativePath: String
    /// Canonical absolute path inside the repository root.
    var canonicalPath: String
}

/// Pure filesystem & path policy ensuring File Tree viewing is enabled ONLY
/// for actual, non-temporary paths strictly contained within the current repository.
enum RepoFileTreePolicy {
    /// Well-known system temporary directories on macOS.
    static let defaultTemporaryRoots: [String] = {
        let candidates: [String] = [
            "/tmp",
            "/private/tmp",
            "/var/tmp",
            "/private/var/tmp",
            "/var/folders",
            "/private/var/folders",
            NSTemporaryDirectory(),
            FileManager.default.temporaryDirectory.path
        ]
        var normalized: [String] = []
        var seen: Set<String> = []
        for raw in candidates where !raw.isEmpty {
            for variant in [standardizeRawPath(raw), CanonicalPath.of(raw)] {
                let clean = trimTrailingSlash(variant)
                if !clean.isEmpty && seen.insert(clean).inserted {
                    normalized.append(clean)
                }
            }
        }
        return normalized
    }()

    /// Relative directory segments considered temporary scratch folders.
    static let temporaryDirectoryNames: Set<String> = [
        ".tmp", ".temp", "deriveddata", ".cache", "__pycache__"
    ]

    /// File extensions treated as temporary/editor-backup artifacts.
    static let temporaryFileExtensions: Set<String> = [
        "tmp", "temp", "swp", "swo", "swn", "bak", "orig", "rej",
        "part", "crdownload", "download", "autosave"
    ]

    /// Resolves the canonical repository root eligible for File Tree viewing, or
    /// returns `nil` when the workspace path does not exist as a directory or
    /// lives inside a temporary directory.
    static func eligibleRepositoryRoot(
        projectPath: String,
        gitState: GitRepositoryState,
        temporaryRoots: [String] = defaultTemporaryRoots
    ) -> String? {
        let trimmedProject = projectPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedProject.isEmpty else { return nil }

        let candidate: String
        if gitState.isRepository, let gitRoot = gitState.root, !gitRoot.isEmpty {
            candidate = gitRoot
        } else if let discoveredGitRoot = findGitRootSync(from: trimmedProject) {
            candidate = discoveredGitRoot
        } else {
            candidate = trimmedProject
        }

        let canonicalRoot = trimTrailingSlash(CanonicalPath.of(candidate))
        guard !canonicalRoot.isEmpty, canonicalRoot != "/" else { return nil }

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: canonicalRoot, isDirectory: &isDir),
              isDir.boolValue else {
            return nil
        }

        guard !isTemporaryLocation(candidate, temporaryRoots: temporaryRoots),
              !isTemporaryLocation(canonicalRoot, temporaryRoots: temporaryRoots) else {
            return nil
        }

        return canonicalRoot
    }

    /// Walks up from `directory` checking for a `.git` directory or worktree file.
    static func findGitRootSync(from directory: String) -> String? {
        let canonical = trimTrailingSlash(CanonicalPath.of(directory))
        guard !canonical.isEmpty else { return nil }
        var current = URL(fileURLWithPath: canonical)
        var visited: Set<String> = []
        while visited.insert(current.path).inserted {
            let dotGit = current.appendingPathComponent(".git").path
            if FileManager.default.fileExists(atPath: dotGit) {
                return trimTrailingSlash(current.path)
            }
            let parent = current.deletingLastPathComponent()
            if parent.path == current.path { break }
            current = parent
        }
        return nil
    }

    /// Validates whether `path` is an actual, non-temporary file strictly inside `repoRoot`.
    /// - Parameters:
    ///   - path: Relative or absolute file path from a Git or Session change entry.
    ///   - status: Git change status; `.deleted` files are allowed when their resolved
    ///     parent stays strictly inside `repoRoot`, whereas non-deleted entries must
    ///     exist on disk as a real non-directory file.
    ///   - repoRoot: Canonical repository root from `eligibleRepositoryRoot(...)`.
    ///   - projectPath: Active session's `projectPath` (used as fallback base for relative paths).
    static func resolveEligibleFile(
        path: String,
        status: GitFileChange.Status = .modified,
        repoRoot: String,
        projectPath: String,
        temporaryRoots: [String] = defaultTemporaryRoots
    ) -> EligibleRepoFile? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              trimmed != ".",
              trimmed != ".." else {
            return nil
        }

        let canonicalRoot = trimTrailingSlash(CanonicalPath.of(repoRoot))
        guard !canonicalRoot.isEmpty,
              !isCanonicalTemporaryLocation(canonicalRoot, temporaryRoots: temporaryRoots) else {
            return nil
        }
        let canonicalProject = trimTrailingSlash(CanonicalPath.of(projectPath))
        return resolveEligibleFilePrecomputed(
            path: path,
            status: status,
            canonicalRoot: canonicalRoot,
            canonicalProject: canonicalProject,
            temporaryRoots: temporaryRoots
        )
    }

    /// Fast-path variant of `resolveEligibleFile` taking pre-canonicalized roots so
    /// batch tree builders avoid repeating root canonicalization and temporary checks per file.
    static func resolveEligibleFilePrecomputed(
        path: String,
        status: GitFileChange.Status = .modified,
        canonicalRoot: String,
        canonicalProject: String,
        temporaryRoots: [String] = defaultTemporaryRoots
    ) -> EligibleRepoFile? {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty,
              !trimmed.contains("\0"),
              trimmed != ".",
              trimmed != ".." else {
            return nil
        }

        let rawAbsolute: String
        if trimmed.isAbsolutePath {
            rawAbsolute = trimmed
        } else {
            let repoCandidate = (canonicalRoot as NSString).appendingPathComponent(trimmed)
            if canonicalProject == canonicalRoot || FileManager.default.fileExists(atPath: repoCandidate) {
                rawAbsolute = repoCandidate
            } else {
                let projectCandidate = (canonicalProject as NSString).appendingPathComponent(trimmed)
                rawAbsolute = FileManager.default.fileExists(atPath: projectCandidate)
                    ? projectCandidate
                    : repoCandidate
            }
        }

        let canonicalFile = trimTrailingSlash(canonicalizeResolvingAncestors(rawAbsolute))
        guard !canonicalFile.isEmpty else { return nil }

        // Reject temporary locations (both lexical and canonical) without re-canonicalizing.
        if !temporaryRoots.isEmpty {
            let rawStandardized = trimTrailingSlash(standardizeRawPath(rawAbsolute))
            guard !isPathInTemporaryRoots(rawStandardized, temporaryRoots: temporaryRoots),
                  !isPathInTemporaryRoots(canonicalFile, temporaryRoots: temporaryRoots) else {
                return nil
            }
        }

        // Must be strictly inside canonical repository root (blocks sibling-prefix and symlink escapes).
        guard isStrictlyInsideDirectory(canonicalFile, root: canonicalRoot) else {
            return nil
        }

        let relativePath = String(canonicalFile.dropFirst(canonicalRoot.count + 1))
        guard !relativePath.isEmpty, !isTemporaryRelativePath(relativePath) else {
            return nil
        }

        // Must be an actual file on disk unless explicitly tracked as deleted.
        var isDir: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: canonicalFile, isDirectory: &isDir)
        if status == .deleted {
            if exists && isDir.boolValue { return nil }
        } else {
            guard exists, !isDir.boolValue else { return nil }
        }

        return EligibleRepoFile(relativePath: relativePath, canonicalPath: canonicalFile)
    }

    /// Returns direct children of `directory` filtered to real, non-temporary entries
    /// strictly inside `repoRoot` (blocking symlinks that escape the repository).
    static func eligibleDirectoryChildren(
        of directory: String,
        repoRoot: String,
        includeHidden: Bool = false,
        temporaryRoots: [String] = defaultTemporaryRoots
    ) -> [FileNode] {
        let canonicalRoot = trimTrailingSlash(CanonicalPath.of(repoRoot))
        let canonicalDir = trimTrailingSlash(CanonicalPath.of(directory))
        return eligibleDirectoryChildrenPrecomputed(
            ofCanonicalDir: canonicalDir,
            canonicalRoot: canonicalRoot,
            includeHidden: includeHidden,
            temporaryRoots: temporaryRoots
        )
    }

    private static func eligibleDirectoryChildrenPrecomputed(
        ofCanonicalDir canonicalDir: String,
        canonicalRoot: String,
        includeHidden: Bool,
        temporaryRoots: [String]
    ) -> [FileNode] {
        guard isInsideOrEqualDirectory(canonicalDir, root: canonicalRoot) else { return [] }

        return ProjectFileTree.children(of: canonicalDir, includeHidden: includeHidden).compactMap { node in
            if node.isDirectory {
                let lower = node.name.lowercased()
                if temporaryDirectoryNames.contains(lower) { return nil }
            } else if isTemporaryFileName(node.name) {
                return nil
            }

            let canonicalChild = trimTrailingSlash(CanonicalPath.of(node.path))
            guard isStrictlyInsideDirectory(canonicalChild, root: canonicalRoot),
                  !isCanonicalTemporaryLocation(canonicalChild, temporaryRoots: temporaryRoots) else {
                return nil
            }

            var cleanNode = node
            cleanNode.path = canonicalChild
            return cleanNode
        }
    }

    /// Flat filename/path search inside `repoRoot` respecting the same containment
    /// and non-temporary file rules as `eligibleDirectoryChildren`.
    static func searchEligibleFiles(
        repoRoot: String,
        query: String,
        includeHidden: Bool = false,
        limit: Int = 250,
        maxVisitedEntries: Int = 50_000,
        temporaryRoots: [String] = defaultTemporaryRoots
    ) -> [FileNode] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else { return [] }
        let canonicalRoot = trimTrailingSlash(CanonicalPath.of(repoRoot))
        guard !canonicalRoot.isEmpty,
              !isCanonicalTemporaryLocation(canonicalRoot, temporaryRoots: temporaryRoots) else {
            return []
        }

        // BFS finds shallow/top-level matches quickly and avoids diving deep into one subtree.
        var results: [FileNode] = []
        var queue: [String] = [canonicalRoot]
        var cursor = 0
        var visitedDirs: Set<String> = [canonicalRoot]
        var visitedEntries = 0

        while cursor < queue.count, results.count < limit, visitedEntries < maxVisitedEntries {
            if Task.isCancelled { break }
            let dir = queue[cursor]
            cursor += 1
            let children = eligibleDirectoryChildrenPrecomputed(
                ofCanonicalDir: dir,
                canonicalRoot: canonicalRoot,
                includeHidden: includeHidden,
                temporaryRoots: temporaryRoots
            )
            for node in children {
                visitedEntries += 1
                if visitedEntries > maxVisitedEntries { break }
                if node.isDirectory {
                    if visitedDirs.insert(node.path).inserted {
                        queue.append(node.path)
                    }
                } else {
                    let relative = ProjectFileTree.relativePath(of: node.path, from: canonicalRoot)
                    if node.name.lowercased().contains(needle) || relative.lowercased().contains(needle) {
                        results.append(node)
                        if results.count >= limit { break }
                    }
                }
            }
        }
        return results.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }

    // MARK: - Path helpers

    static func isTemporaryLocation(
        _ path: String,
        temporaryRoots: [String] = defaultTemporaryRoots
    ) -> Bool {
        guard !temporaryRoots.isEmpty else { return false }
        let raw = trimTrailingSlash(standardizeRawPath(path))
        if isPathInTemporaryRoots(raw, temporaryRoots: temporaryRoots) {
            return true
        }
        let canonical = trimTrailingSlash(canonicalizeResolvingAncestors(path))
        if canonical != raw, isPathInTemporaryRoots(canonical, temporaryRoots: temporaryRoots) {
            return true
        }
        return false
    }

    private static func isCanonicalTemporaryLocation(
        _ canonicalPath: String,
        temporaryRoots: [String]
    ) -> Bool {
        guard !temporaryRoots.isEmpty else { return false }
        return isPathInTemporaryRoots(canonicalPath, temporaryRoots: temporaryRoots)
    }

    private static func isPathInTemporaryRoots(_ normalizedPath: String, temporaryRoots: [String]) -> Bool {
        for tempRoot in temporaryRoots {
            let cleanTemp = trimTrailingSlash(tempRoot)
            guard !cleanTemp.isEmpty else { continue }
            if isInsideOrEqualDirectory(normalizedPath, root: cleanTemp) {
                return true
            }
        }
        return false
    }

    static func isTemporaryFileName(_ fileName: String) -> Bool {
        let trimmed = fileName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != ".", trimmed != ".." else { return true }
        let lower = trimmed.lowercased()
        if lower == ".ds_store" { return true }
        if lower.hasSuffix("~") { return true }
        if lower.hasPrefix(".#") || lower.hasPrefix("~$") { return true }
        if lower.hasPrefix("#") && lower.hasSuffix("#") && lower.count > 1 { return true }
        let ext = (lower as NSString).pathExtension
        if !ext.isEmpty && temporaryFileExtensions.contains(ext) { return true }
        return false
    }

    static func isTemporaryRelativePath(_ relativePath: String) -> Bool {
        let components = relativePath.split(separator: "/").map(String.init)
        guard let fileName = components.last else { return true }
        if isTemporaryFileName(fileName) { return true }
        for component in components.dropLast() {
            if temporaryDirectoryNames.contains(component.lowercased()) {
                return true
            }
        }
        return false
    }

    static func isStrictlyInsideDirectory(_ candidate: String, root: String) -> Bool {
        let cleanCandidate = trimTrailingSlash(candidate)
        let cleanRoot = trimTrailingSlash(root)
        guard !cleanRoot.isEmpty, !cleanCandidate.isEmpty else { return false }
        if cleanRoot == "/" {
            return cleanCandidate.hasPrefix("/") && cleanCandidate.count > 1
        }
        return cleanCandidate.hasPrefix(cleanRoot + "/")
    }

    static func isInsideOrEqualDirectory(_ candidate: String, root: String) -> Bool {
        let cleanCandidate = trimTrailingSlash(candidate)
        let cleanRoot = trimTrailingSlash(root)
        return cleanCandidate == cleanRoot || isStrictlyInsideDirectory(cleanCandidate, root: cleanRoot)
    }

    /// Resolves symlinks on the deepest existing ancestor even if the leaf file
    /// itself does not exist (e.g. a deleted file), preventing symlink escapes.
    static func canonicalizeResolvingAncestors(_ rawPath: String) -> String {
        let standardized = standardizeRawPath(rawPath)
        if FileManager.default.fileExists(atPath: standardized) {
            return CanonicalPath.of(standardized)
        }
        var url = URL(fileURLWithPath: standardized)
        var tail: [String] = []
        while !FileManager.default.fileExists(atPath: url.path) {
            let component = url.lastPathComponent
            let parent = url.deletingLastPathComponent()
            if parent.path == url.path { break }
            tail.append(component)
            url = parent
        }
        var resolved = URL(fileURLWithPath: CanonicalPath.of(url.path))
        for component in tail.reversed() {
            resolved.appendPathComponent(component)
        }
        return resolved.standardizedFileURL.path
    }

    private static func standardizeRawPath(_ path: String) -> String {
        URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func trimTrailingSlash(_ path: String) -> String {
        guard path.count > 1 else { return path }
        var copy = path
        while copy.count > 1 && copy.hasSuffix("/") {
            copy.removeLast()
        }
        return copy
    }

    static func canonicalRootNormalized(_ repoRoot: String) -> String {
        trimTrailingSlash(CanonicalPath.of(repoRoot))
    }
}

// MARK: - Changed-Files Hierarchical Tree

/// Node in the compacted changed-files tree shown inside `ChangesPane`.
struct ChangesFileTreeNode: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case directory(
            relativePath: String,
            displayName: String,
            children: [ChangesFileTreeNode],
            fileCount: Int,
            totalAdditions: Int?,
            totalDeletions: Int?
        )
        case file(
            change: GitFileChange,
            eligibleFile: EligibleRepoFile,
            source: DiffSource
        )
    }

    var id: String
    var kind: Kind
}

struct ChangesFileTreeBuildResult: Equatable, Sendable {
    var roots: [ChangesFileTreeNode]
    var eligibleCount: Int
    var excludedChanges: [GitFileChange]
    var directoryIDs: Set<String>
}

enum ChangesFileTreeBuilder {
    private final class MutableDir {
        var name: String
        var relativePath: String
        var subdirs: [String: MutableDir] = [:]
        var files: [(change: GitFileChange, eligible: EligibleRepoFile)] = []

        init(name: String, relativePath: String) {
            self.name = name
            self.relativePath = relativePath
        }
    }

    /// Builds a compacted directory tree from `changes`, keeping ONLY eligible
    /// repository-local non-temporary files and reporting excluded entries separately.
    static func build(
        changes: [GitFileChange],
        source: DiffSource,
        repoRoot: String,
        projectPath: String,
        temporaryRoots: [String] = RepoFileTreePolicy.defaultTemporaryRoots
    ) -> ChangesFileTreeBuildResult {
        let canonicalRoot = RepoFileTreePolicy.canonicalRootNormalized(repoRoot)
        guard !canonicalRoot.isEmpty,
              !RepoFileTreePolicy.isTemporaryLocation(canonicalRoot, temporaryRoots: temporaryRoots) else {
            return ChangesFileTreeBuildResult(
                roots: [],
                eligibleCount: 0,
                excludedChanges: changes,
                directoryIDs: []
            )
        }
        let canonicalProject = RepoFileTreePolicy.canonicalRootNormalized(projectPath)
        let rootDir = MutableDir(name: "", relativePath: "")
        var eligibleCount = 0
        var excluded: [GitFileChange] = []

        for change in changes {
            guard let eligible = RepoFileTreePolicy.resolveEligibleFilePrecomputed(
                path: change.path,
                status: change.status,
                canonicalRoot: canonicalRoot,
                canonicalProject: canonicalProject,
                temporaryRoots: temporaryRoots
            ) else {
                excluded.append(change)
                continue
            }

            eligibleCount += 1
            let components = eligible.relativePath.split(separator: "/").map(String.init)
            var current = rootDir
            var runningPath = ""
            for folderName in components.dropLast() {
                runningPath = runningPath.isEmpty ? folderName : "\(runningPath)/\(folderName)"
                if let existing = current.subdirs[folderName] {
                    current = existing
                } else {
                    let created = MutableDir(name: folderName, relativePath: runningPath)
                    current.subdirs[folderName] = created
                    current = created
                }
            }
            current.files.append((change: change, eligible: eligible))
        }

        var directoryIDs: Set<String> = []
        let roots = finalizeChildren(of: rootDir, source: source, directoryIDs: &directoryIDs)
        return ChangesFileTreeBuildResult(
            roots: roots,
            eligibleCount: eligibleCount,
            excludedChanges: excluded,
            directoryIDs: directoryIDs
        )
    }

    /// Computes ancestor directory canonical paths containing at least one changed file,
    /// so the full repository tree can mark modified directories without extra disk I/O.
    static func modifiedDirectoryPaths(
        for canonicalFilePaths: some Sequence<String>,
        repoRoot: String
    ) -> Set<String> {
        let canonicalRoot = URL(fileURLWithPath: CanonicalPath.of(repoRoot)).standardizedFileURL.path
        var dirs: Set<String> = []
        for filePath in canonicalFilePaths {
            guard RepoFileTreePolicy.isStrictlyInsideDirectory(filePath, root: canonicalRoot) else { continue }
            var current = URL(fileURLWithPath: filePath).deletingLastPathComponent().standardizedFileURL.path
            while RepoFileTreePolicy.isStrictlyInsideDirectory(current, root: canonicalRoot) {
                if !dirs.insert(current).inserted { break }
                let parent = URL(fileURLWithPath: current).deletingLastPathComponent().standardizedFileURL.path
                if parent == current { break }
                current = parent
            }
        }
        return dirs
    }

    private static func finalizeChildren(
        of dir: MutableDir,
        source: DiffSource,
        directoryIDs: inout Set<String>
    ) -> [ChangesFileTreeNode] {
        let sortedSubdirs = dir.subdirs.values.sorted {
            $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        var nodes: [ChangesFileTreeNode] = []
        for subdir in sortedSubdirs {
            nodes.append(compactAndFinalize(subdir, source: source, directoryIDs: &directoryIDs))
        }

        let sortedFiles = dir.files.sorted { lhs, rhs in
            let lhsName = (lhs.eligible.relativePath as NSString).lastPathComponent
            let rhsName = (rhs.eligible.relativePath as NSString).lastPathComponent
            return lhsName.localizedStandardCompare(rhsName) == .orderedAscending
        }
        for entry in sortedFiles {
            nodes.append(
                ChangesFileTreeNode(
                    id: "file:\(source.rawValue):\(entry.eligible.relativePath)",
                    kind: .file(change: entry.change, eligibleFile: entry.eligible, source: source)
                )
            )
        }
        return nodes
    }

    private static func compactAndFinalize(
        _ dir: MutableDir,
        source: DiffSource,
        directoryIDs: inout Set<String>
    ) -> ChangesFileTreeNode {
        var displayParts = [dir.name]
        var cursor = dir
        while cursor.files.isEmpty && cursor.subdirs.count == 1,
              let onlyChild = cursor.subdirs.values.first {
            displayParts.append(onlyChild.name)
            cursor = onlyChild
        }

        let children = finalizeChildren(of: cursor, source: source, directoryIDs: &directoryIDs)
        var fileCount = 0
        var additionsSum = 0
        var deletionsSum = 0
        var hasAdditions = false
        var hasDeletions = false

        for child in children {
            switch child.kind {
            case .directory(_, _, _, let count, let add, let del):
                fileCount += count
                if let add {
                    additionsSum += add
                    hasAdditions = true
                }
                if let del {
                    deletionsSum += del
                    hasDeletions = true
                }
            case .file(let change, _, _):
                fileCount += 1
                if let add = change.additions {
                    additionsSum += add
                    hasAdditions = true
                }
                if let del = change.deletions {
                    deletionsSum += del
                    hasDeletions = true
                }
            }
        }

        let id = "dir:\(source.rawValue):\(cursor.relativePath)"
        directoryIDs.insert(id)
        return ChangesFileTreeNode(
            id: id,
            kind: .directory(
                relativePath: cursor.relativePath,
                displayName: displayParts.joined(separator: "/"),
                children: children,
                fileCount: fileCount,
                totalAdditions: hasAdditions ? additionsSum : nil,
                totalDeletions: hasDeletions ? deletionsSum : nil
            )
        )
    }
}
