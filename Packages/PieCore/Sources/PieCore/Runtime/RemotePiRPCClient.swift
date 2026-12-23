//
//  RemotePiRPCClient.swift
//  PieCore
//
//  `AgentRuntime` adapter backed by a `PieCore.RemoteConnectionSupervisor`
//  multiplexed session channel over `WSS /v1/ws` (`pi-daemon` Remote Gateway v1).
//  Supports both `.interactive` (`pi-rpc`) and `.background` (`DaemonSessionSnapshot`
//  + `DaemonLiveEvent`) profiles on macOS and iOS.
//

import Foundation

/// `AgentRuntime` implementation multiplexing over `RemoteConnectionSupervisor`.
public final class RemotePiRPCClient: AgentRuntime, @unchecked Sendable {
    public var descriptor: HarnessDescriptor
    public let sessionID: String
    public let supervisor: RemoteConnectionSupervisor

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
    private var _onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)?
    private var _onDaemonEvent: ((JSONValue) -> Void)?
    private var _onInteractionResolved: ((String, String) -> Void)?

    public var recordsPayloads: Bool {
        get { lock.withLock { _recordsPayloads } }
        set { lock.withLock { _recordsPayloads = newValue } }
    }

    public var onEvent: ((PiEvent, JSONValue) -> Void)? {
        get { lock.withLock { _onEvent } }
        set { lock.withLock { _onEvent = newValue } }
    }

    public var onDisconnect: ((RuntimeDisconnectReason) -> Void)? {
        get { lock.withLock { _onDisconnect } }
        set { lock.withLock { _onDisconnect = newValue } }
    }

    public var onConnectionStateChanged: ((RuntimeConnectionState) -> Void)? {
        get { lock.withLock { _onConnectionStateChanged } }
        set { lock.withLock { _onConnectionStateChanged = newValue } }
    }

    public var onStderr: ((String) -> Void)? {
        get { lock.withLock { _onStderr } }
        set { lock.withLock { _onStderr = newValue } }
    }

    public var onProtocolError: ((String) -> Void)? {
        get { lock.withLock { _onProtocolError } }
        set { lock.withLock { _onProtocolError = newValue } }
    }

    public var onResponseWithoutID: ((RPCResponse) -> Void)? {
        get { lock.withLock { _onResponseWithoutID } }
        set { lock.withLock { _onResponseWithoutID = newValue } }
    }

    public var onPayloadRecord: ((String) -> Void)? {
        get { lock.withLock { _onPayloadRecord } }
        set { lock.withLock { _onPayloadRecord = newValue } }
    }

    public var onSnapshotSynced: ((RemoteSessionProfile, UInt64, UInt64, JSONValue) -> Void)? {
        get { lock.withLock { _onSnapshotSynced } }
        set { lock.withLock { _onSnapshotSynced = newValue } }
    }

    public var onDaemonEvent: ((JSONValue) -> Void)? {
        get { lock.withLock { _onDaemonEvent } }
        set { lock.withLock { _onDaemonEvent = newValue } }
    }

    public var onInteractionResolved: ((String, String) -> Void)? {
        get { lock.withLock { _onInteractionResolved } }
        set { lock.withLock { _onInteractionResolved = newValue } }
    }

    public init(
        sessionID: String,
        supervisor: RemoteConnectionSupervisor,
        descriptor: HarnessDescriptor = .descriptor(for: .pi)
    ) {
        self.sessionID = sessionID
        self.supervisor = supervisor
        self.descriptor = descriptor
    }

    public func prepare() async {
        await supervisor.start()
        let token = await supervisor.subscribe(sessionID: sessionID, subscriber: makeSubscriber())
        lock.withLock {
            subscriptionToken = token
            isStopped = false
        }
    }

    /// Re-subscribes the underlying WebSocket session channel from scratch (clearing
    /// any previous background subscription cursor/stream) — used after taking over a
    /// `.background` daemon session into `.interactive` RPC mode.
    public func resubscribe() async {
        let oldToken: UUID? = lock.withLock {
            let t = subscriptionToken
            subscriptionToken = nil
            return t
        }
        if let oldToken {
            await supervisor.unsubscribe(sessionID: sessionID, token: oldToken)
        }
        await supervisor.start()
        let newToken = await supervisor.subscribe(
            sessionID: sessionID,
            initialEpoch: nil,
            initialLastSeq: nil,
            subscriber: makeSubscriber()
        )
        lock.withLock {
            subscriptionToken = newToken
            isStopped = false
        }
    }

    private func makeSubscriber() -> RemoteSessionSubscriber {
        RemoteSessionSubscriber(
            onSnapshot: { [weak self] profile, epoch, seq, snapshot in
                guard let self else { return }
                if profile == .interactive {
                    // Re-inject any live unanswered permission or extension UI prompts carried in snapshot.
                    if let pendingPerms = snapshot.array("pendingPermissions") {
                        for perm in pendingPerms {
                            self.onEvent?(PiEvent(json: perm), perm)
                        }
                    }
                    if let pendingDialogs = snapshot.array("pendingExtensionUi") {
                        for dialog in pendingDialogs {
                            self.onEvent?(PiEvent(json: dialog), dialog)
                        }
                    }
                }
                self.onSnapshotSynced?(profile, epoch, seq, snapshot)
            },
            onRPCEvent: { [weak self] _, _, payload in
                guard let self else { return }
                if self.recordsPayloads {
                    self.onPayloadRecord?("← \(payload.prettyDescription)")
                }
                self.onEvent?(PiEvent(json: payload), payload)
            },
            onDaemonEvent: { [weak self] event in
                guard let self else { return }
                if self.recordsPayloads {
                    self.onPayloadRecord?("← daemon_event \(event.prettyDescription)")
                }
                self.onDaemonEvent?(event)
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
    }

    public func start() throws {
        let stopped = lock.withLock { isStopped }
        if stopped {
            throw PiRPCError.notRunning
        }
    }

    public func stop() {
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

    public func send(_ command: RPCCommand, timeout: TimeInterval = PiRPCDefaults.defaultTimeout) async throws -> RPCResponse {
        let wireJSON = command.json(id: UUID().uuidString)
        if recordsPayloads {
            onPayloadRecord?("→ \(wireJSON.prettyDescription)")
        }
        let remoteResponse = try await supervisor.sendRPCCommand(
            sessionID: sessionID,
            command: wireJSON,
            timeout: timeout
        )
        if recordsPayloads {
            onPayloadRecord?("← \(remoteResponse.prettyDescription)")
        }
        let response = RPCResponse(json: remoteResponse)
        if !response.success {
            throw PiRPCError.commandFailed(
                command: response.command,
                message: response.error ?? "Remote RPC command failed."
            )
        }
        return response
    }

    public func sendRaw(_ payload: JSONValue) {
        if recordsPayloads {
            onPayloadRecord?("→ \(payload.prettyDescription)")
        }
        let sid = sessionID
        let sup = supervisor
        Task {
            try? await sup.sendRPCRaw(sessionID: sid, payload: payload)
        }
    }
}
