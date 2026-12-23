//
//  RemoteTranscriptReducer.swift
//  PieCore
//
//  Cross-platform deterministic transcript reducer for remote `pi-daemon`
//  sessions (both `InteractiveProfile` pi-rpc events and `BackgroundProfile`
//  daemon events), plus multi-device permission / extension UI synchronization.
//

import Foundation

public enum RemotePermissionDecision: Equatable, Sendable {
    case allowOnce
    case allowSession
    case allowAlways(rule: String?)
    case reject(reason: String?)

    public func wirePayload(requestID: String) -> RemoteJSONValue {
        var obj: [String: RemoteJSONValue] = [
            "type": .string("permission_response"),
            "id": .string(requestID),
        ]
        switch self {
        case .allowOnce:
            obj["decision"] = .string("allow_once")
        case .allowSession:
            obj["decision"] = .string("allow_session")
        case .allowAlways(let rule):
            obj["decision"] = .string("allow_always")
            if let rule = rule?.trimmingCharacters(in: .whitespacesAndNewlines), !rule.isEmpty {
                obj["rule"] = .string(rule)
            }
        case .reject(let reason):
            obj["decision"] = .string("reject")
            if let reason = reason?.trimmingCharacters(in: .whitespacesAndNewlines), !reason.isEmpty {
                obj["reason"] = .string(reason)
            }
        }
        return .object(obj)
    }
}

public struct RemotePermissionPrompt: Identifiable, Equatable, Sendable {
    public var id: String
    public var toolCallID: String
    public var toolName: String
    public var summary: String
    public var risk: String
    public var mode: String
    public var suggestedRule: String?
    public var primaryDetail: String?
    public var formattedArgs: String?
    public var isSubagent: Bool

    public init?(json: RemoteJSONValue) {
        guard let id = json.string("id"), !id.isEmpty else { return nil }
        self.id = id
        self.toolCallID = json.string("toolCallId") ?? ""
        self.toolName = json.string("toolName") ?? "tool"
        let rawSummary = json.string("summary")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.summary = rawSummary.isEmpty ? self.toolName : rawSummary
        self.risk = json.string("risk") ?? "medium"
        self.mode = json.string("mode") ?? "default"
        let rule = json.string("suggestedRule")?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.suggestedRule = (rule?.isEmpty == false) ? rule : nil
        self.isSubagent = json.bool("isSubagent") ?? false

        let args = json["args"]
        if let command = args?.string("command") ?? args?.string("cmd"), !command.isEmpty {
            self.primaryDetail = command
        } else if let path = args?.string("path") ?? args?.string("file_path") ?? args?.string("filePath"), !path.isEmpty {
            self.primaryDetail = path
        } else if let url = args?.string("url"), !url.isEmpty {
            self.primaryDetail = url
        } else {
            self.primaryDetail = nil
        }

        if let args, args != .null,
           let data = try? args.encodedData(prettyPrinted: true),
           let text = String(data: data, encoding: .utf8),
           text != "{}" && text != "null" {
            self.formattedArgs = text
        } else {
            self.formattedArgs = nil
        }
    }
}

public struct RemoteExtensionUIPrompt: Identifiable, Equatable, Sendable {
    public var id: String
    public var method: String
    public var title: String
    public var message: String?
    public var placeholder: String?
    public var options: [String]

    public init?(json: RemoteJSONValue) {
        guard let id = json.string("id"), !id.isEmpty else { return nil }
        let method = json.string("method") ?? ""
        // Non-dialog fire-and-forget methods (notify/setStatus/setTitle) are ignored here.
        guard ["select", "confirm", "input", "editor"].contains(method) else { return nil }
        self.id = id
        self.method = method
        self.title = json.string("title") ?? "Action Required"
        self.message = json.string("message")
        self.placeholder = json.string("placeholder")
        self.options = json.array("options")?.compactMap(\.stringValue) ?? []
    }
}

public struct RemoteToolCallRecord: Identifiable, Equatable, Sendable {
    public enum Status: String, Equatable, Sendable {
        case running
        case completed
        case failed
    }

    public var id: String
    public var name: String
    public var argumentsPreview: String
    public var outputText: String
    public var status: Status
    public var durationMs: Double?

    public init(
        id: String,
        name: String,
        argumentsPreview: String = "",
        outputText: String = "",
        status: Status = .running,
        durationMs: Double? = nil
    ) {
        self.id = id
        self.name = name
        self.argumentsPreview = argumentsPreview
        self.outputText = outputText
        self.status = status
        self.durationMs = durationMs
    }
}

public struct RemoteTranscriptMessage: Identifiable, Equatable, Sendable {
    public enum Role: String, Equatable, Sendable {
        case user
        case assistant
        case system
    }

    public var id: String
    public var role: Role
    public var text: String
    public var thinking: String
    public var toolCalls: [RemoteToolCallRecord]
    public var isStreaming: Bool
    public var isError: Bool
    public var timestamp: Date
    public var completedAt: Date?

    public init(
        id: String = UUID().uuidString,
        role: Role,
        text: String = "",
        thinking: String = "",
        toolCalls: [RemoteToolCallRecord] = [],
        isStreaming: Bool = false,
        isError: Bool = false,
        timestamp: Date = Date(),
        completedAt: Date? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.thinking = thinking
        self.toolCalls = toolCalls
        self.isStreaming = isStreaming
        self.isError = isError
        self.timestamp = timestamp
        self.completedAt = completedAt
    }
}

public struct RemoteSuspendReason: Equatable, Sendable {
    public var kind: String
    public var summary: String
    public var suspendID: String?

    public init(kind: String = "user_paused", summary: String = "Paused", suspendID: String? = nil) {
        self.kind = kind
        self.summary = summary
        self.suspendID = suspendID
    }

    public init?(json: RemoteJSONValue) {
        let kind = json.string("kind")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let summary = json.string("summary")?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !kind.isEmpty || !summary.isEmpty else { return nil }
        self.kind = kind.isEmpty ? "user_paused" : kind
        self.summary = summary.isEmpty ? "Paused" : summary
        self.suspendID = json.string("suspendId")
    }
}

public struct RemotePendingRecovery: Equatable, Sendable {
    public var runID: String
    public var phaseType: String
    public var unresolvedToolNames: [String]

    public init(runID: String, phaseType: String, unresolvedToolNames: [String] = []) {
        self.runID = runID
        self.phaseType = phaseType
        self.unresolvedToolNames = unresolvedToolNames
    }

    public init?(json: RemoteJSONValue) {
        guard let runID = json.string("runId"), !runID.isEmpty else { return nil }
        self.runID = runID
        self.phaseType = json["phase"]?.string("type") ?? "model_step"
        self.unresolvedToolNames = (json.array("unresolvedTools") ?? []).compactMap { tool in
            guard tool.bool("resultExists") != true else { return nil }
            return tool.string("toolName")
        }
    }

    public var summaryText: String {
        switch phaseType {
        case "tool_batch":
            if unresolvedToolNames.isEmpty {
                return "Interrupted tool batch"
            }
            return "Interrupted tools: \(unresolvedToolNames.joined(separator: ", "))"
        case "deferred_poll":
            return "Interrupted deferred response"
        case "compaction":
            return "Interrupted compaction"
        case "navigation":
            return "Interrupted branch summary"
        default:
            return "Interrupted model response"
        }
    }
}

/// Complete, pure-value state of one remote session's transcript & metadata.
public struct RemoteTranscriptState: Equatable, Sendable {
    public var profile: RemoteSessionProfile = .interactive
    public var sessionTitle: String?
    public var cwd: String = ""
    public var modelLabel: String?
    public var thinkingLevel: String = "off"
    public var permissionMode: String = "default"
    public var isStreaming: Bool = false
    public var isSuspending: Bool = false
    public var isSuspended: Bool = false
    public var suspendReason: RemoteSuspendReason?
    public var canContinueStopped: Bool = false
    public var pendingRecovery: RemotePendingRecovery?
    public var supportsSuspend: Bool = false
    public var messages: [RemoteTranscriptMessage] = []
    public var pendingPermissions: [RemotePermissionPrompt] = []
    public var pendingExtensionUI: [RemoteExtensionUIPrompt] = []
    public var steeringQueue: [String] = []
    public var followUpQueue: [String] = []
    public var lastError: String?
    public var lastEpoch: UInt64 = 0
    public var lastSeq: UInt64 = 0

    public init() {}

    /// Display title matching desktop Pie: explicit session name if set, otherwise
    /// a cleaned single-line preview of the first user message.
    public var derivedTitle: String? {
        if let explicit = sessionTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        for message in messages where message.role == .user {
            if let preview = RemoteTranscriptReducer.cleanPromptPreview(message.text, limit: 80) {
                return preview
            }
        }
        return nil
    }
}

/// Pure, side-effect-free reducer converting `pi-daemon` snapshots and streaming
/// events into `RemoteTranscriptState`.
public enum RemoteTranscriptReducer {
    public static func applySnapshot(
        state: inout RemoteTranscriptState,
        profile: RemoteSessionProfile,
        epoch: UInt64,
        seq: UInt64,
        snapshot: RemoteJSONValue
    ) {
        state.profile = profile
        state.lastEpoch = epoch
        state.lastSeq = seq
        state.lastError = nil

        if let cwd = snapshot.string("cwd"), !cwd.isEmpty {
            state.cwd = cwd
        }

        if let rpcState = snapshot["state"] {
            applySessionStateObject(state: &state, rpcState: rpcState)
        }

        // Hydrate messages from `snapshot.messages` (which may be a `{messages: [...]}` wrapper or direct array).
        let rawMessages: [RemoteJSONValue] =
            snapshot["messages"]?.array("messages")
            ?? snapshot.array("messages")
            ?? []
        state.messages = parseHistoricalMessages(rawMessages)

        // Hydrate live interactive prompts surviving disconnects.
        state.pendingPermissions = (snapshot.array("pendingPermissions") ?? [])
            .compactMap(RemotePermissionPrompt.init(json:))
        state.pendingExtensionUI = (snapshot.array("pendingExtensionUi") ?? [])
            .compactMap(RemoteExtensionUIPrompt.init(json:))
    }

    public static func applyRPCEvent(
        state: inout RemoteTranscriptState,
        epoch: UInt64,
        seq: UInt64,
        payload: RemoteJSONValue
    ) {
        if epoch == state.lastEpoch, seq > 0, seq <= state.lastSeq {
            // Duplicate event from replay boundary; ignore idempotently.
            return
        }
        state.lastEpoch = epoch
        state.lastSeq = max(state.lastSeq, seq)

        let kind = payload.string("type") ?? ""
        switch kind {
        case "agent_start":
            state.isStreaming = true
            state.isSuspending = false
            state.isSuspended = false
            state.suspendReason = nil
            state.canContinueStopped = false
            state.pendingRecovery = nil
            state.lastError = nil

        case "suspend_requested":
            state.isSuspending = true
            if let reasonJSON = payload["reason"], let reason = RemoteSuspendReason(json: reasonJSON) {
                state.suspendReason = reason
            }

        case "session_suspended":
            state.isSuspending = false
            state.isSuspended = true
            state.canContinueStopped = false
            if let reasonJSON = payload["reason"], let reason = RemoteSuspendReason(json: reasonJSON) {
                state.suspendReason = reason
            } else {
                state.suspendReason = state.suspendReason ?? RemoteSuspendReason()
            }

        case "agent_end":
            let willRetry = payload.bool("willRetry") ?? false
            state.isStreaming = willRetry
            finalizeStreamingAssistant(state: &state)

        case "agent_settled":
            state.isStreaming = false
            state.isSuspending = false
            if payload.bool("aborted") == true {
                state.isSuspended = false
                state.suspendReason = nil
            }
            finalizeStreamingAssistant(state: &state)

        case "message_start":
            guard let msg = payload["message"] else { return }
            let role = msg.string("role") ?? ""
            if role == "user" {
                let text = extractTextContent(from: msg)
                if !text.isEmpty {
                    // Avoid duplicating an optimistic user message if already appended with same trailing text.
                    if state.messages.last?.role != .user || state.messages.last?.text != text {
                        state.messages.append(RemoteTranscriptMessage(role: .user, text: text))
                    }
                }
            } else if role == "assistant" {
                finalizeStreamingAssistant(state: &state)
                var assistant = parseAssistantMessage(msg, streaming: true)
                assistant.isStreaming = true
                state.messages.append(assistant)
            }

        case "message_update":
            guard let delta = payload["assistantMessageEvent"] else { return }
            let deltaType = delta.string("type") ?? ""
            ensureStreamingAssistant(state: &state)
            guard let idx = state.messages.indices.last else { return }

            switch deltaType {
            case "text_delta":
                state.messages[idx].text += delta.string("delta") ?? ""
            case "text_end":
                if let content = delta.string("content"), state.messages[idx].text.isEmpty {
                    state.messages[idx].text = content
                }
            case "thinking_delta", "reasoning_delta":
                state.messages[idx].thinking += delta.string("delta") ?? ""
            case "thinking_end", "reasoning_end":
                if let content = delta.string("content") ?? delta.string("thinking"),
                   state.messages[idx].thinking.isEmpty {
                    state.messages[idx].thinking = content
                }
            case "toolcall_start":
                let callID = delta.string("id") ?? UUID().uuidString
                let name = delta.string("toolName") ?? "tool"
                if !state.messages[idx].toolCalls.contains(where: { $0.id == callID }) {
                    state.messages[idx].toolCalls.append(
                        RemoteToolCallRecord(id: callID, name: name, status: .running)
                    )
                }
            case "toolcall_end":
                if let call = delta["toolCall"] {
                    let callID = call.string("id") ?? ""
                    let name = call.string("name") ?? call.string("toolName") ?? "tool"
                    let argsPreview = summarizeToolArgs(call["arguments"] ?? call["args"])
                    if let tIdx = state.messages[idx].toolCalls.firstIndex(where: { $0.id == callID }) {
                        state.messages[idx].toolCalls[tIdx].name = name
                        if !argsPreview.isEmpty {
                            state.messages[idx].toolCalls[tIdx].argumentsPreview = argsPreview
                        }
                    } else if !callID.isEmpty {
                        state.messages[idx].toolCalls.append(
                            RemoteToolCallRecord(
                                id: callID,
                                name: name,
                                argumentsPreview: argsPreview,
                                status: .running
                            )
                        )
                    }
                }
            default:
                break
            }

        case "message_end":
            guard let msg = payload["message"] else { return }
            let role = msg.string("role") ?? ""
            if role == "assistant" {
                let parsed = parseAssistantMessage(msg, streaming: false)
                if let idx = state.messages.lastIndex(where: { $0.role == .assistant && $0.isStreaming }) {
                    let existing = state.messages[idx]
                    let existingTools = existing.toolCalls
                    var merged = parsed
                    merged.id = existing.id
                    merged.timestamp = existing.timestamp
                    merged.completedAt = Date()
                    if merged.thinking.isEmpty && !existing.thinking.isEmpty {
                        merged.thinking = existing.thinking
                    }
                    if merged.toolCalls.isEmpty {
                        merged.toolCalls = existingTools
                    } else {
                        for tIdx in merged.toolCalls.indices {
                            if let old = existingTools.first(where: { $0.id == merged.toolCalls[tIdx].id }) {
                                if merged.toolCalls[tIdx].outputText.isEmpty {
                                    merged.toolCalls[tIdx].outputText = old.outputText
                                }
                                merged.toolCalls[tIdx].status = old.status
                                merged.toolCalls[tIdx].durationMs = old.durationMs
                            }
                        }
                    }
                    state.messages[idx] = merged
                } else {
                    state.messages.append(parsed)
                }
            } else if role == "toolResult" {
                attachToolResult(state: &state, message: msg)
            }

        case "tool_execution_start":
            let callID = payload.string("toolCallId") ?? UUID().uuidString
            let name = payload.string("toolName") ?? "tool"
            let argsPreview = summarizeToolArgs(payload["args"])
            upsertToolCall(
                state: &state,
                id: callID,
                name: name,
                argsPreview: argsPreview,
                output: nil,
                status: .running,
                durationMs: nil
            )

        case "tool_execution_update":
            let callID = payload.string("toolCallId") ?? ""
            let name = payload.string("toolName") ?? "tool"
            let partial = extractToolResultText(payload["partialResult"])
            upsertToolCall(
                state: &state,
                id: callID,
                name: name,
                argsPreview: nil,
                output: partial,
                status: .running,
                durationMs: nil
            )

        case "tool_execution_end":
            let callID = payload.string("toolCallId") ?? ""
            let name = payload.string("toolName") ?? "tool"
            let isError = payload.bool("isError") ?? false
            let resultText = extractToolResultText(payload["result"])
            let durationMs = payload.double("durationMs")
            upsertToolCall(
                state: &state,
                id: callID,
                name: name,
                argsPreview: nil,
                output: resultText,
                status: isError ? .failed : .completed,
                durationMs: durationMs
            )

        case "permission_request":
            if let prompt = RemotePermissionPrompt(json: payload) {
                state.pendingPermissions.removeAll { $0.id == prompt.id }
                state.pendingPermissions.append(prompt)
            }

        case "extension_ui_request":
            if let prompt = RemoteExtensionUIPrompt(json: payload) {
                state.pendingExtensionUI.removeAll { $0.id == prompt.id }
                state.pendingExtensionUI.append(prompt)
            }

        case "permission_mode_changed":
            if let mode = payload.string("mode"), !mode.isEmpty {
                state.permissionMode = mode
            }

        case "queue_update":
            state.steeringQueue = payload.array("steering")?.compactMap(\.stringValue) ?? []
            state.followUpQueue = payload.array("followUp")?.compactMap(\.stringValue) ?? []

        case "compaction_end":
            let aborted = payload.bool("aborted") ?? false
            if !aborted {
                state.messages.append(
                    RemoteTranscriptMessage(role: .system, text: "Context compacted")
                )
            }

        case "extension_error":
            let msg = payload.string("error") ?? "Extension error"
            state.lastError = msg

        default:
            break
        }
    }

    public static func applyDaemonEvent(
        state: inout RemoteTranscriptState,
        event: RemoteJSONValue
    ) {
        let kind = event.string("kind") ?? event.string("type") ?? ""
        switch kind {
        case "turn_started", "run_started":
            state.isStreaming = true
        case "turn_completed", "run_completed", "run_failed":
            state.isStreaming = false
            finalizeStreamingAssistant(state: &state)
            if let text = event.string("summary") ?? event.string("output"), !text.isEmpty {
                state.messages.append(RemoteTranscriptMessage(role: .assistant, text: text))
            }
        case "assistant_delta", "text_delta":
            ensureStreamingAssistant(state: &state)
            if let idx = state.messages.indices.last {
                state.messages[idx].text += event.string("delta") ?? event.string("text") ?? ""
            }
        default:
            break
        }
    }

    public static func applyInteractionResolved(
        state: inout RemoteTranscriptState,
        interactionID: String
    ) {
        state.pendingPermissions.removeAll { $0.id == interactionID }
        state.pendingExtensionUI.removeAll { $0.id == interactionID }
    }

    public static func applySessionStateObject(
        state: inout RemoteTranscriptState,
        rpcState: RemoteJSONValue
    ) {
        if let title = rpcState.string("sessionName"), !title.isEmpty {
            state.sessionTitle = title
        }
        if let streaming = rpcState.bool("isStreaming") {
            state.isStreaming = streaming
        }
        if let suspending = rpcState.bool("isSuspending") {
            state.isSuspending = suspending
        }
        if let suspended = rpcState.bool("isSuspended") {
            state.isSuspended = suspended
            if suspended {
                if let reasonJSON = rpcState["suspendReason"], let reason = RemoteSuspendReason(json: reasonJSON) {
                    state.suspendReason = reason
                } else {
                    state.suspendReason = state.suspendReason ?? RemoteSuspendReason()
                }
            } else if !state.isSuspending {
                state.suspendReason = nil
            }
        }
        if let canContinue = rpcState.bool("canContinueStopped") {
            state.canContinueStopped = canContinue
        }
        if let recoveryJSON = rpcState["pendingRecovery"], recoveryJSON != .null {
            state.pendingRecovery = RemotePendingRecovery(json: recoveryJSON)
        } else if rpcState.bool("isStreaming") != nil {
            state.pendingRecovery = nil
        }
        if let supportsSuspend = rpcState["capabilities"]?.bool("suspend") {
            state.supportsSuspend = supportsSuspend
        }
        if let thinking = rpcState.string("thinkingLevel"), !thinking.isEmpty {
            state.thinkingLevel = thinking
        }
        if let permMode = rpcState.string("permissionMode"), !permMode.isEmpty {
            state.permissionMode = permMode
        }
        if let model = rpcState["model"] {
            if let id = model.string("id"), !id.isEmpty {
                let provider = model.string("provider")
                state.modelLabel = provider.map { "\($0)/\(id)" } ?? id
            } else if let name = model.string("name"), !name.isEmpty {
                state.modelLabel = name
            }
        }
    }

    // MARK: - Helpers

    private static func ensureStreamingAssistant(state: inout RemoteTranscriptState) {
        if let last = state.messages.last, last.role == .assistant, last.isStreaming {
            return
        }
        state.messages.append(RemoteTranscriptMessage(role: .assistant, isStreaming: true))
    }

    private static func finalizeStreamingAssistant(state: inout RemoteTranscriptState) {
        let now = Date()
        for idx in state.messages.indices where state.messages[idx].isStreaming {
            state.messages[idx].isStreaming = false
            if state.messages[idx].completedAt == nil {
                state.messages[idx].completedAt = now
            }
        }
    }

    private static func parseHistoricalMessages(_ rawMessages: [RemoteJSONValue]) -> [RemoteTranscriptMessage] {
        var result: [RemoteTranscriptMessage] = []
        for raw in rawMessages {
            let role = raw.string("role") ?? ""
            let msgDate = parseTimestamp(from: raw)
            switch role {
            case "user":
                let text = extractTextContent(from: raw)
                if !text.isEmpty {
                    result.append(
                        RemoteTranscriptMessage(
                            role: .user,
                            text: text,
                            timestamp: msgDate ?? Date()
                        )
                    )
                }
            case "assistant":
                let parsed = parseAssistantMessage(raw, streaming: false)
                if !parsed.text.isEmpty || !parsed.thinking.isEmpty || !parsed.toolCalls.isEmpty || parsed.isError {
                    result.append(parsed)
                }
            case "toolResult":
                let toolCallID = raw.string("toolCallId") ?? ""
                let output = extractTextContent(from: raw)
                let isError = raw.bool("isError") ?? false
                if !toolCallID.isEmpty,
                   let msgIdx = result.lastIndex(where: { $0.toolCalls.contains(where: { $0.id == toolCallID }) }),
                   let callIdx = result[msgIdx].toolCalls.firstIndex(where: { $0.id == toolCallID }) {
                    result[msgIdx].toolCalls[callIdx].outputText = output
                    result[msgIdx].toolCalls[callIdx].status = isError ? .failed : .completed
                }
            default:
                break
            }
        }
        return result
    }

    private static func parseAssistantMessage(_ raw: RemoteJSONValue, streaming: Bool) -> RemoteTranscriptMessage {
        var textParts: [String] = []
        var thinkingParts: [String] = []
        var toolCalls: [RemoteToolCallRecord] = []

        if let blocks = raw.array("content") {
            for block in blocks {
                let kind = block.string("type") ?? ""
                switch kind {
                case "text":
                    if let t = block.string("text"), !t.isEmpty {
                        textParts.append(t)
                    }
                case "thinking", "reasoning", "thought":
                    if let t = block.string("thinking") ?? block.string("reasoning") ?? block.string("text"), !t.isEmpty {
                        thinkingParts.append(t)
                    }
                case "toolCall", "tool_use":
                    let id = block.string("id") ?? UUID().uuidString
                    let name = block.string("name") ?? "tool"
                    let args = summarizeToolArgs(block["arguments"] ?? block["input"])
                    toolCalls.append(
                        RemoteToolCallRecord(
                            id: id,
                            name: name,
                            argumentsPreview: args,
                            status: streaming ? .running : .completed
                        )
                    )
                default:
                    break
                }
            }
        } else if let text = raw.string("content") {
            textParts.append(text)
        }

        let stopReason = raw.string("stopReason") ?? ""
        let errorMessage = raw.string("errorMessage")
        let isError = stopReason == "error" || (errorMessage?.isEmpty == false)
        var text = textParts.joined(separator: "\n")
        if text.isEmpty, let errorMessage, !errorMessage.isEmpty {
            text = errorMessage
        }
        let parsedDate = parseTimestamp(from: raw)

        return RemoteTranscriptMessage(
            role: .assistant,
            text: text,
            thinking: thinkingParts.joined(separator: "\n"),
            toolCalls: toolCalls,
            isStreaming: streaming,
            isError: isError,
            timestamp: parsedDate ?? Date(),
            completedAt: streaming ? nil : parsedDate
        )
    }

    private static func parseTimestamp(from raw: RemoteJSONValue) -> Date? {
        if let ms = raw.double("timestamp"), ms > 1_000_000_000 {
            let seconds = ms > 100_000_000_000 ? (ms / 1000.0) : ms
            return Date(timeIntervalSince1970: seconds)
        }
        if let iso = raw.string("timestamp"), !iso.isEmpty {
            let fmt = ISO8601DateFormatter()
            fmt.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let d = fmt.date(from: iso) { return d }
            fmt.formatOptions = [.withInternetDateTime]
            return fmt.date(from: iso)
        }
        return nil
    }

    private static func attachToolResult(state: inout RemoteTranscriptState, message: RemoteJSONValue) {
        let toolCallID = message.string("toolCallId") ?? ""
        guard !toolCallID.isEmpty else { return }
        let output = extractTextContent(from: message)
        let isError = message.bool("isError") ?? false
        if let msgIdx = state.messages.lastIndex(where: { $0.toolCalls.contains(where: { $0.id == toolCallID }) }),
           let callIdx = state.messages[msgIdx].toolCalls.firstIndex(where: { $0.id == toolCallID }) {
            state.messages[msgIdx].toolCalls[callIdx].outputText = output
            state.messages[msgIdx].toolCalls[callIdx].status = isError ? .failed : .completed
        }
    }

    private static func upsertToolCall(
        state: inout RemoteTranscriptState,
        id: String,
        name: String,
        argsPreview: String?,
        output: String?,
        status: RemoteToolCallRecord.Status,
        durationMs: Double?
    ) {
        if let msgIdx = state.messages.lastIndex(where: { $0.toolCalls.contains(where: { $0.id == id }) }),
           let callIdx = state.messages[msgIdx].toolCalls.firstIndex(where: { $0.id == id }) {
            if let argsPreview, !argsPreview.isEmpty {
                state.messages[msgIdx].toolCalls[callIdx].argumentsPreview = argsPreview
            }
            if let output, !output.isEmpty {
                state.messages[msgIdx].toolCalls[callIdx].outputText = output
            }
            state.messages[msgIdx].toolCalls[callIdx].status = status
            if let durationMs {
                state.messages[msgIdx].toolCalls[callIdx].durationMs = durationMs
            }
            return
        }

        ensureStreamingAssistant(state: &state)
        guard let idx = state.messages.indices.last else { return }
        state.messages[idx].toolCalls.append(
            RemoteToolCallRecord(
                id: id,
                name: name,
                argumentsPreview: argsPreview ?? "",
                outputText: output ?? "",
                status: status,
                durationMs: durationMs
            )
        )
    }

    private static func extractTextContent(from message: RemoteJSONValue) -> String {
        if let str = message.string("content") {
            return str
        }
        if let blocks = message.array("content") {
            let parts = blocks.compactMap { block -> String? in
                let type = block.string("type")
                if type == nil || type == "text" {
                    return block.string("text")
                }
                return nil
            }
            return parts.joined(separator: "\n")
        }
        return ""
    }

    private static func extractToolResultText(_ value: RemoteJSONValue?) -> String {
        guard let value else { return "" }
        if let str = value.stringValue { return str }
        if let blocks = value.array("content") {
            return blocks.compactMap { $0.string("text") }.joined(separator: "\n")
        }
        if let text = value.string("text") ?? value.string("output") {
            return text
        }
        return ""
    }

    private static func summarizeToolArgs(_ value: RemoteJSONValue?) -> String {
        guard let value, value != .null else { return "" }
        if let cmd = value.string("command") ?? value.string("cmd"), !cmd.isEmpty {
            return cmd
        }
        if let path = value.string("path") ?? value.string("file_path") ?? value.string("filePath"), !path.isEmpty {
            return path
        }
        if let query = value.string("query") ?? value.string("pattern"), !query.isEmpty {
            return query
        }
        if let data = try? value.encodedData(), let raw = String(data: data, encoding: .utf8), raw != "{}" {
            return String(raw.prefix(160))
        }
        return ""
    }

    /// Strips leading `<pie-context ...>...</pie-context>` tags and collapses whitespace
    /// to a single-line title preview matching desktop Pie's `PromptContextCodec.cleanPromptSummary`.
    public static func cleanPromptPreview(_ raw: String, limit: Int = 120) -> String? {
        var rest = raw[raw.startIndex...]
        while let first = rest.first, first.isWhitespace {
            rest = rest.dropFirst()
        }
        var fallbackPreview: String?

        while rest.hasPrefix("<pie-context") {
            guard let openEnd = rest.firstIndex(of: ">") else { break }
            let openTag = rest[..<openEnd]
            if let attr = extractXMLAttr(in: openTag, name: "preview"), !attr.isEmpty {
                fallbackPreview = attr
            }
            let afterOpen = rest[rest.index(after: openEnd)...]
            guard let closeRange = afterOpen.range(of: "</pie-context>") else { break }
            rest = afterOpen[closeRange.upperBound...]
            while let first = rest.first, first.isWhitespace {
                rest = rest.dropFirst()
            }
        }

        let candidate: String
        if !rest.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            candidate = String(rest)
        } else if let fallbackPreview {
            candidate = fallbackPreview
        } else {
            candidate = raw
        }

        var out = ""
        var count = 0
        var pendingSpace = false
        for ch in candidate {
            if ch.isWhitespace {
                if !out.isEmpty {
                    pendingSpace = true
                }
                continue
            }
            if pendingSpace {
                if count + 1 >= limit {
                    out.append("…")
                    return out
                }
                out.append(" ")
                count += 1
                pendingSpace = false
            }
            if count >= limit {
                out.append("…")
                return out
            }
            out.append(ch)
            count += 1
        }
        return out.isEmpty ? nil : out
    }

    private static func extractXMLAttr(in tag: Substring, name: String) -> String? {
        let needle = "\(name)=\""
        guard let startRange = tag.range(of: needle) else { return nil }
        let afterNeedle = tag[startRange.upperBound...]
        guard let endQuote = afterNeedle.firstIndex(of: "\"") else { return nil }
        return String(afterNeedle[..<endQuote])
            .replacingOccurrences(of: "&#10;", with: " ")
            .replacingOccurrences(of: "&#13;", with: " ")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&amp;", with: "&")
    }
}
