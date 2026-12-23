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
struct ProjectGroup: Identifiable, Equatable, Sendable {
    /// Canonical project key: canonical folder path for `.folder` projects,
    /// or `"workspace:<presetName>"` for named multi-root workspaces backed by
    /// `<agent_dir>/workspaces.json`.
    var id: String
    /// Canonical (symlink-resolved) primary directory for this project or workspace.
    var path: String
    var name: String
    var sessions: [SessionRef]
    /// Folder project vs named `workspaces.json` multi-root workspace.
    var kind: ProjectKind = .folder
    /// Resolved directory roots (empty for plain single-folder projects; primary +
    /// supplemental roots for multi-root workspaces).
    var roots: [WorkspaceRootDescriptor] = []
    /// PiCode-only pin, stored in app preferences.
    var isPinned: Bool = false
    var trustState: ProjectTrustState = .unknown
    /// Folder new chats in this project start in, when the user has pointed the
    /// project somewhere else. `nil` means the project's own path. PiCode-only,
    /// stored in app preferences: Pi still writes each session under the folder it
    /// actually ran in, so existing sessions are never moved by this.
    var workingDirectory: String? = nil
    /// Timestamp when the user explicitly created or opened this project folder
    /// in PiCode, used so newly added empty folders stay near the top of the
    /// sidebar instead of sinking to `.distantPast`.
    var addedAt: Date? = nil

    /// Stable key used in `PreferencesStore` (`pinnedProjects`, `expandedProjects`,
    /// `projectSettingsByPath`, etc.). Equal to `path` for folder projects and
    /// `"workspace:<presetName>"` for named workspaces.
    var settingsKey: String { id }

    var workspacePresetName: String? { kind.workspacePresetName }
    var isWorkspace: Bool { kind.isWorkspace }

    /// The folder a *new* chat in this project runs in.
    var launchDirectory: String { workingDirectory ?? path }

    /// Normalized roots for file browsing, `@` search, and Git inventory.
    var effectiveRoots: [WorkspaceRootDescriptor] {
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

    var isMultiRoot: Bool { effectiveRoots.count > 1 }

    var displayPath: String { launchDirectory.abbreviatingHomeDirectory }

    var mostRecentActivity: Date {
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
struct ProjectSettings: Codable, Equatable {
    /// Sidebar/header name for the project. Empty means the folder's own name.
    var name: String = ""
    /// Folder new chats should start in. Empty means the project's own path.
    var directory: String = ""
    /// Text appended to Pi's system prompt for new sessions in this project,
    /// passed as `--append-system-prompt`.
    var systemPrompt: String = ""
    /// Harness new chats in this project use. `nil` means the app default.
    /// Stored as a raw `HarnessID` string so the model stays codable and stable.
    var harnessID: String?
    /// Last provider chosen for this project's harness, if the harness exposes a
    /// model catalog.
    var providerID: String?
    /// Last model chosen for this project, qualified as `provider/model`.
    var modelID: String?

    var harness: HarnessID? {
        get { harnessID.map(HarnessID.init(rawValue:)) }
        set { harnessID = newValue?.rawValue }
    }

    var isEmpty: Bool {
        name.isEmpty && directory.isEmpty && systemPrompt.isEmpty
            && harnessID == nil && providerID == nil && modelID == nil
    }
}

/// Durable JSONL schema format for a Pi session file.
enum SessionFormatVersion: String, Codable, Equatable, Sendable {
    case v4
    case legacyV3
    case unknown
}

/// A Pi session file discovered on disk or created through the app.
struct SessionRef: Identifiable, Equatable, Sendable {
    var id: String
    var sessionId: String?
    var filePath: String?
    var name: String?
    var cwd: String
    var createdAt: Date
    var updatedAt: Date
    var messageCount: Int
    var firstUserMessage: String?
    var parentSession: String?
    /// PiCode-only pin, stored in app preferences.
    var isPinned: Bool = false
    var isEphemeral: Bool = false
    var harnessID: HarnessID = .pi
    var formatVersion: SessionFormatVersion = .unknown
    /// Disk file size in bytes when indexed, used alongside `updatedAt` (mtime)
    /// to skip re-parsing unchanged `.jsonl` files during incremental refreshes.
    var fileSize: Int64 = 0
    /// Main repository root when `cwd` is a linked Git worktree (`nil` for normal checkouts).
    var mainRepositoryRoot: String? = nil
    /// Checked-out branch name read from `<gitdir>/HEAD` during indexing.
    var worktreeBranch: String? = nil
    /// Named workspace preset recorded in v4 header `metadata["pi-rs.workspace-preset"]`.
    var workspacePresetName: String? = nil
    /// Resolved workspace roots recorded in v4 header `metadata["pi-rs.workspace"]`.
    var workspaceRoots: [WorkspaceRootDescriptor] = []
    /// Whether `confineToRoots` was enabled when this session was created.
    var workspaceConfineToRoots: Bool = false

    var isWorktreeSession: Bool {
        mainRepositoryRoot != nil
    }

    var isMultiRootSession: Bool {
        workspaceRoots.count > 1
    }

    /// Sidebar project identifier this session groups under.
    var groupingProjectID: String {
        if let preset = workspacePresetName?.trimmingCharacters(in: .whitespacesAndNewlines),
           !preset.isEmpty {
            return ProjectIdentity.workspaceProjectID(for: preset)
        }
        return CanonicalPath.of(mainRepositoryRoot ?? cwd)
    }

    var resumeIdentifier: String? {
        harnessID == .pi ? filePath : sessionId
    }

    var controllerKey: String {
        if isEphemeral, id.hasPrefix("new:") { return id }
        if let filePath { return "session:\(filePath)" }
        return "native:\(harnessID.rawValue):\(sessionId ?? id)"
    }

    var displayName: String {
        if let name, !name.trimmingCharacters(in: .whitespaces).isEmpty { return name }
        if let firstUserMessage, !firstUserMessage.isEmpty {
            return PromptContextCodec.cleanPromptSummary(from: firstUserMessage, limit: 48)
                ?? firstUserMessage.oneLinePreview(limit: 48)
        }
        return L10n.string("New session")
    }

    var isNamed: Bool {
        !(name ?? "").trimmingCharacters(in: .whitespaces).isEmpty
    }

    var fileName: String {
        guard let filePath else { return "ephemeral" }
        return (filePath as NSString).lastPathComponent
    }
}

/// Attachment payload prepared in the composer. Images travel through Pi's RPC
/// `images` field; text files are inlined as a fenced reference so the model can
/// read them without extra tool calls.
struct Attachment: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case image
        case text
        case other
    }

    var id = UUID()
    var kind: Kind
    var fileName: String
    var mimeType: String
    var byteSize: Int
    var path: String?
    /// Base64 image data, only for `.image`.
    var imageData: String?
    /// Extracted text content, only for `.text`.
    var textContent: String?
    var error: String?
    /// True when this attachment came from folding a large text paste.
    var isPastedSnippet: Bool = false
    /// Line count for folded pasted text snippets.
    var lineCount: Int? = nil

    /// Counts lines in `text`, normalizing a single trailing newline so
    /// 20-line snippets copied with a trailing `\n` still count as 20 lines.
    static func lineCount(in text: String) -> Int {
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
    static func pastedSnippet(text: String, index: Int) -> Attachment {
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

    var systemImage: String {
        switch kind {
        case .image: return "image-01"
        case .text: return "note-01"
        case .other: return "paperclip"
        }
    }

    var displaySize: String {
        ByteCountFormatter.string(fromByteCount: Int64(byteSize), countStyle: .file)
    }

    var imagePayload: PiImagePayload? {
        guard kind == .image, let imageData else { return nil }
        return PiImagePayload(data: imageData, mimeType: mimeType)
    }

    /// Text attachments become part of the prompt body.
    var promptSnippet: String? {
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

struct GitFileChange: Identifiable, Equatable, Hashable, Sendable {
    enum Status: String, Sendable {
        case modified = "M"
        case added = "A"
        case deleted = "D"
        case renamed = "R"
        case copied = "C"
        case untracked = "??"
        case conflicted = "U"
        case typeChanged = "T"

        var label: String {
            switch self {
            case .modified: return L10n.string("Modified")
            case .added: return L10n.string("Added")
            case .deleted: return L10n.string("Deleted")
            case .renamed: return L10n.string("Renamed")
            case .copied: return L10n.string("Copied")
            case .untracked: return L10n.string("Untracked")
            case .conflicted: return L10n.string("Conflicted")
            case .typeChanged: return L10n.string("Type changed")
            }
        }

        var colorRole: String {
            switch self {
            case .added, .untracked: return "green"
            case .deleted: return "red"
            case .conflicted: return "orange"
            case .renamed, .copied: return "blue"
            default: return "secondary"
            }
        }
    }

    var id: String {
        if let repositoryRoot, !repositoryRoot.isEmpty {
            return "\(repositoryRoot)::\(path)"
        }
        return path
    }
    var path: String
    var oldPath: String?
    /// Canonical root of the Git repository owning this change when surfaced in a
    /// multi-repository workspace (`nil` preserves single-repository compatibility).
    var repositoryRoot: String?
    var status: Status
    var hasStagedChanges: Bool
    var hasUnstagedChanges: Bool
    var additions: Int?
    var deletions: Int?

    /// Compatibility view indicating whether the file has staged index changes.
    var isStaged: Bool { hasStagedChanges }

    init(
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

struct GitRepositoryState: Equatable {
    var isRepository: Bool = false
    var root: String?
    var branch: String?
    var changes: [GitFileChange] = []
    var error: String?
    var lastUpdated: Date?

    var hasChanges: Bool { !changes.isEmpty }
    var totalAdditions: Int { changes.compactMap(\.additions).reduce(0, +) }
    var totalDeletions: Int { changes.compactMap(\.deletions).reduce(0, +) }
}

// MARK: - Runtime state

/// Connection state of the child `pi --mode rpc` process.
enum ConnectionState: Equatable {
    case idle
    case starting
    case connected
    case disconnected(reason: String?)
    case failed(message: String)

    var isConnected: Bool { self == .connected }

    var label: String {
        switch self {
        case .idle: return L10n.string("Not started")
        case .starting: return L10n.string("Starting")
        case .connected: return L10n.string("Connected")
        case .disconnected: return L10n.string("Disconnected")
        case .failed: return L10n.string("Failed")
        }
    }

    var isProblem: Bool {
        switch self {
        case .disconnected, .failed: return true
        default: return false
        }
    }
}

/// State of the agent loop itself, mirrored from Pi events.
enum AgentRuntimeState: Equatable {
    case starting
    case idle
    case working
    case compacting
    case retrying(attempt: Int, maxAttempts: Int, until: Date?)
    case stopping
    case disconnected

    var label: String {
        switch self {
        case .starting: return L10n.string("Starting")
        case .idle: return L10n.string("Idle")
        case .working: return L10n.string("Working")
        case .compacting: return L10n.string("Compacting")
        case .retrying(let attempt, let maxAttempts, _): return L10n.string("Retrying \(attempt)/\(maxAttempts)")
        case .stopping: return L10n.string("Stopping")
        case .disconnected: return L10n.string("Disconnected")
        }
    }

    var isBusy: Bool {
        switch self {
        case .working, .compacting, .retrying, .stopping: return true
        default: return false
        }
    }

    var canAcceptPrompt: Bool {
        switch self {
        case .idle, .disconnected, .starting: return true
        default: return false
        }
    }
}

/// Attention priority for a session row in the sidebar, ordered from lowest to highest urgency.
enum SessionAttention: Int, Comparable, Sendable {
    case none
    case unreadDone
    case failed
    case needsInput

    static func < (lhs: SessionAttention, rhs: SessionAttention) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

/// Trust decision for a project directory, mirroring Pi's semantics.
enum ProjectTrustState: Equatable, Sendable {
    /// Project has no trust-requiring resources; nothing to decide.
    case notRequired
    case unknown
    case trusted
    case untrusted
    /// Project has trust-requiring resources and no saved decision.
    case asked

    var label: String {
        switch self {
        case .notRequired: return L10n.string("No project resources")
        case .unknown: return L10n.string("Not evaluated")
        case .trusted: return L10n.string("Trusted")
        case .untrusted: return L10n.string("Not trusted")
        case .asked: return L10n.string("Needs decision")
        }
    }

    var isTrusted: Bool { self == .trusted }
    var isDecided: Bool { self == .trusted || self == .untrusted }

    var allowsProjectResources: Bool {
        switch self {
        case .trusted, .notRequired: return true
        default: return false
        }
    }
}
