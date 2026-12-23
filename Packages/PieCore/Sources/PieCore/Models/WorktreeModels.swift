//
//  WorktreeModels.swift
//  PiCode
//
//  Pure Foundation models and zero-subprocess Git worktree locator.
//  Reads `<dir>/.git` gitfiles directly in O(1) so SessionIndex, Sidebar,
//  and PiSessionController never spawn `git` during session listing or view body.
//

import CryptoKit
import Foundation

/// Default workspace isolation strategy when creating a new chat inside a Git repository.
public enum NewSessionWorkspaceMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case local
    case worktree

    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .local: return PieCoreL10n.string("Local Checkout")
        case .worktree: return PieCoreL10n.string("Isolated Worktree")
        }
    }
}

/// Resolved identity of a linked Git worktree derived purely from its `.git` gitfile.
public struct WorktreeIdentity: Equatable, Hashable, Sendable {
    /// Canonical path of the linked worktree directory.
    public let worktreePath: String
    /// Canonical path of the main Git repository root.
    public let mainRepositoryRoot: String
    /// Entry directory name under `<mainRepo>/.git/worktrees/<name>`.
    public let worktreeName: String
    /// Branch checked out in this worktree (read from `<gitdir>/HEAD`), or `nil` when detached.
    public let branch: String?

    public init(
        worktreePath: String,
        mainRepositoryRoot: String,
        worktreeName: String,
        branch: String?
    ) {
        self.worktreePath = worktreePath
        self.mainRepositoryRoot = mainRepositoryRoot
        self.worktreeName = worktreeName
        self.branch = branch
    }
}

/// One worktree reported by `git worktree list --porcelain`.
public struct GitWorktreeEntry: Identifiable, Equatable, Hashable, Sendable {
    public var id: String { path }
    public let path: String
    public let headSHA: String?
    public let branch: String?
    public let isBare: Bool
    public let isDetached: Bool
    public let isLocked: Bool
    public let isPrunable: Bool
    public let isMain: Bool

    public init(
        path: String,
        headSHA: String?,
        branch: String?,
        isBare: Bool,
        isDetached: Bool,
        isLocked: Bool,
        isPrunable: Bool,
        isMain: Bool
    ) {
        self.path = path
        self.headSHA = headSHA
        self.branch = branch
        self.isBare = isBare
        self.isDetached = isDetached
        self.isLocked = isLocked
        self.isPrunable = isPrunable
        self.isMain = isMain
    }
}

/// Pre-removal safety audit for a linked worktree.
public struct GitWorktreeRemovalSafety: Equatable, Sendable {
    public let worktreePath: String
    public let mainRepositoryRoot: String?
    public let branch: String?
    public let uncommittedFileCount: Int
    public let unpushedCommitCount: Int
    public let existsOnDisk: Bool

    public init(
        worktreePath: String,
        mainRepositoryRoot: String?,
        branch: String?,
        uncommittedFileCount: Int,
        unpushedCommitCount: Int,
        existsOnDisk: Bool
    ) {
        self.worktreePath = worktreePath
        self.mainRepositoryRoot = mainRepositoryRoot
        self.branch = branch
        self.uncommittedFileCount = uncommittedFileCount
        self.unpushedCommitCount = unpushedCommitCount
        self.existsOnDisk = existsOnDisk
    }

    public var isClean: Bool {
        uncommittedFileCount == 0 && unpushedCommitCount == 0
    }
}

/// Output returned after creating a linked worktree for a session.
public struct GitWorktreeCreationResult: Equatable, Sendable {
    public let worktreePath: String
    public let mainRepositoryRoot: String
    public let branch: String
    public let baseRef: String
    public let identity: WorktreeIdentity

    public init(
        worktreePath: String,
        mainRepositoryRoot: String,
        branch: String,
        baseRef: String,
        identity: WorktreeIdentity
    ) {
        self.worktreePath = worktreePath
        self.mainRepositoryRoot = mainRepositoryRoot
        self.branch = branch
        self.baseRef = baseRef
        self.identity = identity
    }
}

/// One repository member inside a multi-repo worktree session group.
public struct WorktreeGroupMember: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String { worktreePath }
    public let repoDisplayName: String
    public let mainRepositoryRoot: String
    public let worktreePath: String
    public let branch: String
    public let baseRef: String

    public init(
        repoDisplayName: String,
        mainRepositoryRoot: String,
        worktreePath: String,
        branch: String,
        baseRef: String
    ) {
        self.repoDisplayName = repoDisplayName
        self.mainRepositoryRoot = mainRepositoryRoot
        self.worktreePath = worktreePath
        self.branch = branch
        self.baseRef = baseRef
    }
}

/// Persisted manifest binding a multi-repo worktree session (`session.cwd == primaryWorktreePath`)
/// to all linked worktrees created for that session so cleanup audits and removes every member.
public struct WorktreeGroupRecord: Identifiable, Codable, Equatable, Sendable {
    public var id: String { primaryWorktreePath }
    public let primaryWorktreePath: String
    public let workspacePresetName: String?
    public let members: [WorktreeGroupMember]
    public let createdAt: Date

    public init(
        primaryWorktreePath: String,
        workspacePresetName: String?,
        members: [WorktreeGroupMember],
        createdAt: Date
    ) {
        self.primaryWorktreePath = primaryWorktreePath
        self.workspacePresetName = workspacePresetName
        self.members = members
        self.createdAt = createdAt
    }
}

/// Per-member safety audit for removing a multi-repo worktree group.
public struct WorktreeGroupMemberSafety: Identifiable, Equatable, Sendable {
    public var id: String { member.worktreePath }
    public let member: WorktreeGroupMember
    public let safety: GitWorktreeRemovalSafety

    public init(member: WorktreeGroupMember, safety: GitWorktreeRemovalSafety) {
        self.member = member
        self.safety = safety
    }
}

/// Lightweight JSON catalog persisting multi-repo worktree groups under
/// `<AppSupport>/PiCode/worktree-groups/<sha256-prefix>.json`.
public struct WorktreeGroupCatalogStore: Sendable {
    public let storageDirectory: URL

    public init(storageDirectory: URL? = nil) {
        if let storageDirectory {
            self.storageDirectory = storageDirectory
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            self.storageDirectory = appSupport.appendingPathComponent("PiCode/worktree-groups", isDirectory: true)
        }
    }

    public func load(primaryWorktreePath: String) -> WorktreeGroupRecord? {
        let url = fileURL(for: primaryWorktreePath)
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder.piCode.decode(WorktreeGroupRecord.self, from: data) else {
            return nil
        }
        return record
    }

    public func save(_ record: WorktreeGroupRecord) {
        let url = fileURL(for: record.primaryWorktreePath)
        try? FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder.piCode.encode(record) {
            try? PiFileLock.writeAtomically(data, to: url, permissions: 0o644, fsync: false)
        }
    }

    public func remove(primaryWorktreePath: String) {
        try? FileManager.default.removeItem(at: fileURL(for: primaryWorktreePath))
    }

    private func fileURL(for primaryWorktreePath: String) -> URL {
        let canonical = CanonicalPath.of(primaryWorktreePath)
        let digest = SHA256.hash(data: Data(canonical.utf8))
        let slug = digest.prefix(8).map { String(format: "%02x", $0) }.joined()
        return storageDirectory.appendingPathComponent("\(slug).json")
    }
}

/// Zero-subprocess, O(1) Git linked-worktree resolver.
public enum GitWorktreeLocator {
    /// Resolves linked-worktree metadata by reading `<directory>/.git` when it is a
    /// regular file (`gitdir: ...`). Returns `nil` for non-git folders or main checkouts
    /// where `.git` is a directory.
    public static func identity(for directory: String) -> WorktreeIdentity? {
        let canonicalDir = CanonicalPath.of(directory)
        let dotGitURL = URL(fileURLWithPath: canonicalDir).appendingPathComponent(".git")

        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dotGitURL.path, isDirectory: &isDir),
              !isDir.boolValue else {
            return nil
        }

        guard let rawGitFile = try? String(contentsOf: dotGitURL, encoding: .utf8) else {
            return nil
        }
        guard let rawGitDir = parseGitDirLine(rawGitFile) else {
            return nil
        }

        let resolvedGitDirURL: URL
        if rawGitDir.hasPrefix("/") {
            resolvedGitDirURL = URL(fileURLWithPath: rawGitDir).standardizedFileURL
        } else {
            resolvedGitDirURL = URL(fileURLWithPath: canonicalDir)
                .appendingPathComponent(rawGitDir)
                .standardizedFileURL
        }
        let gitDirPath = CanonicalPath.of(resolvedGitDirURL.path)
        let gitDirURL = URL(fileURLWithPath: gitDirPath)

        // Linked worktrees live at `<commonGitDir>/worktrees/<name>`.
        let worktreeName = gitDirURL.lastPathComponent
        let parentDir = gitDirURL.deletingLastPathComponent()
        guard parentDir.lastPathComponent == "worktrees" else {
            return nil
        }

        let commonGitDirURL: URL
        let commonDirFile = gitDirURL.appendingPathComponent("commondir")
        if let rawCommon = try? String(contentsOf: commonDirFile, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !rawCommon.isEmpty {
            if rawCommon.hasPrefix("/") {
                commonGitDirURL = URL(fileURLWithPath: rawCommon).standardizedFileURL
            } else {
                commonGitDirURL = gitDirURL.appendingPathComponent(rawCommon).standardizedFileURL
            }
        } else {
            commonGitDirURL = parentDir.deletingLastPathComponent()
        }

        let canonicalCommonGitDir = CanonicalPath.of(commonGitDirURL.path)
        let commonURL = URL(fileURLWithPath: canonicalCommonGitDir)
        let mainRootPath: String
        if commonURL.lastPathComponent == ".git" {
            mainRootPath = CanonicalPath.of(commonURL.deletingLastPathComponent().path)
        } else {
            // Bare repository hosting linked worktrees.
            mainRootPath = canonicalCommonGitDir
        }

        guard mainRootPath != canonicalDir else { return nil }

        let branch = readHeadBranch(inGitDir: gitDirURL)
        return WorktreeIdentity(
            worktreePath: canonicalDir,
            mainRepositoryRoot: mainRootPath,
            worktreeName: worktreeName,
            branch: branch
        )
    }

    /// Returns the main repository root if `directory` is a linked Git worktree, else `nil`.
    public static func resolveMainRepositoryRoot(for directory: String) -> String? {
        identity(for: directory)?.mainRepositoryRoot
    }

    /// True if `path` resides inside Pie's or pi-daemon's managed worktrees directory.
    public static func isManagedWorktreePath(
        _ path: String,
        agentDirectory: URL = PiPaths.agentDirectory
    ) -> Bool {
        let canonical = CanonicalPath.of(path)
        let pieRoot = CanonicalPath.of(agentDirectory.appendingPathComponent("worktrees").path)
        let daemonRoot = CanonicalPath.of(agentDirectory.appendingPathComponent("daemon/worktrees").path)
        return isStrictDescendant(canonical, of: pieRoot)
            || isStrictDescendant(canonical, of: daemonRoot)
    }

    /// Resolves the sidebar grouping project path for a session ref:
    /// 1. Live linked worktree `.git` gitfile → exact main repository root.
    /// 2. Deleted worktree whose `.jsonl` sits in a known main-project bucket → that main project.
    /// 3. Fallback → canonical `ref.cwd`.
    public static func resolveGroupingProjectPath(
        cwd: String,
        sessionFilePath: String?,
        liveIdentity: WorktreeIdentity?,
        knownProjectByBucket: [String: String]
    ) -> String {
        if let liveIdentity {
            return liveIdentity.mainRepositoryRoot
        }
        let canonicalCWD = CanonicalPath.of(cwd)
        if !FileManager.default.fileExists(atPath: canonicalCWD),
           let sessionFilePath, !sessionFilePath.isEmpty {
            let bucket = URL(fileURLWithPath: sessionFilePath)
                .deletingLastPathComponent()
                .lastPathComponent
            if let matchedMain = knownProjectByBucket[bucket] {
                return matchedMain
            }
        }
        return canonicalCWD
    }

    /// Parses a `gitdir: <path>` line from a `.git` file.
    public static func parseGitDirLine(_ text: String) -> String? {
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            guard trimmed.lowercased().hasPrefix("gitdir:") else { continue }
            let value = trimmed.dropFirst("gitdir:".count).trimmingCharacters(in: .whitespaces)
            if !value.isEmpty { return value }
        }
        return nil
    }

    /// Reads the checked-out branch name from `<gitDir>/HEAD`, returning `nil` for detached HEAD.
    public static func readHeadBranch(inGitDir gitDirURL: URL) -> String? {
        let headURL = gitDirURL.appendingPathComponent("HEAD")
        guard let raw = try? String(contentsOf: headURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              raw.hasPrefix("ref:") else {
            return nil
        }
        let ref = raw.dropFirst("ref:".count).trimmingCharacters(in: .whitespaces)
        if ref.hasPrefix("refs/heads/") {
            return String(ref.dropFirst("refs/heads/".count))
        }
        return ref.isEmpty ? nil : ref
    }

    /// Produces a safe filesystem / branch slug from arbitrary text.
    public static func sanitizeSlug(_ raw: String, maxLength: Int = 40) -> String {
        let lowered = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var scalars: [Character] = []
        var lastWasDash = false
        for ch in lowered {
            if ch.isASCII && (ch.isLetter || ch.isNumber) {
                scalars.append(ch)
                lastWasDash = false
            } else if ch == "-" || ch == "_" || ch == "." || ch == " " || ch == "/" {
                if !lastWasDash && !scalars.isEmpty {
                    scalars.append("-")
                    lastWasDash = true
                }
            }
            if scalars.count >= maxLength { break }
        }
        let trimmed = String(scalars).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        return trimmed.isEmpty ? "worktree" : trimmed
    }

    private static func isStrictDescendant(_ path: String, of root: String) -> Bool {
        let prefix = root.hasSuffix("/") ? root : root + "/"
        return path.hasPrefix(prefix) && path.count > prefix.count
    }
}
