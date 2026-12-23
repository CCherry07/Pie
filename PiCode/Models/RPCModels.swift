//
//  RPCModels.swift
//  PiCode
//
//  Typed views over the raw `JSONValue` RPC payloads. Raw protocol shapes live
//  here; presentation shapes live in `TranscriptItem` so protocol changes do not
//  ripple through the views.
//

import Foundation

// MARK: - Model catalog

struct PiModel: Identifiable, Equatable, Hashable {
    var id: String
    var name: String
    var provider: String
    var api: String?
    var baseURL: String?
    var reasoning: Bool
    var thinkingEfforts: [String]
    var input: [String]
    var contextWindow: Int?
    var maxTokens: Int?

    init?(json: JSONValue) {
        guard let id = json.string("id"), let provider = json.string("provider") else { return nil }
        self.id = id
        self.provider = provider
        self.name = json.string("name") ?? id
        self.api = json.string("api")
        self.baseURL = json.string("baseUrl")
        self.reasoning = json.bool("reasoning") ?? false
        self.thinkingEfforts = json.object("thinking")?.array("efforts")?.compactMap(\.stringValue) ?? []
        self.input = json.array("input")?.compactMap(\.stringValue) ?? ["text"]
        self.contextWindow = json.int("contextWindow")
        self.maxTokens = json.int("maxTokens")
    }

    var qualifiedID: String { "\(provider)/\(id)" }

    var supportsImages: Bool { input.contains("image") }

    var displayName: String {
        name.isEmpty ? id : name
    }
}

// MARK: - Usage

struct PiUsage: Equatable {
    var input: Int = 0
    var output: Int = 0
    var cacheRead: Int = 0
    var cacheWrite: Int = 0
    var totalTokens: Int = 0
    var cost: Double = 0

    init(json: JSONValue?) {
        input = json?.int("input") ?? 0
        output = json?.int("output") ?? 0
        cacheRead = json?.int("cacheRead") ?? 0
        cacheWrite = json?.int("cacheWrite") ?? 0
        totalTokens = json?.int("totalTokens") ?? (input + output + cacheRead + cacheWrite)
        cost = json?.object("cost")?.double("total") ?? json?.double("cost") ?? 0
    }

    static let zero = PiUsage(json: nil)

    var isEmpty: Bool { totalTokens == 0 && cost == 0 }
}

// MARK: - Content

/// Optional semantic phase attached to OpenAI Responses API text blocks via
/// `textSignature` (`{"v":1,"id":"...","phase":"commentary"|"final_answer"}`)
/// or a direct `phase` field.
enum AssistantMessagePhase: String, Equatable, Hashable, Sendable {
    case commentary
    case finalAnswer = "final_answer"

    init?(rawPhase: String?) {
        guard let normalized = rawPhase?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased(),
              !normalized.isEmpty else {
            return nil
        }
        switch normalized {
        case "commentary":
            self = .commentary
        case "final_answer", "finalanswer":
            self = .finalAnswer
        default:
            return nil
        }
    }

    static func parse(fromContentBlock json: JSONValue) -> AssistantMessagePhase? {
        if let direct = AssistantMessagePhase(rawPhase: json.string("phase")) {
            return direct
        }
        if let sigObj = json.object("textSignature") ?? json.object("text_signature"),
           let phase = AssistantMessagePhase(rawPhase: sigObj.string("phase")) {
            return phase
        }
        guard let sigRaw = json.string("textSignature") ?? json.string("text_signature"),
              sigRaw.first == "{",
              sigRaw.contains("phase"),
              let data = sigRaw.data(using: .utf8),
              let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawPhase = dict["phase"] as? String else {
            return nil
        }
        return AssistantMessagePhase(rawPhase: rawPhase)
    }
}

struct PiContentBlock: Equatable {
    enum Kind: Equatable {
        case text
        case thinking
        case image
        case toolCall
        case unknown(String)
    }

    var kind: Kind
    var text: String = ""
    /// Optional Responses API semantic phase (`commentary` vs `final_answer`).
    var messagePhase: AssistantMessagePhase?
    /// Thinking/reasoning text, when the provider exposes it.
    var thinking: String = ""
    var imageMimeType: String?
    var imageData: String?
    var toolCallId: String?
    var toolName: String?
    var toolArguments: JSONValue?
    var raw: JSONValue = .null

    init(json: JSONValue) {
        switch json.string("type") {
        case "text":
            kind = .text
            text = json.string("text") ?? ""
            messagePhase = AssistantMessagePhase.parse(fromContentBlock: json)
        case "thinking", "reasoning":
            kind = .thinking
            thinking = json.string("thinking") ?? json.string("text") ?? ""
        case "image":
            kind = .image
            imageMimeType = json.string("mimeType")
            imageData = json.string("data")
        case "toolCall", "tool_call":
            kind = .toolCall
            toolCallId = json.string("id")
            toolName = json.string("name")
            toolArguments = json.object("arguments") ?? json["arguments"]
        default:
            kind = .unknown(json.string("type") ?? "unknown")
            // Only retain raw JSON on unknown block types so known blocks do not double RAM.
            raw = json
        }
    }

    var isText: Bool { kind == .text }
    var isThinking: Bool { kind == .thinking }
    var isToolCall: Bool { kind == .toolCall }
}

// MARK: - Messages

/// A single `AgentMessage` as delivered by `get_messages`, events, or session
/// entries. Pi's message union is open ended, so this type keeps the raw payload
/// while exposing typed accessors for the roles PiCode renders.
struct PiMessage: Equatable {
    var role: String
    var raw: JSONValue

    var content: [PiContentBlock] = []
    var text: String = ""
    var timestamp: Date?
    var provider: String?
    var model: String?
    var stopReason: String?
    var errorMessage: String?
    var usage: PiUsage?
    var toolCallId: String?
    var toolName: String?
    var isError: Bool = false
    /// `bashExecution` messages and RPC bash results.
    var command: String?
    var output: String?
    var exitCode: Int?
    var cancelled: Bool = false
    var truncated: Bool = false
    var fullOutputPath: String?
    /// `custom` / `custom_message` extension payloads.
    var customType: String?
    var display: Bool = true
    var details: JSONValue?
    /// `compactionSummary` / `branchSummary`.
    var summary: String = ""
    var tokensBefore: Int?
    var fromId: String?
    /// Optional durable `pi-rs` run id stamped from live RPC events (`message_end` / `agent_end`).
    var runId: String?

    init(raw: JSONValue) {
        self.raw = raw
        role = raw.string("role") ?? "unknown"

        switch raw["content"] {
        case .some(.string(let string)):
            text = string
            content = [PiContentBlock(json: .object(["type": .string("text"), "text": .string(string)]))]
        case .some(.array(let blocks)):
            content = blocks.map(PiContentBlock.init(json:))
            text = content.filter(\.isText).map(\.text).joined()
        default:
            break
        }

        if let millis = raw.double("timestamp") {
            timestamp = Date(timeIntervalSince1970: millis / 1000)
        } else if let iso = raw.string("timestamp") {
            timestamp = PiCodeISO8601.date(from: iso)
        }

        provider = raw.string("provider")
        model = raw.string("model")
        stopReason = raw.string("stopReason")
        errorMessage = raw.string("errorMessage")
        if raw.object("usage") != nil { usage = PiUsage(json: raw.object("usage")) }
        toolCallId = raw.string("toolCallId")
        toolName = raw.string("toolName")
        isError = raw.bool("isError") ?? false
        command = raw.string("command")
        output = raw.string("output")
        exitCode = raw.int("exitCode")
        cancelled = raw.bool("cancelled") ?? false
        truncated = raw.bool("truncated") ?? false
        fullOutputPath = raw.string("fullOutputPath")
        customType = raw.string("customType")
        display = raw.bool("display") ?? true
        details = raw["details"]
        summary = raw.string("summary") ?? ""
        tokensBefore = raw.int("tokensBefore")
        fromId = raw.string("fromId")

        // `bashExecution` uses `command`/`output` rather than `content`.
        if role == "bashExecution", text.isEmpty, let output {
            text = output
        }
    }

    var isUser: Bool { role == "user" }
    var isAssistant: Bool { role == "assistant" }
    var isToolResult: Bool { role == "toolResult" || role == "tool_result" }

    var textContent: String {
        if role == "bashExecution" || role == "branchSummary" || role == "compactionSummary" {
            return summary.isEmpty ? text : summary
        }
        return text
    }

    var images: [PiContentBlock] { content.filter { $0.kind == .image } }
}

// MARK: - Tool results

struct PiToolResult: Equatable {
    var content: [PiContentBlock] = []
    var details: JSONValue?
    var isError: Bool = false

    init(json: JSONValue?) {
        content = json?.array("content")?.map(PiContentBlock.init(json:)) ?? []
        details = json?["details"]
        isError = json?.bool("isError") ?? false
    }

    var text: String {
        content.map { block -> String in
            switch block.kind {
            case .text: return block.text
            case .image: return "[image]"
            default: return ""
            }
        }.joined()
    }

    var truncation: (truncated: Bool, fullOutputPath: String?)? {
        guard let truncation = details?["truncation"], !truncation.isNull else { return nil }
        return (truncation.bool("truncated") ?? false, truncation.string("fullOutputPath"))
    }
}

// MARK: - Commands and responses

struct RPCResponse: Equatable {
    var id: String?
    var command: String
    var success: Bool
    var error: String?
    var data: JSONValue?

    init(json: JSONValue) {
        id = json.string("id")
        command = json.string("command") ?? "unknown"
        success = json.bool("success") ?? false
        error = json.string("error")
        data = json["data"]
    }
}

/// Outgoing RPC commands. Every case maps to one documented command.
enum RPCCommand {
    case getState
    case getMessages
    case getAvailableModels
    case getAvailableThinkingLevels
    case getCommands
    case getSessionStats
    case getEntries(since: String?)
    case getRuns(since: String?)
    /// The session as a tree of entries. PiCode does not call this: it builds the
    /// tree locally from `get_tree`'s underlying entries (`PiTreeNode.buildTree`),
    /// because Pi walks the whole session here (measured ~32s for 787 entries) and
    /// that stall blocks Pi's request queue. Kept because it is part of the RPC
    /// surface and the smoke tests verify Pi still answers it.
    case getTree
    case getForkMessages
    case getLastAssistantText
    case setModel(provider: String, modelId: String)
    case cycleModel
    case setThinkingLevel(level: String)
    case cycleThinkingLevel
    case setSteeringMode(mode: String)
    case setFollowUpMode(mode: String)
    case setAutoCompaction(enabled: Bool)
    case setAutoRetry(enabled: Bool)
    case setSessionName(name: String)
    case prompt(message: String, images: [PiImagePayload], behavior: StreamingBehavior?)
    case steer(message: String, images: [PiImagePayload])
    case followUp(message: String, images: [PiImagePayload])
    case abort
    case suspend(reason: String?)
    case continueSuspended
    case continueStopped
    case resumeInterrupted(restartLimit: Int?)
    case abandonInterrupted
    case abortRetry
    case abortBash
    case clearQueue
    case newSession(parentSession: String?)
    case switchSession(path: String)
    case fork(entryId: String)
    case navigateTree(entryId: String, summarize: Bool = false)
    case clone
    case compact(customInstructions: String?)
    case exportHTML(outputPath: String?)
    case bash(command: String)
    case getPermissionMode
    case setPermissionMode(mode: PiPermissionMode)
    case getPermissionRules
    case addPermissionRule(bucket: PiPermissionRuleBucket, rule: String, persist: Bool)
    case removePermissionRule(bucket: PiPermissionRuleBucket, rule: String, persist: Bool)

    enum StreamingBehavior: String {
        case steer
        case followUp
    }

    var name: String {
        switch self {
        case .getState: return "get_state"
        case .getMessages: return "get_messages"
        case .getAvailableModels: return "get_available_models"
        case .getAvailableThinkingLevels: return "get_available_thinking_levels"
        case .getCommands: return "get_commands"
        case .getSessionStats: return "get_session_stats"
        case .getEntries: return "get_entries"
        case .getRuns: return "get_runs"
        case .getTree: return "get_tree"
        case .getForkMessages: return "get_fork_messages"
        case .getLastAssistantText: return "get_last_assistant_text"
        case .setModel: return "set_model"
        case .cycleModel: return "cycle_model"
        case .setThinkingLevel: return "set_thinking_level"
        case .cycleThinkingLevel: return "cycle_thinking_level"
        case .setSteeringMode: return "set_steering_mode"
        case .setFollowUpMode: return "set_follow_up_mode"
        case .setAutoCompaction: return "set_auto_compaction"
        case .setAutoRetry: return "set_auto_retry"
        case .setSessionName: return "set_session_name"
        case .prompt: return "prompt"
        case .steer: return "steer"
        case .followUp: return "follow_up"
        case .abort: return "abort"
        case .suspend: return "suspend"
        case .continueSuspended: return "continue_suspended"
        case .continueStopped: return "continue_stopped"
        case .resumeInterrupted: return "resume_interrupted"
        case .abandonInterrupted: return "abandon_interrupted"
        case .abortRetry: return "abort_retry"
        case .abortBash: return "abort_bash"
        case .clearQueue: return "clear_queue"
        case .newSession: return "new_session"
        case .switchSession: return "switch_session"
        case .fork: return "fork"
        case .navigateTree: return "navigate_tree"
        case .clone: return "clone"
        case .compact: return "compact"
        case .exportHTML: return "export_html"
        case .bash: return "bash"
        case .getPermissionMode: return "get_permission_mode"
        case .setPermissionMode: return "set_permission_mode"
        case .getPermissionRules: return "get_permission_rules"
        case .addPermissionRule: return "add_permission_rule"
        case .removePermissionRule: return "remove_permission_rule"
        }
    }

    func json(id: String) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(id), "type": .string(name)]
        switch self {
        case .prompt(let message, let images, let behavior):
            object["message"] = .string(message)
            if !images.isEmpty { object["images"] = .array(images.map(\.json)) }
            if let behavior { object["streamingBehavior"] = .string(behavior.rawValue) }
        case .steer(let message, let images), .followUp(let message, let images):
            object["message"] = .string(message)
            if !images.isEmpty { object["images"] = .array(images.map(\.json)) }
        case .suspend(let reason):
            if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                object["reason"] = .string(reason)
            }
        case .resumeInterrupted(let restartLimit):
            if let restartLimit { object["restartLimit"] = .number(Double(restartLimit)) }
        case .setModel(let provider, let modelId):
            object["provider"] = .string(provider)
            object["modelId"] = .string(modelId)
        case .setThinkingLevel(let level):
            object["level"] = .string(level)
        case .setSteeringMode(let mode):
            object["mode"] = .string(mode)
        case .setFollowUpMode(let mode):
            object["mode"] = .string(mode)
        case .setAutoCompaction(let enabled), .setAutoRetry(let enabled):
            object["enabled"] = .bool(enabled)
        case .setSessionName(let name):
            object["name"] = .string(name)
        case .newSession(let parent):
            if let parent { object["parentSession"] = .string(parent) }
        case .switchSession(let path):
            object["sessionPath"] = .string(path)
        case .fork(let entryId):
            object["entryId"] = .string(entryId)
        case .navigateTree(let entryId, let summarize):
            object["entryId"] = .string(entryId)
            object["summarize"] = .bool(summarize)
        case .compact(let instructions):
            if let instructions { object["customInstructions"] = .string(instructions) }
        case .exportHTML(let outputPath):
            if let outputPath { object["outputPath"] = .string(outputPath) }
        case .bash(let command):
            object["command"] = .string(command)
        case .getEntries(let since), .getRuns(let since):
            if let since { object["since"] = .string(since) }
        case .setPermissionMode(let mode):
            object["mode"] = .string(mode.rawValue)
        case .addPermissionRule(let bucket, let rule, let persist):
            object["bucket"] = .string(bucket.rawValue)
            object["rule"] = .string(rule)
            object["persist"] = .bool(persist)
        case .removePermissionRule(let bucket, let rule, let persist):
            object["bucket"] = .string(bucket.rawValue)
            object["rule"] = .string(rule)
            object["persist"] = .bool(persist)
        default:
            break
        }
        return .object(object)
    }
}

struct PiImagePayload: Equatable {
    var data: String
    var mimeType: String

    var json: JSONValue {
        .object(["type": .string("image"), "data": .string(data), "mimeType": .string(mimeType)])
    }
}

// MARK: - Commands, skills, and prompt templates from `get_commands`

struct PiCommand: Identifiable, Equatable, Hashable {
    enum Source: String {
        case session
        case `extension`
        case prompt
        case skill
        case unknown
    }

    var id: String { "\(source.rawValue):\(name)" }
    var name: String
    var description: String
    var source: Source
    var location: String?
    var path: String?

    init(json: JSONValue) {
        name = json.string("name") ?? ""
        description = json.string("description") ?? ""
        source = Source(rawValue: json.string("source") ?? "") ?? .unknown
        let sourceInfo = json.object("sourceInfo")
        location = json.string("location") ?? sourceInfo?.string("scope")
        path = json.string("path") ?? sourceInfo?.string("path")
    }

    var invocation: String {
        name.hasPrefix("/") ? name : "/" + name
    }

    var sourceLabel: String {
        switch source {
        case .session: return "Session"
        case .`extension`: return "Extension"
        case .prompt: return "Prompt"
        case .skill: return "Skill"
        case .unknown: return "Command"
        }
    }

    var scopeLabel: String? {
        switch location {
        case "user": return "user"
        case "project": return "project"
        case "path": return "path"
        default: return nil
        }
    }
}

// MARK: - Session Runs (`get_runs` & v4 JSONL `kind: "record"`)

enum PiRunOutcome: String, Equatable, Hashable, Sendable {
    case running
    case completed
    case suspended
    case aborted
    case failed
    case declined

    init(raw: String?) {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed": self = .completed
        case "suspended": self = .suspended
        case "aborted": self = .aborted
        case "failed": self = .failed
        case "declined": self = .declined
        default: self = .running
        }
    }

    var isTerminal: Bool {
        self != .running
    }
}

/// Durable execution run reconstructed from `pi-rs` v4 `kind: "record"` lines
/// (`operation_started` / `step_attempt` / `tool_started` / `operation_finished`)
/// or fetched via the `get_runs` RPC command.
struct PiSessionRun: Identifiable, Equatable, Sendable {
    var id: String { runId }
    var runId: String
    var lane: String = "main"
    var kind: String = "run"
    var sourceLeafId: String?
    var startedAt: Date?
    var finishedAt: Date?
    var outcome: PiRunOutcome = .running
    var entryIds: [String] = []
    var toolStartTimes: [String: Date] = [:]

    var duration: TimeInterval? {
        guard let startedAt, let finishedAt, finishedAt >= startedAt else { return nil }
        return finishedAt.timeIntervalSince(startedAt)
    }

    init(
        runId: String,
        lane: String = "main",
        kind: String = "run",
        sourceLeafId: String? = nil,
        startedAt: Date? = nil,
        finishedAt: Date? = nil,
        outcome: PiRunOutcome = .running,
        entryIds: [String] = [],
        toolStartTimes: [String: Date] = [:]
    ) {
        self.runId = runId
        self.lane = lane
        self.kind = kind
        self.sourceLeafId = sourceLeafId
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.outcome = outcome
        self.entryIds = entryIds
        self.toolStartTimes = toolStartTimes
    }

    init?(json: JSONValue) {
        guard let runId = json.string("runId"), !runId.isEmpty else { return nil }
        self.runId = runId
        self.lane = json.string("lane") ?? "main"
        self.kind = json.string("kind") ?? "run"
        self.sourceLeafId = json.string("sourceLeafId")
        self.startedAt = Self.decodeTimestamp(json["startedAt"])
        self.finishedAt = Self.decodeTimestamp(json["finishedAt"])
        self.outcome = PiRunOutcome(raw: json.string("outcome"))
        self.entryIds = json.array("entryIds")?.compactMap(\.stringValue) ?? []
        var toolTimes: [String: Date] = [:]
        if let rawToolTimes = json.object("toolStartTimes")?.objectValue {
            for (callId, rawTs) in rawToolTimes {
                if let date = Self.decodeTimestamp(rawTs) {
                    toolTimes[callId] = date
                }
            }
        }
        self.toolStartTimes = toolTimes
    }

    private static func decodeTimestamp(_ value: JSONValue?) -> Date? {
        guard let value else { return nil }
        if case .number(let millis) = value {
            return Date(timeIntervalSince1970: millis / 1000.0)
        }
        if case .string(let iso) = value {
            return PiCodeISO8601.date(from: iso)
        }
        return nil
    }
}

// MARK: - Session state, stats, and tree

struct PiSuspendReason: Equatable, Hashable, Sendable {
    var kind: String
    var summary: String
    var suspendId: String?

    init(kind: String = "user_paused", summary: String = "Paused", suspendId: String? = nil) {
        self.kind = kind
        self.summary = summary
        self.suspendId = suspendId
    }

    init?(json: JSONValue?) {
        guard let json else { return nil }
        let kind = json.string("kind")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = json.string("summary")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !kind.isEmpty || !summary.isEmpty else { return nil }
        self.kind = kind.isEmpty ? "user_paused" : kind
        self.summary = summary.isEmpty ? "Paused" : summary
        self.suspendId = json.string("suspendId")
    }
}

struct PiPendingRecovery: Equatable, Hashable, Sendable {
    var runId: String
    var phaseType: String
    var unresolvedToolNames: [String]
    var consecutiveRestarts: Int

    init(runId: String, phaseType: String, unresolvedToolNames: [String] = [], consecutiveRestarts: Int = 0) {
        self.runId = runId
        self.phaseType = phaseType
        self.unresolvedToolNames = unresolvedToolNames
        self.consecutiveRestarts = consecutiveRestarts
    }

    init?(json: JSONValue?) {
        guard let json, let runId = json.string("runId"), !runId.isEmpty else { return nil }
        self.runId = runId
        self.phaseType = json.object("phase")?.string("type") ?? "model_step"
        self.unresolvedToolNames = (json.array("unresolvedTools") ?? []).compactMap { tool in
            guard tool.bool("resultExists") != true else { return nil }
            return tool.string("toolName")
        }
        self.consecutiveRestarts = json.int("consecutiveRestarts") ?? 0
    }

    var summaryText: String {
        switch phaseType {
        case "tool_batch":
            if unresolvedToolNames.isEmpty {
                return L10n.string("Interrupted tool batch")
            }
            return L10n.string("Interrupted tools: \(unresolvedToolNames.joined(separator: ", "))")
        case "deferred_poll":
            return L10n.string("Interrupted deferred response")
        case "compaction":
            return L10n.string("Interrupted compaction")
        case "navigation":
            return L10n.string("Interrupted branch summary")
        default:
            return L10n.string("Interrupted model response")
        }
    }
}

struct PiSessionState: Equatable {
    var model: PiModel?
    var thinkingLevel: String?
    var isStreaming = false
    var isCompacting = false
    var isSuspending = false
    var isSuspended = false
    var suspendReason: PiSuspendReason?
    var canContinueStopped = false
    var pendingRecovery: PiPendingRecovery?
    var steeringMode: String = "one-at-a-time"
    var followUpMode: String = "one-at-a-time"
    var sessionFile: String?
    var sessionId: String?
    var sessionName: String?
    var autoCompactionEnabled = true
    var autoRetryEnabled = true
    var messageCount = 0
    var pendingMessageCount = 0
    var permissionMode: PiPermissionMode?
    var permissionRules: PiPermissionRuleSet?
    var supportsPermissions = false
    var supportsEphemeralMCP = false
    var supportsWorkspace = false
    var supportsRuns = false
    var supportsSuspend = false
    var workspace: SessionWorkspaceSnapshot? = nil

    init(json: JSONValue?) {
        model = json?.object("model").flatMap(PiModel.init(json:))
        thinkingLevel = json?.string("thinkingLevel")
        isStreaming = json?.bool("isStreaming") ?? false
        isCompacting = json?.bool("isCompacting") ?? false
        isSuspending = json?.bool("isSuspending") ?? false
        isSuspended = json?.bool("isSuspended") ?? false
        suspendReason = PiSuspendReason(json: json?.object("suspendReason"))
        canContinueStopped = json?.bool("canContinueStopped") ?? false
        pendingRecovery = PiPendingRecovery(json: json?.object("pendingRecovery"))
        steeringMode = json?.string("steeringMode") ?? "one-at-a-time"
        followUpMode = json?.string("followUpMode") ?? "one-at-a-time"
        sessionFile = json?.string("sessionFile")
        sessionId = json?.string("sessionId")
        sessionName = json?.string("sessionName")
        autoCompactionEnabled = json?.bool("autoCompactionEnabled") ?? true
        autoRetryEnabled = json?.bool("autoRetryEnabled") ?? true
        messageCount = json?.int("messageCount") ?? 0
        pendingMessageCount = json?.int("pendingMessageCount") ?? 0
        permissionMode = json?.string("permissionMode").flatMap(PiPermissionMode.init(wireValue:))
        if let rulesJSON = json?.object("permissionRules") {
            permissionRules = PiPermissionRuleSet(json: rulesJSON)
        }
        supportsPermissions = json?.object("capabilities")?.bool("permissions") ?? (permissionMode != nil)
        supportsEphemeralMCP = json?.object("capabilities")?.bool("ephemeralMcp") ?? false
        supportsWorkspace = json?.object("capabilities")?.bool("workspace") ?? false
        supportsRuns = json?.object("capabilities")?.bool("runs") ?? false
        supportsSuspend = json?.object("capabilities")?.bool("suspend") ?? false
        if let wsJSON = json?.object("workspace") {
            workspace = SessionWorkspaceSnapshot.decode(workspaceJSON: wsJSON)
        }
    }
}

struct PiContextUsage: Equatable, Sendable {
    var tokens: Int?
    var contextWindow: Int?
    var percent: Double?

    init(tokens: Int? = nil, contextWindow: Int? = nil, percent: Double? = nil) {
        self.tokens = tokens
        self.contextWindow = contextWindow
        self.percent = percent
    }

    init(json: JSONValue?) {
        tokens = json?.int("tokens")
        contextWindow = json?.int("contextWindow")
        percent = json?.double("percent")
    }
}

enum PiContextCategory: String, Equatable, Hashable, Sendable {
    case systemPrompt
    case systemTools
    case mcpTools
    case skills
    case memoryFiles
    case messages
}

struct PiContextUsageItem: Equatable, Sendable {
    var name: String
    var tokens: Int

    init(name: String, tokens: Int) {
        self.name = name
        self.tokens = tokens
    }

    init(json: JSONValue) {
        name = json.string("name") ?? ""
        tokens = max(0, json.int("tokens") ?? 0)
    }
}

struct PiContextCategoryUsage: Equatable, Sendable {
    var category: PiContextCategory
    var tokens: Int
    var items: [PiContextUsageItem]

    init(category: PiContextCategory, tokens: Int, items: [PiContextUsageItem] = []) {
        self.category = category
        self.tokens = tokens
        self.items = items
    }

    init?(json: JSONValue) {
        guard let rawCategory = json.string("category"),
              let category = PiContextCategory(rawValue: rawCategory) else {
            return nil
        }
        self.category = category
        tokens = max(0, json.int("tokens") ?? 0)
        items = json.array("items")?.map(PiContextUsageItem.init(json:)) ?? []
    }
}

struct PiContextRequestUsage: Equatable, Sendable {
    var model: String
    var estimatedTokens: Int
    var categories: [PiContextCategoryUsage]
    var undeclaredMcpTools: [String]

    init(
        model: String = "",
        estimatedTokens: Int = 0,
        categories: [PiContextCategoryUsage] = [],
        undeclaredMcpTools: [String] = []
    ) {
        self.model = model
        self.estimatedTokens = estimatedTokens
        self.categories = categories
        self.undeclaredMcpTools = undeclaredMcpTools
    }

    init(json: JSONValue?) {
        model = json?.string("model") ?? ""
        estimatedTokens = max(0, json?.int("estimatedTokens") ?? 0)
        categories = json?.array("categories")?.compactMap(PiContextCategoryUsage.init(json:)) ?? []
        undeclaredMcpTools = json?.array("undeclaredMcpTools")?.compactMap(\.stringValue) ?? []
    }
}

struct PiContextBudget: Equatable, Sendable {
    var request: PiContextRequestUsage
    var contextWindow: Int?
    var reserveTokens: Int
    var freeTokens: Int?

    init(
        request: PiContextRequestUsage,
        contextWindow: Int? = nil,
        reserveTokens: Int = 0,
        freeTokens: Int? = nil
    ) {
        self.request = request
        self.contextWindow = contextWindow
        self.reserveTokens = reserveTokens
        self.freeTokens = freeTokens
    }

    init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        guard let requestJSON = json["request"], case .object = requestJSON else { return nil }
        request = PiContextRequestUsage(json: requestJSON)
        contextWindow = json.int("contextWindow").flatMap { $0 > 0 ? $0 : nil }
        reserveTokens = max(0, json.int("reserveTokens") ?? 0)
        freeTokens = json.int("freeTokens").map { max(0, $0) }
    }
}

struct PiSessionStats: Equatable {
    var sessionFile: String?
    var sessionId: String?
    var userMessages = 0
    var assistantMessages = 0
    var toolCalls = 0
    var toolResults = 0
    var totalMessages = 0
    var tokens = PiUsage.zero
    var cost: Double = 0
    var contextUsage: PiContextUsage?
    var contextBudget: PiContextBudget?

    init(json: JSONValue?) {
        sessionFile = json?.string("sessionFile")
        sessionId = json?.string("sessionId")
        userMessages = json?.int("userMessages") ?? 0
        assistantMessages = json?.int("assistantMessages") ?? 0
        toolCalls = json?.int("toolCalls") ?? 0
        toolResults = json?.int("toolResults") ?? 0
        totalMessages = json?.int("totalMessages") ?? 0
        tokens = PiUsage(json: json?.object("tokens"))
        cost = json?.double("cost") ?? 0
        if json?["contextUsage"] != nil { contextUsage = PiContextUsage(json: json?["contextUsage"]) }
        contextBudget = PiContextBudget(json: json?["contextBudget"])
    }
}

struct PiSessionEntry: Identifiable, Equatable {
    var id: String
    var parentId: String?
    var type: String
    var timestamp: Date?
    var message: PiMessage?
    var summary: String?
    var label: String?
    var targetId: String?
    var customType: String?
    var provider: String?
    var modelId: String?
    var thinkingLevel: String?
    var name: String?
    /// Tokens in the branch before a compaction entry, when present.
    var tokensBefore: Int?
    var raw: JSONValue = .null

    init(json: JSONValue) {
        id = json.string("id") ?? UUID().uuidString
        parentId = json.string("parentId")
        type = json.string("type") ?? "unknown"
        // Message entries already store their parsed `PiMessage`; drop the duplicate
        // outer `JSONValue` wrapper to cut long-session entry RAM roughly in half.
        raw = (type == "message") ? .null : json
        if let millis = json.double("timestamp") {
            timestamp = Date(timeIntervalSince1970: millis / 1000.0)
        } else if let iso = json.string("timestamp") {
            timestamp = PiCodeISO8601.date(from: iso)
        }
        if let messageJSON = json.object("message") { message = PiMessage(raw: messageJSON) }
        summary = json.string("summary")
        label = json.string("label")
        targetId = json.string("targetId")
        customType = json.string("customType")
        provider = json.string("provider")
        modelId = json.string("modelId")
        thinkingLevel = json.string("thinkingLevel")
        name = json.string("name")
        tokensBefore = json.int("tokensBefore")
    }

    var systemImage: String {
        switch type {
        case "message":
            switch message?.role {
            case "user": return "user"
            case "assistant": return "magic-wand-01"
            case "toolResult": return "wrench-01"
            case "bashExecution": return "terminal"
            default: return "message-01"
            }
        case "model_change": return "cpu"
        case "thinking_level_change": return "bulb"
        case "compaction": return "shrink"
        case "branch_summary": return "git-branch"
        case "label": return "bookmark-01"
        case "session_info": return "tag"
        default: return "circle"
        }
    }
}

struct PiForkPoint: Identifiable, Equatable {
    var entryId: String
    var text: String

    var id: String { entryId }

    init(json: JSONValue) {
        entryId = json.string("entryId") ?? ""
        text = json.string("text") ?? ""
    }
}

struct PiCompactionResult: Equatable {
    var summary: String
    var firstKeptEntryId: String?
    var tokensBefore: Int?
    var estimatedTokensAfter: Int?
    var usage: PiUsage?

    init(json: JSONValue?) {
        summary = json?.string("summary") ?? ""
        firstKeptEntryId = json?.string("firstKeptEntryId")
        tokensBefore = json?.int("tokensBefore")
        estimatedTokensAfter = json?.int("estimatedTokensAfter")
        if json?["usage"] != nil { usage = PiUsage(json: json?["usage"]) }
    }
}

// MARK: - Extension UI

struct ExtensionUIRequest: Identifiable, Equatable {
    enum Method: Equatable {
        case select
        case confirm
        case input
        case editor
        case notify
        case setStatus
        case setWidget
        case setTitle
        case setEditorText
        case unsupported(String)
    }

    var id: String
    var method: Method
    var title: String?
    var message: String?
    var options: [String]
    var placeholder: String?
    var prefill: String?
    var timeout: Double?
    var notifyType: String?
    var statusKey: String?
    var statusText: String?
    var widgetKey: String?
    var widgetLines: [String]?
    var widgetPlacement: String?
    var text: String?
    var raw: JSONValue

    var isDialog: Bool {
        switch method {
        case .select, .confirm, .input, .editor: return true
        default: return false
        }
    }

    /// Pi sends this in **milliseconds** (`docs/rpc.md`); everything in PiCode
    /// measures time in seconds, so convert once here rather than at each use.
    var timeoutSeconds: TimeInterval? {
        guard let timeout else { return nil }
        return timeout / 1000
    }

    init(json: JSONValue) {
        id = json.string("id") ?? UUID().uuidString
        raw = json
        let rawMethod = json.string("method") ?? "unknown"
        switch rawMethod {
        case "select": method = .select
        case "confirm": method = .confirm
        case "input": method = .input
        case "editor": method = .editor
        case "notify": method = .notify
        case "setStatus": method = .setStatus
        case "setWidget": method = .setWidget
        case "setTitle": method = .setTitle
        case "set_editor_text": method = .setEditorText
        default: method = .unsupported(rawMethod)
        }
        methodName = rawMethod
        title = json.string("title")
        message = json.string("message")
        options = json.array("options")?.compactMap(\.stringValue) ?? []
        placeholder = json.string("placeholder")
        prefill = json.string("prefill")
        timeout = json.double("timeout")
        notifyType = json.string("notifyType")
        statusKey = json.string("statusKey")
        statusText = json.string("statusText")
        widgetKey = json.string("widgetKey")
        widgetLines = json.array("widgetLines")?.compactMap(\.stringValue)
        widgetPlacement = json.string("widgetPlacement")
        text = json.string("text")
    }

    /// Raw method name, kept for diagnostics and compatibility cards.
    var methodName: String = "unknown"

    func valueResponse(_ value: String) -> JSONValue {
        .object(["type": .string("extension_ui_response"), "id": .string(id), "value": .string(value)])
    }

    func confirmResponse(_ confirmed: Bool) -> JSONValue {
        .object(["type": .string("extension_ui_response"), "id": .string(id), "confirmed": .bool(confirmed)])
    }

    func cancelResponse() -> JSONValue {
        .object(["type": .string("extension_ui_response"), "id": .string(id), "cancelled": .bool(true)])
    }
}

/// TUI-only extension surfaces that RPC cannot render. Surfaced as explicit
/// compatibility cards rather than silently ignored.
struct ExtensionCompatibilityNotice: Identifiable, Equatable {
    var id = UUID()
    var surface: String
    var detail: String
}

// MARK: - Date helpers

enum PiCodeISO8601 {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    static func date(from string: String) -> Date? {
        (try? fractional.parse(string)) ?? (try? wholeSeconds.parse(string))
    }

    static func string(from date: Date) -> String {
        fractional.format(date)
    }
}

extension String {
    /// Collapses newlines for compact list rows.
    func oneLinePreview(limit: Int = 120) -> String {
        // Reads only as far as the preview needs. The sidebar asks for a chat's
        // title on every redraw, and a first prompt can be a pasted file: the
        // whole string used to be split and rejoined each time.
        var collapsed = ""
        var lineStart = startIndex
        while lineStart < endIndex, collapsed.count <= limit {
            let lineEnd = self[lineStart...].firstIndex(where: \.isNewline) ?? endIndex
            if let first = self[lineStart..<lineEnd].firstIndex(where: { !$0.isWhitespace }) {
                let budget = limit + 1 - collapsed.count
                let cut = index(first, offsetBy: budget, limitedBy: lineEnd) ?? lineEnd
                var piece = self[first..<cut]
                // A line is trimmed at its end; a cut line only when nothing but
                // whitespace was cut off (the scan stops at the first letter).
                if cut == lineEnd || !self[cut..<lineEnd].contains(where: { !$0.isWhitespace }) {
                    while let last = piece.last, last.isWhitespace { piece = piece.dropLast() }
                }
                if !collapsed.isEmpty { collapsed += " " }
                collapsed += piece
            }
            lineStart = lineEnd < endIndex ? index(after: lineEnd) : endIndex
        }
        if collapsed.count <= limit { return collapsed }
        let index = collapsed.index(collapsed.startIndex, offsetBy: limit)
        return String(collapsed[..<index]) + "…"
    }
}
