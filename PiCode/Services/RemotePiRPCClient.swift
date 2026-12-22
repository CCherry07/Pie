//
//  RemotePiRPCClient.swift
//  PiCode
//
//  `AgentRuntime` adapter backed by a `PieCore.RemoteConnectionSupervisor`
//  multiplexed session channel over `WSS /v1/ws` (`pi-daemon` Remote Gateway v1).
//
//  Zero `Process` or local filesystem usage — identical transport semantics on
//  macOS and future iOS/iPadOS targets.
//

import Foundation
import PieCore

/// Descriptor binding one `PiSessionController` to a remote `pi-daemon` session.
struct RemoteSessionTarget: Sendable {
    let hostID: String
    let hostDisplayName: String
    let sessionID: String
    let supervisor: RemoteConnectionSupervisor
}

// MARK: - Lossless JSONValue <-> RemoteJSONValue Bridging

extension JSONValue {
    func toRemoteJSONValue() -> RemoteJSONValue {
        switch self {
        case .null: return .null
        case .bool(let v): return .bool(v)
        case .number(let v): return .number(v)
        case .string(let v): return .string(v)
        case .array(let items): return .array(items.map { $0.toRemoteJSONValue() })
        case .object(let dict): return .object(dict.mapValues { $0.toRemoteJSONValue() })
        }
    }

    init(remote: RemoteJSONValue) {
        switch remote {
        case .null: self = .null
        case .bool(let v): self = .bool(v)
        case .number(let v): self = .number(v)
        case .string(let v): self = .string(v)
        case .array(let items): self = .array(items.map(JSONValue.init(remote:)))
        case .object(let dict): self = .object(dict.mapValues(JSONValue.init(remote:)))
        }
    }
}

/// `AgentRuntime` implementation multiplexing over `RemoteConnectionSupervisor`.
final class RemotePiRPCClient: AgentRuntime, @unchecked Sendable {
    var descriptor: HarnessDescriptor
    let sessionID: String
    private let supervisor: RemoteConnectionSupervisor

    private let lock = NSLock()
    private var subscriptionToken: UUID?
    private var isStopped = false
    private var _recordsPayloads = false
    private var _onEvent: ((PiEvent, JSONValue) -> Void)?
    private var _onDisconnect: ((RuntimeDisconnectReason) -> Void)?
    private var _onConnectionStateChanged: ((RuntimeConnectionState) -> Void)?
    private var _onStderr: ((String) -> Void)?
    private var _onProtocolError: ((String) -> Void)?
    private var _onResponseWithoutID: ((RPCResponse) -> Void)?
    private var _onPayloadRecord: ((String) -> Void)?
    private var _onSnapshotSynced: ((RemoteJSONValue) -> Void)?
    private var _onInteractionResolved: ((String, String) -> Void)?

    var recordsPayloads: Bool {
        get { lock.withLock { _recordsPayloads } }
        set { lock.withLock { _recordsPayloads = newValue } }
    }

    var onEvent: ((PiEvent, JSONValue) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }

    var onDisconnect: ((RuntimeDisconnectReason) -> Void)? {
        get { lock.withLock { _onDisconnect } }
        set { lock.withLock { _onDisconnect = newValue } }
    }

    var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)? {
        get { lock.withLock { _onConnectionStateChanged } }
        set { lock.withLock { _onConnectionStateChanged = newValue } }
    }

    var onStderr: ((String) -> Void)? {
        get { lock.withLock { _onStderr } }
        set { lock.withLock { _onStderr = newValue } }
    }

    var onProtocolError: ((String) -> Void)? {
        get { lock.withLock { _onProtocolError } }
        set { lock.withLock { _onProtocolError = newValue } }
    }

    var onResponseWithoutID: ((RPCResponse) -> Void)? {
        get { lock.withLock { _onResponseWithoutID } }
        set { lock.withLock { _onResponseWithoutID = newValue } }
    }

    var onPayloadRecord: ((String) -> Void)? {
        get { lock.withLock { _onPayloadRecord } }
        set { lock.withLock { _onPayloadRecord = newValue } }
    }

    var onSnapshotSynced: ((RemoteJSONValue) -> Void)? {
        get { lock.withLock { _onSnapshotSynced } }
        set { lock.withLock { _onSnapshotSynced = newValue } }
    }

    var onInteractionResolved: ((String, String) -> Void)? {
        get { lock.withLock { _onInteractionResolved } }
        set { lock.withLock { _onInteractionResolved = newValue } }
    }

    init(
        sessionID: String,
        supervisor: RemoteConnectionSupervisor,
        descriptor: HarnessDescriptor = .descriptor(for: .pi)
    ) {
        self.sessionID = sessionID
        self.supervisor = supervisor
        self.descriptor = descriptor
    }

    func prepare() async {
        await supervisor.start()
        let subscriber = RemoteSessionSubscriber(
            onSnapshot: { [weak self] _, _, _, snapshot in
                guard let self else { return }
                // Re-inject any live unanswered permission or extension UI prompts carried in snapshot.
                if let pendingPerms = snapshot.array("pendingPermissions") {
                    for perm in pendingPerms {
                        let localJSON = JSONValue(remote: perm)
                        self.onEvent?(PiEvent(json: localJSON), localJSON)
                    }
                }
                if let pendingDialogs = snapshot.array("pendingExtensionUi") {
                    for dialog in pendingDialogs {
                        let localJSON = JSONValue(remote: dialog)
                        self.onEvent?(PiEvent(json: localJSON), localJSON)
                    }
                }
                self.onSnapshotSynced?(snapshot)
            },
            onRPCEvent: { [weak self] _, _, payload in
                guard let self else { return }
                let localJSON = JSONValue(remote: payload)
                if self.recordsPayloads {
                    self.onPayloadRecord?("← \(localJSON.prettyDescription)")
                }
                self.onEvent?(PiEvent(json: localJSON), localJSON)
            },
            onInteractionResolved: { [weak self] interactionID, device in
                self?.onInteractionResolved?(interactionID, device)
            },
            onSessionClosed: { [weak self] reason in
                let mapped: RuntimeDisconnectReason = switch reason {
                case "lease_released": .leaseReleased
                case "daemon_stopping": .hostStopped
                default: .networkLost(reason)
                }
                self?.onDisconnect?(mapped)
            },
            onConnectionStateChanged: { [weak self] state in
                self?.onConnectionStateChanged?(state)
            }
        )
        let token = await supervisor.subscribe(sessionID: sessionID, subscriber: subscriber)
        lock.withLock {
            subscriptionToken = token
            isStopped = false
        }
    }

    func start() throws {
        let stopped = lock.withLock { isStopped }
        if stopped {
            throw PiRPCError.notRunning
        }
    }

    func stop() {
        let token: UUID? = lock.withLock {
            isStopped = true
            let t = subscriptionToken
            subscriptionToken = nil
            return t
        }
        if let token {
            let sid = sessionID
            let sup = supervisor
            Task {
                await sup.unsubscribe(sessionID: sid, token: token)
            }
        }
    }

    func send(_ command: RPCCommand, timeout: TimeInterval = PiRPCClient.defaultTimeout) async throws -> RPCResponse {
        let wireJSON = command.json(id: UUID().uuidString)
        if recordsPayloads {
            onPayloadRecord?("→ \(wireJSON.prettyDescription)")
        }
        let remoteResponse = try await supervisor.sendRPCCommand(
            sessionID: sessionID,
            command: wireJSON.toRemoteJSONValue(),
            timeout: timeout
        )
        let localJSON = JSONValue(remote: remoteResponse)
        if recordsPayloads {
            onPayloadRecord?("← \(localJSON.prettyDescription)")
        }
        let response = RPCResponse(json: localJSON)
        if !response.success {
            throw PiRPCError.commandFailed(
                command: response.command,
                message: response.error ?? "Remote RPC command failed."
            )
        }
        return response
    }

    func sendRaw(_ payload: JSONValue) {
        if recordsPayloads {
            onPayloadRecord?("→ \(payload.prettyDescription)")
        }
        let remotePayload = payload.toRemoteJSONValue()
        let sid = sessionID
        let sup = supervisor
        Task {
            try? await sup.sendRPCRaw(sessionID: sid, payload: remotePayload)
        }
    }
}
