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

public struct PiModel: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var provider: String
    public var api: String?
    public var baseURL: String?
    public var reasoning: Bool
    public var thinkingEfforts: [String]
    public var input: [String]
    public var contextWindow: Int?
    public var maxTokens: Int?

    public init(
        id: String,
        name: String,
        provider: String,
        api: String? = nil,
        baseURL: String? = nil,
        reasoning: Bool,
        thinkingEfforts: [String],
        input: [String],
        contextWindow: Int? = nil,
        maxTokens: Int? = nil
    ) {
        self.id = id
        self.name = name
        self.provider = provider
        self.api = api
        self.baseURL = baseURL
        self.reasoning = reasoning
        self.thinkingEfforts = thinkingEfforts
        self.input = input
        self.contextWindow = contextWindow
        self.maxTokens = maxTokens
    }

    public init?(json: JSONValue) {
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

    public var qualifiedID: String { "\(provider)/\(id)" }

    public var supportsImages: Bool { input.contains("image") }

    public var displayName: String {
        name.isEmpty ? id : name
    }
}

// MARK: - Usage

public struct PiUsage: Equatable, Sendable {
    public var input: Int = 0
    public var output: Int = 0
    public var cacheRead: Int = 0
    public var cacheWrite: Int = 0
    public var totalTokens: Int = 0
    public var cost: Double = 0

    public init(json: JSONValue?) {
        input = json?.int("input") ?? 0
        output = json?.int("output") ?? 0
        cacheRead = json?.int("cacheRead") ?? 0
        cacheWrite = json?.int("cacheWrite") ?? 0
        totalTokens = json?.int("totalTokens") ?? (input + output + cacheRead + cacheWrite)
        cost = json?.object("cost")?.double("total") ?? json?.double("cost") ?? 0
    }

    public static let zero = PiUsage(json: nil)

    public var isEmpty: Bool { totalTokens == 0 && cost == 0 }
}

// MARK: - Content

/// Optional semantic phase attached to OpenAI Responses API text blocks via
/// `textSignature` (`{"v":1,"id":"...","phase":"commentary"|"final_answer"}`)
/// or a direct `phase` field.
public enum AssistantMessagePhase: String, Equatable, Hashable, Sendable {
    case commentary
    case finalAnswer = "final_answer"

    public init?(rawPhase: String?) {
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

    public static func parse(fromContentBlock json: JSONValue) -> AssistantMessagePhase? {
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

public struct PiContentBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case text
        case thinking
        case image
        case toolCall
        case unknown(String)
    }

    public var kind: Kind
    public var text: String = ""
    /// Optional Responses API semantic phase (`commentary` vs `final_answer`).
    public var messagePhase: AssistantMessagePhase?
    /// Thinking/reasoning text, when the provider exposes it.
    public var thinking: String = ""
    public var imageMimeType: String?
    public var imageData: String?
    public var toolCallId: String?
    public var toolName: String?
    public var toolArguments: JSONValue?
    public var raw: JSONValue = .null

    public init(json: JSONValue) {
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

    public var isText: Bool { kind == .text }
    public var isThinking: Bool { kind == .thinking }
    public var isToolCall: Bool { kind == .toolCall }
}

// MARK: - Messages

/// A single `AgentMessage` as delivered by `get_messages`, events, or session
/// entries. Pi's message union is open ended, so this type keeps the raw payload
/// while exposing typed accessors for the roles PiCode renders.
public struct PiMessage: Equatable, Sendable {
    public var role: String
    public var raw: JSONValue

    public var content: [PiContentBlock] = []
    public var text: String = ""
    public var timestamp: Date?
    public var provider: String?
    public var model: String?
    public var stopReason: String?
    public var errorMessage: String?
    public var usage: PiUsage?
    public var toolCallId: String?
    public var toolName: String?
    public var isError: Bool = false
    /// `bashExecution` messages and RPC bash results.
    public var command: String?
    public var output: String?
    public var exitCode: Int?
    public var cancelled: Bool = false
    public var truncated: Bool = false
    public var fullOutputPath: String?
    /// `custom` / `custom_message` extension payloads.
    public var customType: String?
    public var display: Bool = true
    public var details: JSONValue?
    /// `compactionSummary` / `branchSummary`.
    public var summary: String = ""
    public var tokensBefore: Int?
    public var fromId: String?
    /// Optional durable `pi-rs` run id stamped from live RPC events (`message_end` / `agent_end`).
    public var runId: String?

    public init(raw: JSONValue) {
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

    public var isUser: Bool { role == "user" }
    public var isAssistant: Bool { role == "assistant" }
    public var isToolResult: Bool { role == "toolResult" || role == "tool_result" }

    public var textContent: String {
        if role == "bashExecution" || role == "branchSummary" || role == "compactionSummary" {
            return summary.isEmpty ? text : summary
        }
        return text
    }

    public var images: [PiContentBlock] { content.filter { $0.kind == .image } }
}

// MARK: - Tool results

public struct PiToolResult: Equatable, Sendable {
    public var content: [PiContentBlock] = []
    public var details: JSONValue?
    public var isError: Bool = false

    public init(json: JSONValue?) {
        content = json?.array("content")?.map(PiContentBlock.init(json:)) ?? []
        details = json?["details"]
        isError = json?.bool("isError") ?? false
    }

    public var text: String {
        content.map { block -> String in
            switch block.kind {
            case .text: return block.text
            case .image: return "[image]"
            default: return ""
            }
        }.joined()
    }

    public var truncation: (truncated: Bool, fullOutputPath: String?)? {
        guard let truncation = details?["truncation"], !truncation.isNull else { return nil }
        return (truncation.bool("truncated") ?? false, truncation.string("fullOutputPath"))
    }
}

// MARK: - Commands and responses

public struct RPCResponse: Equatable, Sendable {
    public var id: String?
    public var command: String
    public var success: Bool
    public var error: String?
    public var data: JSONValue?

    public init(json: JSONValue) {
        id = json.string("id")
        command = json.string("command") ?? "unknown"
        success = json.bool("success") ?? false
        error = json.string("error")
        data = json["data"]
    }
}

/// Outgoing RPC commands. Every case maps to one documented command.
public enum RPCCommand: Sendable {
    case getState
    case getMessages
    case getAvailableModels
    case getAvailableThinkingLevels
    case getCommands
    case getSessionStats
    case getSessionInspect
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
    case prompt(message: String, images: [PiImagePayload], blobIds: [String] = [], behavior: StreamingBehavior?)
    case steer(message: String, images: [PiImagePayload], blobIds: [String] = [])
    case followUp(message: String, images: [PiImagePayload], blobIds: [String] = [])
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

    public enum StreamingBehavior: String, Sendable {
        case steer
        case followUp
    }

    public var name: String {
        switch self {
        case .getState: return "get_state"
        case .getMessages: return "get_messages"
        case .getAvailableModels: return "get_available_models"
        case .getAvailableThinkingLevels: return "get_available_thinking_levels"
        case .getCommands: return "get_commands"
        case .getSessionStats: return "get_session_stats"
        case .getSessionInspect: return "get_session_inspect"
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

    public func json(id: String) -> JSONValue {
        var object: [String: JSONValue] = ["id": .string(id), "type": .string(name)]
        switch self {
        case .prompt(let message, let images, let blobIds, let behavior):
            object["message"] = .string(message)
            if !images.isEmpty { object["images"] = .array(images.map(\.json)) }
            if !blobIds.isEmpty { object["blobIds"] = .array(blobIds.map(JSONValue.string)) }
            if let behavior { object["streamingBehavior"] = .string(behavior.rawValue) }
        case .steer(let message, let images, let blobIds), .followUp(let message, let images, let blobIds):
            object["message"] = .string(message)
            if !images.isEmpty { object["images"] = .array(images.map(\.json)) }
            if !blobIds.isEmpty { object["blobIds"] = .array(blobIds.map(JSONValue.string)) }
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

public struct PiImagePayload: Equatable, Sendable {
    public var data: String
    public var mimeType: String

    public init(data: String, mimeType: String) {
        self.data = data
        self.mimeType = mimeType
    }

    public var json: JSONValue {
        .object(["type": .string("image"), "data": .string(data), "mimeType": .string(mimeType)])
    }
}

// MARK: - Commands, skills, and prompt templates from `get_commands`

public struct PiCommand: Identifiable, Equatable, Hashable, Sendable {
    public enum Source: String, Sendable {
        case session
        case `extension`
        case prompt
        case skill
        case unknown
    }

    public var id: String { "\(source.rawValue):\(name)" }
    public var name: String
    public var description: String
    public var source: Source
    public var location: String?
    public var path: String?

    public init(json: JSONValue) {
        name = json.string("name") ?? ""
        description = json.string("description") ?? ""
        source = Source(rawValue: json.string("source") ?? "") ?? .unknown
        let sourceInfo = json.object("sourceInfo")
        location = json.string("location") ?? sourceInfo?.string("scope")
        path = json.string("path") ?? sourceInfo?.string("path")
    }

    public var invocation: String {
        name.hasPrefix("/") ? name : "/" + name
    }

    public var sourceLabel: String {
        switch source {
        case .session: return "Session"
        case .`extension`: return "Extension"
        case .prompt: return "Prompt"
        case .skill: return "Skill"
        case .unknown: return "Command"
        }
    }

    public var scopeLabel: String? {
        switch location {
        case "user": return "user"
        case "project": return "project"
        case "path": return "path"
        default: return nil
        }
    }
}

// MARK: - Session Runs (`get_runs` & v4 JSONL `kind: "record"`)

public enum PiRunOutcome: String, Equatable, Hashable, Sendable {
    case running
    case completed
    case suspended
    case aborted
    case failed
    case declined

    public init(raw: String?) {
        switch (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
        case "completed": self = .completed
        case "suspended": self = .suspended
        case "aborted": self = .aborted
        case "failed": self = .failed
        case "declined": self = .declined
        default: self = .running
        }
    }

    public var isTerminal: Bool {
        self != .running
    }
}

/// Durable execution run reconstructed from `pi-rs` v4 `kind: "record"` lines
/// (`operation_started` / `step_attempt` / `tool_started` / `operation_finished`)
/// or fetched via the `get_runs` RPC command.
public struct PiSessionRun: Identifiable, Equatable, Sendable {
    public var id: String { runId }
    public var runId: String
    public var lane: String = "main"
    public var kind: String = "run"
    public var sourceLeafId: String?
    public var startedAt: Date?
    public var finishedAt: Date?
    public var outcome: PiRunOutcome = .running
    public var entryIds: [String] = []
    public var toolStartTimes: [String: Date] = [:]

    public var duration: TimeInterval? {
        guard let startedAt, let finishedAt, finishedAt >= startedAt else { return nil }
        return finishedAt.timeIntervalSince(startedAt)
    }

    public init(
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

    public init?(json: JSONValue) {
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

public struct PiSuspendReason: Equatable, Hashable, Sendable {
    public var kind: String
    public var summary: String
    public var suspendId: String?

    public init(kind: String = "user_paused", summary: String = "Paused", suspendId: String? = nil) {
        self.kind = kind
        self.summary = summary
        self.suspendId = suspendId
    }

    public init?(json: JSONValue?) {
        guard let json else { return nil }
        let kind = json.string("kind")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = json.string("summary")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !kind.isEmpty || !summary.isEmpty else { return nil }
        self.kind = kind.isEmpty ? "user_paused" : kind
        self.summary = summary.isEmpty ? "Paused" : summary
        self.suspendId = json.string("suspendId")
    }
}

public struct PiPendingRecovery: Equatable, Hashable, Sendable {
    public var runId: String
    public var phaseType: String
    public var unresolvedToolNames: [String]
    public var consecutiveRestarts: Int

    public init(runId: String, phaseType: String, unresolvedToolNames: [String] = [], consecutiveRestarts: Int = 0) {
        self.runId = runId
        self.phaseType = phaseType
        self.unresolvedToolNames = unresolvedToolNames
        self.consecutiveRestarts = consecutiveRestarts
    }

    public init?(json: JSONValue?) {
        guard let json, let runId = json.string("runId"), !runId.isEmpty else { return nil }
        self.runId = runId
        self.phaseType = json.object("phase")?.string("type") ?? "model_step"
        self.unresolvedToolNames = (json.array("unresolvedTools") ?? []).compactMap { tool in
            guard tool.bool("resultExists") != true else { return nil }
            return tool.string("toolName")
        }
        self.consecutiveRestarts = json.int("consecutiveRestarts") ?? 0
    }

    public var summaryText: String {
        switch phaseType {
        case "tool_batch":
            if unresolvedToolNames.isEmpty {
                return PieCoreL10n.string("Interrupted tool batch")
            }
            return PieCoreL10n.string("Interrupted tools: \(unresolvedToolNames.joined(separator: ", "))")
        case "deferred_poll":
            return PieCoreL10n.string("Interrupted deferred response")
        case "compaction":
            return PieCoreL10n.string("Interrupted compaction")
        case "navigation":
            return PieCoreL10n.string("Interrupted branch summary")
        default:
            return PieCoreL10n.string("Interrupted model response")
        }
    }
}

public struct PiSessionState: Equatable, Sendable {
    public var model: PiModel?
    public var thinkingLevel: String?
    public var isStreaming = false
    public var isCompacting = false
    public var isSuspending = false
    public var isSuspended = false
    public var suspendReason: PiSuspendReason?
    public var canContinueStopped = false
    public var pendingRecovery: PiPendingRecovery?
    public var steeringMode: String = "one-at-a-time"
    public var followUpMode: String = "one-at-a-time"
    public var sessionFile: String?
    public var sessionId: String?
    public var sessionName: String?
    public var autoCompactionEnabled = true
    public var autoRetryEnabled = true
    public var messageCount = 0
    public var pendingMessageCount = 0
    public var permissionMode: PiPermissionMode?
    public var permissionRules: PiPermissionRuleSet?
    public var supportsPermissions = false
    public var supportsEphemeralMCP = false
    public var supportsWorkspace = false
    public var supportsRuns = false
    public var supportsSuspend = false
    public var supportsSessionInspect = false
    public var workspace: SessionWorkspaceSnapshot? = nil

    public init(json: JSONValue?) {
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
        supportsSessionInspect = json?.object("capabilities")?.bool("sessionInspect") ?? false
        if let wsJSON = json?.object("workspace") {
            workspace = SessionWorkspaceSnapshot.decode(workspaceJSON: wsJSON)
        }
    }
}

public struct PiContextUsage: Equatable, Sendable {
    public var tokens: Int?
    public var contextWindow: Int?
    public var percent: Double?

    public init(tokens: Int? = nil, contextWindow: Int? = nil, percent: Double? = nil) {
        self.tokens = tokens
        self.contextWindow = contextWindow
        self.percent = percent
    }

    public init(json: JSONValue?) {
        tokens = json?.int("tokens")
        contextWindow = json?.int("contextWindow")
        percent = json?.double("percent")
    }
}

public enum PiContextCategory: String, Equatable, Hashable, Sendable {
    case systemPrompt
    case systemTools
    case mcpTools
    case skills
    case memoryFiles
    case messages
}

public struct PiContextUsageItem: Equatable, Sendable {
    public var name: String
    public var tokens: Int

    public init(name: String, tokens: Int) {
        self.name = name
        self.tokens = tokens
    }

    public init(json: JSONValue) {
        name = json.string("name") ?? ""
        tokens = max(0, json.int("tokens") ?? 0)
    }
}

public struct PiContextCategoryUsage: Equatable, Sendable {
    public var category: PiContextCategory
    public var tokens: Int
    public var items: [PiContextUsageItem]

    public init(category: PiContextCategory, tokens: Int, items: [PiContextUsageItem] = []) {
        self.category = category
        self.tokens = tokens
        self.items = items
    }

    public init?(json: JSONValue) {
        guard let rawCategory = json.string("category"),
              let category = PiContextCategory(rawValue: rawCategory) else {
            return nil
        }
        self.category = category
        tokens = max(0, json.int("tokens") ?? 0)
        items = json.array("items")?.map(PiContextUsageItem.init(json:)) ?? []
    }
}

public struct PiContextRequestUsage: Equatable, Sendable {
    public var model: String
    public var estimatedTokens: Int
    public var categories: [PiContextCategoryUsage]
    public var undeclaredMcpTools: [String]

    public init(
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

    public init(json: JSONValue?) {
        model = json?.string("model") ?? ""
        estimatedTokens = max(0, json?.int("estimatedTokens") ?? 0)
        categories = json?.array("categories")?.compactMap(PiContextCategoryUsage.init(json:)) ?? []
        undeclaredMcpTools = json?.array("undeclaredMcpTools")?.compactMap(\.stringValue) ?? []
    }
}

public struct PiContextBudget: Equatable, Sendable {
    public var request: PiContextRequestUsage
    public var contextWindow: Int?
    public var reserveTokens: Int
    public var freeTokens: Int?

    public init(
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

    public init?(json: JSONValue?) {
        guard let json, case .object = json else { return nil }
        guard let requestJSON = json["request"], case .object = requestJSON else { return nil }
        request = PiContextRequestUsage(json: requestJSON)
        contextWindow = json.int("contextWindow").flatMap { $0 > 0 ? $0 : nil }
        reserveTokens = max(0, json.int("reserveTokens") ?? 0)
        freeTokens = json.int("freeTokens").map { max(0, $0) }
    }
}

public struct PiSessionStats: Equatable, Sendable {
    public var sessionFile: String?
    public var sessionId: String?
    public var userMessages = 0
    public var assistantMessages = 0
    public var toolCalls = 0
    public var toolResults = 0
    public var totalMessages = 0
    public var tokens = PiUsage.zero
    public var cost: Double = 0
    public var contextUsage: PiContextUsage?
    public var contextBudget: PiContextBudget?

    public init(json: JSONValue?) {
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

public struct PiSessionEntry: Identifiable, Equatable, Sendable {
    public var id: String
    public var parentId: String?
    public var type: String
    public var timestamp: Date?
    public var message: PiMessage?
    public var summary: String?
    public var label: String?
    public var targetId: String?
    public var customType: String?
    public var provider: String?
    public var modelId: String?
    public var thinkingLevel: String?
    public var name: String?
    /// Tokens in the branch before a compaction entry, when present.
    public var tokensBefore: Int?
    public var raw: JSONValue = .null

    public init(json: JSONValue) {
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

    public var systemImage: String {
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

public struct PiForkPoint: Identifiable, Equatable, Sendable {
    public var entryId: String
    public var text: String

    public var id: String { entryId }

    public init(json: JSONValue) {
        entryId = json.string("entryId") ?? ""
        text = json.string("text") ?? ""
    }
}

public struct PiCompactionResult: Equatable, Sendable {
    public var summary: String
    public var firstKeptEntryId: String?
    public var tokensBefore: Int?
    public var estimatedTokensAfter: Int?
    public var usage: PiUsage?

    public init(json: JSONValue?) {
        summary = json?.string("summary") ?? ""
        firstKeptEntryId = json?.string("firstKeptEntryId")
        tokensBefore = json?.int("tokensBefore")
        estimatedTokensAfter = json?.int("estimatedTokensAfter")
        if json?["usage"] != nil { usage = PiUsage(json: json?["usage"]) }
    }
}

// MARK: - Extension UI

public struct ExtensionUIRequest: Identifiable, Equatable, Sendable {
    public enum Method: Equatable, Sendable {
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

    public var id: String
    public var method: Method
    public var title: String?
    public var message: String?
    public var options: [String]
    public var placeholder: String?
    public var prefill: String?
    public var timeout: Double?
    public var notifyType: String?
    public var statusKey: String?
    public var statusText: String?
    public var widgetKey: String?
    public var widgetLines: [String]?
    public var widgetPlacement: String?
    public var text: String?
    public var raw: JSONValue

    public var isDialog: Bool {
        switch method {
        case .select, .confirm, .input, .editor: return true
        default: return false
        }
    }

    /// Pi sends this in **milliseconds** (`docs/rpc.md`); everything in PiCode
    /// measures time in seconds, so convert once here rather than at each use.
    public var timeoutSeconds: TimeInterval? {
        guard let timeout else { return nil }
        return timeout / 1000
    }

    public init(json: JSONValue) {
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
    public var methodName: String = "unknown"

    public func valueResponse(_ value: String) -> JSONValue {
        .object(["type": .string("extension_ui_response"), "id": .string(id), "value": .string(value)])
    }

    public func confirmResponse(_ confirmed: Bool) -> JSONValue {
        .object(["type": .string("extension_ui_response"), "id": .string(id), "confirmed": .bool(confirmed)])
    }

    public func cancelResponse() -> JSONValue {
        .object(["type": .string("extension_ui_response"), "id": .string(id), "cancelled": .bool(true)])
    }
}

/// TUI-only extension surfaces that RPC cannot render. Surfaced as explicit
/// compatibility cards rather than silently ignored.
public struct ExtensionCompatibilityNotice: Identifiable, Equatable, Sendable {
    public var id = UUID()
    public var surface: String
    public var detail: String

    public init(
        id: UUID = UUID(),
        surface: String,
        detail: String
    ) {
        self.id = id
        self.surface = surface
        self.detail = detail
    }
}

// MARK: - Date helpers

public enum PiCodeISO8601 {
    private static let fractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let wholeSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    public static func date(from string: String) -> Date? {
        (try? fractional.parse(string)) ?? (try? wholeSeconds.parse(string))
    }

    public static func string(from date: Date) -> String {
        fractional.format(date)
    }
}

extension String {
    /// Collapses newlines for compact list rows.
    public func oneLinePreview(limit: Int = 120) -> String {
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
