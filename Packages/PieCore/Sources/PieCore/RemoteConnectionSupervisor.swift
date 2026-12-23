//
//  RemoteConnectionSupervisor.swift
//  PieCore
//
//  Mobile-resilient WebSocket connection supervisor (multi-route failover,
//  one-time WS ticket minting, foreground 1.5s zombie-socket probe, NWPathMonitor
//  network-switch handling, exponential backoff, and multiplexed `epoch + seq`
//  session replay across reconnects).
//

import Foundation
import Network

/// Callbacks registered by one subscribed session on [`RemoteConnectionSupervisor`].
public struct RemoteSessionSubscriber: Sendable {
    public var onSnapshot: @Sendable (RemoteSessionProfile, UInt64, UInt64, RemoteJSONValue) -> Void
    public var onReplayStart: @Sendable (UInt64, Int, UInt64) -> Void
    public var onRPCEvent: @Sendable (UInt64, UInt64, RemoteJSONValue) -> Void
    public var onDaemonEvent: @Sendable (RemoteJSONValue) -> Void
    public var onInteractionResolved: @Sendable (String, String) -> Void
    public var onSessionClosed: @Sendable (String) -> Void
    public var onConnectionStateChanged: @Sendable (RuntimeConnectionState) -> Void

    public init(
        onSnapshot: @escaping @Sendable (RemoteSessionProfile, UInt64, UInt64, RemoteJSONValue) -> Void,
        onReplayStart: @escaping @Sendable (UInt64, Int, UInt64) -> Void = { _, _, _ in },
        onRPCEvent: @escaping @Sendable (UInt64, UInt64, RemoteJSONValue) -> Void,
        onDaemonEvent: @escaping @Sendable (RemoteJSONValue) -> Void = { _ in },
        onInteractionResolved: @escaping @Sendable (String, String) -> Void = { _, _ in },
        onSessionClosed: @escaping @Sendable (String) -> Void = { _ in },
        onConnectionStateChanged: @escaping @Sendable (RuntimeConnectionState) -> Void = { _ in }
    ) {
        self.onSnapshot = onSnapshot
        self.onReplayStart = onReplayStart
        self.onRPCEvent = onRPCEvent
        self.onDaemonEvent = onDaemonEvent
        self.onInteractionResolved = onInteractionResolved
        self.onSessionClosed = onSessionClosed
        self.onConnectionStateChanged = onConnectionStateChanged
    }
}

public enum RemoteSupervisorError: LocalizedError, Sendable {
    case notConnected
    case authRevoked(String)
    case missingToken
    case remoteError(code: String, message: String)
    case timeout(String)

    public var errorDescription: String? {
        switch self {
        case .notConnected:
            return "Not connected to remote host."
        case .authRevoked(let message):
            return message
        case .missingToken:
            return "Missing device token for remote host; please pair again."
        case .remoteError(let code, let message):
            return "Remote error (\(code)): \(message)"
        case .timeout(let detail):
            return detail
        }
    }
}

/// Manages a single persistent multiplexed connection to one `HostDescriptor`.
public actor RemoteConnectionSupervisor {
    private static let backoffScheduleSeconds: [TimeInterval] = [0.5, 1, 2, 4, 8, 15]
    private static let foregroundProbeTimeoutSeconds: TimeInterval = 4.0
    private static let keepaliveIntervalSeconds: TimeInterval = 20
    private static let stableConnectionThresholdSeconds: TimeInterval = 5
    private static let maxWebSocketMessageBytes: Int = 64 * 1024 * 1024

    public let host: HostDescriptor
    private let tokenStore: any RemoteTokenStore
    private let onDiagnosisChanged: (@Sendable (ConnectionDiagnosis) -> Void)?

    private var diagnosis: ConnectionDiagnosis = .idle
    private var activeRoute: HostRoute?
    private var restClient: RemoteGatewayClient?
    private var wsSession: URLSession?
    private var wsDelegate: PinnedTLSSessionDelegate?
    private var wsTask: URLSessionWebSocketTask?
    private var heartbeatTask: Task<Void, Never>?
    private var isStarted = false
    private var isStopped = false
    private var runLoopTask: Task<Void, Never>?
    private var retryWakeup: CheckedContinuation<Void, Never>?
    private var pendingPong: CheckedContinuation<Void, Error>?
    private var isProbingLink = false
    private var pathMonitor: NWPathMonitor?
    private var lastPathSignature: String?

    private struct SubscriptionRecord {
        var token: UUID
        var epoch: UInt64?
        var lastSeq: UInt64?
        var subscriber: RemoteSessionSubscriber
    }

    private var subscriptions: [String: SubscriptionRecord] = [:]
    private var pendingCommands: [String: CheckedContinuation<RemoteJSONValue, Error>] = [:]
    private var pendingApprovals: [String: CheckedContinuation<String, Error>] = [:]
    private var requestCounter: UInt64 = 0

    public init(
        host: HostDescriptor,
        tokenStore: any RemoteTokenStore,
        onDiagnosisChanged: (@Sendable (ConnectionDiagnosis) -> Void)? = nil
    ) {
        self.host = host
        self.tokenStore = tokenStore
        self.onDiagnosisChanged = onDiagnosisChanged
    }

    public func currentDiagnosis() -> ConnectionDiagnosis {
        diagnosis
    }

    public func currentActiveRoute() -> HostRoute? {
        activeRoute
    }

    /// Returns a REST client bound to the currently active (or highest-priority) route.
    public func makeRestClient() throws -> RemoteGatewayClient {
        if let restClient {
            return restClient
        }
        guard let token = tokenStore.loadToken(for: host.id) else {
            throw RemoteSupervisorError.missingToken
        }
        guard let route = activeRoute ?? host.sortedRoutes.first else {
            throw RemoteSupervisorError.notConnected
        }
        return RemoteGatewayClient(
            baseURL: route.baseURL,
            bearerToken: token,
            certSPKIFingerprint: host.certSPKIFingerprint
        )
    }

    // MARK: - Lifecycle

    public func start() {
        guard !isStarted else { return }
        isStarted = true
        isStopped = false
        startPathMonitor()
        runLoopTask = Task { [weak self] in
            await self?.supervisionLoop()
        }
    }

    public func stop() {
        isStopped = true
        isStarted = false
        pathMonitor?.cancel()
        pathMonitor = nil
        runLoopTask?.cancel()
        runLoopTask = nil
        wakeRetrySleeper()
        teardownActiveSocket(reason: "stopped")
        failAllPending(error: RemoteSupervisorError.notConnected)
        updateDiagnosis(.idle)
        broadcastSessionState(.disconnected)
    }

    /// Wakes up a sleeping backoff wait and attempts reconnection immediately.
    public func retryNow() {
        guard isStarted, !isStopped else { return }
        wakeRetrySleeper()
    }

    /// Called when the iOS/macOS app returns to foreground. Probes the live socket with a
    /// strict 1.5s ping timeout so silently dead sockets are recycled immediately.
    public func handleApplicationDidBecomeActive() async {
        guard isStarted, !isStopped else { return }
        guard !isProbingLink else { return }
        guard let wsTask, case .live(let routeURL) = diagnosis else {
            wakeRetrySleeper()
            return
        }

        isProbingLink = true
        defer { isProbingLink = false }

        updateDiagnosis(.probing(routeURL: routeURL))
        let probeOK = await sendPingWithTimeout(wsTask: wsTask, timeout: Self.foregroundProbeTimeoutSeconds)
        if probeOK {
            if self.wsTask === wsTask {
                updateDiagnosis(.live(routeURL: routeURL))
            }
        } else if self.wsTask === wsTask {
            // Silently dead socket after iOS suspension: tear down immediately so supervisionLoop reconnects.
            teardownActiveSocket(reason: "foreground_probe_timeout")
        }
    }

    // MARK: - Multiplexed Session Subscriptions & Commands

    /// Subscribes to `sessionID`. If already live, sends `subscribe` immediately;
    /// on any future reconnect, the supervisor automatically re-subscribes with `(epoch, lastSeq)`.
    @discardableResult
    public func subscribe(
        sessionID: String,
        initialEpoch: UInt64? = nil,
        initialLastSeq: UInt64? = nil,
        subscriber: RemoteSessionSubscriber
    ) async -> UUID {
        let token = UUID()
        subscriptions[sessionID] = SubscriptionRecord(
            token: token,
            epoch: initialEpoch,
            lastSeq: initialLastSeq,
            subscriber: subscriber
        )
        if case .live = diagnosis, let wsTask {
            subscriber.onConnectionStateChanged(.syncingSnapshot)
            await sendSubscribeFrame(
                wsTask: wsTask,
                sessionID: sessionID,
                epoch: initialEpoch,
                fromSeq: initialLastSeq
            )
        } else {
            subscriber.onConnectionStateChanged(.connecting)
        }
        return token
    }

    public func unsubscribe(sessionID: String, token: UUID? = nil) async {
        if let token, subscriptions[sessionID]?.token != token {
            return
        }
        subscriptions.removeValue(forKey: sessionID)
        if let wsTask {
            let reqId = nextRequestID(prefix: "unsub")
            if let text = try? WsClientEnvelope.unsubscribe(reqId: reqId, sessionId: sessionID).encodedJSONString() {
                try? await wsTask.send(.string(text))
            }
        }
    }

    /// Sends a typed `pi-rpc` command over the multiplexed socket and awaits its correlated response.
    public func sendRPCCommand(
        sessionID: String,
        command: RemoteJSONValue,
        timeout: TimeInterval = 60
    ) async throws -> RemoteJSONValue {
        guard case .live = diagnosis, let wsTask else {
            throw RemoteSupervisorError.notConnected
        }
        let reqId = nextRequestID(prefix: "rpc")
        let wireText = try WsClientEnvelope.rpcCommand(
            reqId: reqId,
            sessionId: sessionID,
            command: command
        ).encodedJSONString()

        return try await withCheckedThrowingContinuation { continuation in
            pendingCommands[reqId] = continuation
            Task { [weak self] in
                do {
                    try await wsTask.send(.string(wireText))
                } catch {
                    await self?.failPendingCommand(reqId: reqId, error: error)
                }
            }
            if timeout.isFinite {
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    await self?.failPendingCommand(
                        reqId: reqId,
                        error: RemoteSupervisorError.timeout("RPC command timed out after \(Int(timeout))s.")
                    )
                }
            }
        }
    }

    /// Sends a fire-and-forget raw frame (`permission_response` / `extension_ui_response`).
    public func sendRPCRaw(sessionID: String, payload: RemoteJSONValue) async throws {
        guard case .live = diagnosis, let wsTask else {
            throw RemoteSupervisorError.notConnected
        }
        let wireText = try WsClientEnvelope.rpcRaw(sessionId: sessionID, payload: payload).encodedJSONString()
        try await wsTask.send(.string(wireText))
    }

    /// Resolves a background `pi-daemon` approval (`approve`, `approve_session`, `reject`, `revise`).
    public func resolveDaemonApproval(
        approvalID: String,
        action: String,
        note: String? = nil,
        timeout: TimeInterval = 30
    ) async throws -> String {
        guard case .live = diagnosis, let wsTask else {
            throw RemoteSupervisorError.notConnected
        }
        let reqId = nextRequestID(prefix: "appr")
        let wireText = try WsClientEnvelope.daemonApproval(
            reqId: reqId,
            approvalId: approvalID,
            action: action,
            note: note
        ).encodedJSONString()

        return try await withCheckedThrowingContinuation { continuation in
            pendingApprovals[reqId] = continuation
            Task { [weak self] in
                do {
                    try await wsTask.send(.string(wireText))
                } catch {
                    await self?.failPendingApproval(reqId: reqId, error: error)
                }
            }
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                await self?.failPendingApproval(
                    reqId: reqId,
                    error: RemoteSupervisorError.timeout("Approval request timed out.")
                )
            }
        }
    }

    // MARK: - Supervision Loop

    private func supervisionLoop() async {
        var attempt = 0
        while !Task.isCancelled && !isStopped {
            attempt += 1
            guard let token = tokenStore.loadToken(for: host.id), !token.isEmpty else {
                updateDiagnosis(.authRevoked(message: "Device token missing; please re-pair this host."))
                broadcastSessionState(.disconnected)
                return
            }

            let routes = host.sortedRoutes
            guard !routes.isEmpty else {
                updateDiagnosis(.unreachable(attemptedRoutes: [], lastError: "Host has no configured routes."))
                return
            }

            updateDiagnosis(.connecting(routeURL: routes.first?.baseURL))
            broadcastSessionState(attempt == 1 ? .connecting : .reconnecting(attempt: attempt, reason: "Connecting"))

            // 1. Multi-route resolution & one-time WS ticket minting.
            var resolved: (HostRoute, RemoteGatewayClient, WsTicketResponse)?
            var lastError = "Unable to reach host"
            var authFailedMessage: String?

            for route in routes {
                let candidate = RemoteGatewayClient(
                    baseURL: route.baseURL,
                    bearerToken: token,
                    certSPKIFingerprint: host.certSPKIFingerprint,
                    timeoutInterval: 8
                )
                do {
                    let ticket = try await candidate.mintWsTicket()
                    resolved = (route, candidate, ticket)
                    break
                } catch let err as RemoteGatewayError where err.isAuthFailure {
                    authFailedMessage = err.localizedDescription
                    break
                } catch {
                    lastError = error.localizedDescription
                }
            }

            if let authFailedMessage {
                updateDiagnosis(.authRevoked(message: authFailedMessage))
                broadcastSessionState(.disconnected)
                return
            }

            guard let (route, client, ticket) = resolved else {
                updateDiagnosis(.unreachable(attemptedRoutes: routes.map(\.baseURL), lastError: lastError))
                broadcastSessionState(.reconnecting(attempt: attempt, reason: lastError))
                await sleepBackoff(attempt: attempt)
                continue
            }

            // 2. Establish WebSocket + first-frame `auth` handshake.
            var liveSince: Date?
            do {
                let task = try openWebSocketTask(route: route)
                self.activeRoute = route
                self.restClient = client
                self.wsTask = task
                task.resume()

                let authText = try WsClientEnvelope.auth(ticket: ticket.ticket).encodedJSONString()
                try await task.send(.string(authText))

                let firstFrame = try await receiveNextEnvelope(from: task)
                switch firstFrame {
                case .authOk:
                    liveSince = Date()
                    updateDiagnosis(.live(routeURL: route.baseURL))
                    startKeepaliveLoop(for: task)
                    // Automatically re-subscribe all active sessions with their `(epoch, lastSeq)` cursors!
                    for (sessionID, record) in subscriptions {
                        record.subscriber.onConnectionStateChanged(.syncingSnapshot)
                        await sendSubscribeFrame(
                            wsTask: task,
                            sessionID: sessionID,
                            epoch: record.epoch,
                            fromSeq: record.lastSeq
                        )
                    }
                case .error(_, let code, let message):
                    if code == "invalid_ticket" || code == "auth_revoked" {
                        teardownActiveSocket(reason: code)
                        updateDiagnosis(.authRevoked(message: message))
                        broadcastSessionState(.disconnected)
                        return
                    }
                    throw RemoteSupervisorError.remoteError(code: code, message: message)
                default:
                    throw RemoteSupervisorError.remoteError(
                        code: "protocol_error",
                        message: "Expected `auth_ok` as first WebSocket frame."
                    )
                }

                // 3. Steady-state receive loop.
                var revokedByServer = false
                while !Task.isCancelled && !isStopped {
                    let envelope = try await receiveNextEnvelope(from: task)
                    if handleInboundEnvelope(envelope) == .revoked {
                        revokedByServer = true
                        break
                    }
                }
                if revokedByServer {
                    teardownActiveSocket(reason: "auth_revoked")
                    failAllPending(error: RemoteSupervisorError.authRevoked("Device token revoked."))
                    broadcastSessionState(.disconnected)
                    return
                }
            } catch {
                lastError = error.localizedDescription
            }

            teardownActiveSocket(reason: "disconnected")
            failAllPending(error: RemoteSupervisorError.notConnected)
            if isStopped || Task.isCancelled {
                break
            }
            if let liveSince, Date().timeIntervalSince(liveSince) >= Self.stableConnectionThresholdSeconds {
                attempt = 0
            }
            let displayAttempt = attempt + 1
            updateDiagnosis(.reconnecting(attempt: displayAttempt, reason: lastError))
            broadcastSessionState(.reconnecting(attempt: displayAttempt, reason: lastError))
            await sleepBackoff(attempt: displayAttempt)
        }
    }

    private enum InboundDisposition {
        case keepGoing
        case revoked
    }

    private func handleInboundEnvelope(_ envelope: WsServerEnvelope) -> InboundDisposition {
        switch envelope {
        case .authOk:
            return .keepGoing
        case .pong:
            if let cont = pendingPong {
                pendingPong = nil
                cont.resume()
            }
            return .keepGoing
        case .subscribedReplay(_, let sessionID, let epoch, let count, let currentSeq):
            if var record = subscriptions[sessionID] {
                record.epoch = epoch
                record.lastSeq = max(record.lastSeq ?? 0, currentSeq)
                subscriptions[sessionID] = record
                record.subscriber.onReplayStart(epoch, count, currentSeq)
                record.subscriber.onConnectionStateChanged(.live(epoch: epoch, seq: currentSeq))
            }
            return .keepGoing
        case .subscribedSnapshot(_, let sessionID, let profile, let epoch, let seq, let snapshot):
            if var record = subscriptions[sessionID] {
                record.epoch = epoch
                record.lastSeq = seq
                subscriptions[sessionID] = record
                record.subscriber.onSnapshot(profile, epoch, seq, snapshot)
                record.subscriber.onConnectionStateChanged(.live(epoch: epoch, seq: seq))
            }
            return .keepGoing
        case .rpcEvent(let sessionID, let epoch, let seq, let payload):
            if var record = subscriptions[sessionID] {
                record.epoch = epoch
                record.lastSeq = max(record.lastSeq ?? 0, seq)
                subscriptions[sessionID] = record
                record.subscriber.onRPCEvent(epoch, seq, payload)
            }
            return .keepGoing
        case .daemonEvent(let sessionID, let event):
            subscriptions[sessionID]?.subscriber.onDaemonEvent(event)
            return .keepGoing
        case .rpcResponse(let reqId, _, let response):
            if let cont = pendingCommands.removeValue(forKey: reqId) {
                cont.resume(returning: response)
            }
            return .keepGoing
        case .daemonApprovalResolved(let reqId, _, let status):
            if let reqId, let cont = pendingApprovals.removeValue(forKey: reqId) {
                cont.resume(returning: status)
            }
            return .keepGoing
        case .interactionResolved(let sessionID, let interactionID, let resolvedByDevice):
            subscriptions[sessionID]?.subscriber.onInteractionResolved(interactionID, resolvedByDevice)
            return .keepGoing
        case .sessionClosed(let sessionID, let reason):
            subscriptions[sessionID]?.subscriber.onSessionClosed(reason)
            return .keepGoing
        case .error(let reqId, let code, let message):
            if code == "auth_revoked" {
                updateDiagnosis(.authRevoked(message: message))
                return .revoked
            }
            if let reqId, let cont = pendingCommands.removeValue(forKey: reqId) {
                cont.resume(throwing: RemoteSupervisorError.remoteError(code: code, message: message))
            } else if let reqId, let cont = pendingApprovals.removeValue(forKey: reqId) {
                cont.resume(throwing: RemoteSupervisorError.remoteError(code: code, message: message))
            }
            return .keepGoing
        case .unsubscribed, .unknown:
            return .keepGoing
        }
    }

    private func openWebSocketTask(route: HostRoute) throws -> URLSessionWebSocketTask {
        guard var components = URLComponents(url: route.baseURL, resolvingAgainstBaseURL: false) else {
            throw RemoteGatewayError.invalidURL(route.baseURL.absoluteString)
        }
        components.scheme = (components.scheme?.lowercased() == "https") ? "wss" : "ws"
        let basePath = components.path.hasSuffix("/") ? String(components.path.dropLast()) : components.path
        components.path = basePath + "/v1/ws"
        guard let wsURL = components.url else {
            throw RemoteGatewayError.invalidURL("ws://.../v1/ws")
        }

        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 300
        config.timeoutIntervalForResource = 86_400
        let delegate = host.certSPKIFingerprint.map { PinnedTLSSessionDelegate(expectedFingerprint: $0) }
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        wsSession?.invalidateAndCancel()
        self.wsDelegate = delegate
        self.wsSession = session
        let task = session.webSocketTask(with: wsURL)
        task.maximumMessageSize = Self.maxWebSocketMessageBytes
        return task
    }

    private func startKeepaliveLoop(for task: URLSessionWebSocketTask) {
        heartbeatTask?.cancel()
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(Self.keepaliveIntervalSeconds))
                guard !Task.isCancelled else { break }
                let ts = Int64(Date().timeIntervalSince1970 * 1000)
                guard let text = try? WsClientEnvelope.ping(ts: ts).encodedJSONString() else {
                    continue
                }
                do {
                    try await task.send(.string(text))
                } catch {
                    await self?.teardownActiveSocket(reason: "keepalive_send_failed")
                    break
                }
            }
        }
    }

    private func receiveNextEnvelope(from task: URLSessionWebSocketTask) async throws -> WsServerEnvelope {
        while true {
            let message = try await task.receive()
            switch message {
            case .string(let text):
                return try WsServerEnvelope.decode(from: text)
            case .data(let data):
                let text = String(decoding: data, as: UTF8.self)
                return try WsServerEnvelope.decode(from: text)
            @unknown default:
                continue
            }
        }
    }

    private func sendSubscribeFrame(
        wsTask: URLSessionWebSocketTask,
        sessionID: String,
        epoch: UInt64?,
        fromSeq: UInt64?
    ) async {
        let reqId = nextRequestID(prefix: "sub")
        if let text = try? WsClientEnvelope.subscribe(
            reqId: reqId,
            sessionId: sessionID,
            epoch: epoch,
            fromSeqExclusive: fromSeq
        ).encodedJSONString() {
            try? await wsTask.send(.string(text))
        }
    }

    private func sendPingWithTimeout(
        wsTask: URLSessionWebSocketTask,
        timeout: TimeInterval
    ) async -> Bool {
        let ts = Int64(Date().timeIntervalSince1970 * 1000)
        guard let text = try? WsClientEnvelope.ping(ts: ts).encodedJSONString() else {
            return false
        }
        do {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.pendingPong = continuation
                Task { [weak self] in
                    do {
                        try await wsTask.send(.string(text))
                    } catch {
                        await self?.failPendingPong(error: error)
                    }
                }
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(timeout))
                    await self?.failPendingPong(error: RemoteSupervisorError.timeout("ping timeout"))
                }
            }
            return true
        } catch {
            return false
        }
    }

    private func failPendingPong(error: Error) {
        if let cont = pendingPong {
            pendingPong = nil
            cont.resume(throwing: error)
        }
    }

    private func failPendingCommand(reqId: String, error: Error) {
        if let cont = pendingCommands.removeValue(forKey: reqId) {
            cont.resume(throwing: error)
        }
    }

    private func failPendingApproval(reqId: String, error: Error) {
        if let cont = pendingApprovals.removeValue(forKey: reqId) {
            cont.resume(throwing: error)
        }
    }

    private func failAllPending(error: Error) {
        failPendingPong(error: error)
        let cmds = pendingCommands.values
        pendingCommands.removeAll()
        for cont in cmds { cont.resume(throwing: error) }
        let apprs = pendingApprovals.values
        pendingApprovals.removeAll()
        for cont in apprs { cont.resume(throwing: error) }
    }

    private func teardownActiveSocket(reason: String) {
        heartbeatTask?.cancel()
        heartbeatTask = nil
        wsTask?.cancel(with: .goingAway, reason: Data(reason.utf8))
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        wsDelegate = nil
    }

    private func sleepBackoff(attempt: Int) async {
        let idx = min(max(0, attempt - 1), Self.backoffScheduleSeconds.count - 1)
        let delay = Self.backoffScheduleSeconds[idx]
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            self.retryWakeup = continuation
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(delay))
                await self?.wakeRetrySleeper()
            }
        }
    }

    private func wakeRetrySleeper() {
        if let cont = retryWakeup {
            retryWakeup = nil
            cont.resume()
        }
    }

    private func startPathMonitor() {
        lastPathSignature = nil
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            let signature = Self.pathSignature(for: path)
            Task { await self?.handleNetworkPathChanged(signature: signature) }
        }
        monitor.start(queue: DispatchQueue(label: "com.pi-rs.pie.remote.path-monitor"))
        pathMonitor = monitor
    }

    private static func pathSignature(for path: NWPath) -> String {
        let ifaces = path.availableInterfaces
            .map { "\($0.name):\($0.type)" }
            .sorted()
            .joined(separator: ",")
        return "\(path.status)|\(ifaces)|expensive:\(path.isExpensive)|constrained:\(path.isConstrained)"
    }

    private func handleNetworkPathChanged(signature: String) {
        guard isStarted, !isStopped else { return }
        if lastPathSignature == nil {
            // Record the initial satisfied path without interrupting a fresh handshake.
            lastPathSignature = signature
            return
        }
        guard lastPathSignature != signature else {
            // Ignore identical corporate Wi-Fi RA/DNS refreshes that did not change interfaces.
            return
        }
        lastPathSignature = signature
        if case .live = diagnosis {
            Task { await handleApplicationDidBecomeActive() }
        } else {
            wakeRetrySleeper()
        }
    }

    private func updateDiagnosis(_ next: ConnectionDiagnosis) {
        guard diagnosis != next else { return }
        diagnosis = next
        onDiagnosisChanged?(next)
    }

    private func broadcastSessionState(_ state: RuntimeConnectionState) {
        for record in subscriptions.values {
            record.subscriber.onConnectionStateChanged(state)
        }
    }

    private func nextRequestID(prefix: String) -> String {
        requestCounter &+= 1
        return "\(prefix)_\(requestCounter)"
    }
}
