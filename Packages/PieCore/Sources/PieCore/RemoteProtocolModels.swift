//
//  RemoteProtocolModels.swift
//  PieCore
//
//  Wire DTOs matching `pi-rs/domains/daemon/src/remote/protocol.rs` v1 byte-for-byte.
//

import Foundation

public struct RemoteAPIErrorBody: Codable, Equatable, Sendable {
    public struct Detail: Codable, Equatable, Sendable {
        public var code: String
        public var message: String
    }
    public var error: Detail
}

public struct RemoteHostInfo: Codable, Equatable, Sendable {
    public var hostId: String
    public var hostname: String
    public var os: String
    public var arch: String
    public var serverVersion: String
    public var protocolVersion: Int
    public var capabilities: [String]
    public var certSpkiFingerprint: String?
    public var routes: [String]
}

public struct RemoteDeviceRecord: Identifiable, Codable, Equatable, Sendable {
    public var deviceId: String
    public var deviceName: String
    public var platform: RemoteDevicePlatform
    public var role: RemoteDeviceRole
    public var scopes: [RemoteScope]
    public var createdAtMs: Int64
    public var lastUsedAtMs: Int64
    public var expiresAtMs: Int64
    public var revokedAtMs: Int64?

    public var id: String { deviceId }

    public init(
        deviceId: String,
        deviceName: String,
        platform: RemoteDevicePlatform,
        role: RemoteDeviceRole,
        scopes: [RemoteScope] = [],
        createdAtMs: Int64 = 0,
        lastUsedAtMs: Int64 = 0,
        expiresAtMs: Int64 = 0,
        revokedAtMs: Int64? = nil
    ) {
        self.deviceId = deviceId
        self.deviceName = deviceName
        self.platform = platform
        self.role = role
        self.scopes = scopes
        self.createdAtMs = createdAtMs
        self.lastUsedAtMs = lastUsedAtMs
        self.expiresAtMs = expiresAtMs
        self.revokedAtMs = revokedAtMs
    }

    /// Short 6-character identifier useful for distinguishing devices with the same name (e.g. multiple "iPhone" entries).
    public var shortId: String {
        var trimmed = deviceId.trimmingCharacters(in: .whitespacesAndNewlines)
        for prefix in ["dev_", "dev-", "device_", "device-"] {
            if trimmed.hasPrefix(prefix) {
                trimmed.removeFirst(prefix.count)
                break
            }
        }
        let compact = trimmed.replacingOccurrences(of: "-", with: "")
        return String(compact.prefix(6))
    }

    public var isRevoked: Bool {
        revokedAtMs != nil
    }

    public var createdDate: Date? {
        createdAtMs > 0 ? Date(timeIntervalSince1970: Double(createdAtMs) / 1000.0) : nil
    }

    public var lastUsedDate: Date? {
        lastUsedAtMs > 0 ? Date(timeIntervalSince1970: Double(lastUsedAtMs) / 1000.0) : nil
    }
}

public struct RedeemPairRequest: Codable, Sendable {
    public var code: String
    public var deviceName: String
    public var platform: RemoteDevicePlatform

    public init(code: String, deviceName: String, platform: RemoteDevicePlatform) {
        self.code = code
        self.deviceName = deviceName
        self.platform = platform
    }
}

public struct RedeemPairResponse: Codable, Equatable, Sendable {
    public var hostId: String
    public var device: RemoteDeviceRecord
    public var deviceToken: String
    public var hostInfo: RemoteHostInfo
}

public struct WsTicketResponse: Codable, Equatable, Sendable {
    public var ticket: String
    public var expiresAtMs: Int64
    public var deviceId: String
    public var scopes: [RemoteScope]
}

public struct RemoteDevicesListResponse: Codable, Equatable, Sendable {
    public var devices: [RemoteDeviceRecord]
}

public struct RemoteProjectSummary: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var rootPath: String
    public var isWorkspacePreset: Bool
    public var roots: [String]
    public var sessionCount: Int
    public var updatedAtMs: Int64
}

public struct RemoteProjectsResponse: Codable, Equatable, Sendable {
    public var projects: [RemoteProjectSummary]
}

public enum RemoteSessionProfile: String, Codable, Equatable, Hashable, Sendable {
    case interactive
    case background
}

public enum RemoteSessionKind: String, Codable, Equatable, Hashable, Sendable {
    case main
    case sidecar
}

public struct RemoteUnifiedSessionSummary: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var sessionId: String
    public var profile: RemoteSessionProfile
    public var cwd: String
    public var title: String?
    public var firstUserMessage: String?
    public var workspacePreset: String?
    public var branch: String?
    public var jsonlPath: String?
    public var isRunning: Bool
    public var inMemory: Bool
    public var activeSubscribers: Int
    public var pendingApprovals: Int
    public var updatedAtMs: Int64

    public var id: String { sessionId }

    public init(
        sessionId: String,
        profile: RemoteSessionProfile,
        cwd: String,
        title: String? = nil,
        firstUserMessage: String? = nil,
        workspacePreset: String? = nil,
        branch: String? = nil,
        jsonlPath: String? = nil,
        isRunning: Bool,
        inMemory: Bool,
        activeSubscribers: Int,
        pendingApprovals: Int,
        updatedAtMs: Int64
    ) {
        self.sessionId = sessionId
        self.profile = profile
        self.cwd = cwd
        self.title = title
        self.firstUserMessage = firstUserMessage
        self.workspacePreset = workspacePreset
        self.branch = branch
        self.jsonlPath = jsonlPath
        self.isRunning = isRunning
        self.inMemory = inMemory
        self.activeSubscribers = activeSubscribers
        self.pendingApprovals = pendingApprovals
        self.updatedAtMs = updatedAtMs
    }

    /// Explicit session title if named, otherwise the cleaned first user prompt preview.
    public var resolvedTitle: String? {
        if let title = title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
            return title
        }
        if let first = firstUserMessage?.trimmingCharacters(in: .whitespacesAndNewlines), !first.isEmpty {
            return first
        }
        return nil
    }

    /// Project or workspace display label derived from `workspacePreset` or `cwd`.
    public var projectDisplayName: String {
        if let preset = workspacePreset?.trimmingCharacters(in: .whitespacesAndNewlines), !preset.isEmpty {
            return preset
        }
        let name = URL(fileURLWithPath: cwd).lastPathComponent
        return name.isEmpty || name == "/" ? cwd : name
    }
}

public struct RemoteSessionsResponse: Codable, Equatable, Sendable {
    public var sessions: [RemoteUnifiedSessionSummary]
}

public struct CreateRemoteSessionRequest: Codable, Sendable {
    public var cwd: String
    public var workspacePreset: String?
    public var additionalDirectories: [String]
    public var permissionMode: String?
    public var model: String?
    public var sessionKind: RemoteSessionKind?
    public var parentSessionId: String?

    public init(
        cwd: String,
        workspacePreset: String? = nil,
        additionalDirectories: [String] = [],
        permissionMode: String? = nil,
        model: String? = nil,
        sessionKind: RemoteSessionKind? = nil,
        parentSessionId: String? = nil
    ) {
        self.cwd = cwd
        self.workspacePreset = workspacePreset
        self.additionalDirectories = additionalDirectories
        self.permissionMode = permissionMode
        self.model = model
        self.sessionKind = sessionKind
        self.parentSessionId = parentSessionId
    }
}

public struct RemoteInteractiveSnapshot: Codable, Equatable, Sendable {
    public var sessionId: String
    public var profile: RemoteSessionProfile
    public var sessionKind: RemoteSessionKind
    public var parentSessionId: String?
    public var cwd: String
    public var workspacePreset: String?
    public var jsonlPath: String?
    public var state: RemoteJSONValue
    public var messages: RemoteJSONValue
    public var pendingPermissions: [RemoteJSONValue]
    public var pendingExtensionUi: [RemoteJSONValue]

    public init(
        sessionId: String,
        profile: RemoteSessionProfile,
        sessionKind: RemoteSessionKind = .main,
        parentSessionId: String? = nil,
        cwd: String,
        workspacePreset: String? = nil,
        jsonlPath: String? = nil,
        state: RemoteJSONValue = .object([:]),
        messages: RemoteJSONValue = .array([]),
        pendingPermissions: [RemoteJSONValue] = [],
        pendingExtensionUi: [RemoteJSONValue] = []
    ) {
        self.sessionId = sessionId
        self.profile = profile
        self.sessionKind = sessionKind
        self.parentSessionId = parentSessionId
        self.cwd = cwd
        self.workspacePreset = workspacePreset
        self.jsonlPath = jsonlPath
        self.state = state
        self.messages = messages
        self.pendingPermissions = pendingPermissions
        self.pendingExtensionUi = pendingExtensionUi
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.sessionId = try container.decode(String.self, forKey: .sessionId)
        self.profile = try container.decode(RemoteSessionProfile.self, forKey: .profile)
        self.sessionKind = try container.decodeIfPresent(RemoteSessionKind.self, forKey: .sessionKind) ?? .main
        self.parentSessionId = try container.decodeIfPresent(String.self, forKey: .parentSessionId)
        self.cwd = try container.decode(String.self, forKey: .cwd)
        self.workspacePreset = try container.decodeIfPresent(String.self, forKey: .workspacePreset)
        self.jsonlPath = try container.decodeIfPresent(String.self, forKey: .jsonlPath)
        self.state = try container.decode(RemoteJSONValue.self, forKey: .state)
        self.messages = try container.decode(RemoteJSONValue.self, forKey: .messages)
        self.pendingPermissions = try container.decodeIfPresent([RemoteJSONValue].self, forKey: .pendingPermissions) ?? []
        self.pendingExtensionUi = try container.decodeIfPresent([RemoteJSONValue].self, forKey: .pendingExtensionUi) ?? []
    }

    /// Stack-safe initializer from an already-iteratively-decoded `JSONValue`.
    public init?(json: JSONValue) {
        guard let sessionId = json.string("sessionId"),
              let profileRaw = json.string("profile"),
              let profile = RemoteSessionProfile(rawValue: profileRaw),
              let cwd = json.string("cwd") else {
            return nil
        }
        self.sessionId = sessionId
        self.profile = profile
        self.sessionKind = json.string("sessionKind").flatMap(RemoteSessionKind.init(rawValue:)) ?? .main
        self.parentSessionId = json.string("parentSessionId")
        self.cwd = cwd
        self.workspacePreset = json.string("workspacePreset")
        self.jsonlPath = json.string("jsonlPath")
        self.state = json["state"] ?? .object([:])
        self.messages = json["messages"] ?? .array([])
        self.pendingPermissions = json.array("pendingPermissions") ?? []
        self.pendingExtensionUi = json.array("pendingExtensionUi") ?? []
    }
}

public struct RemotePromoteSessionResponse: Codable, Equatable, Sendable {
    public var sessionId: String
    public var sessionKind: RemoteSessionKind
    public var jsonlPath: String?

    public init(sessionId: String, sessionKind: RemoteSessionKind, jsonlPath: String? = nil) {
        self.sessionId = sessionId
        self.sessionKind = sessionKind
        self.jsonlPath = jsonlPath
    }
}

public struct OpenRemoteSessionResponse: Codable, Equatable, Sendable {
    public var sessionId: String
    public var epoch: UInt64
    public var seq: UInt64
    public var snapshot: RemoteInteractiveSnapshot

    public init(
        sessionId: String,
        epoch: UInt64,
        seq: UInt64,
        snapshot: RemoteInteractiveSnapshot
    ) {
        self.sessionId = sessionId
        self.epoch = epoch
        self.seq = seq
        self.snapshot = snapshot
    }

    /// Decodes an `OpenRemoteSessionResponse` using the iterative `JSONScanner`
    /// so arbitrarily deep nested session transcripts never overflow the call stack.
    public static func decodeIteratively(from data: Data) throws -> OpenRemoteSessionResponse {
        let root = try JSONValue.decode(from: data)
        guard let sessionId = root.string("sessionId"),
              let snapshotJSON = root["snapshot"],
              let snapshot = RemoteInteractiveSnapshot(json: snapshotJSON) else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(
                    codingPath: [],
                    debugDescription: "Malformed OpenRemoteSessionResponse payload"
                )
            )
        }
        let epoch = UInt64(max(0, root.int("epoch") ?? 0))
        let seq = UInt64(max(0, root.int("seq") ?? 0))
        return OpenRemoteSessionResponse(
            sessionId: sessionId,
            epoch: epoch,
            seq: seq,
            snapshot: snapshot
        )
    }
}

public struct DeleteRemoteSessionResponse: Codable, Equatable, Sendable {
    public var sessionId: String
    public var deleted: Bool

    public init(sessionId: String, deleted: Bool) {
        self.sessionId = sessionId
        self.deleted = deleted
    }
}

public struct RemoteGitFileStatus: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var indexStatus: String
    public var worktreeStatus: String
    public var originalPath: String?
}

public struct RemoteGitStatusResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var isGitRepo: Bool
    public var branch: String?
    public var files: [RemoteGitFileStatus]
}

public struct RemoteGitBranchesResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var currentBranch: String?
    public var defaultBaseRef: String?
    public var branches: [String]

    public init(
        workspaceId: String,
        currentBranch: String? = nil,
        defaultBaseRef: String? = nil,
        branches: [String] = []
    ) {
        self.workspaceId = workspaceId
        self.currentBranch = currentBranch
        self.defaultBaseRef = defaultBaseRef
        self.branches = branches
    }
}

public struct RemoteGitBranchFileChange: Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var status: String
    public var originalPath: String?
    public var staged: Bool
    public var unstaged: Bool
    public var additions: Int?
    public var deletions: Int?

    public init(
        path: String,
        status: String,
        originalPath: String? = nil,
        staged: Bool = false,
        unstaged: Bool = true,
        additions: Int? = nil,
        deletions: Int? = nil
    ) {
        self.path = path
        self.status = status
        self.originalPath = originalPath
        self.staged = staged
        self.unstaged = unstaged
        self.additions = additions
        self.deletions = deletions
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.path = try container.decode(String.self, forKey: .path)
        self.status = try container.decode(String.self, forKey: .status)
        self.originalPath = try container.decodeIfPresent(String.self, forKey: .originalPath)
        self.staged = try container.decodeIfPresent(Bool.self, forKey: .staged) ?? false
        self.unstaged = try container.decodeIfPresent(Bool.self, forKey: .unstaged) ?? true
        self.additions = try container.decodeIfPresent(Int.self, forKey: .additions)
        self.deletions = try container.decodeIfPresent(Int.self, forKey: .deletions)
    }
}

public struct RemoteGitBranchChangesResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var baseRef: String
    public var files: [RemoteGitBranchFileChange]

    public init(
        workspaceId: String,
        baseRef: String,
        files: [RemoteGitBranchFileChange] = []
    ) {
        self.workspaceId = workspaceId
        self.baseRef = baseRef
        self.files = files
    }
}

public struct RemoteGitDiffResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var scope: String
    public var diff: String
    public var truncated: Bool
    public var totalBytes: Int
}

public struct RemoteGitCommitResponse: Codable, Equatable, Sendable {
    public var committed: Bool
    public var summary: String
}

public struct RemoteGitWorktreeItem: Codable, Equatable, Sendable {
    public var path: String
    public var branch: String?
    public var head: String?
    public var isBare: Bool
}

public struct RemoteGitWorktreesResponse: Codable, Equatable, Sendable {
    public var worktrees: [RemoteGitWorktreeItem]
}

public struct RemoteFileEntry: Identifiable, Codable, Equatable, Hashable, Sendable {
    public var path: String
    public var name: String
    public var isDir: Bool
    public var sizeBytes: UInt64?

    public var id: String { path }

    public init(path: String, name: String, isDir: Bool, sizeBytes: UInt64? = nil) {
        self.path = path
        self.name = name
        self.isDir = isDir
        self.sizeBytes = sizeBytes
    }
}

public struct RemoteFileTreeResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var basePath: String
    public var entries: [RemoteFileEntry]
    public var truncated: Bool

    public init(workspaceId: String, basePath: String, entries: [RemoteFileEntry], truncated: Bool) {
        self.workspaceId = workspaceId
        self.basePath = basePath
        self.entries = entries
        self.truncated = truncated
    }
}

public struct RemoteFileContentResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var path: String
    public var content: String
    public var totalLines: Int
    public var startLine: Int
    public var endLine: Int
    public var truncated: Bool

    public init(
        workspaceId: String,
        path: String,
        content: String,
        totalLines: Int,
        startLine: Int,
        endLine: Int,
        truncated: Bool
    ) {
        self.workspaceId = workspaceId
        self.path = path
        self.content = content
        self.totalLines = totalLines
        self.startLine = startLine
        self.endLine = endLine
        self.truncated = truncated
    }
}

public struct RemoteFileSearchResponse: Codable, Equatable, Sendable {
    public var workspaceId: String
    public var query: String
    public var matches: [String]
}

public struct RemoteBlobUploadResponse: Codable, Equatable, Sendable {
    public var blobId: String
    public var mimeType: String
    public var sizeBytes: Int
    public var sha256: String
}

public struct RemoteUnifiedApprovalItem: Identifiable, Codable, Equatable, Sendable {
    public var id: String
    public var sessionId: String
    public var profile: RemoteSessionProfile
    public var kind: String
    public var payload: RemoteJSONValue

    public init(
        id: String,
        sessionId: String,
        profile: RemoteSessionProfile,
        kind: String,
        payload: RemoteJSONValue
    ) {
        self.id = id
        self.sessionId = sessionId
        self.profile = profile
        self.kind = kind
        self.payload = payload
    }

    public init?(json: JSONValue) {
        guard let id = json.string("id"),
              let sessionId = json.string("sessionId"),
              let profileRaw = json.string("profile"),
              let profile = RemoteSessionProfile(rawValue: profileRaw),
              let kind = json.string("kind") else {
            return nil
        }
        self.id = id
        self.sessionId = sessionId
        self.profile = profile
        self.kind = kind
        self.payload = json["payload"] ?? .null
    }
}

/// Typed pending approval record for a background `pi-daemon` session
/// (decoded from `DaemonSessionSnapshot.pendingApprovals` or `DaemonLiveEvent.ApprovalRequested`).
public struct RemotePendingApproval: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var sessionId: String
    public var runId: String
    public var toolCallId: String
    public var toolName: String
    public var canonicalArgsJSON: String
    public var summary: String
    public var status: String
    public var createdAtMs: Int64
    public var expiresAtMs: Int64

    public init(
        id: String,
        sessionId: String,
        runId: String = "",
        toolCallId: String = "",
        toolName: String,
        canonicalArgsJSON: String = "",
        summary: String,
        status: String = "pending",
        createdAtMs: Int64 = 0,
        expiresAtMs: Int64 = 0
    ) {
        self.id = id
        self.sessionId = sessionId
        self.runId = runId
        self.toolCallId = toolCallId
        self.toolName = toolName
        self.canonicalArgsJSON = canonicalArgsJSON
        self.summary = summary
        self.status = status
        self.createdAtMs = createdAtMs
        self.expiresAtMs = expiresAtMs
    }

    public init?(json: JSONValue) {
        let approvalID = json.string("approvalId") ?? json.string("id") ?? ""
        guard !approvalID.isEmpty else { return nil }
        self.id = approvalID
        self.sessionId = json.string("sessionId") ?? ""
        self.runId = json.string("runId") ?? ""
        self.toolCallId = json.string("toolCallId") ?? ""
        self.toolName = json.string("toolName") ?? "tool"
        self.canonicalArgsJSON = json.string("canonicalArgsJson") ?? ""
        let rawSummary = json.string("summary")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.summary = rawSummary.isEmpty ? self.toolName : rawSummary
        self.status = json.string("status") ?? "pending"
        self.createdAtMs = Int64(json.double("createdAtMs") ?? 0)
        self.expiresAtMs = Int64(json.double("expiresAtMs") ?? 0)
    }

    public var isPending: Bool {
        status.lowercased() == "pending"
    }
}

public struct RemoteApprovalsListResponse: Codable, Equatable, Sendable {
    public var approvals: [RemoteUnifiedApprovalItem]

    public static func decodeIteratively(from data: Data) throws -> RemoteApprovalsListResponse {
        let root = try JSONValue.decode(from: data)
        let items = (root.array("approvals") ?? []).compactMap(RemoteUnifiedApprovalItem.init(json:))
        return RemoteApprovalsListResponse(approvals: items)
    }
}

public struct RemoteModelsResponse: Codable, Equatable, Sendable {
    public var models: RemoteJSONValue

    public static func decodeIteratively(from data: Data) throws -> RemoteModelsResponse {
        let root = try JSONValue.decode(from: data)
        return RemoteModelsResponse(models: root["models"] ?? .array([]))
    }
}

// MARK: - WebSocket Envelopes (`/v1/ws`)

public enum WsClientEnvelope: Sendable {
    case auth(ticket: String)
    case subscribe(reqId: String?, sessionId: String, epoch: UInt64?, fromSeqExclusive: UInt64?)
    case unsubscribe(reqId: String?, sessionId: String)
    case rpcCommand(reqId: String, sessionId: String, command: RemoteJSONValue)
    case rpcRaw(sessionId: String, payload: RemoteJSONValue)
    case daemonApproval(reqId: String?, approvalId: String, action: String, note: String?)
    case ping(ts: Int64?)

    public func encodedJSONString() throws -> String {
        var obj: [String: RemoteJSONValue] = [:]
        switch self {
        case .auth(let ticket):
            obj["type"] = .string("auth")
            obj["ticket"] = .string(ticket)
        case .subscribe(let reqId, let sessionId, let epoch, let fromSeq):
            obj["type"] = .string("subscribe")
            if let reqId { obj["reqId"] = .string(reqId) }
            obj["sessionId"] = .string(sessionId)
            if let epoch { obj["epoch"] = .number(Double(epoch)) }
            if let fromSeq { obj["fromSeqExclusive"] = .number(Double(fromSeq)) }
        case .unsubscribe(let reqId, let sessionId):
            obj["type"] = .string("unsubscribe")
            if let reqId { obj["reqId"] = .string(reqId) }
            obj["sessionId"] = .string(sessionId)
        case .rpcCommand(let reqId, let sessionId, let command):
            obj["type"] = .string("rpc_command")
            obj["reqId"] = .string(reqId)
            obj["sessionId"] = .string(sessionId)
            obj["command"] = command
        case .rpcRaw(let sessionId, let payload):
            obj["type"] = .string("rpc_raw")
            obj["sessionId"] = .string(sessionId)
            obj["payload"] = payload
        case .daemonApproval(let reqId, let approvalId, let action, let note):
            obj["type"] = .string("daemon_approval")
            if let reqId { obj["reqId"] = .string(reqId) }
            obj["approvalId"] = .string(approvalId)
            obj["action"] = .string(action)
            if let note { obj["note"] = .string(note) }
        case .ping(let ts):
            obj["type"] = .string("ping")
            if let ts { obj["ts"] = .number(Double(ts)) }
        }
        let data = try RemoteJSONValue.object(obj).encodedData()
        return String(decoding: data, as: UTF8.self)
    }
}

public enum WsServerEnvelope: Equatable, Sendable {
    case authOk(hostId: String, deviceId: String, serverVersion: String, grantedScopes: [RemoteScope])
    case subscribedReplay(reqId: String?, sessionId: String, epoch: UInt64, replayedCount: Int, currentSeq: UInt64)
    case subscribedSnapshot(reqId: String?, sessionId: String, profile: RemoteSessionProfile, epoch: UInt64, seq: UInt64, snapshot: RemoteJSONValue)
    case unsubscribed(reqId: String?, sessionId: String)
    case rpcEvent(sessionId: String, epoch: UInt64, seq: UInt64, payload: RemoteJSONValue)
    case rpcResponse(reqId: String, sessionId: String, response: RemoteJSONValue)
    case daemonEvent(sessionId: String, event: RemoteJSONValue)
    case daemonApprovalResolved(reqId: String?, approvalId: String, status: String)
    case interactionResolved(sessionId: String, interactionId: String, resolvedByDevice: String)
    case sessionClosed(sessionId: String, reason: String)
    case pong(ts: Int64?, serverTs: Int64)
    case error(reqId: String?, code: String, message: String)
    case unknown(type: String, raw: RemoteJSONValue)

    public static func decode(from text: String) throws -> WsServerEnvelope {
        let raw = try RemoteJSONValue.decode(from: Data(text.utf8))
        let kind = raw.string("type") ?? "unknown"
        switch kind {
        case "auth_ok":
            let scopes = raw.array("grantedScopes")?
                .compactMap(\.stringValue)
                .compactMap(RemoteScope.init(rawValue:)) ?? []
            return .authOk(
                hostId: raw.string("hostId") ?? "",
                deviceId: raw.string("deviceId") ?? "",
                serverVersion: raw.string("serverVersion") ?? "",
                grantedScopes: scopes
            )
        case "subscribed_replay":
            return .subscribedReplay(
                reqId: raw.string("reqId"),
                sessionId: raw.string("sessionId") ?? "",
                epoch: UInt64(max(0, raw.int("epoch") ?? 0)),
                replayedCount: raw.int("replayedCount") ?? 0,
                currentSeq: UInt64(max(0, raw.int("currentSeq") ?? 0))
            )
        case "subscribed_snapshot":
            let profile = raw.string("profile").flatMap(RemoteSessionProfile.init(rawValue:)) ?? .interactive
            return .subscribedSnapshot(
                reqId: raw.string("reqId"),
                sessionId: raw.string("sessionId") ?? "",
                profile: profile,
                epoch: UInt64(max(0, raw.int("epoch") ?? 0)),
                seq: UInt64(max(0, raw.int("seq") ?? 0)),
                snapshot: raw["snapshot"] ?? .null
            )
        case "unsubscribed":
            return .unsubscribed(
                reqId: raw.string("reqId"),
                sessionId: raw.string("sessionId") ?? ""
            )
        case "rpc_event":
            return .rpcEvent(
                sessionId: raw.string("sessionId") ?? "",
                epoch: UInt64(max(0, raw.int("epoch") ?? 0)),
                seq: UInt64(max(0, raw.int("seq") ?? 0)),
                payload: raw["payload"] ?? .null
            )
        case "rpc_response":
            return .rpcResponse(
                reqId: raw.string("reqId") ?? "",
                sessionId: raw.string("sessionId") ?? "",
                response: raw["response"] ?? .null
            )
        case "daemon_event":
            return .daemonEvent(
                sessionId: raw.string("sessionId") ?? "",
                event: raw["event"] ?? .null
            )
        case "daemon_approval_resolved":
            return .daemonApprovalResolved(
                reqId: raw.string("reqId"),
                approvalId: raw.string("approvalId") ?? "",
                status: raw.string("status") ?? ""
            )
        case "interaction_resolved":
            return .interactionResolved(
                sessionId: raw.string("sessionId") ?? "",
                interactionId: raw.string("interactionId") ?? "",
                resolvedByDevice: raw.string("resolvedByDevice") ?? ""
            )
        case "session_closed":
            return .sessionClosed(
                sessionId: raw.string("sessionId") ?? "",
                reason: raw.string("reason") ?? ""
            )
        case "pong":
            return .pong(
                ts: raw.int("ts").map(Int64.init),
                serverTs: Int64(raw.int("serverTs") ?? 0)
            )
        case "error":
            return .error(
                reqId: raw.string("reqId"),
                code: raw.string("code") ?? "unknown_error",
                message: raw.string("message") ?? ""
            )
        default:
            return .unknown(type: kind, raw: raw)
        }
    }
}
