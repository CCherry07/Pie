//
//  Project.swift
//  PiCode
//
//  PiCode-owned metadata about projects and sessions, plus attachment and git
//  presentation models. Pi remains the source of truth for sessions; these types
//  hold only what the sidebar, composer, and inspector need to render.
//

import Foundation

/// A working directory that Pi sessions were created in.
public struct ProjectGroup: Identifiable, Equatable, Sendable {
    /// Canonical project key: canonical folder path for `.folder` projects,
    /// or `"workspace:<presetName>"` for named multi-root workspaces backed by
    /// `<agent_dir>/workspaces.json`.
    public var id: String
    /// Canonical (symlink-resolved) primary directory for this project or workspace.
    public var path: String
    public var name: String
    public var sessions: [SessionRef]
    /// Folder project vs named `workspaces.json` multi-root workspace.
    public var kind: ProjectKind = .folder
    /// Resolved directory roots (empty for plain single-folder projects; primary +
    /// supplemental roots for multi-root workspaces).
    public var roots: [WorkspaceRootDescriptor] = []
    /// PiCode-only pin, stored in app preferences.
    public var isPinned: Bool = false
    public var trustState: ProjectTrustState = .unknown
    /// Folder new chats in this project start in, when the user has pointed the
    /// project somewhere else. `nil` means the project's own path. PiCode-only,
    /// stored in app preferences: Pi still writes each session under the folder it
    /// actually ran in, so existing sessions are never moved by this.
    public var workingDirectory: String? = nil
    /// Timestamp when the user explicitly created or opened this project folder
    /// in PiCode, used so newly added empty folders stay near the top of the
    /// sidebar instead of sinking to `.distantPast`.
    public var addedAt: Date? = nil

    public init(
        id: String,
        path: String,
        name: String,
        sessions: [SessionRef],
        kind: ProjectKind = .folder,
        roots: [WorkspaceRootDescriptor] = [],
        isPinned: Bool = false,
        trustState: ProjectTrustState = .unknown,
        workingDirectory: String? = nil,
        addedAt: Date? = nil
    ) {
        self.id = id
        self.path = path
        self.name = name
        self.sessions = sessions
        self.kind = kind
        self.roots = roots
        self.isPinned = isPinned
        self.trustState = trustState
        self.workingDirectory = workingDirectory
        self.addedAt = addedAt
    }

    /// Stable key used in `PreferencesStore` (`pinnedProjects`, `expandedProjects`,
    /// `projectSettingsByPath`, etc.). Equal to `path` for folder projects and
    /// `"workspace:<presetName>"` for named workspaces.
    public var settingsKey: String { id }

    public var workspacePresetName: String? { kind.workspacePresetName }
    public var isWorkspace: Bool { kind.isWorkspace }

    /// The folder a *new* chat in this project runs in.
    public var launchDirectory: String { workingDirectory ?? path }

    /// Normalized roots for file browsing, `@` search, and Git inventory.
    public var effectiveRoots: [WorkspaceRootDescriptor] {
        if !roots.isEmpty { return roots }
        let dir = CanonicalPath.of(launchDirectory)
        let label = URL(fileURLWithPath: dir).lastPathComponent
        return [
            WorkspaceRootDescriptor(
                id: "primary",
                name: label.isEmpty ? name : label,
                path: dir,
                description: nil,
                isPrimary: true
            )
        ]
    }

    public var isMultiRoot: Bool { effectiveRoots.count > 1 }

    public var displayPath: String { launchDirectory.abbreviatingHomeDirectory }

    public var mostRecentActivity: Date {
        var latest = addedAt ?? .distantPast
        for session in sessions where session.updatedAt > latest {
            latest = session.updatedAt
        }
        return latest
    }
}

/// PiCode-only per-project settings, keyed by the project's canonical path.
/// Nothing here is written to Pi configuration; these are presentation and launch
/// choices that live on this Mac alone.
public struct ProjectSettings: Codable, Equatable, Sendable {
    /// Sidebar/header name for the project. Empty means the folder's own name.
    public var name: String = ""
    /// Folder new chats should start in. Empty means the project's own path.
    public var directory: String = ""
    /// Text appended to Pi's system prompt for new sessions in this project,
    /// passed as `--append-system-prompt`.
    public var systemPrompt: String = ""
    /// Harness new chats in this project use. `nil` means the app default.
    /// Stored as a raw `HarnessID` string so the model stays codable and stable.
    public var harnessID: String?
    /// Last provider chosen for this project's harness, if the harness exposes a
    /// model catalog.
    public var providerID: String?
    /// Last model chosen for this project, qualified as `provider/model`.
    public var modelID: String?

    public init(
        name: String = "",
        directory: String = "",
        systemPrompt: String = "",
        harnessID: String? = nil,
        providerID: String? = nil,
        modelID: String? = nil
    ) {
        self.name = name
        self.directory = directory
        self.systemPrompt = systemPrompt
        self.harnessID = harnessID
        self.providerID = providerID
        self.modelID = modelID
    }

    public var harness: HarnessID? {
        get { harnessID.map(HarnessID.init(rawValue:)) }
        set { harnessID = newValue?.rawValue }
    }

    public var isEmpty: Bool {
        name.isEmpty && directory.isEmpty && systemPrompt.isEmpty
            && harnessID == nil && providerID == nil && modelID == nil
    }
}

/// Durable JSONL schema format for a Pi session file.
public enum SessionFormatVersion: String, Codable, Equatable, Sendable {
    case v4
    case legacyV3
    case unknown
}

/// A Pi session file discovered on disk or created through the app.
public struct SessionRef: Identifiable, Equatable, Sendable {
    public var id: String
    public var sessionId: String?
    public var filePath: String?
    public var name: String?
    public var cwd: String
    public var createdAt: Date
    public var updatedAt: Date
    public var messageCount: Int
    public var firstUserMessage: String?
    public var parentSession: String?
    /// PiCode-only pin, stored in app preferences.
    public var isPinned: Bool = false
    public var isEphemeral: Bool = false
    public var harnessID: HarnessID = .pi
    public var formatVersion: SessionFormatVersion = .unknown
    /// Disk file size in bytes when indexed, used alongside `updatedAt` (mtime)
    /// to skip re-parsing unchanged `.jsonl` files during incremental refreshes.
    public var fileSize: Int64 = 0
    /// Main repository root when `cwd` is a linked Git worktree (`nil` for normal checkouts).
    public var mainRepositoryRoot: String? = nil
    /// Checked-out branch name read from `<gitdir>/HEAD` during indexing.
    public var worktreeBranch: String? = nil
    /// Named workspace preset recorded in v4 header `metadata["pi-rs.workspace-preset"]`.
    public var workspacePresetName: String? = nil
    /// Resolved workspace roots recorded in v4 header `metadata["pi-rs.workspace"]`.
    public var workspaceRoots: [WorkspaceRootDescriptor] = []
    /// Whether `confineToRoots` was enabled when this session was created.
    public var workspaceConfineToRoots: Bool = false

    public init(
        id: String,
        sessionId: String? = nil,
        filePath: String? = nil,
        name: String? = nil,
        cwd: String,
        createdAt: Date,
        updatedAt: Date,
        messageCount: Int,
        firstUserMessage: String? = nil,
        parentSession: String? = nil,
        isPinned: Bool = false,
        isEphemeral: Bool = false,
        harnessID: HarnessID = .pi,
        formatVersion: SessionFormatVersion = .unknown,
        fileSize: Int64 = 0,
        mainRepositoryRoot: String? = nil,
        worktreeBranch: String? = nil,
        workspacePresetName: String? = nil,
        workspaceRoots: [WorkspaceRootDescriptor] = [],
        workspaceConfineToRoots: Bool = false
    ) {
        self.id = id
        self.sessionId = sessionId
        self.filePath = filePath
        self.name = name
        self.cwd = cwd
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.messageCount = messageCount
        self.firstUserMessage = firstUserMessage
        self.parentSession = parentSession
        self.isPinned = isPinned
        self.isEphemeral = isEphemeral
        self.harnessID = harnessID
        self.formatVersion = formatVersion
        self.fileSize = fileSize
        self.mainRepositoryRoot = mainRepositoryRoot
        self.worktreeBranch = worktreeBranch
        self.workspacePresetName = workspacePresetName
        self.workspaceRoots = workspaceRoots
        self.workspaceConfineToRoots = workspaceConfineToRoots
    }

    public var isWorktreeSession: Bool {
        mainRepositoryRoot != nil
    }

    public var isMultiRootSession: Bool {
        workspaceRoots.count > 1
    }

    /// Sidebar project identifier this session groups under.
    public var groupingProjectID: String {
        if let preset = workspacePresetName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preset.isEmpty {
            return ProjectIdentity.workspaceProjectID(for: preset)
        }
        return CanonicalPath.of(mainRepositoryRoot ?? cwd)
    }

    public var resumeIdentifier: String? {
        harnessID == .pi ? filePath : sessionId
    }

    public var controllerKey: String {
        if isEphemeral, id.hasPrefix("new:") { return id }
        if let filePath { return "session:\(filePath)" }
        return "native:\(harnessID.rawValue):\(sessionId ?? id)"
    }

    public var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        if let firstUserMessage, !firstUserMessage.isEmpty {
            return PromptContextCodec.cleanPromptSummary(from: firstUserMessage, limit: 48)
                ?? firstUserMessage.oneLinePreview(limit: 48)
        }
        return PieCoreL10n.string("New session")
    }

    public var isNamed: Bool {
        !(name ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    public var fileName: String {
        guard let filePath else { return "ephemeral" }
        return (filePath as NSString).lastPathComponent
    }
}

/// Attachment payload prepared in the composer. Images travel through Pi's RPC
/// `images` field; text files are inlined as a fenced reference so the model can
/// read them without extra tool calls.
public struct Attachment: Identifiable, Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case image
        case text
        case other
    }

    public var id = UUID()
    public var kind: Kind
    public var fileName: String
    public var mimeType: String
    public var byteSize: Int
    public var path: String?
    /// Base64 image data, only for `.image`.
    public var imageData: String?
    /// Extracted text content, only for `.text`.
    public var textContent: String?
    public var error: String?
    /// True when this attachment came from folding a large text paste.
    public var isPastedSnippet: Bool = false
    /// Line count for folded pasted text snippets.
    public var lineCount: Int? = nil

    public init(
        id: UUID = UUID(),
        kind: Kind,
        fileName: String,
        mimeType: String,
        byteSize: Int,
        path: String? = nil,
        imageData: String? = nil,
        textContent: String? = nil,
        error: String? = nil,
        isPastedSnippet: Bool = false,
        lineCount: Int? = nil
    ) {
        self.id = id
        self.kind = kind
        self.fileName = fileName
        self.mimeType = mimeType
        self.byteSize = byteSize
        self.path = path
        self.imageData = imageData
        self.textContent = textContent
        self.error = error
        self.isPastedSnippet = isPastedSnippet
        self.lineCount = lineCount
    }

    /// Counts lines in `text`, normalizing a single trailing newline so
    /// 20-line snippets copied with a trailing `\n` still count as 20 lines.
    public static func lineCount(in text: String) -> Int {
        guard !text.isEmpty else { return 0 }
        var count = 1
        var previousWasNewline = false
        for character in text {
            if character.isNewline {
                count += 1
                previousWasNewline = true
            } else {
                previousWasNewline = false
            }
        }
        if previousWasNewline {
            count -= 1
        }
        return count
    }

    /// Creates a folded text-snippet attachment for a large pasteboard text payload.
    public static func pastedSnippet(text: String, index: Int) -> Attachment {
        Attachment(
            kind: .text,
            fileName: "pasted-text-\(index).txt",
            mimeType: "text/plain",
            byteSize: text.utf8.count,
            path: nil,
            imageData: nil,
            textContent: text,
            error: nil,
            isPastedSnippet: true,
            lineCount: lineCount(in: text)
        )
    }

    public var systemImage: String {
        switch kind {
        case .image: return "image-01"
        case .text: return "note-01"
        case .other: return "paperclip"
        }
    }

    public var displaySize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }

    public var imagePayload: PiImagePayload? {
        guard kind == .image, let imageData else { return nil }
        return PiImagePayload(data: imageData, mimeType: mimeType)
    }

    /// Text attachments become part of the prompt body.
    public var promptSnippet: String? {
        guard kind == .text else { return nil }
        let body = textContent ?? ""
        if isPastedSnippet {
            let lines = lineCount ?? Self.lineCount(in: body)
            let header = lines == 1 ? "Pasted text (1 line)" : "Pasted text (\(lines) lines)"
            let fence = Self.markdownFence(for: body)
            let separator = body.isEmpty || body.hasSuffix("\n") ? "" : "\n"
            return "\(header)\n\(fence)\n\(body)\(separator)\(fence)"
        }
        let header = path.map { "@\($0)" } ?? fileName
        return "\(header)\n```\n\(body)\n```"
    }

    private static func markdownFence(for text: String) -> String {
        var longestRun = 0
        var currentRun = 0
        for character in text {
            if character == "`" {
                currentRun += 1
                if currentRun > longestRun { longestRun = currentRun }
            } else {
                currentRun = 0
            }
        }
        return String(repeating: "`", count: max(3, longestRun + 1))
    }
}

// MARK: - Git

public struct GitFileChange: Identifiable, Equatable, Hashable, Sendable {
    public enum Status: String, Sendable {
        case modified = "M"
        case added = "A"
        case deleted = "D"
        case renamed = "R"
        case copied = "C"
        case untracked = "??"
        case conflicted = "U"
        case typeChanged = "T"

        public var label: String {
            switch self {
            case .modified: return PieCoreL10n.string("Modified")
            case .added: return PieCoreL10n.string("Added")
            case .deleted: return PieCoreL10n.string("Deleted")
            case .renamed: return PieCoreL10n.string("Renamed")
            case .copied: return PieCoreL10n.string("Copied")
            case .untracked: return PieCoreL10n.string("Untracked")
            case .conflicted: return PieCoreL10n.string("Conflicted")
            case .typeChanged: return PieCoreL10n.string("Type changed")
            }
        }

        public var colorRole: String {
            switch self {
            case .added, .untracked: return "green"
            case .deleted: return "red"
            case .conflicted: return "orange"
            case .renamed, .copied: return "blue"
            default: return "secondary"
            }
        }
    }

    public var id: String {
        if let repositoryRoot, !repositoryRoot.isEmpty {
            return "\(repositoryRoot)::\(path)"
        }
        return path
    }
    public var path: String
    public var oldPath: String?
    /// Canonical root of the Git repository owning this change when surfaced in a
    /// multi-repository workspace (`nil` preserves single-repository compatibility).
    public var repositoryRoot: String?
    public var status: Status
    public var hasStagedChanges: Bool
    public var hasUnstagedChanges: Bool
    public var additions: Int?
    public var deletions: Int?

    /// Compatibility view indicating whether the file has staged index changes.
    public var isStaged: Bool { hasStagedChanges }

    public init(
        path: String,
        oldPath: String? = nil,
        repositoryRoot: String? = nil,
        status: Status,
        isStaged: Bool = false,
        hasStagedChanges: Bool? = nil,
        hasUnstagedChanges: Bool? = nil,
        additions: Int? = nil,
        deletions: Int? = nil
    ) {
        self.path = path
        self.oldPath = oldPath
        self.repositoryRoot = repositoryRoot
        self.status = status
        let staged = hasStagedChanges ?? isStaged
        let unstaged = hasUnstagedChanges ?? !isStaged
        self.hasStagedChanges = staged
        self.hasUnstagedChanges = unstaged
        self.additions = additions
        self.deletions = deletions
    }
}

public struct GitRepositoryState: Equatable, Sendable {
    public var isRepository: Bool = false
    public var root: String?
    public var branch: String?
    public var changes: [GitFileChange] = []
    public var error: String?
    public var lastUpdated: Date?

    public init(
        isRepository: Bool = false,
        root: String? = nil,
        branch: String? = nil,
        changes: [GitFileChange] = [],
        error: String? = nil,
        lastUpdated: Date? = nil
    ) {
        self.isRepository = isRepository
        self.root = root
        self.branch = branch
        self.changes = changes
        self.error = error
        self.lastUpdated = lastUpdated
    }

    public var hasChanges: Bool { !changes.isEmpty }
    public var totalAdditions: Int { changes.compactMap(\.additions).reduce(0, +) }
    public var totalDeletions: Int { changes.compactMap(\.deletions).reduce(0, +) }
}

// MARK: - Runtime state

/// Connection state of the child `pi --mode rpc` process.
public enum ConnectionState: Equatable, Sendable {
    case idle
    case starting
    case connected
    case disconnected(reason: String?)
    case failed(message: String)

    public var isConnected: Bool { self == .connected }

    public var label: String {
        switch self {
        case .idle: return PieCoreL10n.string("Not started")
        case .starting: return PieCoreL10n.string("Starting")
        case .connected: return PieCoreL10n.string("Connected")
        case .disconnected: return PieCoreL10n.string("Disconnected")
        case .failed: return PieCoreL10n.string("Failed")
        }
    }

    public var isProblem: Bool {
        switch self {
        case .disconnected, .failed: return true
        default: return false
        }
    }
}

/// State of the agent loop itself, mirrored from Pi events.
public enum AgentRuntimeState: Equatable, Sendable {
    case starting
    case idle
    case working
    case compacting
    case retrying(attempt: Int, maxAttempts: Int, until: Date?)
    case stopping
    case disconnected

    public var label: String {
        switch self {
        case .starting: return PieCoreL10n.string("Starting")
        case .idle: return PieCoreL10n.string("Idle")
        case .working: return PieCoreL10n.string("Working")
        case .compacting: return PieCoreL10n.string("Compacting")
        case .retrying(let attempt, let maxAttempts, _): return PieCoreL10n.string("Retrying \(attempt)/\(maxAttempts)")
        case .stopping: return PieCoreL10n.string("Stopping")
        case .disconnected: return PieCoreL10n.string("Disconnected")
        }
    }

    public var isBusy: Bool {
        switch self {
        case .working, .compacting, .retrying, .stopping: return true
        default: return false
        }
    }

    public var canAcceptPrompt: Bool {
        switch self {
        case .idle, .disconnected, .starting: return true
        default: return false
        }
    }
}

/// Attention priority for a session row in the sidebar, ordered from lowest to highest urgency.
public enum SessionAttention: Int, Comparable, Sendable {
    case none
    case unreadDone
    case failed
    case needsInput

    public static func < (lhs: SessionAttention, rhs: SessionAttention) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Trust decision for a project directory, mirroring Pi's semantics.
public enum ProjectTrustState: Equatable, Sendable {
    /// Project has no trust-requiring resources; nothing to decide.
    case notRequired
    case unknown
    case trusted
    case untrusted
    /// Project has trust-requiring resources and no saved decision.
    case asked

    public var label: String {
        switch self {
        case .notRequired: return PieCoreL10n.string("No project resources")
        case .unknown: return PieCoreL10n.string("Not evaluated")
        case .trusted: return PieCoreL10n.string("Trusted")
        case .untrusted: return PieCoreL10n.string("Not trusted")
        case .asked: return PieCoreL10n.string("Needs decision")
        }
    }

    public var isTrusted: Bool { self == .trusted }
    public var isDecided: Bool { self == .trusted || self == .untrusted }

    public var allowsProjectResources: Bool {
        switch self {
        case .trusted, .notRequired: return true
        default: return false
        }
    }
}
